(* Layer 3 of RFC the-registry-knows-who-reads-each-field (§3.4, row 3b):
   the usage buffer and its sender against a scripted Hive. Each record's
   timestamp is its id, so a test reads which records a request carried. *)

module R = Graphql_hive_usage_reporter
module Report = Graphql_hive_usage_report
module P = Graphql_hive_publisher

let document =
  match Graphql_parser.parse "query Q { ping }" with
  | Ok document -> document
  | Error message -> failwith message
;;

let some = function
  | Some record -> record
  | None -> Alcotest.fail "no record"
;;

let record id =
  some
    (Option.map
       (fun entry -> Report.record entry ~timestamp_ms:id ~duration_ns:1000 ~errors_total:0 ~client:None ~document_id:None)
       (Report.entry ~request_operation_name:None ~document ~coordinates:[ "Query.ping" ]))
;;

let ids_of_body body =
  match Yojson.Safe.from_string body with
  | `Assoc fields ->
    (match List.assoc "operations" fields with
     | `List operations ->
       List.map
         (function
           | `Assoc op ->
             (match List.assoc "timestamp" op with
              | `Int id -> id
              | _ -> Alcotest.fail "timestamp")
           | _ -> Alcotest.fail "operation")
         operations
     | _ -> Alcotest.fail "operations")
  | _ -> Alcotest.fail "body"
;;

let response ?(headers = []) status body :
    (Masc_http_client.response, Masc_http_client.failure) result =
  Ok { Masc_http_client.status; headers; body }
;;

let counted ~accepted ~rejected =
  response 200
    (Printf.sprintf {|{"id":"r1","operations":{"accepted":%d,"rejected":%d}}|} accepted rejected)
;;

(* Hive answers with [answer] for the ids of each request; [sent] keeps the
   ids of every request in order. [during] runs inside the request. *)
type hive =
  { mutable answer : int list -> (Masc_http_client.response, Masc_http_client.failure) result
  ; mutable sent : int list list
  ; mutable during : unit -> unit
  ; mutable yield : unit -> unit  (** what preparation yields to *)
  ; mutable token : int P.token
  ; mutable clock : float  (** what [now] reads *)
  }

let all_taken ids = counted ~accepted:(List.length ids) ~rejected:0

let make ?(capacity = 100) ?(max_bytes = 1_000_000) () =
  let hive =
    { answer = all_taken
    ; sent = []
    ; during = ignore
    ; yield = ignore
    ; token = P.Token { value = "secret"; stamp = 1 }
    ; clock = 1.
    }
  in
  let post ~headers ~body =
    Alcotest.(check (option string)) "version header" (Some "2")
      (List.assoc_opt "X-Usage-API-Version" headers);
    let ids = ids_of_body body in
    hive.sent <- hive.sent @ [ ids ];
    hive.during ();
    hive.answer ids
  in
  let reporter =
    match
      R.create ~capacity ~max_bytes ~prepare:Option.some
        ~yield:(fun () -> hive.yield ())
        ~read_token:(fun () -> hive.token)
        ~same_stamp:Int.equal ~post ~request_id:(fun () -> "req")
        ~now:(fun () -> hive.clock)
    with
    | Ok reporter -> reporter
    | Error reason -> Alcotest.fail reason
  in
  hive, reporter
;;

let add_ids ?(bytes = 1) reporter ids = List.iter (fun id -> R.add reporter ~bytes (record id)) ids
let range a b = List.init (b - a + 1) (fun i -> a + i)
let ints = Alcotest.(list int)
let last_sent hive = List.nth hive.sent (List.length hive.sent - 1)

let name_of_mode = function
  | R.Sending -> "sending"
  | R.Retrying (R.No_response _) -> "retrying: no response"
  | R.Retrying (R.Server_error status) -> Printf.sprintf "retrying: %d" status
  | R.Rate_limited -> "rate limited"
  | R.Waiting_for_token reason -> "waiting: " ^ reason
  | R.Stopped_until_new_record _ -> "stopped until new record"
  | R.Stopped_until_restart _ -> "stopped until restart"
;;

let mode_name reporter = name_of_mode (R.mode reporter)
let tick reporter = ignore (R.tick reporter)

let is_sending reporter = String.equal (mode_name reporter) "sending"

(* Every record added is sent, rejected, of unknown result, dropped as
   buffer-full, or still held: none is counted twice. *)
let check_conserved reporter ~added =
  let c = R.counts reporter in
  Alcotest.(check int) "records conserved" added
    (c.sent + c.hive_rejected + c.result_unknown + c.buffer_full + R.buffered reporter)
;;

let test_full_buffer_drops_oldest () =
  let hive, reporter = make ~capacity:3 () in
  add_ids reporter (range 1 5);
  Alcotest.(check int) "buffer full" 2 (R.counts reporter).buffer_full;
  tick reporter;
  Alcotest.check ints "the newest stay" [ 3; 4; 5 ] (last_sent hive);
  check_conserved reporter ~added:5
;;

(* Records that arrive while a batch is out fill the buffer, not the batch;
   when the batch comes back the overflow drops the oldest, once each. *)
let test_batch_in_flight_is_not_counted_twice () =
  let hive, reporter = make ~capacity:3 () in
  add_ids reporter (range 1 3);
  hive.answer <- (fun _ -> response 503 "");
  hive.during <- (fun () -> add_ids reporter (range 4 7));
  tick reporter;
  Alcotest.check ints "batch" [ 1; 2; 3 ] (last_sent hive);
  let c = R.counts reporter in
  (* 4..7 in a buffer of 3 drops 4; 1..3 back in front then drops 1, 2, 3. *)
  Alcotest.(check int) "buffer full" 4 c.buffer_full;
  check_conserved reporter ~added:7;
  hive.during <- ignore;
  hive.answer <- all_taken;
  tick reporter;
  Alcotest.check ints "left" [ 5; 6; 7 ] (last_sent hive)
;;

let test_retry_sends_the_same_records () =
  List.iter
    (fun (label, failing, mode_after, advance_seconds) ->
       let hive, reporter = make () in
       add_ids reporter [ 1; 2 ];
       hive.answer <- (fun _ -> failing);
       tick reporter;
       Alcotest.(check string) (label ^ ": mode") mode_after (mode_name reporter);
       add_ids reporter [ 3 ];
       hive.answer <- all_taken;
       hive.clock <- hive.clock +. advance_seconds;
       tick reporter;
       Alcotest.check ints (label ^ ": same records first") [ 1; 2; 3 ] (last_sent hive);
       Alcotest.(check int) (label ^ ": sent") 3 (R.counts reporter).sent;
       Alcotest.(check bool) (label ^ ": sending") true (is_sending reporter))
    [ "5xx", response 502 "", "retrying: 502", 0.
    ; "no response", Error Masc_http_client.Pool_unavailable, "retrying: no response", 0.
    ; ( "timed out"
      , Error (Masc_http_client.Request_failed (Masc_http_client.Pool.Timed_out { after_seconds = 1. }))
      , "retrying: no response"
      , 0. )
    ; ( "5xx answer over the limit"
      , Error
          (Masc_http_client.Request_failed
             (Masc_http_client.Pool.Body_limit_exceeded { status = 503; limit = 10 }))
      , "retrying: 503"
      , 0. )
    ; "429", response 429 "", "rate limited", 60.
    ]
;;

(* Consecutive 429s apply capped exponential backoff (60s -> 120s -> ... ->
   3600s), skipping POSTs during cooldown, and reset after a successful send. *)
let test_rate_limit_exponential_backoff_and_reset () =
  let hive, reporter = make () in
  hive.clock <- 100.;
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response 429 "");
  Alcotest.(check (option string)) "first 429 reports rate limited" (Some "rate limited")
    (Option.map name_of_mode (R.tick reporter));
  Alcotest.(check int) "one request sent" 1 (List.length hive.sent);
  Alcotest.(check int) "record returned to buffer" 1 (R.buffered reporter);
  let check_cooldown ~sent_so_far ~wait_seconds =
    let start = hive.clock in
    hive.clock <- start +. wait_seconds -. 1.;
    Alcotest.(check (option string))
      (Printf.sprintf "skipped before %.0fs" wait_seconds)
      None
      (Option.map name_of_mode (R.tick reporter));
    Alcotest.(check int)
      (Printf.sprintf "no POST during %.0fs cooldown" wait_seconds)
      sent_so_far
      (List.length hive.sent);
    hive.clock <- start +. wait_seconds;
    Alcotest.(check (option string))
      (Printf.sprintf "retry at %.0fs still rate limited" wait_seconds)
      None
      (Option.map name_of_mode (R.tick reporter));
    Alcotest.(check int)
      (Printf.sprintf "retried once at %.0fs" wait_seconds)
      (sent_so_far + 1)
      (List.length hive.sent)
  in
  List.iteri
    (fun index wait_seconds -> check_cooldown ~sent_so_far:(index + 1) ~wait_seconds)
    [ 60.; 120.; 240.; 480.; 960.; 1920.; 3600.; 3600. ];
  let before_recovery = List.length hive.sent in
  let start = hive.clock in
  hive.answer <- all_taken;
  hive.clock <- start +. 3599.;
  Alcotest.(check (option string)) "still in capped cooldown" None
    (Option.map name_of_mode (R.tick reporter));
  Alcotest.(check int) "no POST before cap expires" before_recovery (List.length hive.sent);
  hive.clock <- start +. 3600.;
  Alcotest.(check (option string)) "recovers to sending" (Some "sending")
    (Option.map name_of_mode (R.tick reporter));
  Alcotest.(check int) "sent after recovery" 1 (R.counts reporter).sent;
  Alcotest.(check int) "buffer drained" 0 (R.buffered reporter);
  (* After recovery, a fresh 429 starts back at 60s instead of 3600s. *)
  add_ids reporter [ 2 ];
  hive.answer <- (fun _ -> response 429 "");
  Alcotest.(check (option string)) "fresh 429" (Some "rate limited")
    (Option.map name_of_mode (R.tick reporter));
  let after_reset = List.length hive.sent in
  let reset_at = hive.clock in
  hive.answer <- all_taken;
  hive.clock <- reset_at +. 59.;
  tick reporter;
  Alcotest.(check int) "59s after reset still skipped" after_reset (List.length hive.sent);
  hive.clock <- reset_at +. 60.;
  Alcotest.(check (option string)) "60s after reset sends and recovers" (Some "sending")
    (Option.map name_of_mode (R.tick reporter));
  Alcotest.(check int) "second record sent" 2 (R.counts reporter).sent
;;

(* Retry-After (delta-seconds or IMF-fixdate) extends cooldown past the base
   backoff; shorter, past, or malformed headers keep the exponential floor,
   and rotating the token record wakes up immediately. *)
let test_rate_limit_retry_after_header () =
  (* Delta-seconds longer than the 60s base backoff. *)
  let hive, reporter = make () in
  hive.clock <- 1000.;
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response ~headers:[ "Retry-After", "300" ] 429 "");
  tick reporter;
  Alcotest.(check int) "initial 429" 1 (List.length hive.sent);
  hive.answer <- all_taken;
  hive.clock <- 1060.;
  tick reporter;
  Alcotest.(check int) "skipped past 60s while Retry-After holds" 1 (List.length hive.sent);
  hive.clock <- 1299.;
  tick reporter;
  Alcotest.(check int) "still skipped at 299s" 1 (List.length hive.sent);
  hive.clock <- 1300.;
  tick reporter;
  Alcotest.(check int) "retried at 300s" 2 (List.length hive.sent);
  Alcotest.(check bool) "recovered" true (is_sending reporter);
  (* Shorter delta-seconds keeps the 60s backoff floor (case-insensitive header). *)
  add_ids reporter [ 2 ];
  hive.clock <- 2000.;
  hive.answer <- (fun _ -> response ~headers:[ "retry-after", "10" ] 429 "");
  tick reporter;
  hive.answer <- all_taken;
  hive.clock <- 2059.;
  tick reporter;
  Alcotest.(check int) "short Retry-After still respects 60s floor" 3 (List.length hive.sent);
  hive.clock <- 2060.;
  tick reporter;
  Alcotest.(check int) "retried at 60s floor" 4 (List.length hive.sent);
  (* IMF-fixdate: Sun, 06 Nov 1994 08:49:37 GMT = Unix 784_111_777. *)
  add_ids reporter [ 3 ];
  hive.clock <- 784_111_000.;
  hive.answer <-
    (fun _ -> response ~headers:[ "Retry-After", "Sun, 06 Nov 1994 08:49:37 GMT" ] 429 "");
  tick reporter;
  hive.answer <- all_taken;
  hive.clock <- 784_111_776.;
  tick reporter;
  Alcotest.(check int) "skipped before HTTP-date" 5 (List.length hive.sent);
  hive.clock <- 784_111_777.;
  tick reporter;
  Alcotest.(check int) "retried at HTTP-date" 6 (List.length hive.sent);
  (* Past HTTP-date and malformed Retry-After fall back to the 60s backoff. *)
  List.iter
    (fun (label, header_val, start_clock) ->
       let before = List.length hive.sent in
       add_ids reporter [ 4 ];
       hive.clock <- start_clock;
       hive.answer <- (fun _ -> response ~headers:[ "Retry-After", header_val ] 429 "");
       tick reporter;
       hive.answer <- all_taken;
       hive.clock <- start_clock +. 59.;
       tick reporter;
       Alcotest.(check int) (label ^ ": skipped before 60s") (before + 1) (List.length hive.sent);
       hive.clock <- start_clock +. 60.;
       tick reporter;
       Alcotest.(check int) (label ^ ": retried at 60s") (before + 2) (List.length hive.sent))
    [ "past HTTP-date", "Sun, 06 Nov 1994 08:49:37 GMT", 784_112_000.
    ; "malformed header", "not-a-date", 784_113_000.
    ];
  (* A new token record clears cooldown and sends on the next tick. *)
  let before = List.length hive.sent in
  add_ids reporter [ 5 ];
  hive.clock <- 784_114_000.;
  hive.answer <- (fun _ -> response ~headers:[ "Retry-After", "3600" ] 429 "");
  tick reporter;
  hive.answer <- all_taken;
  hive.clock <- 784_114_010.;
  tick reporter;
  Alcotest.(check int) "same token stays in cooldown" (before + 1) (List.length hive.sent);
  hive.token <- P.Token { value = "new"; stamp = 2 };
  Alcotest.(check (option string)) "new token wakes up and recovers" (Some "sending")
    (Option.map name_of_mode (R.tick reporter));
  Alcotest.(check int) "new token sent immediately" (before + 2) (List.length hive.sent)
;;

let unreadable_after_quota () =
  let hive, reporter = make () in
  let original = hive.token in
  hive.clock <- 0.;
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response ~headers:[ "Retry-After", "300" ] 429 "");
  tick reporter;
  hive.clock <- 60.;
  hive.token <- P.No_token "read failed";
  add_ids reporter [ 2 ];
  Alcotest.(check (option string)) "report the read failure" (Some "waiting: read failed")
    (Option.map name_of_mode (R.tick reporter));
  hive.answer <- all_taken;
  hive.token <- original;
  hive.clock <- 120.;
  hive, reporter
;;

let test_rate_limit_same_record_after_read_failure () =
  let hive, reporter = unreadable_after_quota () in
  Alcotest.(check (option string)) "same record is still limited" (Some "rate limited")
    (Option.map name_of_mode (R.tick reporter));
  hive.clock <- 299.;
  tick reporter;
  Alcotest.(check int) "no early POST" 1 (List.length hive.sent);
  Alcotest.(check int) "both records still queued" 2 (R.buffered reporter);
  hive.clock <- 300.;
  hive.answer <- (fun _ -> response 429 "");
  tick reporter;
  Alcotest.check ints "retry in arrival order" [ 1; 2 ] (last_sent hive);
  hive.answer <- all_taken;
  hive.clock <- 419.;
  tick reporter;
  Alcotest.(check int) "the second 429 still waits 120s" 2 (List.length hive.sent);
  hive.clock <- 420.;
  tick reporter;
  Alcotest.(check int) "recovered at the deadline" 0 (R.buffered reporter);
  Alcotest.(check int) "one successful POST" 3 (List.length hive.sent)
;;

let test_rate_limit_changed_record_after_read_failure () =
  let hive, reporter = unreadable_after_quota () in
  hive.token <- P.Token { value = "replacement"; stamp = 2 };
  tick reporter;
  Alcotest.(check int) "the new record sends immediately" 2 (List.length hive.sent);
  Alcotest.check ints "both records arrive once" [ 1; 2 ] (last_sent hive);
  Alcotest.(check int) "no outstanding records" 0 (R.buffered reporter)
;;

let test_rate_limit_shutdown_after_read_failure () =
  let hive, reporter = unreadable_after_quota () in
  R.shutdown reporter;
  Alcotest.(check int) "shutdown does not retry a 429" 1 (List.length hive.sent);
  Alcotest.(check int) "reports both unsent records" 2 (R.buffered reporter)
;;

let test_refusal_stops_until_the_record_changes () =
  List.iter
    (fun status ->
       let label = string_of_int status in
       let hive, reporter = make () in
       add_ids reporter [ 1 ];
       hive.answer <- (fun _ -> response status "no");
       tick reporter;
       (match R.mode reporter with
        | R.Stopped_until_new_record { stop = R.Refused { status = s; _ }; stamp = 1 } ->
          Alcotest.(check int) label status s
        | _ -> Alcotest.failf "%s: not stopped" label);
       hive.answer <- all_taken;
       tick reporter;
       Alcotest.(check int) (label ^ ": same record, no send") 1 (List.length hive.sent);
       hive.token <- P.Token { value = "new"; stamp = 2 };
       tick reporter;
       Alcotest.check ints (label ^ ": new record sends") [ 1 ] (last_sent hive);
       Alcotest.(check bool) (label ^ ": sending") true (is_sending reporter))
    [ 400; 401; 403; 404; 302; 418 ]
;;

(* 413 halves the batch, front half first. A half that fails sends every
   unsent half back in order. *)
let test_too_large_halves () =
  let hive, reporter = make () in
  add_ids reporter (range 1 8);
  hive.answer <- (fun ids -> if List.length ids > 2 then response 413 "" else all_taken ids);
  tick reporter;
  Alcotest.(check (list ints)) "halves"
    [ range 1 8; range 1 4; [ 1; 2 ]; [ 3; 4 ]; range 5 8; [ 5; 6 ]; [ 7; 8 ] ]
    hive.sent;
  Alcotest.(check int) "all sent" 8 (R.counts reporter).sent;
  let hive, reporter = make () in
  add_ids reporter (range 1 8);
  hive.answer <-
    (fun ids ->
      if List.length ids > 2
      then response 413 ""
      else if List.mem 3 ids
      then response 503 ""
      else all_taken ids);
  tick reporter;
  Alcotest.(check int) "1 and 2 sent" 2 (R.counts reporter).sent;
  hive.answer <- all_taken;
  tick reporter;
  Alcotest.check ints "3..8 back in order" (range 3 8) (last_sent hive);
  check_conserved reporter ~added:8
;;

let test_one_record_too_large_stops () =
  let hive, reporter = make () in
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response 413 "");
  tick reporter;
  (match R.mode reporter with
   | R.Stopped_until_new_record { stop = R.Refused { status = 413; _ }; _ } -> ()
   | _ -> Alcotest.fail "one record at 413 stops");
  Alcotest.(check int) "kept" 1 (R.buffered reporter);
  Alcotest.(check int) "one request" 1 (List.length hive.sent)
;;

let test_rejected_count_and_continue () =
  let hive, reporter = make () in
  add_ids reporter [ 1; 2; 3 ];
  hive.answer <- (fun _ -> counted ~accepted:2 ~rejected:1);
  tick reporter;
  let c = R.counts reporter in
  Alcotest.(check (pair int int)) "sent, rejected" (2, 1) (c.sent, c.hive_rejected);
  Alcotest.(check bool) "still sending" true (is_sending reporter);
  add_ids reporter [ 4 ];
  hive.answer <- all_taken;
  tick reporter;
  Alcotest.check ints "next batch" [ 4 ] (last_sent hive)
;;

let test_unknown_result_stops_for_good () =
  List.iter
    (fun (label, body) ->
       let hive, reporter = make () in
       add_ids reporter [ 1; 2 ];
       hive.answer <- (fun _ -> response 200 body);
       tick reporter;
       Alcotest.(check int) (label ^ ": unknown") 2 (R.counts reporter).result_unknown;
       Alcotest.(check int) (label ^ ": not kept") 0 (R.buffered reporter);
       Alcotest.(check string) (label ^ ": stopped for good") "stopped until restart"
         (mode_name reporter);
       add_ids reporter [ 3 ];
       hive.token <- P.Token { value = "new"; stamp = 2 };
       hive.answer <- all_taken;
       tick reporter;
       Alcotest.(check int) (label ^ ": no more requests") 1 (List.length hive.sent);
       check_conserved reporter ~added:3)
    [ "sum differs", {|{"id":"r","operations":{"accepted":1,"rejected":0}}|}
    ; "extra key", {|{"id":"r","operations":{"accepted":2,"rejected":0},"x":1}|}
    ; "negative", {|{"id":"r","operations":{"accepted":3,"rejected":-1}}|}
    ; "not JSON", "ok"
    ]
;;

let test_send_that_raises_returns_the_batch () =
  let hive, reporter = make () in
  add_ids reporter [ 1; 2 ];
  hive.during <- (fun () -> failwith "cancelled");
  (match R.tick reporter with
   | Some _ | None -> Alcotest.fail "the exception is kept"
   | exception Failure _ -> ());
  Alcotest.(check int) "back in the buffer" 2 (R.buffered reporter);
  hive.during <- ignore;
  tick reporter;
  Alcotest.(check (list ints)) "sent again next" [ [ 1; 2 ]; [ 1; 2 ] ] hive.sent;
  Alcotest.(check int) "then sent" 2 (R.counts reporter).sent
;;

let test_shutdown () =
  let hive, reporter = make () in
  add_ids reporter [ 1; 2 ];
  R.shutdown reporter;
  Alcotest.(check int) "sends once, nothing left" 0 (R.buffered reporter);
  Alcotest.check ints "sent" [ 1; 2 ] (last_sent hive);
  let hive, reporter = make () in
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response 429 "");
  tick reporter;
  add_ids reporter [ 2 ];
  R.shutdown reporter;
  Alcotest.(check int) "after 429: no send, two left" 2 (R.buffered reporter);
  Alcotest.(check int) "one request" 1 (List.length hive.sent);
  let hive, reporter = make () in
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response 401 "");
  tick reporter;
  R.shutdown reporter;
  Alcotest.(check int) "stopped: no send" 1 (R.buffered reporter);
  Alcotest.(check int) "one request (stopped)" 1 (List.length hive.sent)
;;

(* RFC §3.4 "켜기": without a hive_usage record at start there is no
   buffer, and the reason says which record. *)
let test_no_record_no_buffer () =
  match
    R.create ~capacity:10 ~max_bytes:1_000_000 ~prepare:Option.some ~yield:ignore
      ~read_token:(fun () -> P.No_token "hive_usage is not configured in the store")
      ~same_stamp:Int.equal
      ~post:(fun ~headers:_ ~body:_ -> Alcotest.fail "no request")
      ~request_id:(fun () -> "req")
      ~now:(fun () -> 0.)
  with
  | Ok _ -> Alcotest.fail "a buffer without the record"
  | Error reason ->
    Alcotest.(check string) "reason" "hive_usage is not configured in the store" reason
;;

(* A record that stops reading after start: the reason is kept, nothing is
   sent, and the log hears each change once. *)
let test_record_gone_waits () =
  let hive, reporter = make () in
  add_ids reporter [ 1 ];
  hive.token <- P.No_token "hive_usage does not read: denied";
  Alcotest.(check (option string)) "into waiting"
    (Some "waiting: hive_usage does not read: denied")
    (Option.map name_of_mode (R.tick reporter));
  Alcotest.(check (option string)) "still waiting: no line" None
    (Option.map name_of_mode (R.tick reporter));
  Alcotest.(check int) "no request" 0 (List.length hive.sent);
  hive.token <- P.Token { value = "secret"; stamp = 1 };
  Alcotest.(check (option string)) "out of waiting" (Some "sending")
    (Option.map name_of_mode (R.tick reporter));
  Alcotest.check ints "sent" [ 1 ] (last_sent hive)
;;

(* A failing send is a typed mode; the log hears the way in and the way out,
   not every retry. *)
let test_failure_transitions_are_reported_once () =
  let hive, reporter = make () in
  let step ids answer =
    add_ids reporter ids;
    hive.answer <- (fun _ -> answer);
    Option.map name_of_mode (R.tick reporter)
  in
  Alcotest.(check (option string)) "into retrying" (Some "retrying: 503")
    (step [ 1 ] (response 503 ""));
  Alcotest.(check (option string)) "retrying again" None (step [] (response 502 ""));
  Alcotest.(check (option string)) "out" (Some "sending")
    (step [] (counted ~accepted:1 ~rejected:0));
  Alcotest.(check (option string)) "stop" (Some "stopped until new record")
    (step [ 2 ] (response 401 ""));
  hive.token <- P.Token { value = "new"; stamp = 2 };
  Alcotest.(check (option string)) "a new record refused again is a new line"
    (Some "stopped until new record") (step [] (response 401 ""))
;;

(* What the HTTP client gives instead of a response is judged like the
   status it saw. *)
let test_client_failures () =
  let over status =
    Error
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Body_limit_exceeded { status; limit = 65536 }))
  in
  let run answer =
    let hive, reporter = make () in
    add_ids reporter [ 1; 2 ];
    hive.answer <- (fun _ -> answer);
    tick reporter;
    let first = mode_name reporter in
    hive.answer <- all_taken;
    tick reporter;
    let same_record = List.length hive.sent in
    hive.token <- P.Token { value = "new"; stamp = 2 };
    tick reporter;
    hive, reporter, first, same_record
  in
  let hive, reporter, _, _ = run (over 200) in
  Alcotest.(check string) "200 too large: stopped for good" "stopped until restart"
    (mode_name reporter);
  Alcotest.(check int) "result unknown" 2 (R.counts reporter).result_unknown;
  Alcotest.(check int) "not sent again" 1 (List.length hive.sent);
  let hive, reporter, first, same_record = run (over 400) in
  Alcotest.(check string) "400 too large: stopped" "stopped until new record" first;
  Alcotest.(check int) "400 too large: no send on the same record" 1 same_record;
  Alcotest.(check int) "400 too large: kept, sent after a new record" 2 (List.length hive.sent);
  Alcotest.(check int) "then taken" 2 (R.counts reporter).sent;
  let hive, reporter, first, same_record =
    run
      (Error
         (Masc_http_client.Request_failed
            (Masc_http_client.Pool.Invalid_request Masc_http_client.Pool.No_resolved_addresses)))
  in
  Alcotest.(check string) "refused by the client: stopped" "stopped until new record" first;
  Alcotest.(check int) "refused by the client: no send on the same record" 1 same_record;
  Alcotest.(check int) "refused by the client: sent after a new record" 2 (List.length hive.sent);
  Alcotest.(check int) "then taken (client)" 2 (R.counts reporter).sent
;;


(* The buffer is bounded in document bytes as well as in records: past the
   bytes the oldest goes. One item over the whole bound goes alone and
   pushes out nothing. *)
let record_bytes record = Report.operation_bytes record + Report.entry_bytes record

let test_byte_bound_drops_oldest () =
  let one = record_bytes (record 1) in
  let hive, reporter = make ~max_bytes:(2 * one) () in
  add_ids ~bytes:one reporter [ 1; 2; 3 ];
  Alcotest.(check int) "one dropped for bytes" 1 (R.counts reporter).buffer_full;
  add_ids ~bytes:((2 * one) + 1) reporter [ 4 ];
  Alcotest.(check int) "an item over the bound goes alone" 2 (R.counts reporter).buffer_full;
  Alcotest.(check int) "older records stay" 2 (R.buffered reporter);
  tick reporter;
  Alcotest.check ints "2 and 3 sent" [ 2; 3 ] (last_sent hive);
  check_conserved reporter ~added:4
;;

(* A record is larger than the text it came from. Prepared records count with
   their own size: the oldest go, and one over the whole bound goes alone. *)
let test_byte_bound_counts_prepared_records () =
  let one = record_bytes (record 1) in
  let hive, reporter = make ~max_bytes:(2 * one) () in
  add_ids ~bytes:1 reporter [ 1; 2; 3; 4 ];
  Alcotest.(check int) "as text all fit" 4 (R.buffered reporter);
  tick reporter;
  Alcotest.check ints "as records two fit" [ 3; 4 ] (last_sent hive);
  Alcotest.(check int) "the others are counted" 2 (R.counts reporter).buffer_full;
  let hive, reporter = make ~max_bytes:one () in
  let entry =
    some
      (Report.entry ~request_operation_name:None ~document
         ~coordinates:[ "Query." ^ String.make one 'x' ])
  in
  add_ids ~bytes:1 reporter [ 1 ];
  R.add reporter ~bytes:1
    (Report.record entry ~timestamp_ms:2 ~duration_ns:1 ~errors_total:0 ~client:None ~document_id:None);
  tick reporter;
  Alcotest.check ints "the older record stays" [ 1 ] (last_sent hive);
  Alcotest.(check int) "the large one goes alone" 1 (R.counts reporter).buffer_full
;;

(* A cancel at a yield while preparing loses nothing and keeps the order. *)
let test_cancelled_preparation_keeps_items () =
  let hive, reporter = make () in
  add_ids reporter [ 1; 2; 3 ];
  let calls = ref 0 in
  hive.yield <-
    (fun () ->
      incr calls;
      (* A request adds while the first item is prepared. *)
      if !calls = 1 then add_ids reporter [ 4 ];
      if !calls = 2 then failwith "cancelled");
  (match R.tick reporter with
   | Some _ | None -> Alcotest.fail "the exception is kept"
   | exception Failure _ -> ());
  Alcotest.(check int) "nothing sent" 0 (List.length hive.sent);
  Alcotest.(check int) "all kept" 4 (R.buffered reporter);
  hive.yield <- ignore;
  tick reporter;
  Alcotest.check ints "in order" [ 1; 2; 3; 4 ] (last_sent hive)
;;

(* [prepare] raising on an item loses nothing either: the record made
   before it waits in order, and that item and the rest go back. The status
   read follows: nothing stays "being prepared". *)
let test_raising_preparation_keeps_items () =
  let raise_on = ref (Some 2) in
  let sent = ref [] in
  let clock = ref 0. in
  match
    R.create ~capacity:10 ~max_bytes:1_000_000 ~yield:ignore
      ~prepare:(fun id ->
        if Option.equal Int.equal !raise_on (Some id) then failwith "prepare" else Some (record id))
      ~read_token:(fun () -> P.Token { value = "secret"; stamp = 1 })
      ~same_stamp:Int.equal
      ~post:(fun ~headers:_ ~body ->
        let ids = ids_of_body body in
        sent := !sent @ [ ids ];
        counted ~accepted:(List.length ids) ~rejected:0)
      ~request_id:(fun () -> "req")
      ~now:(fun () -> !clock)
  with
  | Error reason -> Alcotest.fail reason
  | Ok reporter ->
    List.iter
      (fun id ->
         clock := float_of_int id;
         R.add reporter ~bytes:1 id)
      [ 1; 2; 3 ];
    (match R.tick reporter with
     | Some _ | None -> Alcotest.fail "the exception is kept"
     | exception Failure _ -> ());
    Alcotest.(check int) "nothing sent" 0 (List.length !sent);
    Alcotest.(check int) "all kept" 3 (R.buffered reporter);
    check_conserved reporter ~added:3;
    Alcotest.(check (option (float 0.))) "the oldest is the first added" (Some 1.)
      (R.status reporter).oldest_unsent_at;
    raise_on := None;
    ignore (R.tick reporter);
    Alcotest.check Alcotest.(list ints) "in order" [ [ 1; 2; 3 ] ] !sent;
    Alcotest.(check (option (float 0.))) "nothing left unsent" None
      (R.status reporter).oldest_unsent_at
;;

(* A map entry counts once per batch: 30 records sharing a 1 MB entry fit
   one report. *)
let test_shared_entry_counts_once () =
  let hive, reporter = make ~max_bytes:max_int () in
  let entry =
    match
      Report.entry ~request_operation_name:None ~document
        ~coordinates:
          (List.init 100 (fun i -> Printf.sprintf "Query.f%d_%s" i (String.make 10_000 'x')))
    with
    | Some entry -> entry
    | None -> Alcotest.fail "entry"
  in
  List.iter
    (fun id ->
       R.add reporter ~bytes:1
         (Report.record entry ~timestamp_ms:id ~duration_ns:1 ~errors_total:0 ~client:None ~document_id:None))
    (range 1 30);
  tick reporter;
  Alcotest.check ints "one batch" (range 1 30) (last_sent hive)
;;

(* An item [prepare] turns into nothing leaves the buffer. *)
let test_prepare_none () =
  let sent = ref 0 in
  match
    R.create ~capacity:10 ~max_bytes:1_000_000 ~yield:ignore
      ~prepare:(fun id -> if id = 2 then None else Some (record id))
      ~read_token:(fun () -> P.Token { value = "secret"; stamp = 1 })
      ~same_stamp:Int.equal
      ~post:(fun ~headers:_ ~body ->
        sent := List.length (ids_of_body body);
        counted ~accepted:!sent ~rejected:0)
      ~request_id:(fun () -> "req")
      ~now:(fun () -> 0.)
  with
  | Error reason -> Alcotest.fail reason
  | Ok reporter ->
    List.iter (R.add reporter ~bytes:1) [ 1; 2; 3 ];
    ignore (R.tick reporter);
    Alcotest.(check int) "two sent" 2 !sent;
    Alcotest.(check int) "none left" 0 (R.buffered reporter)
;;

(* A batch stays under Hive's 15 MB: the sender cuts it before it would
   need a 413. Each record here has its own map entry of about 1 MB. *)
let test_batch_stays_under_the_report_limit () =
  let hive, reporter = make ~max_bytes:max_int () in
  let big id =
    some
      (Option.map
         (fun entry -> Report.record entry ~timestamp_ms:id ~duration_ns:1 ~errors_total:0 ~client:None ~document_id:None)
         (Report.entry ~request_operation_name:None ~document
            ~coordinates:
              (List.init 100 (fun i -> Printf.sprintf "Query.f%d_%d_%s" id i (String.make 10_000 'x')))))
  in
  List.iter (fun id -> R.add reporter ~bytes:1 (big id)) (range 1 20);
  tick reporter;
  tick reporter;
  match hive.sent with
  | [ first; second ] ->
    Alcotest.(check bool) "cut into two batches in order" true
      (List.length first > 1 && first @ second = range 1 20);
    Alcotest.(check bool) "first body under the limit" true
      (String.length (Report.body (List.map big first)) <= Report.max_report_bytes)
  | sent -> Alcotest.failf "%d requests" (List.length sent)
;;


module S = Graphql_hive_settings

let settings_text ?(drop = "") () =
  let lines =
    [ "registry_url", {|"https://app.graphql-hive.com/graphql"|}
    ; "publish_retry_seconds", "300"
    ; "publish_timeout_seconds", "55"
    ; "usage_url", {|"https://app.graphql-hive.com/usage/"|}
    ; "usage_interval_seconds", "60"
    ; "usage_buffer_records", "50000"
    ; "usage_buffer_bytes", "67108864"
    ; "usage_client_max_bytes", "256"
    ; "usage_timeout_seconds", "10"
    ]
  in
  "[graphql_hive]\ntarget = \"0b6c0a4e-8f0e-4f7a-9d1c-3e2b1a0f9c8d\"\n"
  ^ String.concat ""
      (List.filter_map
         (fun (k, v) -> if String.equal k drop then None else Some (k ^ " = " ^ v ^ "\n"))
         lines)
;;

(* No Hive section, a refused one, or one layer 3 key missing or 0: no
   buffer. The publish layer stays on when only a layer 3 key is missing. *)
let test_enabled () =
  let enabled text = R.enabled (Some (S.of_text text)) in
  Alcotest.(check bool) "settings not read" true (Option.is_none (R.enabled None));
  Alcotest.(check bool) "no section" true (Option.is_none (enabled ""));
  Alcotest.(check bool) "no target" true
    (Option.is_none (enabled "[graphql_hive]\nusage_interval_seconds = 60\n"));
  List.iter
    (fun key ->
       Alcotest.(check bool) (key ^ " missing: off") true
         (Option.is_none (enabled (settings_text ~drop:key ())));
       match S.of_text (settings_text ~drop:key ()) with
       | S.Configured { publish = S.On _; _ } -> ()
       | S.Configured { publish = S.Off _; _ } | S.Absent | S.Refused _ ->
         Alcotest.failf "%s missing turned off more than layer 3" key)
    [ "usage_url"
    ; "usage_interval_seconds"
    ; "usage_buffer_records"
    ; "usage_buffer_bytes"
    ; "usage_client_max_bytes"
    ; "usage_timeout_seconds"
    ];
  let zero =
    Str.global_replace (Str.regexp_string "usage_buffer_records = 50000") "usage_buffer_records = 0"
      (settings_text ())
  in
  Alcotest.(check bool) "buffer 0: off" true (Option.is_none (enabled zero));
  match enabled (settings_text ()) with
  | Some { R.endpoint; usage } ->
    Alcotest.(check string) "one slash before the target"
      "https://app.graphql-hive.com/usage/0b6c0a4e-8f0e-4f7a-9d1c-3e2b1a0f9c8d" endpoint;
    Alcotest.(check int) "buffer size" 50000 usage.buffer_records
  | None -> Alcotest.fail "all keys: on"
;;

let test_entry_cache () =
  let schema =
    Graphql_hive_coordinates.schema ~query:(Some "Query") ~mutation:None ~subscription:None
      [ ( "Query"
        , Graphql_hive_coordinates.Object
            [ { Graphql_hive_coordinates.field_name = "ping"
              ; arguments =
                  [ { Graphql_hive_coordinates.input_name = "text"
                    ; input_type = Graphql_hive_coordinates.Named "String"
                    }
                  ]
              ; field_type = Graphql_hive_coordinates.Named "String"
              }
            ] )
      ; "String", Graphql_hive_coordinates.Scalar
      ]
  in
  let problems = ref 0 in
  let parsed = ref 0 in
  let cache =
    Graphql_hive_usage_entries.create ~max_entries:2 ~max_query_bytes:64
      ~parse:(fun query ->
        incr parsed;
        Graphql_parser.parse query)
      ~on_problem:(fun _ -> incr problems) schema
  in
  let ask ?(variables = []) query =
    Graphql_hive_usage_entries.entry cache ~query ~operation_name:None
      ~variables:(Graphql_hive_coordinates.variables variables)
  in
  let fields result =
    match result with
    | Ok entry ->
      (match Yojson.Safe.from_string (Report.body [ Report.record entry ~timestamp_ms:1 ~duration_ns:1 ~errors_total:0 ~client:None ~document_id:None ]) with
       | `Assoc f ->
         (match List.assoc "map" f with
          | `Assoc [ (_, `Assoc e) ] -> Yojson.Safe.Util.(convert_each to_string (List.assoc "fields" e))
          | _ -> Alcotest.fail "one entry")
       | _ -> Alcotest.fail "body")
    | Error problem -> Alcotest.fail (Graphql_hive_usage_entries.problem_to_string problem)
  in
  let q = "query Q($t: String) { ping(text: $t) }" in
  let unset = fields (ask q) in
  Alcotest.(check int) "kept" 1 (Graphql_hive_usage_entries.cached cache);
  Alcotest.(check (list string)) "same key, same entry" unset (fields (ask q));
  Alcotest.(check int) "still one" 1 (Graphql_hive_usage_entries.cached cache);
  Alcotest.(check int) "a kept entry is not parsed again" 1 !parsed;
  let set = fields (ask ~variables:[ "t", `String "x" ] q) in
  Alcotest.(check bool) "a set variable is another key" true (List.mem "Query.ping.text!" set);
  Alcotest.(check bool) "unset has no !" false (List.mem "Query.ping.text!" unset);
  ignore (ask "{ ping }");
  Alcotest.(check int) "bounded" 2 (Graphql_hive_usage_entries.cached cache);
  let long = "{ ping " ^ String.make 64 ' ' ^ "}" in
  ignore (fields (ask long));
  Alcotest.(check int) "a long query is not kept" 2 (Graphql_hive_usage_entries.cached cache);
  (* A failure is heard when it is computed, not when it is found again. *)
  let failed () =
    match ask "{ nope }" with
    | Error (Graphql_hive_usage_entries.Collect_failed _) -> ()
    | Error (Graphql_hive_usage_entries.Unparsable _ | Graphql_hive_usage_entries.No_coordinates)
    | Ok _ -> Alcotest.fail "collect fails"
  in
  failed ();
  failed ();
  Alcotest.(check int) "one problem heard" 1 !problems;
  (* A long failing query is not kept as an entry, but its failure is. *)
  let long_failed () =
    match ask ("{ nope " ^ String.make 64 ' ' ^ "}") with
    | Error (Graphql_hive_usage_entries.Collect_failed _) -> ()
    | Error (Graphql_hive_usage_entries.Unparsable _ | Graphql_hive_usage_entries.No_coordinates)
    | Ok _ -> Alcotest.fail "collect fails"
  in
  long_failed ();
  long_failed ();
  Alcotest.(check int) "a long failure heard once" 2 !problems;
  (match ask "{" with
   | Error (Graphql_hive_usage_entries.Unparsable _) -> ()
   | Error (Graphql_hive_usage_entries.Collect_failed _ | Graphql_hive_usage_entries.No_coordinates)
   | Ok _ -> Alcotest.fail "the text does not parse");
  Alcotest.(check int) "text that does not parse is a problem" 3 !problems
;;

(* The request path only calls [add]. While a send is out, [add] on a full
   buffer returns at once and drops the oldest. *)
let test_add_does_not_wait_on_a_send () =
  let hive, reporter = make ~capacity:2 () in
  add_ids reporter [ 1; 2 ];
  let added_during_send = ref 0 in
  hive.during <-
    (fun () ->
      add_ids reporter (range 3 6);
      added_during_send := R.buffered reporter);
  tick reporter;
  Alcotest.(check int) "batch out, buffer full" 4 !added_during_send;
  Alcotest.(check int) "dropped as buffer full" 2 (R.counts reporter).buffer_full
;;

(* The reference's header order: the x- name first, then the plain one; a
   client only with both. Each value is at most the bound, valid UTF-8, and
   without a control byte, or there is no client. *)
let test_client_of_headers () =
  let read headers =
    Option.map
      (fun { Report.name; version } -> name, version)
      (Report.client_of_headers ~max_bytes:8 (fun name -> List.assoc_opt name headers))
  in
  let check label expected headers =
    Alcotest.(check (option (pair string string))) label expected (read headers)
  in
  check "x- headers" (Some ("tui", "1"))
    [ "x-graphql-client-name", "tui"; "x-graphql-client-version", "1" ];
  check "plain headers" (Some ("tui", "1"))
    [ "graphql-client-name", "tui"; "graphql-client-version", "1" ];
  check "x- wins" (Some ("x", "2"))
    [ "graphql-client-name", "plain"
    ; "x-graphql-client-name", "x"
    ; "graphql-client-version", "1"
    ; "x-graphql-client-version", "2"
    ];
  check "mixed forms" (Some ("tui", "1"))
    [ "x-graphql-client-name", "tui"; "graphql-client-version", "1" ];
  check "name only" None [ "x-graphql-client-name", "tui" ];
  check "version only" None [ "graphql-client-version", "1" ];
  check "none" None [];
  let with_version version = [ "x-graphql-client-name", "tui"; "x-graphql-client-version", version ] in
  let with_name name = [ "x-graphql-client-name", name; "x-graphql-client-version", "1" ] in
  check "at the bound" (Some ("tui", "12345678")) (with_version "12345678");
  check "over the bound" None (with_version "123456789");
  check "a name over the bound" None (with_name "123456789");
  check "NUL" None (with_version "1\0002");
  check "a control byte in the name" None (with_name "t\nui");
  check "DEL" None (with_version "1\127");
  check "invalid UTF-8" None (with_name "\xff");
  check "UTF-8 is kept" (Some ("\xed\x95\x9c", "1")) (with_name "\xed\x95\x9c");
  (* The first header present decides; a bad one does not fall back. *)
  check "a bad x- value is not replaced by the plain one" None
    [ "x-graphql-client-name", "t\001"; "graphql-client-name", "tui"; "graphql-client-version", "1" ]
;;

let failure_name = function
  | R.Will_retry (R.No_response _) -> "no response"
  | R.Will_retry (R.Server_error status) -> Printf.sprintf "retry %d" status
  | R.Quota_exceeded -> "429"
  | R.Stopped (R.Refused { status; body = _ }) -> Printf.sprintf "refused %d" status
  | R.Stopped (R.Answer_too_large _ | R.Not_sent _ | R.Unreadable_answer _ | R.Count_mismatch _) ->
    "other stop"
;;

(* RFC §3.4 "상태": when collecting began, the oldest record Hive does not
   have (the batch in flight and the items being prepared included), the
   last counted 200 and the answer that holds the mode. *)
(* A character that crosses the bound is left out whole. *)
let test_a_cut_answer_is_utf_8 () =
  let hive, reporter = make () in
  hive.answer <- (fun _ -> response 401 (String.make 511 'a' ^ "가"));
  add_ids reporter [ 1 ];
  tick reporter;
  match (R.status reporter).last_failure with
  | None -> Alcotest.fail "expected a failure"
  | Some { R.at = _; failure } ->
    let text = R.failure_to_string failure in
    Alcotest.(check bool) "valid UTF-8" true (String.is_valid_utf_8 text);
    Alcotest.(check bool)
      "ends at the last whole character"
      true
      (String.ends_with ~suffix:(String.make 511 'a') text)
;;

let test_status () =
  let hive, reporter = make () in
  let status () = R.status reporter in
  let failure () =
    Option.map (fun { R.at; failure } -> at, failure_name failure) (status ()).last_failure
  in
  let check_oldest label expected =
    Alcotest.(check (option (float 0.))) label expected (status ()).oldest_unsent_at
  in
  let failed = Alcotest.(option (pair (float 0.) string)) in
  Alcotest.(check (float 0.)) "started" 1. (status ()).started_at;
  check_oldest "nothing held" None;
  hive.clock <- 2.;
  add_ids reporter [ 1 ];
  hive.clock <- 3.;
  add_ids reporter [ 2 ];
  check_oldest "the first added" (Some 2.);
  let seen = ref None in
  hive.during <- (fun () -> seen := (status ()).oldest_unsent_at);
  hive.clock <- 4.;
  tick reporter;
  Alcotest.(check (option (float 0.))) "the batch in flight counts" (Some 2.) !seen;
  check_oldest "all taken" None;
  Alcotest.(check (option (float 0.))) "success" (Some 4.) (status ()).last_success_at;
  hive.during <- ignore;
  hive.clock <- 5.;
  add_ids reporter [ 3 ];
  let held = ref 0 in
  hive.yield
  <- (fun () ->
      seen := (status ()).oldest_unsent_at;
      held := (status ()).buffered);
  hive.answer <- (fun _ -> response 503 "");
  hive.clock <- 6.;
  tick reporter;
  Alcotest.(check (option (float 0.))) "an item being prepared counts" (Some 5.) !seen;
  Alcotest.(check int) "and is in the buffered count" 1 !held;
  check_oldest "returned to the front" (Some 5.);
  Alcotest.check failed "5xx" (Some (6., "retry 503")) (failure ());
  Alcotest.(check (option (float 0.))) "success kept" (Some 4.) (status ()).last_success_at;
  hive.answer <- (fun _ -> response 401 "no");
  hive.clock <- 7.;
  tick reporter;
  Alcotest.(check string) "stopped" "stopped until new record" (name_of_mode (status ()).mode);
  Alcotest.check failed "the stop's answer" (Some (7., "refused 401")) (failure ());
  hive.clock <- 8.;
  tick reporter;
  Alcotest.check failed "no send while stopped" (Some (7., "refused 401")) (failure ());
  hive.token <- P.Token { value = "secret"; stamp = 2 };
  hive.answer <- (fun _ -> response 429 "");
  hive.clock <- 9.;
  tick reporter;
  Alcotest.(check string) "429" "rate limited" (name_of_mode (status ()).mode);
  Alcotest.check failed "429 kept" (Some (9., "429")) (failure ());
  Alcotest.(check int) "held" 1 (status ()).buffered;
  check_conserved reporter ~added:3
;;

let test_report_shape () =
  let other =
    some
      (Option.map
         (fun entry ->
           Report.record entry ~timestamp_ms:3 ~duration_ns:5 ~errors_total:2
             ~client:
               (Report.client_of_headers ~max_bytes:32 (function
                  | "x-graphql-client-name" -> Some "masc-dashboard"
                  | "x-graphql-client-version" -> Some "abc"
                  | _ -> None))
             ~document_id:None)
         (Report.entry ~request_operation_name:None ~document ~coordinates:[ "Query.ping"; "Query.x" ]))
  in
  let body = Report.body [ record 1; record 2; other ] in
  let json = Yojson.Safe.from_string body in
  let member k = function
    | `Assoc f -> List.assoc k f
    | _ -> Alcotest.fail k
  in
  Alcotest.(check int) "size" 3 (Yojson.Safe.Util.to_int (member "size" json));
  (match member "map" json with
   | `Assoc entries -> Alcotest.(check int) "same entry once" 2 (List.length entries)
   | _ -> Alcotest.fail "map");
  (match member "operations" json with
   | `List [ _; _; op ] ->
     Alcotest.(check string) "client" {|{"name":"masc-dashboard","version":"abc"}|}
       (Yojson.Safe.to_string (member "client" (member "metadata" op)));
     Alcotest.(check bool) "not ok" false
       (Yojson.Safe.Util.to_bool (member "ok" (member "execution" op)));
     Alcotest.(check (list string)) "no other keys"
       [ "operationMapKey"; "timestamp"; "execution"; "metadata" ] (Yojson.Safe.Util.keys op)
   | _ -> Alcotest.fail "operations");
  let by_id =
    some
      (Option.map
         (fun entry ->
           Report.record entry ~timestamp_ms:4 ~duration_ns:5 ~errors_total:0
             ~client:
               (Report.client_of_headers ~max_bytes:32 (fun _ -> Some "from-the-headers"))
             ~document_id:(Some "masc-dashboard~v~h"))
         (Report.entry ~request_operation_name:None ~document ~coordinates:[ "Query.ping" ]))
  in
  (match member "operations" (Yojson.Safe.from_string (Report.body [ by_id ])) with
   | `List [ op ] ->
     Alcotest.(check string) "the document id" "masc-dashboard~v~h"
       (Yojson.Safe.Util.to_string (member "persistedDocumentHash" op));
     Alcotest.(check (list string)) "and no client beside it"
       [ "operationMapKey"; "timestamp"; "execution"; "persistedDocumentHash" ]
       (Yojson.Safe.Util.keys op)
   | _ -> Alcotest.fail "one operation");
  let unnamed =
    match Graphql_parser.parse "{ ping }" with
    | Ok d -> d
    | Error m -> Alcotest.fail m
  in
  let entry_name r =
    match Yojson.Safe.from_string (Report.body [ r ]) |> member "map" with
    | `Assoc [ (_, entry) ] -> Yojson.Safe.Util.to_string (member "operationName" entry)
    | _ -> Alcotest.fail "one entry"
  in
  let make_unnamed name =
    some
      (Option.map
         (fun entry -> Report.record entry ~timestamp_ms:1 ~duration_ns:1 ~errors_total:0 ~client:None ~document_id:None)
         (Report.entry ~request_operation_name:name ~document:unnamed ~coordinates:[ "Query.ping" ]))
  in
  Alcotest.(check bool) "no coordinates, no record" true
    (Option.is_none
       (Report.entry ~request_operation_name:None ~document ~coordinates:[]));
  Alcotest.(check string) "document name" "Q" (entry_name (record 1));
  Alcotest.(check string) "anonymous" "anonymous" (entry_name (make_unnamed None));
  let many_errors =
    some
      (Option.map
         (fun entry -> Report.record entry ~timestamp_ms:1 ~duration_ns:1 ~errors_total:70_000 ~client:None ~document_id:None)
         (Report.entry ~request_operation_name:None ~document ~coordinates:[ "Query.ping" ]))
  in
  (match Yojson.Safe.from_string (Report.body [ many_errors ]) |> member "operations" with
   | `List [ op ] ->
     Alcotest.(check int) "errorsTotal bound" Report.max_errors_total
       (Yojson.Safe.Util.to_int (member "errorsTotal" (member "execution" op)))
   | _ -> Alcotest.fail "one operation");
  Alcotest.(check string) "request name" "R" (entry_name (make_unnamed (Some "R")));
  (* Same document, another [!] set: two entries, two keys. *)
  let keys rs =
    match Yojson.Safe.from_string (Report.body rs) |> member "map" with
    | `Assoc entries -> List.map fst entries
    | _ -> Alcotest.fail "map"
  in
  let with_bang =
    some
      (Option.map
         (fun entry -> Report.record entry ~timestamp_ms:4 ~duration_ns:1 ~errors_total:0 ~client:None ~document_id:None)
         (Report.entry ~request_operation_name:None ~document
            ~coordinates:[ "Query.ping!"; "Query.ping" ]))
  in
  (match keys [ record 1; with_bang ] with
   | [ a; b ] ->
     Alcotest.(check bool) "keys differ" false (String.equal a b);
     Alcotest.(check int) "SHA-1 hex" 40 (String.length a)
   | _ -> Alcotest.fail "two entries")
;;

let () =
  Alcotest.run "graphql_hive_usage_reporter"
    [ ( "buffer"
      , [ Alcotest.test_case "a full buffer drops the oldest" `Quick test_full_buffer_drops_oldest
        ; Alcotest.test_case "the batch in flight is not counted twice" `Quick
            test_batch_in_flight_is_not_counted_twice
        ] )
    ; ( "send"
      , [ Alcotest.test_case "5xx, 429, no response: the same records again" `Quick
            test_retry_sends_the_same_records
        ; Alcotest.test_case "429 applies capped exponential backoff and resets after recovery"
            `Quick test_rate_limit_exponential_backoff_and_reset
        ; Alcotest.test_case "429 respects Retry-After and resets on token change" `Quick
            test_rate_limit_retry_after_header
        ; Alcotest.test_case "429 survives a temporary token read failure" `Quick
            test_rate_limit_same_record_after_read_failure
        ; Alcotest.test_case "429 releases a new token record after a failed read" `Quick
            test_rate_limit_changed_record_after_read_failure
        ; Alcotest.test_case "shutdown remembers a 429 while the token is unreadable" `Quick
            test_rate_limit_shutdown_after_read_failure
        ; Alcotest.test_case "a refusal stops until the record changes" `Quick
            test_refusal_stops_until_the_record_changes
        ; Alcotest.test_case "413 halves; a failed half returns the rest in order" `Quick
            test_too_large_halves
        ; Alcotest.test_case "413 for one record stops" `Quick test_one_record_too_large_stops
        ; Alcotest.test_case "rejected counts and sending goes on" `Quick
            test_rejected_count_and_continue
        ; Alcotest.test_case "an unreadable 200 stops until restart" `Quick
            test_unknown_result_stops_for_good
        ; Alcotest.test_case "a send that raises returns the batch" `Quick
            test_send_that_raises_returns_the_batch
        ; Alcotest.test_case "no record at start, no buffer" `Quick test_no_record_no_buffer
        ; Alcotest.test_case "a record gone after start waits" `Quick test_record_gone_waits
        ; Alcotest.test_case "failures are logged on the way in and out" `Quick
            test_failure_transitions_are_reported_once
        ; Alcotest.test_case "client failures are judged by status" `Quick test_client_failures
        ; Alcotest.test_case "a shared entry counts once" `Quick test_shared_entry_counts_once
        ; Alcotest.test_case "prepare gives nothing" `Quick test_prepare_none
        ; Alcotest.test_case "a raising preparation keeps the items" `Quick
            test_raising_preparation_keeps_items
        ; Alcotest.test_case "the byte bound drops the oldest" `Quick test_byte_bound_drops_oldest
        ; Alcotest.test_case "the byte bound counts prepared records" `Quick
            test_byte_bound_counts_prepared_records
        ; Alcotest.test_case "a cancelled preparation keeps the items" `Quick
            test_cancelled_preparation_keeps_items
        ; Alcotest.test_case "shutdown sends once unless stopped or after 429" `Quick test_shutdown
        ; Alcotest.test_case "a batch stays under the report limit" `Quick
            test_batch_stays_under_the_report_limit
        ; Alcotest.test_case "the status read" `Quick test_status
        ; Alcotest.test_case "a cut answer is UTF-8" `Quick test_a_cut_answer_is_utf_8
        ] )
    ; ( "report"
      , [ Alcotest.test_case "body shape" `Quick test_report_shape
        ; Alcotest.test_case "the client comes from two headers" `Quick test_client_of_headers
        ; Alcotest.test_case "entries are kept by request shape" `Quick test_entry_cache
        ] )
    ; ( "start"
      , [ Alcotest.test_case "layer 3 needs every key" `Quick test_enabled
        ; Alcotest.test_case "add does not wait on a send" `Quick test_add_does_not_wait_on_a_send
        ] )
    ]
;;
