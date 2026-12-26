open Alcotest
open Masc
open Test_schedule_tool_wiring_fixture

let fields action args =
  let schema : Masc_domain.tool_schema = (schedule_definition action).schema in
  match Tool_input_validation.validate_args ~schema:schema.input_schema ~name:schema.name ~args () with
  | Ok _ -> args
  | Error _ -> failf "%s refused calendar input at the tool boundary" schema.name
;;

let daily =
  [ "recurrence_kind", `String "daily"
  ; "recurrence_timezone", `String "Pacific/Kiritimati"
  ; "recurrence_hour", `Int 9
  ; "recurrence_minute", `Int 0
  ; "recurrence_second", `Int 17
  ]
;;

let start = "recurrence_start_date", `String "2100-01-01"

let calendar_writes () =
  with_config @@ fun config ->
  let exercise schedule_id create update payload =
    let write action timing =
      let args = `Assoc (("schedule_id", `String schedule_id) :: (payload @ timing)) in
      let reply = dispatch_exn config action (fields action args) in
      if not (Tool_result.is_success reply) then fail (Tool_result.message reply);
      stored_schedule config schedule_id
    in
    let first = write create (start :: daily) in
    (* Jan 1 at 09:00:17 UTC+14 is on Dec 31 UTC. *)
    check (float 0.) "the chosen day is local, down to the second"
      (future_due_at -. (5. *. 3600.) +. 17.) first.due_at;
    let edited =
      write update
        [ start
        ; "recurrence_kind", `String "cron"
        ; "recurrence_timezone", `String "Etc/GMT+5"
        ; "recurrence_cron", `String "30 9 2 1 *"
        ]
    in
    check (float 0.) "first matching day on or after Jan 1, at 09:30 UTC-05"
      (future_due_at +. 86400. +. (14. *. 3600.) +. 1800.) edited.due_at;
    let untouched = write update [] in
    check (float 0.) "a content-only edit keeps the run" edited.due_at untouched.due_at;
    check bool "and the region" true (edited.recurrence = untouched.recurrence);
    let rejected =
      dispatch_exn config update
        (`Assoc (("schedule_id", `String schedule_id) :: start :: payload))
    in
    check bool "a new start requires the rule on an edit" false (Tool_result.is_success rejected);
    check string "the rejected edit did not replace the row" untouched.schedule_instance_id
      (stored_schedule config schedule_id).schedule_instance_id
  in
  exercise "local-wake" Tool_schemas_schedule.Create_request Tool_schemas_schedule.Update_request
    [ "keeper_name", `String "schedule-keeper"; "message", `String "check the date" ];
  exercise "local-action"
    Tool_schemas_schedule.Create_lane_act_request Tool_schemas_schedule.Update_lane_act_request
    [ "installation_id", `String "operator-quiz"; "action", `Assoc [ "kind", `String "compose" ] ]
;;

let calendar_refusals () =
  with_config @@ fun config ->
  let create extra =
    dispatch_exn config Tool_schemas_schedule.Create_request (wake_args ~extra ())
  in
  List.iter
    (fun field ->
       check_refusal "two ways to give the first run" Schedule_contract_values.Refusal_due_inputs_conflict
         (create (start :: field :: daily)))
    [ "due_at_unix", `Float future_due_at
    ; "due_at_iso", `String "2100-01-01T00:00:00Z"
    ; "due_in_sec", `Int 60
    ];
  List.iter
    (fun extra ->
       check bool "invalid date or rule" false (Tool_result.is_success (create extra)))
    [ [ start ]
    ; [ start; "recurrence_kind", `String "interval"; "recurrence_interval_sec", `Int 3600 ]
    ; ("recurrence_start_date", `String "2100-02-29") :: daily
    ; ("recurrence_start_date", `String "") :: daily
    ; ("recurrence_start_date", `Int 21000101) :: daily
    ; [ start; "recurrence_kind", `String "cron"; "recurrence_timezone", `String "America/New_York"
      ; "recurrence_cron", `String "0 2 8-14 3 */7" ]
    ];
  check int "no invalid definition persisted" 0 (List.length (Schedule_store.read_state config).schedules)
;;

let suites =
  [ "calendar",
    [ test_case "local first date for Keeper and Lane writes" `Quick calendar_writes
    ; test_case "reject invalid or conflicting dates before writing" `Quick calendar_refusals
    ]
  ]
;;
