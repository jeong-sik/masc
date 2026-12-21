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
       (fun entry -> Report.record entry ~timestamp_ms:id ~duration_ns:1000 ~errors_total:0 ~client:None)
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

let response status body : (Masc_http_client.response, Masc_http_client.failure) result =
  Ok { Masc_http_client.status; headers = []; body }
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
  ; mutable token : int P.token
  }

let all_taken ids = counted ~accepted:(List.length ids) ~rejected:0

let make ?(capacity = 100) () =
  let hive =
    { answer = all_taken
    ; sent = []
    ; during = ignore
    ; token = P.Token { value = "secret"; stamp = 1 }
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
    R.create ~capacity ~read_token:(fun () -> hive.token) ~same_stamp:Int.equal ~post
      ~request_id:(fun () -> "req")
  in
  hive, reporter
;;

let add_ids reporter ids = List.iter (fun id -> R.add reporter (record id)) ids
let range a b = List.init (b - a + 1) (fun i -> a + i)
let ints = Alcotest.(list int)
let last_sent hive = List.nth hive.sent (List.length hive.sent - 1)

let mode_name reporter =
  match R.mode reporter with
  | R.Sending -> "sending"
  | R.Rate_limited -> "rate limited"
  | R.Stopped_until_new_record _ -> "stopped until new record"
  | R.Stopped_until_restart _ -> "stopped until restart"
;;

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
  R.tick reporter;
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
  R.tick reporter;
  Alcotest.check ints "batch" [ 1; 2; 3 ] (last_sent hive);
  let c = R.counts reporter in
  (* 4..7 in a buffer of 3 drops 4; 1..3 back in front then drops 1, 2, 3. *)
  Alcotest.(check int) "buffer full" 4 c.buffer_full;
  check_conserved reporter ~added:7;
  hive.during <- ignore;
  hive.answer <- all_taken;
  R.tick reporter;
  Alcotest.check ints "left" [ 5; 6; 7 ] (last_sent hive)
;;

let test_retry_sends_the_same_records () =
  List.iter
    (fun (label, failing, mode_after) ->
       let hive, reporter = make () in
       add_ids reporter [ 1; 2 ];
       hive.answer <- (fun _ -> failing);
       R.tick reporter;
       Alcotest.(check string) (label ^ ": mode") mode_after (mode_name reporter);
       add_ids reporter [ 3 ];
       hive.answer <- all_taken;
       R.tick reporter;
       Alcotest.check ints (label ^ ": same records first") [ 1; 2; 3 ] (last_sent hive);
       Alcotest.(check int) (label ^ ": sent") 3 (R.counts reporter).sent;
       Alcotest.(check bool) (label ^ ": sending") true (is_sending reporter))
    [ "5xx", response 502 "", "sending"
    ; "no response", Error Masc_http_client.Pool_unavailable, "sending"
    ; "429", response 429 "", "rate limited"
    ]
;;

let test_refusal_stops_until_the_record_changes () =
  List.iter
    (fun status ->
       let label = string_of_int status in
       let hive, reporter = make () in
       add_ids reporter [ 1 ];
       hive.answer <- (fun _ -> response status "no");
       R.tick reporter;
       (match R.mode reporter with
        | R.Stopped_until_new_record { stop = R.Refused { status = s; _ }; stamp = 1 } ->
          Alcotest.(check int) label status s
        | _ -> Alcotest.failf "%s: not stopped" label);
       hive.answer <- all_taken;
       R.tick reporter;
       Alcotest.(check int) (label ^ ": same record, no send") 1 (List.length hive.sent);
       hive.token <- P.Token { value = "new"; stamp = 2 };
       R.tick reporter;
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
  R.tick reporter;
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
  R.tick reporter;
  Alcotest.(check int) "1 and 2 sent" 2 (R.counts reporter).sent;
  hive.answer <- all_taken;
  R.tick reporter;
  Alcotest.check ints "3..8 back in order" (range 3 8) (last_sent hive);
  check_conserved reporter ~added:8
;;

let test_one_record_too_large_stops () =
  let hive, reporter = make () in
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response 413 "");
  R.tick reporter;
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
  R.tick reporter;
  let c = R.counts reporter in
  Alcotest.(check (pair int int)) "sent, rejected" (2, 1) (c.sent, c.hive_rejected);
  Alcotest.(check bool) "still sending" true (is_sending reporter);
  add_ids reporter [ 4 ];
  hive.answer <- all_taken;
  R.tick reporter;
  Alcotest.check ints "next batch" [ 4 ] (last_sent hive)
;;

let test_unknown_result_stops_for_good () =
  List.iter
    (fun (label, body) ->
       let hive, reporter = make () in
       add_ids reporter [ 1; 2 ];
       hive.answer <- (fun _ -> response 200 body);
       R.tick reporter;
       Alcotest.(check int) (label ^ ": unknown") 2 (R.counts reporter).result_unknown;
       Alcotest.(check int) (label ^ ": not kept") 0 (R.buffered reporter);
       Alcotest.(check string) (label ^ ": stopped for good") "stopped until restart"
         (mode_name reporter);
       add_ids reporter [ 3 ];
       hive.token <- P.Token { value = "new"; stamp = 2 };
       hive.answer <- all_taken;
       R.tick reporter;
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
   | () -> Alcotest.fail "the exception is kept"
   | exception Failure _ -> ());
  Alcotest.(check int) "back in the buffer" 2 (R.buffered reporter);
  hive.during <- ignore;
  R.tick reporter;
  Alcotest.(check (list ints)) "sent again next" [ [ 1; 2 ]; [ 1; 2 ] ] hive.sent;
  Alcotest.(check int) "then sent" 2 (R.counts reporter).sent
;;

let test_shutdown () =
  let hive, reporter = make () in
  add_ids reporter [ 1; 2 ];
  Alcotest.(check int) "sends once, nothing left" 0 (R.shutdown reporter);
  Alcotest.check ints "sent" [ 1; 2 ] (last_sent hive);
  let hive, reporter = make () in
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response 429 "");
  R.tick reporter;
  add_ids reporter [ 2 ];
  Alcotest.(check int) "after 429: no send, two left" 2 (R.shutdown reporter);
  Alcotest.(check int) "one request" 1 (List.length hive.sent);
  let hive, reporter = make () in
  add_ids reporter [ 1 ];
  hive.answer <- (fun _ -> response 401 "");
  R.tick reporter;
  Alcotest.(check int) "stopped: no send" 1 (R.shutdown reporter);
  Alcotest.(check int) "one request (stopped)" 1 (List.length hive.sent)
;;

let test_no_token_waits () =
  let hive, reporter = make () in
  hive.token <- P.No_token "hive_usage is not configured";
  add_ids reporter [ 1 ];
  R.tick reporter;
  Alcotest.(check int) "no request" 0 (List.length hive.sent);
  hive.token <- P.Token { value = "secret"; stamp = 1 };
  R.tick reporter;
  Alcotest.check ints "sent" [ 1 ] (last_sent hive)
;;

(* A batch stays under Hive's 15 MB: the sender cuts it before it would
   need a 413. Each record here holds about 1 MB of coordinates. *)
let test_batch_stays_under_the_report_limit () =
  let hive, reporter = make () in
  let big id =
    some
      (Option.map
         (fun entry -> Report.record entry ~timestamp_ms:id ~duration_ns:1 ~errors_total:0 ~client:None)
         (Report.entry ~request_operation_name:None ~document
            ~coordinates:(List.init 100 (fun i -> Printf.sprintf "Query.f%d_%s" i (String.make 10_000 'x')))))
  in
  List.iter (fun id -> R.add reporter (big id)) (range 1 20);
  R.tick reporter;
  R.tick reporter;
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
    [ "registry_url", {|"https://api.graphql-hive.com/graphql"|}
    ; "publish_retry_seconds", "300"
    ; "publish_timeout_seconds", "55"
    ; "usage_url", {|"https://app.graphql-hive.com/usage/"|}
    ; "usage_interval_seconds", "60"
    ; "usage_buffer_records", "50000"
    ; "usage_timeout_seconds", "10"
    ; "cdn_timeout_seconds", "5"
    ; "cdn_found_entries", "256"
    ; "cdn_missing_entries", "1024"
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
    [ "usage_url"; "usage_interval_seconds"; "usage_buffer_records"; "usage_timeout_seconds" ];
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
  let cache = Graphql_hive_usage_entries.create ~max_entries:2 ~max_query_bytes:64 schema in
  let ask ?(variables = []) query =
    match Graphql_parser.parse query with
    | Error message -> Alcotest.fail message
    | Ok document ->
      Graphql_hive_usage_entries.entry cache ~query ~operation_name:None ~variables document
  in
  let fields result =
    match result with
    | Ok entry ->
      (match Yojson.Safe.from_string (Report.body [ Report.record entry ~timestamp_ms:1 ~duration_ns:1 ~errors_total:0 ~client:None ]) with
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
  let set = fields (ask ~variables:[ "t", `String "x" ] q) in
  Alcotest.(check bool) "a set variable is another key" true (List.mem "Query.ping.text!" set);
  Alcotest.(check bool) "unset has no !" false (List.mem "Query.ping.text!" unset);
  ignore (ask "{ ping }");
  Alcotest.(check int) "bounded" 2 (Graphql_hive_usage_entries.cached cache);
  let long = "{ ping " ^ String.make 64 ' ' ^ "}" in
  ignore (fields (ask long));
  Alcotest.(check int) "a long query is not kept" 2 (Graphql_hive_usage_entries.cached cache)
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
  R.tick reporter;
  Alcotest.(check int) "batch out, buffer full" 4 !added_during_send;
  Alcotest.(check int) "dropped as buffer full" 2 (R.counts reporter).buffer_full
;;

let test_report_shape () =
  let other =
    some
      (Option.map
         (fun entry ->
           Report.record entry ~timestamp_ms:3 ~duration_ns:5 ~errors_total:2
             ~client:(Some { Report.name = "masc-dashboard"; version = "abc" }))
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
         (fun entry -> Report.record entry ~timestamp_ms:1 ~duration_ns:1 ~errors_total:0 ~client:None)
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
         (fun entry -> Report.record entry ~timestamp_ms:1 ~duration_ns:1 ~errors_total:70_000 ~client:None)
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
         (fun entry -> Report.record entry ~timestamp_ms:4 ~duration_ns:1 ~errors_total:0 ~client:None)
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
        ; Alcotest.test_case "no token waits" `Quick test_no_token_waits
        ; Alcotest.test_case "shutdown sends once unless stopped or after 429" `Quick test_shutdown
        ; Alcotest.test_case "a batch stays under the report limit" `Quick
            test_batch_stays_under_the_report_limit
        ] )
    ; ( "report"
      , [ Alcotest.test_case "body shape" `Quick test_report_shape
        ; Alcotest.test_case "entries are kept by request shape" `Quick test_entry_cache
        ] )
    ; ( "start"
      , [ Alcotest.test_case "layer 3 needs every key" `Quick test_enabled
        ; Alcotest.test_case "add does not wait on a send" `Quick test_add_does_not_wait_on_a_send
        ] )
    ]
;;
