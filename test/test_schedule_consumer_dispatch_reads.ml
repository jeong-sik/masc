open Alcotest
open Masc
open Test_schedule_consumer_dispatch_fixture

let schedule_detail config ~schedule_id =
  ask_schedules config [ "scheduleId", `String schedule_id ]
;;

let answer_type answer = Yojson.Safe.Util.(answer |> member "__typename" |> to_string)

let invalid_cursor = "ScheduledAutomationInvalidCursor"

let last_reaction row =
  Yojson.Safe.Util.(row |> member "lastWake" |> member "keeperReactionEvidence")
;;

type dashboard_drain_transition = Completed | Cancelled | Transferred

let test_dashboard_drain_committed_before_projection transition () =
  with_workspace @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let occurrence_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let pending_status, projected_status = match transition with
    | Completed -> "TERMINAL_PROJECTION_PENDING", "MATCHED_TERMINAL_COMPLETED"
    | Cancelled -> "TERMINAL_PROJECTION_PENDING", "MATCHED_TERMINAL_CANCELLED"
    | Transferred -> "TRANSFER_PROJECTION_PENDING", "MATCHED_PENDING"
  in
  let page_row () = schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id in
  let open Yojson.Safe.Util in
  let assert_page ~stage ~status row =
    check string (stage ^ " exact durable status") status
      (row |> member "keeperQueueEvidence" |> member "status" |> to_string)
  in
  let callback_called = ref false in
  let after_commit _ =
    callback_called := true;
    let row = page_row () in
    assert_page ~stage:"committed" ~status:pending_status row;
    check string "read-only page does not invent a reaction projection" "MATCHED_STIMULUS"
      (last_reaction row |> member "status" |> to_string)
  in
  let require_transition = function
    | Error detail -> fail detail
    | Ok (Keeper_event_queue_persistence.Transition_applied receipt) -> receipt
    | Ok (Keeper_event_queue_persistence.Transition_already_applied _) -> fail "fresh transition replayed"
    | Ok (Keeper_event_queue_persistence.Transition_committed_followup_failed { detail; _ }) -> fail detail
  in
  let require_terminal = function
    | Error detail -> fail detail
    | Ok Keeper_event_queue_persistence.Turn_selection_withdrawn -> fail "source withdrawn before terminal"
    | Ok (Keeper_event_queue_persistence.Turn_terminal_committed result) -> require_transition (Ok result)
  in
  let receipt = match transition with
    | Completed ->
      Keeper_event_queue_persistence.terminalize_pending_turn_completed_result
        ~after_commit ~base_path ~keeper_name ~applied_at:202.0 ~selection () |> require_terminal
    | Cancelled ->
      let cancellation : Keeper_event_queue_persistence.accepted_cancellation =
        { source = selection.source; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "dashboard-cancel-before-projection"
        ; reason = "operator cancellation before ledger projection" }
      in
      Keeper_event_queue_persistence.cancel_pending_accepted_result
        ~after_commit ~base_path ~keeper_name ~applied_at:202.0 ~cancellation () |> require_transition
    | Transferred ->
      let target = persist_keeper_meta config "drain-target" in
      let transfer : Keeper_event_queue_persistence.accepted_transfer =
        { source = selection.source; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "dashboard-transfer-before-projection"
        ; from_keeper = keeper_name; to_keeper = "drain-target"
        ; target_trace_id = target.runtime.trace_id }
      in
      Keeper_event_queue_persistence.transfer_pending_accepted_result
        ~after_commit ~base_path ~keeper_name ~applied_at:202.0 ~transfer () |> require_transition
  in
  check bool "actual owner-lock callback ran" true !callback_called;
  let still_committed = page_row () in
  assert_page ~stage:"unprojected" ~status:pending_status still_committed;
  (match transition with
   | Transferred ->
     (match Keeper_event_queue_recovery.project_owner_result ~base_path ~keeper_name with
      | Ok Keeper_event_queue_recovery.Transition_converged -> ()
      | Ok _ -> fail "transfer did not converge"
      | Error error -> fail (Keeper_event_queue_recovery.projection_error_to_string error))
   | Completed | Cancelled ->
     (match Keeper_reaction_ledger.project_event_queue_transition_outbox_result
         ~base_path ~keeper_name ~expected_transition_id:receipt.transition_id with
      | Ok () -> () | Error detail -> fail detail));
  let projected = page_row () in
  assert_page ~stage:"projected" ~status:projected_status projected;
  if transition = Completed then (
    (* Retire this completed schedule's hot witness with a real later terminal.
       Resolution must then use its exact-id compact receipt, not a ledger scan. *)
    let later : Keeper_event_queue.stimulus =
      { post_id = "later-bootstrap"; urgency = Normal; arrived_at = 203.0; payload = Bootstrap }
    in
    (match Keeper_event_queue_persistence.enqueue_stimulus_if_absent_result
        ~base_path ~keeper_name later with Ok _ -> () | Error detail -> fail detail);
    let later_selection = pending_selection_exn ~base_path ~keeper_name in
    let later_receipt =
      Keeper_event_queue_persistence.terminalize_pending_turn_completed_result
        ~base_path ~keeper_name ~applied_at:204.0 ~selection:later_selection () |> require_terminal
    in
    (match Keeper_reaction_ledger.project_event_queue_transition_outbox_result
        ~base_path ~keeper_name ~expected_transition_id:later_receipt.transition_id with
     | Ok () -> () | Error detail -> fail detail);
    assert_page ~stage:"retired" ~status:projected_status (page_row ());
    let path = Keeper_reaction_ledger.For_testing.schedule_occurrence_receipt_path
        ~base_path ~keeper_name ~occurrence_id in
    let bytes = In_channel.with_open_bin path In_channel.input_all in
    Fun.protect ~finally:(fun () -> write_file path bytes) (fun () ->
        write_file path "{";
        assert_page ~stage:"unreadable_receipt" ~status:"READ_ERROR" (page_row ())));
  if transition = Transferred then (
    let target = "drain-target" in
    let target_selection = pending_selection_exn ~base_path ~keeper_name:target in
    Keeper_reaction_ledger.record_event_queue_turn_started
      ~base_path ~keeper_name:target target_selection.source;
    Keeper_reaction_ledger.record_event_queue_turn_finished
      ~base_path ~keeper_name:target
      ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed
      target_selection.source;
    let assert_target_reaction evidence =
      check string "the target's turn is visible" "MATCHED_TURN_FINISHED"
        (evidence |> member "status" |> to_string);
      check string "the target's failure is visible" "FAILED"
        (evidence |> member "turnFinishedDisposition" |> to_string)
    in
    assert_target_reaction (last_reaction (page_row ()));
    let exact = schedule_detail config ~schedule_id:request.schedule_id in
    (match inbox_failures config with
     | [ row ] ->
       let turn = member "keeper_reaction_evidence" row in
       check string "the inbox follows the transfer to the failed turn" "failed"
         (turn |> member "turn_finished_disposition" |> to_string);
       check string "the transferred dispatch itself succeeded" "succeeded"
         (row |> member "last_wake" |> member "status" |> to_string);
       let omitted obj key =
         check bool ("inbox omits " ^ key) false (List.mem_assoc key (to_assoc obj))
       in
       List.iter (omitted row) [ "payload"; "dispatch_receipt"; "keeper_queue_evidence" ];
       List.iter (omitted turn) [ "keeper_name"; "stimulus_id" ];
       omitted (member "last_wake" row) "detail"
     | _ -> fail "expected a single failed turn after transfer");
    assert_target_reaction (last_reaction (member "request" exact));
    match member "wakes" exact |> to_list with
    | [ wake ] -> assert_target_reaction (member "keeperReactionEvidence" wake)
    | _ -> fail "expected one retained transferred wake")
;;

let test_dashboard_resolver_refreshes_target_observed_before_transfer () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "schedule-keeper" in
  let target_name = "drain-target" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let target_meta = persist_keeper_meta config target_name in
  ignore (create_keeper_wake_schedule config : Schedule_domain.schedule_request);
  let occurrence_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let target_reads = ref 0 in
  let moved = ref false in
  let read_state ~base_path owner =
    if String.equal owner target_name then incr target_reads;
    if String.equal owner keeper_name && not !moved then (
      let transfer : Keeper_event_queue_persistence.accepted_transfer =
        { source = selection.source; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "transfer-between-owner-observations"
        ; from_keeper = keeper_name; to_keeper = target_name
        ; target_trace_id = target_meta.runtime.trace_id }
      in
      (match Keeper_event_queue_persistence.transfer_pending_accepted_result
          ~base_path ~keeper_name ~applied_at:202.0 ~transfer () with
       | Ok (Keeper_event_queue_persistence.Transition_applied _) -> ()
       | Ok _ -> fail "fresh transfer did not commit"
       | Error detail -> fail detail);
      (match Keeper_event_queue_recovery.project_owner_result ~base_path ~keeper_name with
       | Ok Keeper_event_queue_recovery.Transition_converged -> ()
       | Ok _ -> fail "interleaved transfer did not converge"
       | Error error -> fail (Keeper_event_queue_recovery.projection_error_to_string error));
      moved := true);
    Keeper_event_queue_persistence.observe_state_result ~base_path ~keeper_name:owner
    |> Result.map_error (fun errors -> Printf.sprintf "owner observation failed: %d" (List.length errors))
  in
  let observed = Schedule_wake_evidence.resolve_with
      ~read_state ~base_path [target_name, occurrence_id; keeper_name, occurrence_id] in
  (match observed with
   | [ (_, _, Ok (Schedule_wake_evidence.Absent_at initially_absent));
       (_, _, Ok (Schedule_wake_evidence.Pending_at { owner; source; source_incarnation })) ] ->
     check string "target really was observed empty before transfer" target_name initially_absent;
     check string "source follows committed transfer to fresh target" target_name owner;
     check bool "transfer preserves complete exact source" true (source = selection.source);
     let target = pending_selection_exn ~base_path ~keeper_name:target_name in
     check int64 "retry carries the target's own incarnation"
       target.admitted_revision source_incarnation
   | _ -> fail "stale target absence escaped transfer refresh");
  check int "cached target absence triggers a second fresh observation" 2 !target_reads;
  (* A cancelled read must stop before following the committed transfer. *)
  let exception Stop_read in
  let cancelled = ref false in
  let check_cancel () = if !cancelled then raise Stop_read in
  let read_source ~base_path owner =
    if not (String.equal owner keeper_name) then fail "cancelled read reached the transfer target";
    let source = read_state ~base_path owner in
    cancelled := true;
    source
  in
  match Schedule_wake_evidence.resolve_with
          ~check:check_cancel ~read_state:read_source ~base_path [ keeper_name, occurrence_id ] with
  | exception Stop_read -> ()
  | _ -> fail "transfer resolution lost cancellation"
;;

let test_keeper_wake_queue_evidence_rejects_stale_occurrence () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  ignore (tick_ok config ~now:201.0 |> single_occurrence_id : string);
  (* Simulate a lost row without fabricating a terminal receipt. *)
  let module P = Keeper_event_queue_persistence in
  let state = match P.load_state_result ~base_path ~keeper_name with
    | Ok state -> state | Error detail -> fail detail in
  let path = Filename.concat
    (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name) P.snapshot_filename in
  write_file path (Keeper_event_queue_snapshot_codec.encode_state
                     (Keeper_event_queue_state.with_pending Keeper_event_queue.empty state));
  P.For_testing.reset_snapshot_cache_for_testing ();
  let stale_payload_json =
    `Assoc
      [ "kind", `String "masc.keeper_wake"
      ; ( "body"
        , `Assoc
            [ "keeper_name", `String keeper_name
            ; "title", `String "Scheduled lane wake"
            ; "message", `String "Run a different scheduled occurrence."
            ; "urgency", `String "immediate"
            ] )
      ]
  in
  let stale_payload =
    match Schedule_domain.payload_of_yojson stale_payload_json with
    | Ok payload -> payload
    | Error message -> fail ("stale payload parse failed: " ^ message)
  in
  let stale_wake : Keeper_event_queue.scheduled_wake =
    { occurrence_id = "stale-schedule-occurrence"
    ; schedule_instance_id = request.schedule_instance_id
    ; schedule_id = request.schedule_id
    ; due_at = request.due_at +. 60.0
    ; payload_digest = Schedule_domain.payload_digest stale_payload
    ; title = Some "Scheduled lane wake"
    ; message = "Run a different scheduled occurrence."
    ; result_delivery = None
    }
  in
  let stale_stimulus : Keeper_event_queue.stimulus =
    { post_id = "stale-schedule-occurrence"
    ; urgency = Keeper_event_queue.Immediate
    ; arrived_at = request.due_at +. 61.0
    ; payload = Keeper_event_queue.Schedule_due stale_wake
    }
  in
  Keeper_registry_event_queue.enqueue ~base_path keeper_name stale_stimulus;
  let open Yojson.Safe.Util in
  check string "stale occurrence does not match" "NOT_FOUND"
    (schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id
     |> member "keeperQueueEvidence"
     |> member "status"
     |> to_string)
;;

let test_dashboard_keeps_unattributed_damage_out_of_exact_evidence () =
  with_workspace
  @@ fun config ->
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  check string
    "initial dispatch succeeds"
    "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  write_malformed_reaction_ledger_row
    ~base_path:config.Workspace_utils.base_path
    ~keeper_name:"schedule-keeper";
  let open Yojson.Safe.Util in
  check string
    "dashboard preserves exact occurrence evidence"
    "MATCHED_STIMULUS"
    (last_reaction (schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id)
     |> member "status"
     |> to_string)
;;

(* #36054: masc_schedule_get returned only the wake's [detail], which dispatch
   writes once. After the Keeper consumed the occurrence the tool still said
   [awaiting_ack]. The receipt keeps saying that, under its own name, and the
   reading next to it follows the reaction ledger the dashboard reads. *)
let test_schedule_get_reads_consumption_next_to_the_dispatch_receipt () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  ignore (tick_ok config ~now:201.0 |> single_occurrence_id : string);
  let ctx : Tool_schedule.context =
    { config
    ; caller = Tool_schedule.Operator_caller "dashboard-operator"
    ; stamp_keeper_wake_result_delivery = (fun ~payload -> Ok payload)
    ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Sent_to_client
    }
  in
  let open Yojson.Safe.Util in
  let last_wake () =
    let result =
      Tool_schedule.handle_get ~keeper_caller:Keeper_access.Operator_keeper_turn
        ~tool_name:"masc_schedule_get"
        ~start_time:(Tool_timing.start ())
        ctx
        (`Assoc [ "schedule_id", `String request.schedule_id ])
    in
    check bool "get succeeds" true (Tool_result.is_success result);
    Tool_result.data result |> member "last_wake"
  in
  let dashboard_reading () =
    schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id
    |> last_reaction
    |> member "status"
    |> to_string
    |> String.lowercase_ascii
  in
  let check_wake ~stage ~reading wake =
    check bool (stage ^ ": the stored detail is not returned under its storage name")
      true (wake |> member "detail" = `Null);
    check string (stage ^ ": the receipt keeps what dispatch saw") "awaiting_ack"
      (wake |> member "dispatch_receipt" |> member "occurrence_status" |> to_string);
    let consumption = wake |> member "current_consumption" in
    check string (stage ^ ": current consumption") reading
      (consumption |> member "status" |> to_string);
    check string (stage ^ ": the dashboard reads the same evidence") (dashboard_reading ())
      (consumption |> member "status" |> to_string)
  in
  check_wake ~stage:"enqueued" ~reading:"matched_stimulus" (last_wake ());
  pending_selection_exn ~base_path ~keeper_name
  |> complete_turn ~base_path ~keeper_name ~applied_at:202.0
  |> check_turn_acked "the turn consumes the occurrence";
  check_wake ~stage:"consumed" ~reading:"matched_consumed_ack" (last_wake ())
;;

(* #38205: the runner holds a heartbeat interval back while its keeper still
   carries the previous occurrence. The hold has no signal and no wake, so the
   schedule row is the only place a reader of the list can learn it, and the
   row reads it from the same runner status [/health] reports. *)
let test_dashboard_row_says_why_the_runner_holds () =
  with_workspace
  @@ fun config ->
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let runner_hold () =
    schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id
    |> Yojson.Safe.Util.member "runnerHold"
  in
  let record (result : Schedule_runner.tick_result) =
    Schedule_runner_status.record_tick_ok ~started_at:0.0 ~finished_at:0.0 result
  in
  Schedule_runner_status.reset_for_test ();
  record (tick_ok config ~now:201.0);
  check bool "a dispatched occurrence is not held" true (runner_hold () = `Null);
  record (tick_ok config ~now:261.0);
  check string "the row says the previous occurrence is still with its Keeper"
    "ScheduleHoldPreviousOccurrenceUnconsumed"
    Yojson.Safe.Util.(
      runner_hold () |> member "reason" |> member "__typename" |> to_string);
  Schedule_runner_status.reset_for_test ()
;;

let test_consumption_unavailable (source : Schedule_runner.consumption_source) () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace_utils.base_path and keeper_name = "schedule-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config in
  let first = tick_ok config ~now:201. |> single_occurrence_id in
  let pending = pending_selection_exn ~base_path ~keeper_name in
  check string "first occurrence queued" first pending.source.post_id;
  let path, wire = match source with
    | Schedule_runner.Schedule_ledger ->
      Filename.concat (Workspace.masc_dir config) Schedule_store.schedules_filename,
      "SCHEDULE_LEDGER"
    | Keeper_queue ->
      let path = match files_named base_path Keeper_event_queue_persistence.snapshot_filename with
        | [file] -> file
        | files -> failf "one queue snapshot expected, found %d" (List.length files)
      in
      path, "KEEPER_QUEUE"
  in
  let real = Server_schedule_consumers.consumer in
  (* Only the observation fails. Any dispatch after this check would find
     writable stores and could supersede the original stimulus. *)
  let defer_wake config ~now ~occurrence_id request =
    let bytes = read_file path in
    Fun.protect ~finally:(fun () -> write_file path bytes) (fun () ->
      write_file path "{damaged";
      real.defer_wake config ~now ~occurrence_id request)
  in
  let result = tick_ok ~consumer:{ real with defer_wake } config ~now:261. in
  let held_id = match result.held with
    | [ { reason = Consumption_unavailable failed; signal } ] ->
      check bool "the unread source" true (source = failed);
      Schedule_occurrence_id.to_string signal.occurrence_id
    | _ -> fail "the missing observation must hold this heartbeat"
  in
  check int "no dispatch while unknown" 0 (List.length result.dispatches);
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:Schedule_runner_status.reset_for_test @@ fun () ->
  Schedule_runner_status.record_tick_ok ~started_at:261. ~finished_at:261. result;
  let reason =
    schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id
    |> Yojson.Safe.Util.member "runnerHold" |> Yojson.Safe.Util.member "reason"
  in
  check string "the dashboard distinguishes unavailable evidence"
    "ScheduleHoldConsumptionUnavailable" (answer_type reason);
  check string "the dashboard identifies which read failed" wire
    Yojson.Safe.Util.(reason |> member "source" |> to_string);
  let current () = Option.get (Schedule_store.get_schedule config ~schedule_id:request.schedule_id) in
  check (float 0.) "keeps the original due time" 260. (current ()).due_at;
  let next = tick_ok config ~now:262. in
  (match next.held with
   | [ { reason = Previous_occurrence_unconsumed; _ } ] -> ()
   | _ -> fail "the new observation must see the previous occurrence");
  check bool "neither tick replaced the pending incarnation" true
    (pending_selection_exn ~base_path ~keeper_name = pending);
  complete_turn ~base_path ~keeper_name ~applied_at:263. pending
  |> check_turn_acked "the pending occurrence still belongs to its original turn";
  let resumed = tick_ok config ~now:264. |> single_occurrence_id in
  check string "the held occurrence itself resumes" held_id resumed;
  check (float 0.) "one interval advanced after consumption" 320. (current ()).due_at;
  let ids = Keeper_registry_event_queue.snapshot ~base_path keeper_name
    |> Keeper_event_queue.to_list
    |> List.map (fun (row : Keeper_event_queue.stimulus) -> row.post_id)
  in
  check (list string) "only the second wake remains" [resumed] ids
;;

(* A hold is not a store write, so only the runner can tell a list that is
   open about it. *)
let test_a_tick_that_holds_an_occurrence_is_announced () =
  with_workspace
  @@ fun config ->
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  ignore
    (create_keeper_wake_schedule
       ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
       config
     : Schedule_domain.schedule_request);
  let tick ~now state =
    Server_schedule_runner_loop.run_tick ~clock:(fun () -> now) config ~state
  in
  let session_id = "schedule-hold-announced" in
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    Masc.Sse.unregister session_id;
    Schedule_runner_status.reset_for_test ())
  @@ fun () ->
  let dispatched = tick ~now:201.0 Server_schedule_runner_loop.initial_state in
  Masc.Mcp_session_store.touch ~id:session_id ();
  match
    Masc.Sse.register ~may_read:(fun _ -> true) ~kind:Observer ~on_disconnect:ignore
      ~principal:(Masc_test_deps.gate_principal "schedule-reader") session_id
      ~last_event_id:(Masc.Sse.current_id ())
  with
  | Error error -> fail (Masc.Sse.registration_error_to_string error)
  | Ok (_, stream) ->
    let rec announced () =
      match Masc.Sse.take_delivery_nonblocking stream with
      | None -> false
      | Some delivery ->
        Yojson.Safe.equal delivery.Masc.Sse.payload Masc.Schedule_invalidation_event.json
        || announced ()
    in
    ignore (tick ~now:261.0 dispatched : Server_schedule_runner_loop.state);
    check bool "the runner holds the next occurrence" true
      (match (Schedule_runner_status.snapshot ()).last_success with
       | Some { held = _ :: _; _ } -> true
       | Some { held = []; _ } | None -> false);
    check bool "the tick that decided it is announced" true (announced ())
;;

(* #38411: a tick that fails does not read the held list again, so the hold a
   row carries is the one the last successful tick decided. The row says when
   that tick decided it, not when it finished, which comes after its
   dispatches. Clearing the hold on the failure instead would have turned
   "not known" into "not held". *)
let test_dashboard_hold_keeps_the_time_a_failed_tick_did_not_refresh () =
  with_workspace
  @@ fun config ->
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let hold () =
    let open Yojson.Safe.Util in
    let row = schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id in
    match member "runnerHold" row with
    | `Assoc _ as h ->
      ( h |> member "reason" |> member "__typename" |> to_string
      , h |> member "observedAtIso" |> to_string )
    | `Null -> fail "a held row was serialized as null"
    | other -> fail ("unexpected runnerHold: " ^ Yojson.Safe.to_string other)
  in
  Schedule_runner_status.reset_for_test ();
  (* The holding tick decides its holds, then spends fourteen seconds on
     dispatch before it finishes. *)
  let decided_at = 261.0 in
  let held_tick_finished_at = decided_at +. 14.0 in
  let failed_at = held_tick_finished_at +. 1.0 in
  Schedule_runner_status.record_tick_ok ~started_at:201.0 ~finished_at:201.0
    (tick_ok config ~now:201.0);
  Schedule_runner_status.record_tick_ok ~started_at:decided_at
    ~finished_at:held_tick_finished_at
    (tick_ok ~clock:(fun () -> decided_at) config ~now:decided_at);
  let before = hold () in
  check string "the hold carries the decision timestamp"
    (Masc_domain.iso8601_of_unix_seconds decided_at) (snd before);
  Schedule_runner_status.record_tick_error ~started_at:failed_at ~finished_at:failed_at
    "schedule store write failed";
  check (pair string string)
    "the failed tick leaves the hold on the row, with the time it was decided" before
    (hold ());
  Schedule_runner_status.reset_for_test ()
;;

let test_dashboard_projects_quarantined_and_unreadable_reaction_evidence () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  let stimulus_id = single_occurrence_id result in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  Keeper_reaction_ledger.record_event_queue_turn_finished
    ~base_path ~keeper_name ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed
    selection.source;
  check int "a confirmed failed turn appears before quarantine" 1
    (List.length (inbox_failures config));
  complete_turn ~base_path ~keeper_name ~applied_at:202.0 selection
  |> check_turn_acked "commit the ACK";
  (match inbox_failures config with
   | [ row ] ->
     let open Yojson.Safe.Util in
     check string "ACK does not erase a failed turn" "matched_consumed_ack"
       (row |> member "keeper_reaction_evidence" |> member "projection_status" |> to_string)
   | _ -> fail "expected the acknowledged failed turn");
  Dated_jsonl.append
    (Dated_jsonl.open_store (Masc.Keeper_reaction_ledger.location ~base_path ~keeper_name))
    (`Assoc
        [ "schema", `String Masc.Keeper_reaction_ledger.schema
        ; "record_kind", `String "reaction"
        ; "event_id", `String (stimulus_id ^ ":reaction:turn_started")
        ; "keeper_name", `String keeper_name
        ; "recorded_at_unix", `Float 202.0
        ; "stimulus_id", `String stimulus_id
        ; ( "reaction"
          , `Assoc
              [ "kind", `String "unknown_custom"
              ; "source", `String "keeper_event_queue"
              ] )
        ]);
  let evidence () =
    last_reaction (schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id)
  in
  let open Yojson.Safe.Util in
  check int "quarantined evidence does not establish a failed turn" 0
    (List.length (inbox_failures config));
  let quarantined = evidence () in
  check string
    "matching semantic-invalid row is quarantined"
    "QUARANTINED"
    (quarantined |> member "status" |> to_string);
  check string
    "dashboard typed quarantine reason"
    "unknown_reaction_kind"
    (quarantined |> member "reason" |> to_string);
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  rm_rf ledger_dir;
  write_empty_file ledger_dir;
  check int "a read error does not establish a failed turn" 0
    (List.length (inbox_failures config));
  let unreadable = evidence () in
  check string
    "storage failure is not projected as empty evidence"
    "READ_ERROR"
    (unreadable |> member "status" |> to_string);
  check bool
    "storage failure reason is explicit"
    true
    (unreadable |> member "reason" |> to_string |> String.length > 0)
;;

let test_inbox_failure_selection () =
  with_workspace @@ fun config ->
  let ids =
    List.init 23 (fun index ->
      let schedule_id = Printf.sprintf "undelivered-%02d" index in
      ignore (create_named_keeper_wake_schedule config ~schedule_id ~keeper_name:"absent"
              : Schedule_domain.schedule_request);
      schedule_id)
  in
  let withdrawn = create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config in
  ignore (tick_ok config ~now:201.0);
  check int "the live recurring failure is initially included" (1 + List.length ids)
    (List.length (inbox_failures config));
  (match Schedule_service.cancel config ~authority:Schedule_store.Operator_authority
           ~schedule_id:withdrawn.schedule_id ~cancelled_by:(human "operator") ~reason:"withdraw"
           ~withdraw_queued_wakes:(fun _ _ -> Ok ()) with
   | Ok _ -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error));
  let open Yojson.Safe.Util in
  let rows = inbox_failures config in
  check (list string) "all current failures in fleet order, excluding withdrawn schedules"
    ids (List.map (fun row -> member "schedule_id" row |> to_string) rows);
  let id = List.hd ids in
  let exact = schedule_detail config ~schedule_id:id in
  check string "same attempt as the history link"
    (member "request" exact |> member "lastWake" |> member "attemptId" |> to_string)
    (List.hd rows |> member "last_wake" |> member "attempt_id" |> to_string)
;;

let test_inbox_failure_settlements () =
  with_workspace @@ fun config ->
  let store = function Ok x -> x | Error e -> fail (Schedule_store.store_error_to_string e) in
  let candidate = create_keeper_wake_schedule config in
  ignore (store (Schedule_store.refresh_due config ~now:201.0
                   ~retention_days:Schedule_store.terminal_schedule_retention_days));
  ignore (store (Schedule_store.start_due_candidate config ~now:202.0 ~candidate));
  let state, _ = store (Schedule_store.recover_running_on_startup config ~now:203.0) in
  let open Yojson.Safe.Util in
  (match inbox_failures config with
   | [ row ] ->
     check string "a recovered attempt retains the interruption"
       "process_interrupted" (row |> member "last_wake" |> member "settlement_kind" |> to_string)
   | _ -> fail "expected a failed wake after interrupted dispatch");
  (* On historical input exercise settlement precedence independently of
     the schedule cancellation filter. Keep the same wake and instance. *)
  let wake = List.hd state.wakes in
  let path = Filename.concat (Workspace.masc_dir config) "schedules.json" in
  let fields = Yojson.Safe.from_string (read_file path) |> to_assoc in
  List.iter (fun kind ->
      let updated = { wake with settlement_kind = Some kind } in
      let json = `Assoc (("wakes", `List [Schedule_domain.wake_record_to_yojson updated])
                         :: List.remove_assoc "wakes" fields) in
      write_file path (Yojson.Safe.to_string json);
      let restored = List.hd (Schedule_store.read_state config).wakes in
      check bool "a failed wake with that settlement was restored" true
        (restored.status = Wake_failed && restored.settlement_kind = Some kind);
      check int "withdrawal and orphan cleanup are excluded" 0 (List.length (inbox_failures config)))
    [ Schedule_domain.Cancelled_schedule; Schedule_domain.Orphaned_attempt ]
;;

let test_inbox_schedule_store_error () =
  with_workspace @@ fun config ->
  write_file (Filename.concat (Workspace.masc_dir config) "schedules.json") "{invalid";
  let response = failures_for_an_operator config in
  let open Yojson.Safe.Util in
  check string "unreadable store is unknown" "unknown" (member "status" response |> to_string);
  check bool "no successful empty selection" false (member "schedule_store_known" response |> to_bool);
  check bool "read failure has a reason" true
    (String.length (member "schedule_store_read_error" response |> to_string) > 0)
;;

let test_dashboard_schedule_pages_bind_the_selector () =
  with_workspace @@ fun config ->
  let expected =
    List.init 25 (fun index ->
      let schedule_id = Printf.sprintf "page-schedule-%02d" index in
      let keeper_name = if index < 22 then "alpha" else "beta" in
      ignore (create_named_keeper_wake_schedule config ~schedule_id ~keeper_name
              : Schedule_domain.schedule_request);
      schedule_id)
  in
  let open Yojson.Safe.Util in
  let first = schedule_page config in
  let rows page =
    page |> member "requests" |> to_list
    |> List.map (fun row -> row |> member "scheduleId" |> to_string)
  in
  let cursor = first |> member "nextCursor" |> to_string in
  let second =
    schedule_page
      ~cursor config
  in
  check string "second page echoes its cursor" cursor
    (second |> member "pageCursor" |> to_string);
  check bool "last page has no successor" true (second |> member "nextCursor" = `Null);
  check (list string) "both pages cover each unchanged schedule exactly once"
    (List.sort String.compare expected)
    (List.sort String.compare (rows first @ rows second));
  check int "target page reads only its Keeper" 22
    (schedule_page
       ~payload_target:"keeper:alpha" config
     |> member "requestCount" |> to_int);
  let wrong_target =
    schedule_page
      ~payload_target:"keeper:alpha" ~cursor config
  in
  check string "fleet cursor is refused on a Keeper page" invalid_cursor
    (wrong_target |> answer_type);
  let extra =
    List.init 179 (fun index ->
      let schedule_id = Printf.sprintf "target-extra-%03d" index in
      ignore (create_named_keeper_wake_schedule config ~schedule_id ~keeper_name:"alpha"
              : Schedule_domain.schedule_request);
      schedule_id)
  in
  let alpha_expected =
    List.filteri (fun index _ -> index < 22) expected @ extra |> List.sort String.compare
  in
  let alpha_first =
    schedule_page
      ~payload_target:"keeper:alpha" config
  in
  check int "a Keeper page is capped at 200" 200 (List.length (rows alpha_first));
  let alpha_cursor = alpha_first |> member "nextCursor" |> to_string in
  let alpha_second =
    schedule_page
      ~payload_target:"keeper:alpha" ~cursor:alpha_cursor config
  in
  check (list string) "201 target rows traverse the boundary exactly once"
    alpha_expected (List.sort String.compare (rows alpha_first @ rows alpha_second));
  let wrong_keeper =
    schedule_page
      ~payload_target:"keeper:beta" ~cursor:alpha_cursor config
  in
  check string "a cursor cannot cross Keeper targets" invalid_cursor
    (wrong_keeper |> answer_type);
  let active_first =
    schedule_page
      ~active_only:true config
  in
  check int "an active-only page is capped at 200" 200 (List.length (rows active_first));
  let active_cursor = active_first |> member "nextCursor" |> to_string in
  let active_second =
    schedule_page
      ~active_only:true ~cursor:active_cursor config
  in
  check (list string) "204 active rows traverse the boundary exactly once"
    (List.sort String.compare (expected @ extra))
    (List.sort String.compare (rows active_first @ rows active_second));
  check string "an active-only cursor does not continue the fleet list" invalid_cursor
    (schedule_page
       ~cursor:active_cursor config
     |> answer_type);
  check string "and a fleet cursor does not continue the active-only list" invalid_cursor
    (schedule_page
       ~active_only:true ~cursor config
     |> answer_type);
  (* Every schedule here is still going to run, so alpha's active-only list is
     alpha's list: the same 201 rows under another selector pair. *)
  let both_first =
    schedule_page
      ~payload_target:"keeper:alpha" ~active_only:true config
  in
  let both_cursor = both_first |> member "nextCursor" |> to_string in
  let both_second =
    schedule_page
      ~payload_target:"keeper:alpha" ~active_only:true ~cursor:both_cursor config
  in
  check (list string) "a cursor of both selectors continues the list of both"
    alpha_expected (List.sort String.compare (rows both_first @ rows both_second));
  check string "and not the Keeper list without the active-only selector" invalid_cursor
    (schedule_page
       ~payload_target:"keeper:alpha" ~cursor:both_cursor config
     |> answer_type);
  check string "nor the active-only list without the Keeper" invalid_cursor
    (schedule_page
       ~active_only:true ~cursor:both_cursor config
     |> answer_type);
  check string "a Keeper cursor does not continue that Keeper's active-only list"
    invalid_cursor
    (schedule_page
       ~payload_target:"keeper:alpha" ~active_only:true ~cursor:alpha_cursor config
     |> answer_type);
  (* The cursor is URL-safe base64 of a JSON object. Version 1 carried no
     selector for the active-only list; a cursor written by hand at this
     version is read, so the two refusals below are for the version. *)
  let answer_to_cursor fields =
    let cursor =
      Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
        (Yojson.Safe.to_string (`Assoc fields))
    in
    schedule_page ~cursor config
    |> answer_type
  in
  let page_key =
    [ "active", `Bool true; "due_at", `Float 200.0; "schedule_id", `String "page-schedule-00" ]
  in
  check string "a fleet cursor at this version is read" "ScheduledAutomationPage"
    (answer_to_cursor
       ([ "version", `Int 2; "target", `Null; "active_only", `Bool false ] @ page_key));
  check string "the same cursor at version 1 is refused" invalid_cursor
    (answer_to_cursor
       ([ "version", `Int 1; "target", `Null; "active_only", `Bool false ] @ page_key));
  check string "and so is a version 1 cursor as it was issued, with no active-only field"
    invalid_cursor
    (answer_to_cursor ([ "version", `Int 1; "target", `Null ] @ page_key));
  let tail_id = match rows alpha_second with
    | [id] -> id
    | _ -> fail "expected one row after the Keeper's first page" in
  (match Schedule_service.update config ~authority:Schedule_store.Operator_authority
           ~now:100.0 ~runner_tick_sec ~schedule_id:tail_id
           ~requested_at:100.0 ~requested_by:(human "operator")
           ~scheduled_by:(automated "scheduler-agent") ~due_at:150.0
           ~payload:(keeper_wake_payload_for "alpha")
           ~source:Schedule_domain.Operator_request () with
   | Ok _ -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error));
  let moved =
    schedule_page
      ~payload_target:"keeper:alpha" ~cursor:alpha_cursor config
  in
  check (list string) "moving the tail before the cursor may leave an empty page" [] (rows moved);
  check bool "an empty page has no next cursor" true (moved |> member "nextCursor" = `Null);
  let invalid =
    schedule_page
      ~cursor:"not-a-page" config
  in
  check string "malformed cursor is not an empty page" invalid_cursor
    (invalid |> answer_type)
;;

(* The fleet page holds the 20 soonest schedules. Once polling schedules took
   those rows, the Dashboard calendar drew a week without the schedules due
   after them (#52961). The active-only page holds every schedule that is still
   going to run, and it narrows the counts with the rows. *)
let test_dashboard_schedule_page_can_hold_only_active_schedules () =
  with_workspace @@ fun config ->
  let active =
    List.init 25 (fun index ->
      let schedule_id = Printf.sprintf "active-schedule-%02d" index in
      ignore (create_named_keeper_wake_schedule config ~schedule_id ~keeper_name:"alpha"
              : Schedule_domain.schedule_request);
      schedule_id)
  in
  let ended = "ended-schedule" in
  ignore (create_named_keeper_wake_schedule config ~schedule_id:ended ~keeper_name:"alpha"
          : Schedule_domain.schedule_request);
  (match
     Schedule_service.cancel config ~authority:Schedule_store.Operator_authority
       ~schedule_id:ended ~cancelled_by:(human "operator") ~reason:"active-only fixture"
       ~withdraw_queued_wakes:(fun _ _ -> Ok ())
   with
   | Ok _ -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error));
  let open Yojson.Safe.Util in
  let rows page =
    page |> member "requests" |> to_list
    |> List.map (fun row -> row |> member "scheduleId" |> to_string)
  in
  let fleet = schedule_page config in
  check int "the fleet page is cut at its cap" 20 (List.length (rows fleet));
  check int "and counts the ended schedule" 26 (fleet |> member "requestCount" |> to_int);
  check bool "and says it is no active-only page" false
    (fleet |> member "activeOnlySelector" |> to_bool);
  let active_page =
    schedule_page
      ~active_only:true config
  in
  check (list string) "the active-only page holds every active schedule"
    (List.sort String.compare active) (List.sort String.compare (rows active_page));
  check bool "and says what it is narrowed to" true
    (active_page |> member "activeOnlySelector" |> to_bool);
  check int "its counts are the selection's" 25
    (active_page |> member "requestCount" |> to_int);
  check bool "nothing is left out" false (active_page |> member "truncated" |> to_bool);
  check bool "so there is no next page" true (active_page |> member "nextCursor" = `Null);
  (* Every schedule here is alpha's, the ended one included. *)
  let count ?active_only target =
    schedule_page
      ~payload_target:target ?active_only config
    |> member "requestCount" |> to_int
  in
  check int "a Keeper page counts that Keeper's ended schedule" 26 (count "keeper:alpha");
  check int "the two selectors combine: its active-only page leaves the ended one out" 25
    (count ~active_only:true "keeper:alpha");
  check int "and the Keeper still narrows an active-only page" 0
    (count ~active_only:true "keeper:beta")
;;

let suites =
  [ ( "dashboard and inbox"
    , [ test_case "dashboard resolver refreshes target observed before transfer" `Quick
            test_dashboard_resolver_refreshes_target_observed_before_transfer
      ; test_case "dashboard observes committed completion before projection" `Quick
            (test_dashboard_drain_committed_before_projection Completed)
      ; test_case "dashboard observes committed cancellation before projection" `Quick
            (test_dashboard_drain_committed_before_projection Cancelled)
      ; test_case "dashboard observes committed transfer before projection" `Quick
            (test_dashboard_drain_committed_before_projection Transferred)
      ; test_case "keeper wake queue evidence rejects stale occurrence" `Quick
            test_keeper_wake_queue_evidence_rejects_stale_occurrence
      ; test_case "dashboard keeps unattributed damage out of exact evidence" `Quick
            test_dashboard_keeps_unattributed_damage_out_of_exact_evidence
      ; test_case "schedule get reads consumption next to the dispatch receipt" `Quick
            test_schedule_get_reads_consumption_next_to_the_dispatch_receipt
      ; test_case "dashboard row says why the runner holds an occurrence" `Quick
            test_dashboard_row_says_why_the_runner_holds
      ; test_case "an unread queue holds a heartbeat until consumption" `Quick
          (test_consumption_unavailable Keeper_queue)
      ; test_case "a recovery mirror cannot authorize superseding a wake" `Quick
          (test_consumption_unavailable Schedule_ledger)
      ; test_case "a tick that holds an occurrence is announced" `Quick
            test_a_tick_that_holds_an_occurrence_is_announced
      ; test_case "dashboard hold keeps the time a failed tick did not refresh"
            `Quick
            test_dashboard_hold_keeps_the_time_a_failed_tick_did_not_refresh
      ; test_case "inbox respects interruption, withdrawal and orphan settlements" `Quick
            test_inbox_failure_settlements
      ; test_case "inbox keeps current failures beyond the fleet page" `Quick
            test_inbox_failure_selection
      ; test_case "inbox distinguishes schedule store failure from no failures" `Quick
            test_inbox_schedule_store_error
      ; test_case "dashboard schedule pages bind the selector" `Quick
            test_dashboard_schedule_pages_bind_the_selector
      ; test_case "dashboard schedule page can hold only active schedules" `Quick
            test_dashboard_schedule_page_can_hold_only_active_schedules
      ; test_case "dashboard projects quarantined and unreadable reaction evidence"
            `Quick
            test_dashboard_projects_quarantined_and_unreadable_reaction_evidence
      ] )
  ]
