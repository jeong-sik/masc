open Alcotest
open Masc
open Test_schedule_tool_wiring_fixture

let test_update_keeps_public_id_and_replaces_instance () =
  with_config
  @@ fun config ->
  let schedule_id = "sched-modify" in
  let created =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (create_args ~schedule_id ~message:"before" ())
  in
  let open Yojson.Safe.Util in
  let first_instance =
    Tool_result.data created |> member "schedule_instance_id" |> to_string
  in
  let updated =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (`Assoc
        [ "schedule_id", `String schedule_id
        ; "due_at_unix", `Float (future_due_at +. 300.0)
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "after"
        ; "recurrence_kind", `String "one_shot"
        ])
  in
  check bool "update succeeds" true (Tool_result.is_success updated);
  check string "public id remains stable" schedule_id
    (Tool_result.data updated |> member "schedule_id" |> to_string);
  check bool "definition receives a fresh instance" false
    (String.equal first_instance
       (Tool_result.data updated |> member "schedule_instance_id" |> to_string));
  let stored =
    match Schedule_store.get_schedule config ~schedule_id with
    | Some request -> request
    | None -> fail "updated schedule missing"
  in
  check (float 0.0) "new due time persisted" (future_due_at +. 300.0) stored.due_at;
  check string "new message persisted" "after"
    (Schedule_domain.payload_to_yojson stored.payload
     |> member "body"
     |> member "message"
     |> to_string);
  check int "replace does not duplicate the row" 1
    (List.length (Schedule_store.read_state config).schedules)
;;

let test_update_omitted_kind_preserves_daily () =
  with_config
  @@ fun config ->
  let schedule_id = "sched-daily-edit" in
  let original =
    create_service_exn config ~schedule_id ~due_at:future_due_at
      ~payload:(keeper_wake_payload "daily wake")
      ~recurrence:(Schedule_domain.Daily
        { hour = 9; minute = 0; second = 0; timezone = "UTC" }) ()
  in
  let update extra =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (`Assoc
        ([ "schedule_id", `String schedule_id
         ; "due_at_unix", `Float (future_due_at +. 300.0)
         ; "keeper_name", `String "schedule-keeper"
         ; "message", `String "edited wake"
         ] @ extra))
  in
  let stored () =
    match Schedule_store.get_schedule config ~schedule_id with
    | Some request -> request
    | None -> fail "daily schedule missing"
  in
  let omitted = update [] in
  check bool "omitting kind updates the daily schedule" true (Tool_result.is_success omitted);
  let retained = stored () in
  check bool "replacement gets a new instance" false
    (String.equal original.schedule_instance_id retained.schedule_instance_id);
  check string "omission retains the stored recurrence" "daily"
    (Schedule_domain.recurrence_kind_to_string retained.recurrence);
  let explicit = update [ "recurrence_kind", `String "one_shot" ] in
  check bool "explicit one-shot replacement succeeds" true
    (Tool_result.is_success explicit);
  check string "explicit replacement is one-shot" "one_shot"
    (Schedule_domain.recurrence_kind_to_string
       (stored ()).recurrence)
;;

let test_update_omitted_kind_preserves_one_shot () =
  with_config
  @@ fun config ->
  let schedule_id = "sched-one-shot-edit" in
  let created =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (create_args ~schedule_id ())
  in
  check bool "one-shot fixture created" true (Tool_result.is_success created);
  let updated =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (create_args ~schedule_id ~message:"edited one-shot" ())
  in
  check bool "omission updates the one-shot schedule" true
    (Tool_result.is_success updated);
  let stored = match Schedule_store.get_schedule config ~schedule_id with
    | Some request -> request
    | None -> fail "one-shot schedule missing" in
  check string "omission retains one-shot" "one_shot"
    (Schedule_domain.recurrence_kind_to_string stored.recurrence)
;;

let test_update_requires_id_and_active_row () =
  with_config
  @@ fun config ->
  let missing_id =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (create_args ())
  in
  check bool "id is required" false (Tool_result.is_success missing_id);
  check string "id rejection" "schedule_id is required"
    (Tool_result.message missing_id);
  let schedule_id = "sched-finished-modify" in
  ignore
    (dispatch_exn config Tool_schemas_schedule.Create_request
       (create_args ~schedule_id ()));
  ignore
    (dispatch_exn config Tool_schemas_schedule.Cancel_request
       (`Assoc
         [ "schedule_id", `String schedule_id
         ; "reason", `String "done"
         ]));
  let refused =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (create_args ~schedule_id ~recurrence_kind:"one_shot"
         ~message:"too late" ())
  in
  check_refusal "terminal row is immutable"
    Schedule_contract_values.Refusal_transition_refused refused;
  let open Yojson.Safe.Util in
  check string "refusal names the status the row is in" "cancelled"
    (Tool_result.data refused |> member "current_status" |> to_string);
  check string "refusal names the attempted transition" "modify"
    (Tool_result.data refused |> member "attempted" |> to_string)
;;

let test_content_edit_preserves_due_and_recurrence () =
  List.iter
    (fun (schedule_id, due_at, recurrence) ->
       with_config @@ fun config ->
       let original = create_service_exn config ~schedule_id ~due_at
           ~payload:(keeper_wake_payload "before") ~recurrence () in
       let args extra = `Assoc
           ([ "schedule_id", `String schedule_id
            ; "keeper_name", `String "schedule-keeper"
            ; "message", `String "after" ] @ extra) in
       let updated = dispatch_exn config Tool_schemas_schedule.Update_request (args []) in
       check bool "content-only update succeeds" true (Tool_result.is_success updated);
       let stored = match Schedule_store.get_schedule config ~schedule_id with
         | Some request -> request | None -> fail "content edit lost schedule" in
       check (float 0.) "exact due time preserved" original.due_at stored.due_at;
       check bool "recurrence preserved" true (original.recurrence = stored.recurrence);
       check bool "new definition has its own instance" false
         (String.equal original.schedule_instance_id stored.schedule_instance_id);
       check string "content changed" "after"
         Yojson.Safe.Util.(Schedule_domain.payload_to_yojson stored.payload
           |> member "body" |> member "message" |> to_string);
       let malformed = dispatch_exn config Tool_schemas_schedule.Update_request
           (args ["due_at_unix", `String "later"]) in
       check bool "malformed due is not treated as omitted" false
         (Tool_result.is_success malformed);
       check_refusal "explicit one-shot change still requires a due time"
         Schedule_contract_values.Refusal_due_input_missing
         (dispatch_exn config Tool_schemas_schedule.Update_request
            (args ["recurrence_kind", `String "one_shot"])))
    [ "content-future", future_due_at, Schedule_domain.One_shot
    ; "content-overdue", 200., Schedule_domain.One_shot
    ; "content-daily", future_due_at,
        Schedule_domain.Daily {hour=9; minute=0; second=0; timezone="UTC"} ]
;;

(* The expiry is part of the timing a content edit keeps. A content edit that
   dropped it would turn an expiring schedule into one that never reaches
   [Expired]. An expiry sent on the call wins, and an update that also sends a
   due input replaces expiry, so omitting the expiry there still clears
   it, as the tool description says. *)
let test_content_edit_keeps_expiry () =
  with_config @@ fun config ->
  let schedule_id = "content-edit-expiring" in
  let expires_at = future_due_at +. 3600. in
  let stored_expiry () =
    match Schedule_store.get_schedule config ~schedule_id with
    | Some request -> request.expires_at
    | None -> fail "expiring schedule missing"
  in
  let update extra =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (`Assoc
        ([ "schedule_id", `String schedule_id
         ; "keeper_name", `String "schedule-keeper"
         ; "message", `String "after" ] @ extra))
  in
  ignore
    (create_service_exn config ~schedule_id ~due_at:future_due_at ~expires_at
       ~payload:(keeper_wake_payload "before") ());
  check bool "content-only update succeeds" true
    (Tool_result.is_success (update []));
  check (option (float 0.)) "content edit keeps the stored expiry"
    (Some expires_at) (stored_expiry ());
  let later_expiry = expires_at +. 60. in
  check bool "content edit with an expiry succeeds" true
    (Tool_result.is_success
       (update [ "expires_at_unix", `Float later_expiry ]));
  check (option (float 0.)) "an expiry on the call replaces the stored one"
    (Some later_expiry) (stored_expiry ());
  check bool "retiming update succeeds" true
    (Tool_result.is_success
       (update [ "due_at_unix", `Float (future_due_at +. 7200.) ]));
  check (option (float 0.)) "a full replacement without an expiry clears it"
    None (stored_expiry ())
;;

let test_content_edit_preserves_concurrently_changed_due () =
  with_config @@ fun config ->
  let schedule_id = "content-edit-retimed" in
  let original = create_service_exn config ~schedule_id ~due_at:future_due_at
      ~payload:(keeper_wake_payload "before") () in
  let latest_due = future_due_at +. 600. in
  let latest_recurrence = Schedule_domain.Daily
      {hour=10; minute=0; second=0; timezone="UTC"} in
  let context = { (schedule_ctx config) with
    admit_keeper_wake_creation = (fun _config ~keeper_name:_ write ->
      match Schedule_service.update config ~authority:Schedule_store.Operator_authority ~now:100. ~runner_tick_sec ~schedule_id
          ~requested_by:original.requested_by ~scheduled_by:original.scheduled_by
          ~due_at:latest_due ~payload:(Schedule_domain.payload_to_yojson original.payload)
          ~source:original.source ~recurrence:latest_recurrence () with
      | Error error -> Error error
      | Ok _ -> write ()) } in
  let result = match Tool_schedule.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn context
      ~name:(schedule_tool_name Tool_schemas_schedule.Update_request)
      ~args:(`Assoc ["schedule_id",`String schedule_id;
        "keeper_name",`String "schedule-keeper"; "message",`String "after"]) with
    | Some result -> result | None -> fail "update tool missing" in
  check bool "content update succeeds after retiming" true (Tool_result.is_success result);
  let stored = match Schedule_store.get_schedule config ~schedule_id with
    | Some request -> request | None -> fail "concurrent edit lost schedule" in
  check (float 0.) "latest committed due wins over observed snapshot" latest_due stored.due_at;
  check bool "latest committed recurrence survives content edit" true
    (latest_recurrence = stored.recurrence);
  check string "new content is committed" "after"
    Yojson.Safe.Util.(Schedule_domain.payload_to_yojson stored.payload
      |> member "body" |> member "message" |> to_string)
;;

(* Both edits use the public tool. U1 has already observed the old recurrence
   when its intake callback completes U2's explicit cadence change. U1 must
   replace the due time it actually supplied, not restore the old cadence.
   Explicit due inputs resolve independently of recurrence/calendar timezone. *)
let check_due_edit_keeps_concurrent_recurrence
    ~schedule_id ~initial_fields ~latest_fields ~latest_recurrence
    ~due_input ~expected_due_at =
  with_config @@ fun config ->
  let created = dispatch_exn config Tool_schemas_schedule.Create_request
      (`Assoc ([ "schedule_id", `String schedule_id
               ; "keeper_name", `String "schedule-keeper"
               ; "message", `String "original cadence"
               ; "due_at_unix", `Float future_due_at
               ; "expires_at_unix", `Float (future_due_at +. 3600.) ] @ initial_fields)) in
  check bool "original cadence created" true (Tool_result.is_success created);
  let concurrent_instance = ref None in
  let context = { (schedule_ctx config) with
    admit_keeper_wake_creation = (fun _config ~keeper_name:_ write ->
      let changed = dispatch_exn config Tool_schemas_schedule.Update_request
          (`Assoc ([ "schedule_id", `String schedule_id
                   ; "keeper_name", `String "schedule-keeper"
                   ; "message", `String "concurrent cadence change"
                   ; "due_at_unix", `Float (future_due_at +. 600.)
                   ; "expires_at_unix", `Float (future_due_at +. 7200.) ] @ latest_fields)) in
      check bool "explicit concurrent recurrence update commits" true
        (Tool_result.is_success changed);
      let committed = match Schedule_store.get_schedule config ~schedule_id with
        | Some row -> row | None -> fail "concurrent update lost schedule" in
      check bool "latest recurrence established before U1 resumes" true
        (committed.recurrence = latest_recurrence);
      concurrent_instance := Some committed.schedule_instance_id;
      write ()) } in
  let updated = match Tool_schedule.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn context
      ~name:(schedule_tool_name Tool_schemas_schedule.Update_request)
      ~args:(`Assoc [ "schedule_id", `String schedule_id
                   ; "keeper_name", `String "schedule-keeper"
                   ; "message", `String "due-only replacement"
                   ; due_input ]) with
    | Some result -> result | None -> fail "update tool missing" in
  check bool "due-only replacement succeeds" true (Tool_result.is_success updated);
  let stored = match Schedule_store.get_schedule config ~schedule_id with
    | Some row -> row | None -> fail "due-only replacement lost schedule" in
  check (float 0.) "caller's explicit due time wins" expected_due_at stored.due_at;
  check bool "latest recurrence survives omitted kind" true
    (stored.recurrence = latest_recurrence);
  check (option (float 0.)) "due-only omission still removes expiry" None stored.expires_at;
  check string "caller's replacement content is saved" "due-only replacement"
    Yojson.Safe.Util.(Schedule_domain.payload_to_yojson stored.payload
      |> member "body" |> member "message" |> to_string);
  (match !concurrent_instance with
   | Some instance -> check bool "replacement receives its own instance" false
       (String.equal instance stored.schedule_instance_id)
   | None -> fail "concurrent update was never applied")
;;

let test_due_edit_keeps_concurrent_daily_to_interval () =
  check_due_edit_keeps_concurrent_recurrence
    ~schedule_id:"due-edit-daily-to-interval"
    ~initial_fields:[ "recurrence_kind", `String "daily"
                    ; "recurrence_hour", `Int 9
                    ; "recurrence_minute", `Int 0
                    ; "recurrence_timezone", `String "Asia/Seoul" ]
    ~latest_fields:[ "recurrence_kind", `String "interval"; "recurrence_interval_sec", `Int 60 ]
    ~latest_recurrence:(Schedule_domain.Interval { interval_sec = 60 })
    ~due_input:("due_at_iso", `String "2100-01-01T09:20:00+09:00")
    ~expected_due_at:(future_due_at +. 1200.)
;;

let test_due_edit_keeps_concurrent_interval_to_one_shot () =
  check_due_edit_keeps_concurrent_recurrence
    ~schedule_id:"due-edit-interval-to-one-shot"
    ~initial_fields:[ "recurrence_kind", `String "interval"; "recurrence_interval_sec", `Int 60 ]
    ~latest_fields:[ "recurrence_kind", `String "one_shot" ]
    ~latest_recurrence:Schedule_domain.One_shot
    ~due_input:("due_at_unix", `Float (future_due_at +. 1200.))
    ~expected_due_at:(future_due_at +. 1200.)
;;

(* An edit from a surface with no conversation (the TUI and dashboard routes
   stamp no channel) used to replace the creator's route with [none], so the
   wake's result stopped reaching the thread that asked for it. *)
let test_update_keeps_the_creators_result_delivery () =
  with_config
  @@ fun config ->
  let channel =
    match Keeper_continuation_channel.dashboard ~thread_id:"dashboard-thread-77" with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  let schedule_id = "sched-update-keeps-result-destination" in
  let created =
    dispatch_exn
      ~continuation_channel:channel
      config
      Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String schedule_id
        ; "due_at_unix", `Float future_due_at
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "before"
        ])
  in
  check bool "routed schedule creation succeeds" true (Tool_result.is_success created);
  let updated =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (`Assoc
        [ "schedule_id", `String schedule_id
        ; "due_at_unix", `Float (future_due_at +. 300.0)
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "after"
        ; "recurrence_kind", `String "one_shot"
        ])
  in
  check bool "update without a channel succeeds" true (Tool_result.is_success updated);
  let request =
    match Schedule_store.get_schedule config ~schedule_id with
    | Some request -> request
    | None -> fail "updated schedule was not persisted"
  in
  match Schedule_payload_projection.result_delivery request with
  | Ok (Some persisted) ->
    check bool "the creator's route survives the edit" true
      (Keeper_continuation_channel.same_route channel persisted)
  | Ok None -> fail "the edit dropped the creator's result destination"
  | Error detail -> fail detail
;;

(* An update replaces the whole definition, whom it wakes included. The Keeper
   a row wakes may update it, but not point it at another Keeper, and an
   update does not make the updater the row's requester or scheduler. *)
let test_an_update_keeps_the_rows_actors_and_its_target_rule () =
  with_config
  @@ fun config ->
  let schedule_id = "sched-operator-row" in
  ignore
    (create_service_exn config ~schedule_id ~due_at:future_due_at
       ~payload:(keeper_wake_payload "wake") ()
     : Schedule_domain.schedule_request);
  let woken = Tool_schedule.Named_caller "schedule-keeper" in
  let update_args keeper_name =
    `Assoc
      [ "schedule_id", `String schedule_id
      ; "keeper_name", `String keeper_name
      ; "message", `String "moved"
      ; "recurrence_kind", `String "one_shot"
      ; "due_in_sec", `Int 120
      ; "allow_unregistered_keeper", `Bool true
      ]
  in
  check_refusal "the woken keeper retargets the row"
    Schedule_contract_values.Refusal_not_schedule_owner
    (dispatch_exn ~caller:woken config Tool_schemas_schedule.Update_request
       (update_args "other-keeper"));
  check bool "the woken keeper updates the row it keeps" true
    (Tool_result.is_success
       (dispatch_exn ~caller:woken config Tool_schemas_schedule.Update_request
          (update_args "schedule-keeper")));
  let stored = stored_schedule config schedule_id in
  check string "the requester is kept" "operator"
    stored.Schedule_domain.requested_by.Schedule_domain.id;
  check bool "the requester kind is kept" true
    (stored.Schedule_domain.requested_by.Schedule_domain.kind
     = Schedule_domain.Human_operator);
  check string "the scheduler is kept" "scheduler-agent"
    stored.Schedule_domain.scheduled_by.Schedule_domain.id
;;

(* The actor a schedule records is the caller the boundary resolved. A
   client-supplied id that names someone else is refused rather than silently
   ignored: the HTTP boundary already replaced it (#37149), and the MCP path
   does not stamp, so the tool itself must refuse -- otherwise an MCP caller
   names any actor it likes on create, cancel and note_add. *)
(* The real update path reads its authorization snapshot before entering
   Keeper intake. Interleave another public update at that boundary: the old
   recipient must not edit the definition after it stops waking that caller. *)
let test_recipient_edit_rechecks_the_current_target () =
  with_config @@ fun config ->
  let schedule_id = "recipient-edit-retargeted" in
  let creator = Tool_schedule.Named_caller "scheduler-agent" in
  register_wake_target config "replacement-keeper";
  let created = dispatch_exn ~caller:creator config Tool_schemas_schedule.Create_request
      (create_args ~schedule_id ()) in
  check bool "creator schedules A" true (Tool_result.is_success created);
  let committed = ref None in
  let ctx = { (schedule_ctx ~caller:(Tool_schedule.Named_caller "schedule-keeper") config) with
    admit_keeper_wake_creation = (fun _config ~keeper_name:_ write ->
      let retarget = dispatch_exn ~caller:creator config Tool_schemas_schedule.Update_request
          (`Assoc [ "schedule_id", `String schedule_id
                  ; "keeper_name", `String "replacement-keeper"
                  ; "message", `String "creator's replacement" ]) in
      check bool "creator retargets B before recipient commits" true
        (Tool_result.is_success retarget);
      committed := Some (Schedule_store.read_state config);
      write ()) } in
  let result = match Tool_schedule.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
      ~name:(schedule_tool_name Tool_schemas_schedule.Update_request)
      ~args:(`Assoc [ "schedule_id", `String schedule_id
                   ; "keeper_name", `String "schedule-keeper"
                   ; "message", `String "stale recipient edit" ]) with
    | Some result -> result
    | None -> fail "update tool missing" in
  check_refusal "former recipient cannot overwrite B"
    Schedule_contract_values.Refusal_not_schedule_owner result;
  let open Yojson.Safe.Util in
  let facts = Tool_result.data result in
  check string "refusal identifies current target" "replacement-keeper"
    (facts |> member "wake_target" |> to_string);
  check string "refusal identifies caller" "schedule-keeper"
    (facts |> member "caller" |> to_string);
  check string "refusal identifies scheduler" "scheduler-agent"
    (facts |> member "scheduled_by_id" |> to_string);
  let before = match !committed with
    | Some state -> state | None -> fail "retarget did not commit" in
  check int "refused edit leaves the ledger version unchanged" before.version
    (Schedule_store.read_state config).version;
  let stored = stored_schedule config schedule_id in
  check string "creator's content survives" "creator's replacement"
    (Schedule_domain.payload_to_yojson stored.payload |> member "body" |> member "message" |> to_string);
  check bool "creator can still edit the retargeted row" true
    (Tool_result.is_success
       (dispatch_exn ~caller:creator config Tool_schemas_schedule.Update_request
          (`Assoc [ "schedule_id", `String schedule_id
                  ; "keeper_name", `String "schedule-keeper"
                  ; "message", `String "creator's next edit" ])))
;;

let test_locked_replacement_uses_the_current_scheduler () =
  with_config @@ fun config ->
  let schedule_id = "replacement-owner-current-row" in
  let original = create_service_exn config ~schedule_id ~due_at:future_due_at
      ~payload:(keeper_wake_payload "original") () in
  let before = Schedule_store.read_state config in
  let payload = `Assoc [ "kind", `String Schedule_supported_kinds.keeper_wake
    ; "body", `Assoc [ "keeper_name", `String "other-keeper"; "message", `String "moved" ] ] in
  let result = Schedule_service.update config
      ~authority:(Schedule_store.Named_authority
        { name = "schedule-keeper"; wake_keeper_name = Schedule_payload_projection.wake_keeper_name })
      ~now:100. ~runner_tick_sec ~schedule_id
      ~requested_by:(automated "schedule-keeper") ~scheduled_by:(automated "schedule-keeper")
      ~due_at:original.due_at ~payload ~source:original.source () in
  (match result with
   | Error (Schedule_service.Store_error (Schedule_store.Not_schedule_owner
       { scheduled_by_id; wake_target; schedule_id = _; caller = _ })) ->
     check string "current scheduler decides replacement ownership" "scheduler-agent" scheduled_by_id;
     check (option string) "replacement target is refused" (Some "other-keeper") wake_target
   | Error err -> fail (Schedule_service.service_error_to_string err)
   | Ok _ -> fail "replacement supplied its own scheduling authority");
  check int "invalid replacement leaves the ledger unchanged" before.version
    (Schedule_store.read_state config).version
;;

(* The TUI edit form sends a due row's due time back as it read it. That is
   not a new due time; moving it behind the clock is, and it would fire at
   once. *)
let test_update_refuses_a_due_time_moved_behind_the_clock () =
  with_config
  @@ fun config ->
  let schedule_id = "sched-edit-past-due" in
  ignore
    (create_service_exn config ~schedule_id ~due_at:200.0
       ~payload:(keeper_wake_payload "fire once") ()
     : Schedule_domain.schedule_request);
  let update extra =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (wake_args
         ~extra:([ "schedule_id", `String schedule_id
                 ; "recurrence_kind", `String "one_shot" ] @ extra)
         ())
  in
  check bool "the stored due time sent back unchanged is accepted" true
    (Tool_result.is_success (update [ "due_at_iso", `String "1970-01-01T00:03:20Z" ]));
  let moved = update [ "due_at_unix", `Float 150.0 ] in
  check_refusal "a due time moved into the past"
    Schedule_contract_values.Refusal_due_already_past moved;
  let open Yojson.Safe.Util in
  check string "the refusal names the stored due time" "1970-01-01T00:03:20Z"
    (Tool_result.data moved |> member "stored_due_at_iso" |> to_string);
  check bool "a delay is always later and is accepted" true
    (Tool_result.is_success (update [ "due_in_sec", `Int 60 ]))
;;

let suites =
  [ ( "update"
    , [ test_case "update keeps public id and replaces instance" `Quick
            test_update_keeps_public_id_and_replaces_instance
      ; test_case "update omitted kind keeps daily" `Quick
            test_update_omitted_kind_preserves_daily
      ; test_case "update omitted kind keeps one-shot" `Quick
            test_update_omitted_kind_preserves_one_shot
      ; test_case "update requires id and active row" `Quick
            test_update_requires_id_and_active_row
      ; test_case "content edit preserves time and recurrence" `Quick
            test_content_edit_preserves_due_and_recurrence
      ; test_case "content edit keeps the stored expiry" `Quick
            test_content_edit_keeps_expiry
      ; test_case "content edit keeps a concurrent retime" `Quick
            test_content_edit_preserves_concurrently_changed_due
      ; test_case "due edit keeps a concurrent daily-to-interval change" `Quick
            test_due_edit_keeps_concurrent_daily_to_interval
      ; test_case "due edit keeps a concurrent interval-to-one-shot change" `Quick
            test_due_edit_keeps_concurrent_interval_to_one_shot
      ; test_case "update keeps the creator's result delivery" `Quick
            test_update_keeps_the_creators_result_delivery
      ; test_case "an update keeps the row's actors and its target rule" `Quick
            test_an_update_keeps_the_rows_actors_and_its_target_rule
      ; test_case "recipient edit rechecks the current target" `Quick
            test_recipient_edit_rechecks_the_current_target
      ; test_case "locked replacement uses the current scheduler" `Quick
            test_locked_replacement_uses_the_current_scheduler
      ; test_case "update refuses a due time moved behind the clock" `Quick
            test_update_refuses_a_due_time_moved_behind_the_clock
      ] )
  ]
