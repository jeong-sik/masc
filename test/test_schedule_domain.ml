open Alcotest
open Schedule_domain

let human ?display_name id = { id; kind = Human_operator; display_name }

let payload_json ?(kind = "consumer.note") ?body () =
  let body =
    Option.value body
      ~default:(`Assoc [ "text", `String "ship the thing" ])
  in
  `Assoc
    [ "kind", `String kind
    ; "body", body
    ]
;;

let request
  ?(requested_by = human "requester")
  ?(scheduled_by = human "scheduler")
  ?expires_at
  ?recurrence
  ()
  =
  match
    create_request ~schedule_id:"sched-1" ~requested_by ~scheduled_by
      ~requested_at:100.0 ~due_at:200.0
      ?expires_at ~payload:(payload_json ()) ~source:Operator_request ?recurrence ()
  with
  | Ok request -> request
  | Error msg -> fail msg
;;

let check_status label expected actual =
  check string label (schedule_status_to_string expected) (schedule_status_to_string actual)
;;

let timestamp value =
  match Ptime.of_rfc3339 value with
  | Ok (time, _, _) -> Ptime.to_float_s time
  | Error _ -> fail ("invalid test timestamp: " ^ value)
;;

let test_request_starts_scheduled () =
  let req = request () in
  check_status "status" Scheduled req.status
;;

let test_payload_requires_object_envelope () =
  match
    create_request ~schedule_id:"sched-1" ~requested_by:(human "requester")
      ~scheduled_by:(human "scheduler") ~requested_at:100.0 ~due_at:200.0
      ~payload:(`String "do later") ~source:Operator_request ()
  with
  | Ok _ -> fail "expected invalid payload"
  | Error msg -> check string "payload error" "payload must be a JSON object" msg
;;

let test_payload_requires_known_envelope_fields () =
  match
    create_request ~schedule_id:"sched-1" ~requested_by:(human "requester")
      ~scheduled_by:(human "scheduler") ~requested_at:100.0 ~due_at:200.0
      ~payload:(`Assoc [ "body", `Assoc [] ]) ~source:Operator_request ()
  with
  | Ok _ -> fail "expected invalid payload"
  | Error msg -> check string "payload error" "missing field: kind" msg
;;

let test_payload_rejects_retired_schema_version () =
  let payload =
    match payload_json () with
    | `Assoc fields -> `Assoc (("schema_version", `Int 1) :: fields)
    | other -> other
  in
  match
    create_request ~schedule_id:"sched-1" ~requested_by:(human "requester")
      ~scheduled_by:(human "scheduler") ~requested_at:100.0 ~due_at:200.0
      ~payload ~source:Operator_request ()
  with
  | Ok _ -> fail "retired payload schema_version was silently accepted"
  | Error msg ->
    check string "retired field error"
      "schedule payload contains unsupported field schema_version"
      msg
;;

let test_invalid_recurrence_rejected () =
  match
    create_request ~schedule_id:"sched-1" ~requested_by:(human "requester")
      ~scheduled_by:(human "scheduler") ~requested_at:100.0 ~due_at:200.0
      ~payload:(payload_json ()) ~source:Operator_request
      ~recurrence:(Interval { interval_sec = 0 })
      ()
  with
  | Ok _ -> fail "expected invalid recurrence"
  | Error msg ->
    check string "recurrence error" "recurrence.interval_sec must be positive" msg
;;

let test_mark_due_only_scheduled () =
  let scheduled = request () in
  let due = mark_due ~now:201.0 scheduled in
  check_status "scheduled becomes due" Due due.status;
  let running = { scheduled with status = Running } in
  let unchanged = mark_due ~now:201.0 running in
  check_status "running unchanged" Running unchanged.status
;;

let test_interval_recurrence_next_due () =
  let req =
    request
      ~recurrence:(Interval { interval_sec = 60 })
      ()
  in
  match next_due_after ~now:201.0 req with
  | None -> fail "expected next interval due"
  | Some due_at -> check (float 0.001) "next due" 260.0 due_at
;;

let test_calendar_uses_ledger_text () =
  let exercise recurrence expected due =
    let req = request ~recurrence () in
    check bool "the request holds the ledger's calendar" true (req.recurrence = expected);
    match schedule_request_of_yojson (schedule_request_to_yojson req) with
    | Error reason -> fail reason
    | Ok stored ->
      check bool "reopening keeps the rule" true (stored.recurrence = expected);
      check (option (float 0.001)) "the reopened schedule still fires"
        (Some (timestamp due))
        (next_due_after ~now:(timestamp "2026-12-25T00:00:00Z") stored)
  in
  let daily timezone = Daily { hour = 9; minute = 0; second = 0; timezone } in
  exercise (daily "KST\000") (daily "KST ") "2026-12-26T00:00:00Z";
  exercise
    (Cron { expression = "0\0009 * * 1-5"; timezone = "\127KST" })
    (Cron { expression = "0 9 * * 1-5"; timezone = " KST" })
    "2026-12-28T00:00:00Z"
;;

let test_daily_recurrence_next_due_in_seoul () =
  let req =
    request
      ~recurrence:
        (Daily { hour = 9; minute = 0; second = 0; timezone = "Asia/Seoul" })
      ()
  in
  match next_due_after ~now:1.0 req with
  | None -> fail "expected next daily due"
  | Some due_at -> check (float 0.001) "next KST 09:00" 86400.0 due_at
;;

let test_daily_recurrence_next_due_accepts_explicit_fixed_offset () =
  let req =
    request
      ~recurrence:
        (Daily { hour = 9; minute = 0; second = 0; timezone = "+09:00" })
      ()
  in
  match next_due_after ~now:1.0 req with
  | None -> fail "expected next daily due"
  | Some due_at -> check (float 0.001) "next +09:00 09:00" 86400.0 due_at
;;

let test_local_calendar () =
  let ny = "America/New_York" in
  let daily timezone hour minute second = Daily { timezone; hour; minute; second } in
  let cron expression = Cron { timezone = ny; expression } in
  let now = timestamp "2024-11-03T05:45:00Z" in
  let elapsed = request ~recurrence:(Interval { interval_sec = 900 }) () in
  check (option (float 0.)) "an elapsed interval fires inside the repeated hour"
    (Some (timestamp "2024-11-03T06:00:00Z"))
    (next_due_after ~now { elapsed with due_at = now });
  let check_next (recurrence, now, expected) =
    let request = request ~recurrence () in
    let stored =
      match schedule_request_of_yojson (schedule_request_to_yojson request) with
      | Ok row -> row
      | Error reason -> fail reason
    in
    check (option (float 0.)) (recurrence_summary recurrence ^ " after " ^ now)
      (Some (timestamp expected)) (next_due_after ~now:(timestamp now) stored)
  in
  List.iter check_next
    [ daily ny 9 0 7, "2024-03-09T14:00:07Z", "2024-03-10T13:00:07Z"
    ; daily ny 9 0 7, "2024-11-02T13:00:07Z", "2024-11-03T14:00:07Z"
    ; daily "-05:00" 9 0 7, "2024-03-09T14:00:07Z", "2024-03-10T14:00:07Z"
    ; daily ny 2 30 0, "2024-03-10T05:00:00Z", "2024-03-11T06:30:00Z"
    ; cron "30 2,3 * * *", "2024-03-10T05:00:00Z", "2024-03-10T07:30:00Z"
    ; daily ny 1 30 0, "2024-11-03T05:29:59Z", "2024-11-03T05:30:00Z"
    ; daily ny 1 30 0, "2024-11-03T05:30:00Z", "2024-11-04T06:30:00Z"
    ; cron "30 1 * * *", "2024-11-03T06:00:00Z", "2024-11-04T06:30:00Z"
    ; cron "30 1,2 * * *", "2024-11-03T06:15:00Z", "2024-11-03T07:30:00Z"
    ; cron "*/15 * * * *", "2024-11-03T05:45:00Z", "2024-11-03T07:00:00Z"
    ; cron "0 9 * * 1-5", "2024-03-08T14:00:00Z", "2024-03-11T13:00:00Z"
    ; daily "Australia/Lord_Howe" 2 15 0, "2024-10-05T13:30:00Z", "2024-10-06T15:15:00Z"
    ; daily "Pacific/Apia" 9 0 0, "2011-12-29T19:00:00Z", "2011-12-30T19:00:00Z"
    ; daily "Asia/Seoul" 9 0 0, "1987-05-10T00:30:00Z", "1987-05-10T23:00:00Z"
    ]
;;

let test_calendar_refusals () =
  let now = timestamp "2024-01-01T00:00:00Z" in
  let reject recurrence =
    match
      create_request ~schedule_id:"zone" ~requested_by:(human "requester")
        ~scheduled_by:(human "scheduler") ~requested_at:now ~due_at:(now +. 60.)
        ~payload:(payload_json ()) ~source:Operator_request ~recurrence ()
    with
    | Ok _ -> failf "admitted %s" (recurrence_summary recurrence)
    | Error _ -> ()
  in
  List.iter
    (fun timezone -> reject (Daily { hour = 9; minute = 0; second = 0; timezone }))
    [ "Unknown/City"; "localtime"; "right/America/New_York"; "posix/UTC"; "Asia/../Seoul"
    ; "+-1:00"; "UTC+05:-1"; "+09:6_"; "+24:00" ];
  let gaps = Cron { expression = "0 2 8-14 3 */7"; timezone = "America/New_York" } in
  check (option (float 0.)) "second Sunday at 02:00 never occurs" None
    (first_due_after ~now gaps);
  (match calendar_occurrence ~now gaps with
   | Error Schedule_calendar.No_future_occurrence -> ()
   | Error (Schedule_calendar.Unavailable_zone _) -> fail "the New York clock is available"
   | Ok _ -> fail "admitted a time inside the spring gap");
  reject gaps
;;

let test_missing_zone_does_not_lose_a_row () =
  let recurrence = Daily { timezone = "Missing/Zone"; hour = 9; minute = 0; second = 0 } in
  let stored = { (request ()) with status = Due; recurrence } in
  match schedule_request_of_yojson (schedule_request_to_yojson stored) with
  | Error reason -> fail reason
  | Ok row ->
    check bool "the saved region is preserved" true (row.recurrence = recurrence);
    match reschedule_after_due_signal ~now:row.due_at row with
    | Repetition_stopped (next, Schedule_calendar.Unavailable_zone { timezone; reason }) ->
      check_status "no repeat delivery and no silent completion" Failed next.status;
      check string "the missing region is identified" "Missing/Zone" timezone;
      check bool "the zone reader's failure survives settlement" true (String.trim reason <> "")
    | Repetition_stopped (_, Schedule_calendar.No_future_occurrence) ->
      fail "a missing clock was reported as an impossible date"
    | Rescheduled _ -> fail "a substitute clock advanced the schedule"
    | Unchanged -> fail "the occurrence was left due"
;;

let test_cron_recurrence_next_due_weekdays () =
  let req =
    request
      ~recurrence:(Cron { expression = "0 9 * * 1-5"; timezone = "UTC" })
      ()
  in
  match next_due_after ~now:32400.0 req with
  | None -> fail "expected next cron due"
  | Some due_at -> check (float 0.001) "next weekday 09:00" 118800.0 due_at
;;

let test_cron_recurrence_supports_steps_ranges_and_sunday_alias () =
  let req =
    request
      ~recurrence:(Cron { expression = "*/30 9-10 * * 7"; timezone = "UTC" })
      ()
  in
  match next_due_after ~now:259199.0 req with
  | None -> fail "expected next Sunday cron due"
  | Some due_at -> check (float 0.001) "Sunday 09:00" 291600.0 due_at
;;

let test_cron_recurrence_rejects_invalid_expression () =
  match
    create_request ~schedule_id:"sched-1" ~requested_by:(human "requester")
      ~scheduled_by:(human "scheduler") ~requested_at:100.0 ~due_at:200.0
      ~payload:(payload_json ()) ~source:Operator_request
      ~recurrence:(Cron { expression = "*/0 9 * * 1-5"; timezone = "UTC" })
      ()
  with
  | Ok _ -> fail "expected invalid cron rejection"
  | Error msg ->
    check string "cron error" "recurrence.cron.minute step must be positive" msg
;;

let test_cron_step_admission_and_actual_next_due () =
  let create expression =
    create_request ~schedule_id:"cron-step" ~requested_by:(human "requester")
      ~scheduled_by:(human "scheduler") ~requested_at:0.0 ~due_at:60.0
      ~payload:(payload_json ()) ~source:Operator_request
      ~recurrence:(Cron { expression; timezone = "UTC" }) () in
  List.iter (fun expression ->
    match create expression with
    | Error _ -> () | Ok _ -> failf "unsupported step accepted: %s" expression)
    [ "5/10 * * * *"; "5/1 * * * *"; "0 5/10 * * *";
      "0 0 5/10 * *"; "0 0 * 5/10 *"; "0 0 * * 1/2";
      "0,5/10 * * * *"; "*/x * * * *"; "*/2/3 * * * *" ];
  List.iter (fun (expression, now, expected) ->
    let req = match create expression with
      | Ok req -> req | Error reason -> fail reason in
    match next_due_after ~now req with
    | Some due -> check (float 0.001) expression expected due
    | None -> failf "supported step lost its next due: %s" expression)
    [ "5 * * * *", 0.0, 300.0;
      "5-25/10 * * * *", 300.0, 900.0;
      "*/10 * * * *", 0.0, 600.0;
      Printf.sprintf "5-59/%d * * * *" max_int, 0.0, 300.0 ]
;;

let test_cron_day_wildcards_preserve_selected_values () =
  List.iter
    (fun (expression, now, expected) ->
      let req = request ~recurrence:(Cron { expression; timezone = "UTC" }) () in
      match next_due_after ~now:(timestamp now) req with
      | None -> failf "expected next occurrence for %s" expression
      | Some due -> check (float 0.001) expression (timestamp expected) due)
    [ "0 9 */1 * 1", "2026-10-06T00:00:00Z", "2026-10-12T09:00:00Z"
    ; "0 9 */2 * 1", "2026-10-06T00:00:00Z", "2026-10-19T09:00:00Z"
    ; "0 9 13 * */2", "2026-10-01T00:00:00Z", "2026-10-13T09:00:00Z"
    ; "0 9 */2 * */2", "2026-10-04T00:00:00Z", "2026-10-11T09:00:00Z"
    ; "0 9 *,13 * 1", "2026-10-06T00:00:00Z", "2026-10-12T09:00:00Z"
    ; "0 9 13,* * 1", "2026-10-06T00:00:00Z", "2026-10-06T09:00:00Z"
    ; "0 9 13 * 1", "2026-10-06T00:00:00Z", "2026-10-12T09:00:00Z"
    ; "0 9 1-31 * 1", "2026-10-06T00:00:00Z", "2026-10-06T09:00:00Z"
    ]
;;

let test_cron_recurrence_finds_occurrence_beyond_five_years () =
  let req =
    request
      ~recurrence:(Cron { expression = "0 9 29 2 *"; timezone = "UTC" })
      ()
  in
  let now = timestamp "2096-03-01T00:00:00Z" in
  match next_due_after ~now req with
  | None -> fail "expected the 2104 leap-day occurrence"
  | Some due_at ->
    check (float 0.001) "next leap day has no five-year horizon"
      (timestamp "2104-02-29T09:00:00Z") due_at
;;

let test_cron_recurrence_rejects_impossible_calendar_date () =
  List.iter
    (fun dow ->
      let expression = "0 9 31 2 " ^ dow in
      match
        create_request ~schedule_id:"sched-1" ~requested_by:(human "requester")
          ~scheduled_by:(human "scheduler") ~requested_at:100.0 ~due_at:200.0
          ~payload:(payload_json ()) ~source:Operator_request
          ~recurrence:(Cron { expression; timezone = "UTC" }) ()
      with
      | Ok _ -> failf "expected impossible cron date rejection: %s" expression
      | Error msg ->
        check string "cron error" "recurrence.cron has no possible calendar date" msg)
    [ "*"; "*/1"; "*/2"; "*,1" ]
;;

let test_schedule_roundtrip () =
  let req =
    request
      ~recurrence:(Interval { interval_sec = 300 })
      ()
  in
  match schedule_request_to_yojson req |> schedule_request_of_yojson with
  | Error msg -> fail msg
  | Ok decoded ->
    check string "schedule_id" req.schedule_id decoded.schedule_id;
    check string "schedule instance id" req.schedule_instance_id
      decoded.schedule_instance_id;
    check_status "status" req.status decoded.status;
    check string "recurrence" "interval"
      (recurrence_kind_to_string decoded.recurrence);
    check string "payload digest" (payload_digest req.payload)
      (payload_digest decoded.payload)
;;

let test_the_turn_that_wrote_the_payload () =
  let turn =
    { keeper_name = "imp"
    ; turn_ref = Some (Shared_types.Turn_ref.make ~trace_id:"trace-imp" ~absolute_turn:3)
    }
  in
  let reads written_in =
    match
      schedule_request_of_yojson
        (schedule_request_to_yojson { (request ()) with written_in })
    with
    | Error msg -> fail msg
    | Ok decoded -> check bool "the note comes back" true (written_in = decoded.written_in)
  in
  reads (Some turn);
  reads (Some { turn with turn_ref = None });
  reads None;
  match schedule_request_to_yojson (request ()) with
  | `Assoc fields ->
    check bool "a row without the note names none" false (List.mem_assoc "written_in" fields);
    check bool "a note that does not read is refused" true
      (Result.is_error
         (schedule_request_of_yojson
            (`Assoc (("written_in", `Assoc [ "keeper_name", `String "imp" ]) :: fields))))
  | _ -> fail "a schedule is an object"
;;

(* A wake record and an occurrence id carry this digest, so it must stay the
   SHA-256 of the payload's JSON with every object's keys sorted, printed
   compact: here, of the text below. *)
let canonical_payload_text =
  {|{"body":{"a":[{"c":3,"d":2}],"b":"x"},"kind":"consumer.note"}|}

let canonical_payload_sha256 =
  "552baa56de06d4df966875e6c180e3f9c196b826a2d4e12f1789e428942a532e"

let test_payload_digest_is_the_canonical_sha256 () =
  let digest body =
    match payload_of_yojson (payload_json ~body ()) with
    | Ok payload -> payload_digest payload
    | Error msg -> fail msg
  in
  let unsorted =
    `Assoc [ "b", `String "x"; "a", `List [ `Assoc [ "d", `Int 2; "c", `Int 3 ] ] ]
  in
  let sorted =
    `Assoc [ "a", `List [ `Assoc [ "c", `Int 3; "d", `Int 2 ] ]; "b", `String "x" ]
  in
  check string ("the SHA-256 of " ^ canonical_payload_text) canonical_payload_sha256
    (digest unsorted);
  check string "the same with the keys already sorted" canonical_payload_sha256
    (digest sorted)
;;

let test_cron_schedule_roundtrip () =
  let req =
    request
      ~recurrence:(Cron { expression = "0 9 * * 1-5"; timezone = "Asia/Seoul" })
      ()
  in
  match schedule_request_to_yojson req |> schedule_request_of_yojson with
  | Error msg -> fail msg
  | Ok decoded ->
    check string "recurrence" "cron"
      (recurrence_kind_to_string decoded.recurrence);
    (match decoded.recurrence with
     | Cron { expression; timezone } ->
       check string "expression" "0 9 * * 1-5" expression;
       check string "timezone" "Asia/Seoul" timezone
     | _ -> fail "expected cron recurrence")
;;

let test_recurrence_summary () =
  check string "one-shot summary" "one_shot" (recurrence_summary One_shot);
  check string "interval summary" "every 900s"
    (recurrence_summary (Interval { interval_sec = 900 }));
  check string "daily summary" "daily 09:05:07 Asia/Seoul"
    (recurrence_summary
       (Daily { hour = 9; minute = 5; second = 7; timezone = "Asia/Seoul" }));
  check string "cron summary" "cron 0 9 * * 1-5 UTC"
    (recurrence_summary (Cron { expression = "0 9 * * 1-5"; timezone = "UTC" }))
;;

let test_missing_recurrence_is_rejected () =
  let req = request () in
  let json =
    match schedule_request_to_yojson req with
    | `Assoc fields -> `Assoc (List.remove_assoc "recurrence" fields)
    | other -> other
  in
  match schedule_request_of_yojson json with
  | Error _ -> ()
  | Ok _ -> fail "missing recurrence must be rejected"
;;

let wake_record_fixture attempt_identity : wake_record =
  let req = request () in
  { schedule_instance_id = req.schedule_instance_id
  ; schedule_id = req.schedule_id
  ; attempt_identity
  ; settlement_kind = None
  ; started_at = 201.0
  ; finished_at = Some 202.0
  ; due_at = req.due_at
  ; payload_digest = payload_digest req.payload
  ; status = Wake_succeeded
  ; detail = Some (`Assoc [ "kind", `String "test.done" ])
  ; error = None
  }
;;

let wake_json_fields wake =
  match wake_record_to_yojson wake with
  | `Assoc fields -> fields
  | _ -> fail "wake record must encode as an object"
;;

let decode_wake json =
  match wake_record_of_yojson json with
  | Ok wake -> wake
  | Error error -> fail error
;;

let test_wake_record_roundtrip () =
  let attempt_id = fresh_wake_attempt_id () in
  let encoded_id = wake_attempt_id_to_string attempt_id in
  (match wake_attempt_id_of_string encoded_id with
   | Error error -> fail error
   | Ok parsed ->
     check string "factory ID is canonical" encoded_id
       (wake_attempt_id_to_string parsed));
  let wake = wake_record_fixture (Identified attempt_id) in
  let attempt_fields = List.filter (fun (key, _) -> String.equal key "attempt_id")
      (wake_json_fields wake) in
  check int "one durable attempt ID is encoded" 1 (List.length attempt_fields);
  (match attempt_fields with
   | [ _, `String value ] -> check string "encoded attempt ID" encoded_id value
   | _ -> fail "attempt_id must encode as one string field");
  match wake_record_to_yojson wake |> wake_record_of_yojson with
  | Error msg -> fail msg
  | Ok decoded ->
    (match decoded.attempt_identity with
     | Unidentified -> fail "roundtrip lost the persisted attempt identity"
     | Identified actual ->
       check string "attempt identity survives roundtrip" encoded_id
         (wake_attempt_id_to_string actual));
    check string "status" "succeeded"
      (wake_status_to_string decoded.status);
    check (option (float 0.001)) "finished_at" wake.finished_at
      decoded.finished_at;
    check string "payload digest" wake.payload_digest
      decoded.payload_digest
;;

let test_missing_wake_attempt_id_stays_unidentified () =
  let wake = wake_record_fixture Unidentified in
  List.iter
    (fun status ->
       let wake = { wake with status;
         finished_at = (match status with Wake_running -> None
           | Wake_succeeded | Wake_failed -> Some 202.0) } in
       let fields = wake_json_fields wake in
       check bool "unidentified row emits no attempt_id field" false
         (List.mem_assoc "attempt_id" fields);
       let historical = `Assoc fields in
       let first = decode_wake historical in
       let second = decode_wake historical in
       let roundtripped = decode_wake (wake_record_to_yojson first) in
       List.iter
         (fun decoded ->
            (match decoded.attempt_identity with
             | Unidentified -> ()
             | Identified _ -> fail "reading historical evidence invented an attempt ID");
            check string "historical row survives without added identity"
              (Yojson.Safe.to_string historical)
              (Yojson.Safe.to_string (wake_record_to_yojson decoded)))
         [ first; second; roundtripped ])
    [ Wake_running; Wake_succeeded; Wake_failed ]
;;

let reject_wake_attempt_fields label attempt_fields =
  let fields = wake_json_fields (wake_record_fixture Unidentified) in
  match wake_record_of_yojson (`Assoc (attempt_fields @ fields)) with
  | Error _ -> ()
  | Ok _ -> fail (label ^ " must not decode as a valid or unidentified attempt")
;;

let test_wake_attempt_id_rejects_null () =
  reject_wake_attempt_fields "explicit null" [ "attempt_id", `Null ]
;;

let test_wake_attempt_id_rejects_invalid_types () =
  List.iter (fun (label, value) ->
      reject_wake_attempt_fields label [ "attempt_id", value ])
    [ "integer", `Int 1; "boolean", `Bool true;
      "object", `Assoc []; "array", `List [] ]
;;

let test_wake_attempt_id_rejects_invalid_uuid () =
  let canonical = "018f8e7e-7b4c-7abc-8def-0123456789ab" in
  (match wake_attempt_id_of_string canonical with
   | Ok _ -> ()
   | Error error -> fail ("invalid canonical UUID control: " ^ error));
  List.iter (fun (label, value) ->
      reject_wake_attempt_fields label [ "attempt_id", `String value ])
    [ "empty UUID", ""; "malformed UUID", "not-an-attempt-id";
      "UUIDv4", "018f8e7e-7b4c-4abc-8def-0123456789ab";
      "noncanonical UUID", String.uppercase_ascii canonical ]
;;

let test_wake_attempt_id_rejects_duplicate_fields () =
  let first = `String (wake_attempt_id_to_string (fresh_wake_attempt_id ())) in
  let second = `String (wake_attempt_id_to_string (fresh_wake_attempt_id ())) in
  List.iter (fun (label, left, right) ->
      reject_wake_attempt_fields label [ "attempt_id", left; "attempt_id", right ])
    [ "repeated identical ID", first, first;
      "conflicting IDs", first, second;
      "valid ID followed by null", first, `Null;
      "null followed by valid ID", `Null, first ]
;;

let test_wake_settlement_kind_roundtrips () =
  let fixture = wake_record_fixture (Identified (fresh_wake_attempt_id ())) in
  List.iter
    (fun (kind, spelling) ->
       let status = match kind with
         | Accepted -> Wake_succeeded
         | Schedule_rejected | Occurrence_rejected | Retryable_failure
         | Process_interrupted | Unsupported_payload | Cancelled_schedule
         | Orphaned_attempt -> Wake_failed
       in
       let wake = { fixture with status; settlement_kind = Some kind } in
       let fields = wake_json_fields wake in
       (match List.assoc_opt "settlement_kind" fields with
        | Some (`String actual) -> check string "settlement wire spelling" spelling actual
        | Some _ | None -> fail "settlement kind must encode as a string");
       let decoded = decode_wake (`Assoc fields) in
       check bool (spelling ^ " retains its exact verdict") true
         (decoded.settlement_kind = Some kind))
    [ Accepted, "accepted";
      Schedule_rejected, "schedule_rejected";
      Occurrence_rejected, "occurrence_rejected";
      Retryable_failure, "retryable_failure";
      Process_interrupted, "process_interrupted";
      Unsupported_payload, "unsupported_payload";
      Cancelled_schedule, "cancelled_schedule";
      Orphaned_attempt, "orphaned_attempt" ]
;;

let test_missing_wake_settlement_kind_stays_absent () =
  List.iter (fun identity ->
    let fixture = wake_record_fixture identity in
    List.iter (fun status ->
      let wake = { fixture with status;
        finished_at = (match status with Wake_running -> None
          | Wake_succeeded | Wake_failed -> Some 202.0) } in
      let fields = wake_json_fields wake in
      check bool "absent settlement emits no field" false
        (List.mem_assoc "settlement_kind" fields);
      let json = `Assoc fields in
      let first = decode_wake json in
      List.iter (fun decoded ->
        check bool "status alone cannot invent a settlement verdict" true
          (decoded.settlement_kind = None);
        check bool "roundtrip keeps settlement absent" false
          (List.mem_assoc "settlement_kind" (wake_json_fields decoded)))
        [ first; decode_wake json; decode_wake (wake_record_to_yojson first) ])
      [ Wake_running; Wake_succeeded; Wake_failed ])
    [ Unidentified; Identified (fresh_wake_attempt_id ()) ]
;;

let reject_wake_settlement_values label values =
  let fields = wake_json_fields (wake_record_fixture Unidentified) in
  let supplied = List.map (fun value -> "settlement_kind", value) values in
  match wake_record_of_yojson (`Assoc (supplied @ fields)) with
  | Error _ -> ()
  | Ok _ -> fail (label ^ " must not decode as a settlement or absent verdict")
;;

let test_wake_settlement_kind_rejects_invalid_values () =
  List.iter (fun (label, value) -> reject_wake_settlement_values label [ value ])
    [ "explicit null", `Null; "unknown kind", `String "unknown";
      "empty kind", `String ""; "wrong case", `String "Accepted";
      "integer", `Int 1; "boolean", `Bool true;
      "object", `Assoc []; "array", `List [] ]
;;

let test_wake_settlement_kind_rejects_duplicates () =
  List.iter (fun (label, values) -> reject_wake_settlement_values label values)
    [ "same verdict twice", [ `String "accepted"; `String "accepted" ];
      "different rejection scopes", [ `String "schedule_rejected"; `String "occurrence_rejected" ];
      "valid verdict then null", [ `String "accepted"; `Null ];
      "null then valid verdict", [ `Null; `String "accepted" ] ]
;;


(* {1 mark_due transition matrix}

   [mark_due] decided the pass-through case with [| _ -> request], so a new
   schedule_status silently stayed put -- the FSM Sparse Match shape from
   CLAUDE.md. It now enumerates, and these cases pin what each status does
   under the three inputs the guards distinguish. Iterating
   [all_schedule_statuses] means a new status joins the matrix on its own. *)

let with_status status (request : schedule_request) = { request with status }

let mark_due_matrix ~label ~now ~expires_at ~expected =
  List.iter
    (fun status ->
      let before = with_status status (request ?expires_at ()) in
      let after = mark_due ~now before in
      check_status
        (Printf.sprintf "%s: %s" label (schedule_status_to_string status))
        (expected status)
        after.status)
    all_schedule_statuses
;;

(* A matrix over an empty status list would pass by testing nothing. *)
let test_all_statuses_is_populated () =
  check int "every schedule_status is in all_schedule_statuses" 7
    (List.length all_schedule_statuses)
;;

(* Expiry wins over becoming due: now is past both due_at and expires_at. *)
let test_mark_due_expiry_precedes_due () =
  mark_due_matrix ~label:"expired" ~now:300.0 ~expires_at:(Some 150.0)
    ~expected:(function
      | Scheduled | Due -> Expired
      | (Running | Succeeded | Failed | Cancelled | Expired) as s -> s)
;;

(* Past due_at, no expiry: only Scheduled advances. *)
let test_mark_due_advances_scheduled_only () =
  mark_due_matrix ~label:"due" ~now:250.0 ~expires_at:None
    ~expected:(function
      | Scheduled -> Due
      | (Due | Running | Succeeded | Failed | Cancelled | Expired) as s -> s)
;;

(* Before due_at: nothing moves. *)
let test_mark_due_leaves_early_requests_alone () =
  mark_due_matrix ~label:"not yet due" ~now:150.0 ~expires_at:None
    ~expected:(fun s -> s)
;;

(* The record is returned untouched for pass-through statuses. *)
let test_mark_due_preserves_other_fields () =
  let before = with_status Running (request ~expires_at:150.0 ()) in
  let after = mark_due ~now:300.0 before in
  check string "schedule instance id" before.schedule_instance_id
    after.schedule_instance_id;
  check (float 0.0001) "due_at" before.due_at after.due_at
;;

let test_expiry_reaches_first_due () =
  check bool "no expiry always reaches first due" true
    (Result.is_ok
       (expiry_reaches_first_due ~runner_tick_sec:15.0 ~due_at:200.0 ~expires_at:None));
  let check_rejected label ~runner_tick_sec ~due_at ~expires_at =
    match expiry_reaches_first_due ~runner_tick_sec ~due_at ~expires_at:(Some expires_at) with
    | Error { due_at = got_due; expires_at = got_exp; runner_tick_sec = got_tick; minimum_expires_at } ->
      check (float 0.0) (label ^ ": due_at") due_at got_due;
      check (float 0.0) (label ^ ": expires_at") expires_at got_exp;
      let expected_tick = if runner_tick_sec > 0.0 then runner_tick_sec else 0.0 in
      check (float 0.0) (label ^ ": tick") expected_tick got_tick;
      check (float 0.0) (label ^ ": minimum") (due_at +. expected_tick) minimum_expires_at
    | Ok () -> failf "%s: expected Error expiry_before_reachable_due" label
  in
  check_rejected "before due_at" ~runner_tick_sec:15.0 ~due_at:200.0 ~expires_at:150.0;
  check_rejected "equal to due_at" ~runner_tick_sec:15.0 ~due_at:200.0 ~expires_at:200.0;
  check_rejected "inside first runner tick" ~runner_tick_sec:15.0 ~due_at:200.0 ~expires_at:210.0;
  check_rejected "equal to due_at + runner_tick" ~runner_tick_sec:15.0 ~due_at:200.0 ~expires_at:215.0;
  check_rejected "zero tick still rejects equal expiry" ~runner_tick_sec:0.0 ~due_at:200.0 ~expires_at:200.0;
  check bool "zero tick accepts expiry strictly after due_at" true
    (Result.is_ok
       (expiry_reaches_first_due ~runner_tick_sec:0.0 ~due_at:200.0 ~expires_at:(Some 200.5)));
  check bool "strictly after due_at + runner_tick is accepted" true
    (Result.is_ok
       (expiry_reaches_first_due ~runner_tick_sec:15.0 ~due_at:200.0 ~expires_at:(Some 215.5)));
  (* Legacy rows already stored on disk with expires_at < due_at must still load
     so refresh_due can transition them cleanly to Expired. *)
  let legacy_json =
    schedule_request_to_yojson (request ~expires_at:150.0 ())
  in
  check bool "legacy stored row with early expiry still decodes" true
    (Result.is_ok (schedule_request_of_yojson legacy_json))
;;

let () =
  run "Schedule_domain"
    [
      ( "request",
        [
          test_case "request starts scheduled" `Quick
            test_request_starts_scheduled;
          test_case "payload requires object envelope" `Quick
            test_payload_requires_object_envelope;
          test_case "payload requires envelope fields" `Quick
            test_payload_requires_known_envelope_fields;
          test_case "payload rejects retired schema_version" `Quick
            test_payload_rejects_retired_schema_version;
          test_case "invalid recurrence rejected" `Quick
            test_invalid_recurrence_rejected;
          test_case "mark due only affects scheduled" `Quick
            test_mark_due_only_scheduled;
          test_case "interval recurrence next due" `Quick
            test_interval_recurrence_next_due;
          test_case "calendar rules use the text the ledger will store" `Quick
            test_calendar_uses_ledger_text;
          test_case "daily recurrence next due in Seoul" `Quick
            test_daily_recurrence_next_due_in_seoul;
          test_case "daily recurrence next due accepts explicit fixed offset" `Quick
            test_daily_recurrence_next_due_accepts_explicit_fixed_offset;
          test_case "daily and cron follow the local calendar" `Quick test_local_calendar;
          test_case "unknown clocks and rules that only name gaps" `Quick test_calendar_refusals;
          test_case "a missing zone keeps the stored row readable" `Quick
            test_missing_zone_does_not_lose_a_row;
          test_case "cron recurrence next due weekdays" `Quick
            test_cron_recurrence_next_due_weekdays;
          test_case "cron recurrence supports steps ranges and Sunday alias" `Quick
            test_cron_recurrence_supports_steps_ranges_and_sunday_alias;
          test_case "cron step admission and next due" `Quick
            test_cron_step_admission_and_actual_next_due;
          test_case "cron day wildcards preserve selected values" `Quick
            test_cron_day_wildcards_preserve_selected_values;
          test_case "cron recurrence rejects invalid expression" `Quick
            test_cron_recurrence_rejects_invalid_expression;
          test_case "cron recurrence finds occurrence beyond five years" `Quick
            test_cron_recurrence_finds_occurrence_beyond_five_years;
          test_case "cron recurrence rejects impossible calendar date" `Quick
            test_cron_recurrence_rejects_impossible_calendar_date;
          test_case "expiry_reaches_first_due enforces reachable window" `Quick
            test_expiry_reaches_first_due;
        ] );
      ( "mark_due",
        [
          test_case "all_schedule_statuses is populated" `Quick
            test_all_statuses_is_populated;
          test_case "expiry precedes becoming due" `Quick
            test_mark_due_expiry_precedes_due;
          test_case "only Scheduled advances to Due" `Quick
            test_mark_due_advances_scheduled_only;
          test_case "requests before due_at are untouched" `Quick
            test_mark_due_leaves_early_requests_alone;
          test_case "pass-through preserves other fields" `Quick
            test_mark_due_preserves_other_fields;
        ] );
      ( "codec",
        [
          test_case "schedule roundtrip" `Quick test_schedule_roundtrip;
          test_case "cron schedule roundtrip" `Quick test_cron_schedule_roundtrip;
          test_case "the turn that wrote the payload" `Quick
            test_the_turn_that_wrote_the_payload;
          test_case "payload digest is the canonical SHA-256" `Quick
            test_payload_digest_is_the_canonical_sha256;
          test_case "recurrence summary" `Quick test_recurrence_summary;
          test_case "missing recurrence is rejected" `Quick
            test_missing_recurrence_is_rejected;
          test_case "wake record roundtrip" `Quick
            test_wake_record_roundtrip;
          test_case "missing wake attempt ID stays unidentified" `Quick
            test_missing_wake_attempt_id_stays_unidentified;
          test_case "wake attempt ID rejects explicit null" `Quick
            test_wake_attempt_id_rejects_null;
          test_case "wake attempt ID rejects invalid types" `Quick
            test_wake_attempt_id_rejects_invalid_types;
          test_case "wake attempt ID rejects invalid UUIDs" `Quick
            test_wake_attempt_id_rejects_invalid_uuid;
          test_case "wake attempt ID rejects duplicate fields" `Quick
            test_wake_attempt_id_rejects_duplicate_fields;
          test_case "wake settlement kinds retain their exact verdict" `Quick
            test_wake_settlement_kind_roundtrips;
          test_case "missing wake settlement kind stays absent" `Quick
            test_missing_wake_settlement_kind_stays_absent;
          test_case "wake settlement kind rejects explicit invalid values" `Quick
            test_wake_settlement_kind_rejects_invalid_values;
          test_case "wake settlement kind rejects duplicate fields" `Quick
            test_wake_settlement_kind_rejects_duplicates;
        ] );
    ]
;;
