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

type stop =
  | Refused of
      { status : int
      ; body : string
      }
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
  | Rate_limited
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

type 'stamp t =
  { lock : Mutex.t
  ; capacity : int
  ; mutable front : Report.record list
        (** records a failed send returned, oldest first; older than [back] *)
  ; back : Report.record Queue.t
  ; mutable length : int  (** [front] and [back] *)
  ; mutable held : Report.record list
        (** the records of the batch being sent that Hive has not taken *)
  ; mutable mode : 'stamp mode
  ; mutable counts : counts
  ; read_token : unit -> 'stamp Graphql_hive_publisher.token
  ; same_stamp : 'stamp -> 'stamp -> bool
  ; post :
      headers:(string * string) list ->
      body:string ->
      (Masc_http_client.response, Masc_http_client.failure) result
  ; request_id : unit -> string
  }

let create ~capacity ~read_token ~same_stamp ~post ~request_id =
  { lock = Mutex.create ()
  ; capacity
  ; front = []
  ; back = Queue.create ()
  ; length = 0
  ; held = []
  ; mode = Sending
  ; counts = { sent = 0; buffer_full = 0; hive_rejected = 0; result_unknown = 0 }
  ; read_token
  ; same_stamp
  ; post
  ; request_id
  }
;;

let locked t f = Mutex.protect t.lock f

(* The functions below up to [return_held] run with the lock held. *)

let pop_oldest t =
  let popped =
    match t.front with
    | record :: rest ->
      t.front <- rest;
      Some record
    | [] -> Queue.take_opt t.back
  in
  Option.iter (fun _ -> t.length <- t.length - 1) popped;
  popped
;;

let drop_overflow t =
  while t.length > t.capacity do
    ignore (pop_oldest t);
    t.counts <- { t.counts with buffer_full = t.counts.buffer_full + 1 }
  done
;;

let return_held t =
  t.front <- t.held @ t.front;
  t.length <- t.length + List.length t.held;
  t.held <- [];
  drop_overflow t
;;

(* The oldest records up to the report size; at least one, so a record too
   large alone meets Hive's 413. *)
let take_batch t =
  let rec take acc bytes =
    let next =
      match t.front with
      | record :: _ -> Some record
      | [] -> Queue.peek_opt t.back
    in
    match next with
    | None -> List.rev acc
    | Some record ->
      let bytes = bytes + Report.record_bytes record in
      if (not (List.is_empty acc)) && bytes > Report.max_report_bytes
      then List.rev acc
      else (
        ignore (pop_oldest t);
        take (record :: acc) bytes)
  in
  let batch = take [] 0 in
  t.held <- batch;
  batch
;;

let add t record =
  locked t (fun () ->
    Queue.push record t.back;
    t.length <- t.length + 1;
    drop_overflow t)
;;

type outcome =
  | Delivered
  | No_answer
  | Too_many_requests
  | Stop_until_new_record of stop
  | Stop_until_restart of stop

let halves chunk =
  let first = List.length chunk / 2 in
  List.filteri (fun i _ -> i < first) chunk, List.filteri (fun i _ -> i >= first) chunk
;;

(* Sends the chunks in order. Only a counted 200 or an unreadable one takes
   a chunk out of [held]: Hive has it. *)
let rec send_chunks t ~token chunks =
  match chunks with
  | [] -> Delivered
  | chunk :: rest ->
    let gone update =
      locked t (fun () ->
        t.counts <- update t.counts;
        t.held <- List.concat rest)
    in
    let records = List.length chunk in
    (match
       t.post
         ~headers:(Report.request_headers ~token ~request_id:(t.request_id ()))
         ~body:(Report.body chunk)
     with
     | Error _ -> No_answer
     | Ok { status; body; headers = _ } ->
       if status = http_ok
       then (
         match Report.read_answer body with
         | Report.Counted { accepted; rejected } when accepted + rejected = records ->
           gone (fun c ->
             { c with sent = c.sent + accepted; hive_rejected = c.hive_rejected + rejected });
           send_chunks t ~token rest
         | Report.Counted { accepted; rejected } ->
           gone (fun c -> { c with result_unknown = c.result_unknown + records });
           Stop_until_restart (Count_mismatch { accepted; rejected; records })
         | Report.Unexpected reason ->
           gone (fun c -> { c with result_unknown = c.result_unknown + records });
           Stop_until_restart (Unreadable_answer { body = cut body; reason }))
       else if status = http_too_large && records > 1
       then (
         let first, second = halves chunk in
         send_chunks t ~token (first :: second :: rest))
       else if status = http_too_many_requests
       then Too_many_requests
       else if status >= server_error_first && status <= server_error_last
       then No_answer
       else Stop_until_new_record (Refused { status; body = cut body }))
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
         match outcome with
         | Delivered | No_answer -> ()
         | Too_many_requests -> t.mode <- Rate_limited
         | Stop_until_new_record stop -> t.mode <- Stopped_until_new_record { stamp; stop }
         | Stop_until_restart stop -> t.mode <- Stopped_until_restart stop)
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       locked t (fun () -> return_held t);
       Printexc.raise_with_backtrace exn backtrace)
;;

let tick t =
  let token = t.read_token () in
  let send =
    locked t (fun () ->
      match t.mode, token with
      | Stopped_until_restart _, (Graphql_hive_publisher.Token _ | Graphql_hive_publisher.No_token _)
        -> None
      | Stopped_until_new_record { stamp = stopped; _ }, Graphql_hive_publisher.Token { value; stamp }
        ->
        if t.same_stamp stopped stamp
        then None
        else (
          t.mode <- Sending;
          Some (value, stamp))
      | (Sending | Rate_limited), Graphql_hive_publisher.Token { value; stamp } ->
        t.mode <- Sending;
        Some (value, stamp)
      | (Sending | Rate_limited | Stopped_until_new_record _), Graphql_hive_publisher.No_token _ ->
        (* As in layer 1: a record that no longer reads ends the stop, and the
           next readable one sends. *)
        t.mode <- Sending;
        None)
  in
  Option.iter (fun (token, stamp) -> send_one t ~token ~stamp) send
;;

let shutdown t =
  let mode = locked t (fun () -> t.mode) in
  (match mode, t.read_token () with
   | Sending, Graphql_hive_publisher.Token { value; stamp } -> send_one t ~token:value ~stamp
   | Sending, Graphql_hive_publisher.No_token _
   | ( (Rate_limited | Stopped_until_new_record _ | Stopped_until_restart _)
     , (Graphql_hive_publisher.Token _ | Graphql_hive_publisher.No_token _) ) -> ());
  locked t (fun () -> t.length + List.length t.held)
;;

let mode t = locked t (fun () -> t.mode)
let counts t = locked t (fun () -> t.counts)
let buffered t = locked t (fun () -> t.length + List.length t.held)

let stop_to_string = function
  | Refused { status; body } -> Printf.sprintf "HTTP %d: %s" status body
  | Unreadable_answer { body; reason } -> Printf.sprintf "200 that does not read (%s): %s" reason body
  | Count_mismatch { accepted; rejected; records } ->
    Printf.sprintf "200 counted %d accepted and %d rejected for %d records" accepted rejected records
;;

let mode_to_string = function
  | Sending -> "sending"
  | Rate_limited -> "HTTP 429: the batch waits one interval"
  | Stopped_until_new_record { stop; stamp = _ } ->
    "stopped until the hive_usage record changes: " ^ stop_to_string stop
  | Stopped_until_restart stop -> "stopped until restart: " ^ stop_to_string stop
;;
