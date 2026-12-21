module Report = Graphql_hive_usage_report

module Settings = Graphql_hive_settings

type settings =
  { endpoint : string
  ; usage : Settings.usage
  }

let endpoint usage_url target =
  let base = Settings.Http_url.to_string usage_url in
  let base =
    if String.ends_with ~suffix:"/" base then String.sub base 0 (String.length base - 1) else base
  in
  base ^ "/" ^ Settings.Target.to_string target
;;

let enabled = function
  | None
  | Some Settings.Absent
  | Some (Settings.Refused _)
  | Some (Settings.Configured { usage = Settings.Off _; _ }) -> None
  | Some (Settings.Configured { target; usage = Settings.On usage; _ }) ->
    Some { endpoint = endpoint usage.usage_url target; usage }
;;

let max_answer_bytes = 64 * 1024

type retry =
  | No_response of Masc_http_client.failure
  | Server_error of int

type stop =
  | Refused of
      { status : int
      ; body : string
      }
  | Answer_too_large of
      { status : int
      ; limit : int
      }
  | Not_sent of Masc_http_client.failure
  | Unreadable_answer of
      { body : string
      ; reason : string
      }
  | Count_mismatch of
      { accepted : int
      ; rejected : int
      ; records : int
      }

type 'stamp mode =
  | Sending
  | Retrying of retry
  | Rate_limited
  | Waiting_for_token of string
  | Stopped_until_new_record of
      { stamp : 'stamp
      ; stop : stop
      }
  | Stopped_until_restart of stop

type counts =
  { sent : int
  ; buffer_full : int
  ; hive_rejected : int
  ; result_unknown : int
  }

let http_ok = 200
let http_too_large = 413
let http_too_many_requests = 429
let server_error_first = 500
let server_error_last = 599

(* Hive's answer text is cut to this before it reaches a status or the log. *)
let max_kept_body_bytes = 512

let cut text =
  if String.length text <= max_kept_body_bytes then text else String.sub text 0 max_kept_body_bytes
;;

module String_set = Set.Make (String)

type ('item, 'stamp) t =
  { lock : Mutex.t
  ; capacity : int
  ; mutable front : Report.record list
        (** records a failed send returned, oldest first; older than [ready] *)
  ; ready : Report.record Queue.t  (** prepared records; older than [raw] *)
  ; raw : 'item Queue.t  (** added since the last preparation *)
  ; mutable length : int  (** [front], [ready] and [raw] *)
  ; mutable held : Report.record list
        (** the records of the batch being sent that Hive has not taken *)
  ; mutable mode : 'stamp mode
  ; mutable counts : counts
  ; prepare : 'item -> Report.record option
  ; read_token : unit -> 'stamp Graphql_hive_publisher.token
  ; same_stamp : 'stamp -> 'stamp -> bool
  ; post :
      headers:(string * string) list ->
      body:string ->
      (Masc_http_client.response, Masc_http_client.failure) result
  ; request_id : unit -> string
  }

let create ~capacity ~prepare ~read_token ~same_stamp ~post ~request_id =
  match read_token () with
  | Graphql_hive_publisher.No_token reason -> Error reason
  | Graphql_hive_publisher.Token _ ->
    Ok
      { lock = Mutex.create ()
      ; capacity
      ; front = []
      ; ready = Queue.create ()
      ; raw = Queue.create ()
      ; length = 0
      ; held = []
      ; mode = Sending
      ; counts = { sent = 0; buffer_full = 0; hive_rejected = 0; result_unknown = 0 }
      ; prepare
      ; read_token
      ; same_stamp
      ; post
      ; request_id
      }
;;

let locked t f = Mutex.protect t.lock f

(* The functions below up to [take_batch] run with the lock held. They count
   and move values; nothing here serializes or waits. *)

let peek_record t =
  match t.front with
  | record :: _ -> Some record
  | [] -> Queue.peek_opt t.ready
;;

let pop_record t =
  let popped =
    match t.front with
    | record :: rest ->
      t.front <- rest;
      Some record
    | [] -> Queue.take_opt t.ready
  in
  Option.iter (fun _ -> t.length <- t.length - 1) popped;
  popped
;;

let drop_oldest t =
  (match pop_record t with
   | Some _ -> ()
   | None ->
     Option.iter (fun _ -> t.length <- t.length - 1) (Queue.take_opt t.raw));
  t.counts <- { t.counts with buffer_full = t.counts.buffer_full + 1 }
;;

let drop_overflow t =
  while t.length > t.capacity do
    drop_oldest t
  done
;;

let return_held t =
  t.front <- t.held @ t.front;
  t.length <- t.length + List.length t.held;
  t.held <- [];
  drop_overflow t
;;

(* The oldest records whose body fits the report bound; at least one, so a
   record too large alone meets Hive's 413. A map entry counts once. *)
let take_batch t =
  let rec take acc keys bytes =
    match peek_record t with
    | None -> List.rev acc
    | Some record ->
      let key = Report.key record in
      let entry_bytes = if String_set.mem key keys then 0 else Report.entry_bytes record in
      let bytes = bytes + Report.operation_bytes record + entry_bytes in
      if (not (List.is_empty acc)) && bytes > Report.max_report_bytes
      then List.rev acc
      else (
        ignore (pop_record t);
        take (record :: acc) (String_set.add key keys) bytes)
  in
  let batch = take [] String_set.empty 0 in
  t.held <- batch;
  batch
;;

let add t item =
  locked t (fun () ->
    Queue.push item t.raw;
    t.length <- t.length + 1;
    drop_overflow t)
;;

(* Turns what requests added into records, outside the lock. Items added
   meanwhile stay in [raw], newer than these. *)
let prepare_added t =
  let items =
    locked t (fun () ->
      let items = Queue.create () in
      Queue.transfer t.raw items;
      t.length <- t.length - Queue.length items;
      items)
  in
  let records = Queue.fold (fun acc item -> Option.fold ~none:acc ~some:(fun r -> r :: acc) (t.prepare item)) [] items in
  locked t (fun () ->
    List.iter (fun record -> Queue.push record t.ready) (List.rev records);
    t.length <- t.length + List.length records;
    drop_overflow t)
;;

type outcome =
  | Delivered
  | Retry of retry
  | Too_many_requests
  | Stop_until_new_record of stop
  | Stop_until_restart of stop

type status_class =
  | Answered
  | Too_large
  | Over_quota
  | Server_failed
  | Refused_status

let classify status =
  if status = http_ok
  then Answered
  else if status = http_too_large
  then Too_large
  else if status = http_too_many_requests
  then Over_quota
  else if status >= server_error_first && status <= server_error_last
  then Server_failed
  else Refused_status
;;

let halves chunk =
  let first = List.length chunk / 2 in
  List.filteri (fun i _ -> i < first) chunk, List.filteri (fun i _ -> i >= first) chunk
;;

(* Sends the chunks in order. Only a 200 takes a chunk out of [held]: Hive
   has it, read or not. *)
let rec send_chunks t ~token chunks =
  match chunks with
  | [] -> Delivered
  | chunk :: rest ->
    let records = List.length chunk in
    let gone update =
      locked t (fun () ->
        t.counts <- update t.counts;
        t.held <- List.concat rest)
    in
    let unknown stop =
      gone (fun c -> { c with result_unknown = c.result_unknown + records });
      Stop_until_restart stop
    in
    let by_status status ~answered ~refused =
      match classify status with
      | Answered -> answered ()
      | Too_large when records > 1 ->
        let first, second = halves chunk in
        send_chunks t ~token (first :: second :: rest)
      | Over_quota -> Too_many_requests
      | Server_failed -> Retry (Server_error status)
      | Too_large | Refused_status -> Stop_until_new_record (refused ())
    in
    (match
       t.post
         ~headers:(Report.request_headers ~token ~request_id:(t.request_id ()))
         ~body:(Report.body chunk)
     with
     | Ok { status; body; headers = _ } ->
       by_status status
         ~answered:(fun () ->
           match Report.read_answer body with
           | Report.Counted { accepted; rejected } when accepted + rejected = records ->
             gone (fun c ->
               { c with sent = c.sent + accepted; hive_rejected = c.hive_rejected + rejected });
             send_chunks t ~token rest
           | Report.Counted { accepted; rejected } ->
             unknown (Count_mismatch { accepted; rejected; records })
           | Report.Unexpected reason -> unknown (Unreadable_answer { body = cut body; reason }))
         ~refused:(fun () -> Refused { status; body = cut body })
     | Error (Masc_http_client.Request_failed (Masc_http_client.Pool.Body_limit_exceeded { status; limit }))
       ->
       by_status status
         ~answered:(fun () -> unknown (Answer_too_large { status; limit }))
         ~refused:(fun () -> Answer_too_large { status; limit })
     | Error (Masc_http_client.Request_failed (Masc_http_client.Pool.Invalid_request _) as failure) ->
       Stop_until_new_record (Not_sent failure)
     | Error
         (( Masc_http_client.Pool_unavailable
          | Masc_http_client.Request_failed
              ( Masc_http_client.Pool.Connect_failed _ | Masc_http_client.Pool.Connect_held_back _
              | Masc_http_client.Pool.Timed_out _ | Masc_http_client.Pool.Idle_timed_out _
              | Masc_http_client.Pool.Exchange_failed _ ) ) as failure) -> Retry (No_response failure))
;;

(* One batch; whatever Hive did not take goes back to the buffer, also when
   the send raises (a cancelled fiber). *)
let send_one t ~token ~stamp =
  match locked t (fun () -> take_batch t) with
  | [] -> ()
  | batch ->
    (match send_chunks t ~token [ batch ] with
     | outcome ->
       locked t (fun () ->
         return_held t;
         t.mode
         <- (match outcome with
             | Delivered -> Sending
             | Retry retry -> Retrying retry
             | Too_many_requests -> Rate_limited
             | Stop_until_new_record stop -> Stopped_until_new_record { stamp; stop }
             | Stop_until_restart stop -> Stopped_until_restart stop))
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       locked t (fun () -> return_held t);
       Printexc.raise_with_backtrace exn backtrace)
;;

let kind = function
  | Sending -> `Sending
  | Retrying _ -> `Retrying
  | Rate_limited -> `Rate_limited
  | Waiting_for_token _ -> `Waiting_for_token
  | Stopped_until_new_record _ -> `Stopped_until_new_record
  | Stopped_until_restart _ -> `Stopped_until_restart
;;

let mode t = locked t (fun () -> t.mode)

let tick t =
  prepare_added t;
  let before = mode t in
  let token = t.read_token () in
  let send, resumed =
    locked t (fun () ->
      match t.mode, token with
      | Stopped_until_restart _, (Graphql_hive_publisher.Token _ | Graphql_hive_publisher.No_token _)
        -> None, false
      | Stopped_until_new_record { stamp = stopped; _ }, Graphql_hive_publisher.Token { value; stamp }
        ->
        if t.same_stamp stopped stamp
        then None, false
        else (
          t.mode <- Sending;
          Some (value, stamp), true)
      | Waiting_for_token _, Graphql_hive_publisher.Token { value; stamp } ->
        t.mode <- Sending;
        Some (value, stamp), false
      | (Sending | Retrying _ | Rate_limited), Graphql_hive_publisher.Token { value; stamp } ->
        Some (value, stamp), false
      | ( (Sending | Retrying _ | Rate_limited | Waiting_for_token _ | Stopped_until_new_record _)
        , Graphql_hive_publisher.No_token reason ) ->
        (* As in layer 1: a record that no longer reads ends a stop, and the
           next readable one sends. *)
        t.mode <- Waiting_for_token reason;
        None, false)
  in
  Option.iter (fun (token, stamp) -> send_one t ~token ~stamp) send;
  let after = mode t in
  if resumed || kind before <> kind after then Some after else None
;;

let shutdown t =
  prepare_added t;
  (match mode t, t.read_token () with
   | (Sending | Retrying _ | Waiting_for_token _), Graphql_hive_publisher.Token { value; stamp } ->
     send_one t ~token:value ~stamp
   | (Sending | Retrying _ | Waiting_for_token _), Graphql_hive_publisher.No_token _
   | ( (Rate_limited | Stopped_until_new_record _ | Stopped_until_restart _)
     , (Graphql_hive_publisher.Token _ | Graphql_hive_publisher.No_token _) ) -> ());
  locked t (fun () -> t.length + List.length t.held)
;;

let counts t = locked t (fun () -> t.counts)
let buffered t = locked t (fun () -> t.length + List.length t.held)

let stop_to_string = function
  | Refused { status; body } -> Printf.sprintf "HTTP %d: %s" status body
  | Answer_too_large { status; limit } ->
    Printf.sprintf "HTTP %d with an answer over %d bytes" status limit
  | Not_sent failure -> "not sent: " ^ Masc_http_client.failure_to_string failure
  | Unreadable_answer { body; reason } -> Printf.sprintf "200 that does not read (%s): %s" reason body
  | Count_mismatch { accepted; rejected; records } ->
    Printf.sprintf "200 counted %d accepted and %d rejected for %d records" accepted rejected records
;;

let mode_to_string = function
  | Sending -> "sending"
  | Retrying (No_response failure) ->
    "no answer, the batch goes again next interval: " ^ Masc_http_client.failure_to_string failure
  | Retrying (Server_error status) -> Printf.sprintf "HTTP %d, the batch goes again next interval" status
  | Rate_limited -> "HTTP 429: the batch waits one interval"
  | Waiting_for_token reason -> "waiting for the hive_usage record: " ^ reason
  | Stopped_until_new_record { stop; stamp = _ } ->
    "stopped until the hive_usage record changes: " ^ stop_to_string stop
  | Stopped_until_restart stop -> "stopped until restart: " ^ stop_to_string stop
;;
