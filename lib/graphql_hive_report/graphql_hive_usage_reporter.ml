module Report = Graphql_hive_usage_report

module Settings = Graphql_hive_settings

type settings =
  { endpoint : string
  ; usage : Settings.usage
  }

let endpoint usage_url target =
  Host_address.trim_trailing_slashes (Settings.Http_url.to_string usage_url)
  ^ "/"
  ^ Settings.Target.to_string target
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

type failure =
  | Will_retry of retry
  | Quota_exceeded
  | Stopped of stop

type failed =
  { at : float
  ; failure : failure
  }

type status =
  { started_at : float
  ; mode : unit mode
  ; counts : counts
  ; buffered : int
  ; oldest_unsent_at : float option
  ; last_success_at : float option
  ; last_failure : failed option
  }

type running =
  | Not_started
  | Token_unread of string
  | Started of (unit -> status)
  | Ended of Graphql_hive_fiber.ended

let current_running : running Atomic.t = Atomic.make Not_started
let install_running running = Atomic.set current_running running
let running () = Atomic.get current_running

let http_ok = 200
let http_too_large = 413
let http_too_many_requests = 429
let server_error_first = 500
let server_error_last = 599
let rate_limit_base_seconds = 60.0
let rate_limit_max_backoff_seconds = 3600.0
let rate_limit_max_retry_after_seconds = 86_400.0
(* 60 * 2^6 = 3840 >= 3600, so clamping the shift avoids integer overflow on
   long outages while reaching the 3600s cap. *)
let rate_limit_max_backoff_shift = 6

type retry_after =
  | Delay_seconds of float
  | Until_unix of float

type 'stamp rate_limit_backoff =
  { attempts : int
  ; next_retry_at : float
  ; stamp : 'stamp
  }

let is_ascii_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

let parse_fixed_digits ~len text =
  if String.length text = len && String.for_all is_ascii_digit text
  then int_of_string_opt text
  else None
;;

let is_leap_year year = (year mod 4 = 0 && year mod 100 <> 0) || year mod 400 = 0

let days_in_month ~year ~month =
  match month with
  | 1 | 3 | 5 | 7 | 8 | 10 | 12 -> 31
  | 4 | 6 | 9 | 11 -> 30
  | 2 -> if is_leap_year year then 29 else 28
  | _ -> 0
;;

(* Days since 1970-01-01 (Howard Hinnant's civil calendar algorithm). *)
let days_from_civil ~year ~month ~day =
  let y = if month <= 2 then year - 1 else year in
  let era = (if y >= 0 then y else y - 399) / 400 in
  let yoe = y - (era * 400) in
  let m = month + if month > 2 then -3 else 9 in
  let doy = ((153 * m) + 2) / 5 + day - 1 in
  let doe = (yoe * 365) + (yoe / 4) - (yoe / 100) + doy in
  (era * 146_097) + doe - 719_468
;;

let month_of_abbrev = function
  | "Jan" -> Some 1
  | "Feb" -> Some 2
  | "Mar" -> Some 3
  | "Apr" -> Some 4
  | "May" -> Some 5
  | "Jun" -> Some 6
  | "Jul" -> Some 7
  | "Aug" -> Some 8
  | "Sep" -> Some 9
  | "Oct" -> Some 10
  | "Nov" -> Some 11
  | "Dec" -> Some 12
  | _ -> None
;;

let is_weekday_abbrev = function
  | "Mon," | "Tue," | "Wed," | "Thu," | "Fri," | "Sat," | "Sun," -> true
  | _ -> false
;;

let parse_imf_fixdate value =
  let open Option.Syntax in
  match String.split_on_char ' ' value with
  | [ weekday; day_s; month_s; year_s; time_s; "GMT" ] when is_weekday_abbrev weekday ->
    let* day = parse_fixed_digits ~len:2 day_s in
    let* month = month_of_abbrev month_s in
    let* year = parse_fixed_digits ~len:4 year_s in
    if year < 1970 || day < 1 || day > days_in_month ~year ~month
    then None
    else (
      match String.split_on_char ':' time_s with
      | [ hour_s; min_s; sec_s ] ->
        let* hour = parse_fixed_digits ~len:2 hour_s in
        let* minute = parse_fixed_digits ~len:2 min_s in
        let* second = parse_fixed_digits ~len:2 sec_s in
        if hour > 23 || minute > 59 || second > 60
        then None
        else (
          let days = days_from_civil ~year ~month ~day in
          let sec = min second 59 in
          Some (float_of_int ((days * 86_400) + (hour * 3600) + (minute * 60) + sec)))
      | [] | _ :: _ -> None)
  | [] | _ :: _ -> None
;;

(* RFC 9110 §10.2.3: Retry-After carries either delay-seconds (1*DIGIT) or an
   IMF-fixdate. Invalid values return None and fall back to exponential
   backoff. *)
let parse_retry_after value =
  let trimmed = String.trim value in
  if String.length trimmed > 0 && String.for_all is_ascii_digit trimmed
  then Option.map (fun seconds -> Delay_seconds (float_of_int seconds)) (int_of_string_opt trimmed)
  else Option.map (fun unix -> Until_unix unix) (parse_imf_fixdate trimmed)
;;

let retry_after_of_headers headers =
  List.find_map
    (fun (name, value) ->
       if String.equal (String.lowercase_ascii name) "retry-after"
       then parse_retry_after value
       else None)
    headers
;;

let rate_limit_backoff_seconds attempts =
  let shift = min (max 0 (attempts - 1)) rate_limit_max_backoff_shift in
  Float.min rate_limit_max_backoff_seconds
    (rate_limit_base_seconds *. float_of_int (1 lsl shift))
;;

let rate_limit_wait_seconds ~now ~attempts ~retry_after =
  let backoff = rate_limit_backoff_seconds attempts in
  let hinted =
    match retry_after with
    | None -> None
    | Some (Delay_seconds seconds) -> Some seconds
    | Some (Until_unix target) -> Some (target -. now)
  in
  match hinted with
  | Some seconds when Float.is_finite seconds && seconds > 0.0 ->
    Float.max backoff (Float.min rate_limit_max_retry_after_seconds seconds)
  | Some _ | None -> backoff
;;

(* Hive's answer text is cut to this before it reaches a status or the log. *)
let max_kept_body_bytes = 512

let cut text =
  String_util.to_string (String_util.utf8_safe ~max_bytes:max_kept_body_bytes ~suffix:"" text)
;;

module String_set = Set.Make (String)

(* A queued value, the bytes of text it is counted with and when it entered
   the buffer. *)
type 'a weighed =
  { weight : int
  ; added_at : float
  ; value : 'a
  }

(* The items taken out of the buffer to become records. *)
type preparing =
  { since : float  (** when the oldest of them entered the buffer *)
  ; items : int
  }

type ('item, 'stamp) t =
  { lock : Mutex.t
  ; capacity : int
  ; max_bytes : int
  ; mutable front : Report.record weighed list
        (** records a failed send returned, oldest first; older than [ready] *)
  ; ready : Report.record weighed Queue.t  (** prepared records; older than [raw] *)
  ; mutable raw : 'item weighed Queue.t  (** added since the last preparation *)
  ; mutable length : int  (** [front], [ready] and [raw] *)
  ; mutable bytes : int  (** their weights *)
  ; mutable held : Report.record weighed list
        (** the records of the batch being sent that Hive has not taken *)
  ; mutable preparing : preparing option
        (** not in [length]; between [ready] and [raw] in age *)
  ; mutable mode : 'stamp mode
  ; mutable rate_limit : 'stamp rate_limit_backoff option
  ; mutable counts : counts
  ; started_at : float
  ; mutable last_success_at : float option
  ; mutable last_failure : failed option
  ; now : unit -> float
  ; prepare : 'item -> Report.record option
  ; yield : unit -> unit
  ; read_token : unit -> 'stamp Graphql_hive_publisher.token
  ; same_stamp : 'stamp -> 'stamp -> bool
  ; post :
      headers:(string * string) list ->
      body:string ->
      (Masc_http_client.response, Masc_http_client.failure) result
  ; request_id : unit -> string
  }

let create ~capacity ~max_bytes ~prepare ~yield ~read_token ~same_stamp ~post ~request_id ~now =
  match read_token () with
  | Graphql_hive_publisher.No_token reason -> Error reason
  | Graphql_hive_publisher.Token _ ->
    Ok
      { lock = Mutex.create ()
      ; capacity
      ; max_bytes
      ; front = []
      ; ready = Queue.create ()
      ; raw = Queue.create ()
      ; length = 0
      ; bytes = 0
      ; held = []
      ; preparing = None
      ; mode = Sending
      ; rate_limit = None
      ; counts = { sent = 0; buffer_full = 0; hive_rejected = 0; result_unknown = 0 }
      ; started_at = now ()
      ; last_success_at = None
      ; last_failure = None
      ; now
      ; prepare
      ; yield
      ; read_token
      ; same_stamp
      ; post
      ; request_id
      }
;;

let locked t f = Mutex.protect t.lock f
let weight_of values =
  List.fold_left (fun sum { weight; added_at = _; value = _ } -> sum + weight) 0 values
;;

(* The functions below up to [take_batch] run with the lock held. They count
   and move values; nothing here serializes or waits. *)

let count_in t values =
  t.length <- t.length + List.length values;
  t.bytes <- t.bytes + weight_of values
;;

let count_out t values =
  t.length <- t.length - List.length values;
  t.bytes <- t.bytes - weight_of values
;;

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
  Option.iter (fun record -> count_out t [ record ]) popped;
  popped
;;

let drop_oldest t =
  (match pop_record t with
   | Some _ -> ()
   | None ->
     Option.iter
       (fun { weight; added_at; value = _ } -> count_out t [ { weight; added_at; value = () } ])
       (Queue.take_opt t.raw));
  t.counts <- { t.counts with buffer_full = t.counts.buffer_full + 1 }
;;

let drop_overflow t =
  while t.length > 0 && (t.length > t.capacity || t.bytes > t.max_bytes) do
    drop_oldest t
  done
;;

let return_held t =
  t.front <- t.held @ t.front;
  count_in t t.held;
  t.held <- [];
  drop_overflow t
;;

(* The oldest records whose body fits the report bound; at least one, so a
   record too large alone meets Hive's 413. A map entry counts once. *)
let take_batch t =
  let rec take acc keys bytes =
    match peek_record t with
    | None -> List.rev acc
    | Some ({ value = record; weight = _; added_at = _ } as weighed) ->
      let key = Report.key record in
      let entry_bytes = if String_set.mem key keys then 0 else Report.entry_bytes record in
      let bytes = bytes + Report.operation_bytes record + entry_bytes in
      if (not (List.is_empty acc)) && bytes > Report.max_report_bytes
      then List.rev acc
      else (
        ignore (pop_record t);
        take (weighed :: acc) (String_set.add key keys) bytes)
  in
  let batch = take [] String_set.empty 0 in
  t.held <- batch;
  batch
;;

(* An item larger than the whole byte bound would push out every older
   record and then itself: it alone is dropped. *)
let add t ~bytes item =
  let added_at = t.now () in
  locked t (fun () ->
    if bytes > t.max_bytes
    then t.counts <- { t.counts with buffer_full = t.counts.buffer_full + 1 }
    else (
      let weighed = { weight = bytes; added_at; value = item } in
      Queue.push weighed t.raw;
      count_in t [ weighed ];
      drop_overflow t))
;;

(* What a record holds: its operation and its map entry. Records of one shape
   share the entry, and each still counts it, so the bound is never passed. *)
let record_bytes record = Report.operation_bytes record + Report.entry_bytes record

(* Turns what requests added into records, outside the lock, yielding
   between items so other fibers run. Items added meanwhile stay in [raw],
   newer than these. If the fiber is cancelled at a yield, or [prepare]
   raises, the records made so far join [ready] and the rest, the item being
   prepared included, go back to the front of [raw] before the exception
   goes on. A record weighs what it holds, not what its item held: the
   coordinates make it larger than the text. One over the whole bound is
   dropped alone, as in [add]. *)
let prepare_added t =
  let items =
    locked t (fun () ->
      let items = List.of_seq (Queue.to_seq t.raw) in
      Queue.clear t.raw;
      count_out t items;
      t.preparing
      <- (match items with
          | { added_at; weight = _; value = _ } :: _ ->
            Some { since = added_at; items = List.length items }
          | [] -> None);
      items)
  in
  let settle made remaining =
    locked t (fun () ->
      let made, over =
        List.partition
          (fun { weight; added_at = _; value = _ } -> weight <= t.max_bytes)
          (List.rev made)
      in
      List.iter (fun record -> Queue.push record t.ready) made;
      count_in t made;
      t.counts <- { t.counts with buffer_full = t.counts.buffer_full + List.length over };
      let raw = Queue.of_seq (List.to_seq remaining) in
      Queue.transfer t.raw raw;
      t.raw <- raw;
      count_in t remaining;
      t.preparing <- None;
      drop_overflow t)
  in
  let rec go made = function
    | [] -> settle made []
    | ({ weight = _; added_at; value } :: rest) as remaining ->
      (match
         t.yield ();
         t.prepare value
       with
       | prepared ->
         let made =
           Option.fold prepared ~none:made ~some:(fun record ->
             { weight = record_bytes record; added_at; value = record } :: made)
         in
         go made rest
       | exception exn ->
         let backtrace = Printexc.get_raw_backtrace () in
         settle made remaining;
         Printexc.raise_with_backtrace exn backtrace)
  in
  go [] items
;;

type outcome =
  | Delivered
  | Retry of retry
  | Too_many_requests of retry_after option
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
    let gone ~success update =
      locked t (fun () ->
        t.counts <- update t.counts;
        t.held <- List.concat rest;
        Option.iter
          (fun at ->
            t.last_success_at <- Some at;
            t.rate_limit <- None)
          success)
    in
    let unknown stop =
      gone ~success:None (fun c -> { c with result_unknown = c.result_unknown + records });
      Stop_until_restart stop
    in
    let by_status status ~retry_after ~answered ~refused =
      match classify status with
      | Answered -> answered ()
      | Too_large when records > 1 ->
        let first, second = halves chunk in
        send_chunks t ~token (first :: second :: rest)
      | Over_quota -> Too_many_requests retry_after
      | Server_failed -> Retry (Server_error status)
      | Too_large | Refused_status -> Stop_until_new_record (refused ())
    in
    (* The body names every request of the interval and holds each document
       they ran. *)
    let body =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Report.body (List.map (fun { value; weight = _; added_at = _ } -> value) chunk))
    in
    (match
       t.post ~headers:(Report.request_headers ~token ~request_id:(t.request_id ())) ~body
     with
     | Ok { status; body; headers } ->
       let retry_after =
         if status = http_too_many_requests then retry_after_of_headers headers else None
       in
       by_status status ~retry_after
         ~answered:(fun () ->
           match Report.read_answer body with
           | Report.Counted { accepted; rejected } when accepted + rejected = records ->
             gone ~success:(Some (t.now ())) (fun c ->
               { c with sent = c.sent + accepted; hive_rejected = c.hive_rejected + rejected });
             send_chunks t ~token rest
           | Report.Counted { accepted; rejected } ->
             unknown (Count_mismatch { accepted; rejected; records })
           | Report.Unexpected reason -> unknown (Unreadable_answer { body = cut body; reason }))
         ~refused:(fun () -> Refused { status; body = cut body })
     | Error (Masc_http_client.Request_failed (Masc_http_client.Pool.Body_limit_exceeded { status; limit }))
       ->
       by_status status ~retry_after:None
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
       let at = t.now () in
       locked t (fun () ->
         return_held t;
         let mode, failure =
           match outcome with
           | Delivered ->
             t.rate_limit <- None;
             Sending, None
           | Retry retry ->
             t.rate_limit <- None;
             Retrying retry, Some (Will_retry retry)
           | Too_many_requests retry_after ->
             let attempts =
               match t.rate_limit with
               | Some { attempts; stamp = prev_stamp; next_retry_at = _ }
                 when t.same_stamp prev_stamp stamp -> attempts + 1
               | Some _ | None -> 1
             in
             let wait = rate_limit_wait_seconds ~now:at ~attempts ~retry_after in
             t.rate_limit <- Some { attempts; next_retry_at = at +. wait; stamp };
             Rate_limited, Some Quota_exceeded
           | Stop_until_new_record stop ->
             t.rate_limit <- None;
             Stopped_until_new_record { stamp; stop }, Some (Stopped stop)
           | Stop_until_restart stop ->
             t.rate_limit <- None;
             Stopped_until_restart stop, Some (Stopped stop)
         in
         t.mode <- mode;
         Option.iter (fun failure -> t.last_failure <- Some { at; failure }) failure)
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
  let now = t.now () in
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
      | (Sending | Retrying _), Graphql_hive_publisher.Token { value; stamp } ->
        Some (value, stamp), false
      | Rate_limited, Graphql_hive_publisher.Token { value; stamp } ->
        (match t.rate_limit with
         | Some { next_retry_at; stamp = limited_stamp; attempts = _ } ->
           if not (t.same_stamp limited_stamp stamp)
           then (
             t.rate_limit <- None;
             Some (value, stamp), false)
           else if now < next_retry_at
           then None, false
           else Some (value, stamp), false
         | None -> Some (value, stamp), false)
      | ( (Sending | Retrying _ | Rate_limited | Waiting_for_token _ | Stopped_until_new_record _)
        , Graphql_hive_publisher.No_token reason ) ->
        (* As in layer 1: a record that no longer reads ends a stop, and the
           next readable one sends. *)
        t.mode <- Waiting_for_token reason;
        t.rate_limit <- None;
        None, false)
  in
  Option.iter (fun (token, stamp) -> send_one t ~token ~stamp) send;
  let after = mode t in
  if resumed || kind before <> kind after then Some after else None
;;

let shutdown t =
  prepare_added t;
  match mode t, t.read_token () with
  | (Sending | Retrying _ | Waiting_for_token _), Graphql_hive_publisher.Token { value; stamp } ->
    send_one t ~token:value ~stamp
  | (Sending | Retrying _ | Waiting_for_token _), Graphql_hive_publisher.No_token _
  | ( (Rate_limited | Stopped_until_new_record _ | Stopped_until_restart _)
    , (Graphql_hive_publisher.Token _ | Graphql_hive_publisher.No_token _) ) -> ()
;;

let counts t = locked t (fun () -> t.counts)

(* Called under the lock. Items being prepared have left [length]. *)
let waiting t =
  let preparing = Option.fold t.preparing ~none:0 ~some:(fun { items; since = _ } -> items) in
  t.length + List.length t.held + preparing
;;

let buffered t = locked t (fun () -> waiting t)

let without_stamp : 'stamp mode -> unit mode = function
  | Sending -> Sending
  | Retrying retry -> Retrying retry
  | Rate_limited -> Rate_limited
  | Waiting_for_token reason -> Waiting_for_token reason
  | Stopped_until_new_record { stamp = _; stop } -> Stopped_until_new_record { stamp = (); stop }
  | Stopped_until_restart stop -> Stopped_until_restart stop
;;

(* Records leave in the order they came: the batch being sent, the returned
   records, the prepared ones, the items being prepared, then the newest. So
   the first that is there is the oldest. *)
let oldest_unsent_at t =
  let head = function
    | { added_at; weight = _; value = _ } :: _ -> Some added_at
    | [] -> None
  in
  let queue_head queue = Option.map (fun { added_at; _ } -> added_at) (Queue.peek_opt queue) in
  List.find_map
    (fun read -> read ())
    [ (fun () -> head t.held)
    ; (fun () -> head t.front)
    ; (fun () -> queue_head t.ready)
    ; (fun () -> Option.map (fun { since; items = _ } -> since) t.preparing)
    ; (fun () -> queue_head t.raw)
    ]
;;

let status t =
  locked t (fun () ->
    { started_at = t.started_at
    ; mode = without_stamp t.mode
    ; counts = t.counts
    ; buffered = waiting t
    ; oldest_unsent_at = oldest_unsent_at t
    ; last_success_at = t.last_success_at
    ; last_failure = t.last_failure
    })
;;

let stop_to_string = function
  | Refused { status; body } -> Printf.sprintf "HTTP %d: %s" status body
  | Answer_too_large { status; limit } ->
    Printf.sprintf "HTTP %d with an answer over %d bytes" status limit
  | Not_sent failure -> "not sent: " ^ Masc_http_client.failure_to_string failure
  | Unreadable_answer { body; reason } -> Printf.sprintf "200 that does not read (%s): %s" reason body
  | Count_mismatch { accepted; rejected; records } ->
    Printf.sprintf "200 counted %d accepted and %d rejected for %d records" accepted rejected records
;;

let failure_to_string = function
  | Will_retry (No_response failure) -> "no answer: " ^ Masc_http_client.failure_to_string failure
  | Will_retry (Server_error status) -> Printf.sprintf "HTTP %d" status
  | Quota_exceeded -> "HTTP 429: over the monthly quota"
  | Stopped stop -> stop_to_string stop
;;

let mode_to_string = function
  | Sending -> "sending"
  | Retrying (No_response failure) ->
    "no answer to the last batch: " ^ Masc_http_client.failure_to_string failure
  | Retrying (Server_error status) -> Printf.sprintf "HTTP %d to the last batch" status
  | Rate_limited -> "HTTP 429 to the last batch"
  | Waiting_for_token reason -> "waiting for the hive_usage record: " ^ reason
  | Stopped_until_new_record { stop; stamp = _ } ->
    "stopped until the hive_usage record changes or the server restarts: " ^ stop_to_string stop
  | Stopped_until_restart stop -> "stopped until restart: " ^ stop_to_string stop
;;
