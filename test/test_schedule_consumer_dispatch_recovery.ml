open Alcotest
open Masc
open Test_schedule_consumer_dispatch_fixture

(* Withdraw one queued source through the production exact-selection ACK. *)
let ack_queued_post_id ~base_path ~keeper_name ~post_id =
  match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok selections ->
    (match
       List.filter
         (fun (selection : Keeper_event_queue_state.pending_selection) ->
            String.equal selection.source.post_id post_id)
         selections
     with
     | [ selection ] ->
       Keeper_event_queue_persistence.ack_pending_result
         ~after_commit:(Keeper_event_queue_cells.publish ~base_path keeper_name)
         ~base_path ~keeper_name ~selection ()
     | [] -> Error ("no queued source " ^ post_id)
     | _ :: _ :: _ -> Error ("queued source repeated " ^ post_id))
;;

let rec jsonl_rows_under path =
  if Sys.is_directory path
  then
    Sys.readdir path
    |> Array.to_list
    |> List.concat_map (fun entry -> jsonl_rows_under (Filename.concat path entry))
  else if Filename.check_suffix path ".jsonl"
  then
    read_file path
    |> String.split_on_char '\n'
    |> List.filter_map (fun line ->
      let line = String.trim line in
      if String.equal line "" then None else Some (Yojson.Safe.from_string line))
  else []
;;

let test_dashboard_cancels_before_next_cached_occurrence () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let entered, notify = Eio.Promise.create () in
  let context, bind = Eio.Promise.create () in
  let release = Semaphore.Binary.make false in
  let stopped = Atomic.make false in
  let read_state ~base_path:_ _owner =
    if Eio_guard.is_eio_fiber () then fail "blocking owner read ran on the scheduler";
    Eio.Promise.resolve notify ();
    Semaphore.Binary.acquire release;
    Ok Keeper_event_queue_state.empty
  in
  Eio.Switch.run @@ fun sw ->
  let job = Eio.Fiber.fork_promise ~sw (fun () ->
    Eio.Cancel.sub (fun cc ->
      Eio.Promise.resolve bind cc;
      Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__ (fun ~check ->
        match Schedule_wake_evidence.resolve_with
                ~check ~read_state ~base_path [ "owner", "first"; "owner", "second" ] with
        | exception (Eio.Cancel.Cancelled _ as exn) -> Atomic.set stopped true; raise exn
        | _ -> fail "the second occurrence was read after cancellation")))
  in
  let cc = Eio.Promise.await context in
  Eio.Fiber.first
    (fun () -> Eio.Promise.await entered)
    (fun () -> match Eio.Promise.await job with
       | Error error -> raise error
       | Ok _ -> fail "resolution returned before reading the first owner");
  Fun.protect ~finally:(fun () -> Semaphore.Binary.release release)
    (fun () -> Eio.Cancel.cancel cc Exit);
  (match Eio.Promise.await job with
   | Error (Eio.Cancel.Cancelled Exit) -> ()
   | Error error -> raise error
   | Ok _ -> fail "cancelled worker returned a partial observation");
  check bool "the caller waited for the resolver to stop" true (Atomic.get stopped)
;;

let test_keeper_wake_reconfirms_unpublished_pending ~workspace_directory () =
  with_workspace @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let entry = register_keeper config keeper_name in
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
      let live () = Atomic.get entry.Keeper_registry_types.event_queue |> Keeper_event_queue.to_list in
      ignore (create_keeper_wake_schedule config : Schedule_domain.schedule_request);
      let attempted = ref false in
      let owner = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      let target =
        if workspace_directory then Filename.dirname (Filename.dirname owner) else owner in
      let sync path =
        if String.equal path target then (
          attempted := true;
          Error "fixture: directory not synchronized")
        else Fs_compat.sync_file_and_parent_strict path in
      let dispatch _ ~now (signal : Schedule_runner.wake_signal)
            (request : Schedule_domain.schedule_request) ~commit_acceptance:_ =
        let occurrence_id = Schedule_occurrence_id.to_string signal.occurrence_id in
        let source = match Keeper_schedule_input.for_occurrence
              ~request ~occurrence_id ~due_at:request.due_at ~arrived_at:now with
          | Ok (_, source) -> source
          | Error detail -> fail detail in
        match Keeper_event_queue_persistence.For_testing.checkpoint_with_sync
                ~sync ~base_path ~keeper_name (`Strict source) with
        | Ok () -> fail "initial dispatch did not fail at the directory boundary"
        | Error detail -> Error (Schedule_runner.Retryable_dispatch_failure detail)
      in
      let consumer = { Server_schedule_consumers.consumer with Schedule_runner.dispatch } in
      let first = tick_ok ~consumer config ~now:201. in
      let id = single_occurrence_id first in
      check bool "rename was visible at a failed directory sync" true !attempted;
      check bool "the first dispatch was not accepted" true
        ((List.hd first.dispatches).status = Schedule_runner.Dispatch_failed);
      let exact = pending_selection_exn ~base_path ~keeper_name in
      check string "renamed occurrence on disk" id exact.source.post_id;
      check int "no early publication" 0 (List.length (live ()));
      let retry = tick_ok config ~now:202. in
      check bool "the next tick durably accepts the occurrence" true
        ((List.hd retry.dispatches).status = Schedule_runner.Dispatch_succeeded);
      check int "no new occurrence" 0 (List.length retry.emitted);
      check bool "same selection and original delivery destination" true
        (pending_selection_exn ~base_path ~keeper_name = exact);
      check bool "registered Keeper sees exactly the original occurrence" true
        (live () = [exact.source]);
      match Keeper_reaction_ledger.event_queue_reaction_evidence_result
              ~base_path ~keeper_name ~stimulus_id:id with
      | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
        check int "one repaired stimulus row" 1 evidence.matched_record_count
      | _ -> fail "expected one recorded scheduled wake")
;;

let test_keeper_wake_durable_state_failure_retries_same_occurrence () =
  with_workspace
  @@ fun config ->
  let keeper_owner_path =
    Filename.concat
      (Common.keepers_runtime_dir_of_base
         ~base_path:config.Workspace_utils.base_path)
      "schedule-keeper"
  in
  mkdir_p keeper_owner_path;
  let queue_path = Filename.concat keeper_owner_path "event-queue-v19.json" in
  mkdir_p queue_path;
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  let occurrence_id = single_occurrence_id result in
  (match List.hd result.dispatches with
   | { status = Schedule_runner.Dispatch_failed; error = Some message; _ } ->
     check bool "storage failure is explicit" true
       (String_util.contains_substring
          message
          "scheduled keeper wake durable state read failed")
   | _ -> fail "durable state read failure must not report dispatch success");
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing"
   | Some stored ->
     check string "schedule remains retryable" "due"
       (Schedule_domain.schedule_status_to_string stored.status));
  Unix.rmdir queue_path;
  check int "failed commit leaves no queued wake after storage repair" 0
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot
          ~base_path:config.Workspace_utils.base_path
          "schedule-keeper"));
  let retried = tick_ok config ~now:202.0 in
  check int "signal log is not duplicated" 0 (List.length retried.emitted);
  (match List.hd retried.dispatches with
   | { status = Schedule_runner.Dispatch_succeeded; _ } -> ()
   | _ -> fail "next sequential tick did not retry the durable enqueue");
  let queued =
    Keeper_registry_event_queue.snapshot
      ~base_path:config.Workspace_utils.base_path
      "schedule-keeper"
    |> Keeper_event_queue.to_list
  in
  check (list string) "retry preserves occurrence id" [ occurrence_id ]
    (List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.post_id) queued)
;;

(* #38527: projected dispositions no longer remember a consumed occurrence,
   so a retried dispatch must not run it twice. The enqueue committed, the
   keeper consumed and ACKed the occurrence, the ACK projection dropped its
   receipt, and a later receipt displaced it from last_transition -- the
   index answers Absent, and the reaction ledger the ACK projection wrote
   must answer "already delivered" so the retry accepts without enqueueing. *)
let test_consumed_occurrence_retry_does_not_enqueue_again () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let keeper_dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "keepers")
      keeper_name
  in
  mkdir_p keeper_dir;
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p (Filename.dirname ledger_dir);
  write_empty_file ledger_dir;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let failed = tick_ok config ~now:201.0 in
  let occurrence_id = single_occurrence_id failed in
  check string "ledger damage makes the first dispatch retryable" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd failed.dispatches).status);
  Sys.remove ledger_dir;
  mkdir_p ledger_dir;
  let ack_of_selection selection label =
    complete_turn ~base_path ~keeper_name ~applied_at:201.5 selection
    |> check_turn_acked label
  in
  ack_of_selection (pending_selection_exn ~base_path ~keeper_name) "consumed-ack";
  let displacing : Keeper_event_queue.stimulus =
    { post_id = "displacing-source"
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = 202.0
    ; payload = Keeper_event_queue.Bootstrap
    }
  in
  Keeper_event_queue_persistence.persist
    ~base_path
    ~keeper_name
    (Keeper_event_queue.enqueue Keeper_event_queue.empty displacing);
  ack_of_selection
    (pending_selection_exn ~base_path ~keeper_name)
    "displacing-ack";
  let receipt_path =
    Keeper_reaction_ledger.For_testing.schedule_occurrence_receipt_path
      ~base_path ~keeper_name ~occurrence_id
  in
  (match
     Keeper_reaction_ledger.schedule_occurrence_receipt_result
       ~base_path ~keeper_name ~occurrence_id
   with
   | Ok (Some receipt) ->
     check string "the retired receipt names the consumed occurrence"
       occurrence_id receipt.post_id
   | Ok None -> fail "the retired occurrence has no exact-id receipt"
   | Error detail -> fail detail);
  let retried = tick_ok config ~now:203.0 in
  (match List.hd retried.dispatches with
   | { status = Schedule_runner.Dispatch_succeeded; _ } -> ()
   | dispatch ->
     failf "the retry after consumption must accept, got %s"
       (Schedule_runner.dispatch_status_to_string dispatch.status));
  check int "a consumed occurrence is not enqueued again" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  (match
     Keeper_reaction_ledger.event_queue_delivery_seen_for_source_result
       ~base_path
       ~keeper_name
       ~post_id:occurrence_id
       ~stimulus_kind:Keeper_reaction_ledger.Schedule_due
   with
   | Ok true -> ()
   | Ok false -> fail "the ledger must answer delivered for the consumed occurrence"
   | Error error ->
     fail
       (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
          error));
  (* A new occurrence must not rescan the ledger. The exact-id receipt still
     answers after the ledger path becomes unreadable; a damaged receipt then
     fails closed rather than reporting an unconsumed occurrence. *)
  Sys.rename ledger_dir (ledger_dir ^ "-held");
  write_empty_file ledger_dir;
  (match
     Schedule_wake_evidence.resolve
       ~base_path ~keeper_name ~stimulus_id:occurrence_id
   with
   | Ok (Schedule_wake_evidence.Terminal_completed_at _) -> ()
   | Ok _ -> fail "the exact-id receipt did not preserve the completed turn"
   | Error detail -> fail detail);
  write_file receipt_path "{";
  (match
     Schedule_wake_evidence.resolve
       ~base_path ~keeper_name ~stimulus_id:occurrence_id
   with
   | Error _ -> ()
   | Ok _ -> fail "a malformed exact-id receipt must not become absence");
  ignore request
;;

let test_cancelled_occurrence_recovery_does_not_enqueue_again () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let entry = register_keeper config keeper_name in
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
      let request = create_keeper_wake_schedule config in
      let signal =
        match Schedule_runner.tick ~pending_settlements:[] config ~now:201.0
          ~retention_days:Schedule_store.terminal_schedule_retention_days with
        | Ok { emitted = [ signal ]; _ } -> signal
        | Ok _ -> fail "expected one durable schedule signal"
        | Error err -> fail (Schedule_runner.tick_failure_to_string err)
      in
      let running =
        match
          Schedule_store.start_due_candidate
            config
            ~now:201.5
            ~candidate:request
        with
        | Ok started -> started.request
        | Error err -> fail (Schedule_store.store_error_to_string err)
      in
      Keeper_wake_flag.set entry.fiber_wakeup false;
      (match
         Server_schedule_consumers.consumer.dispatch
           config
           ~now:202.0
           signal
           running
           ~commit_acceptance:(fun _detail ->
             Error
               (Schedule_runner.Retryable_dispatch_failure
                  "simulate crash before schedule acceptance"))
       with
       | Ok _ -> ()
       | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
       | Error (Schedule_runner.Occurrence_dispatch_rejection detail)
       | Error (Schedule_runner.Terminal_dispatch_rejection detail) ->
         fail ("initial schedule occurrence dispatch was terminal: " ^ detail));
      check bool "initial cancelled dispatch wakes lane" true
        (Keeper_wake_flag.get entry.fiber_wakeup);
      let pending_state =
        Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
        |> function
        | Ok state -> state
        | Error detail -> fail detail
      in
      let selection =
        select_ready
          ~now:(Unix.gettimeofday ())
          ~ready:(fun _ -> true)
          pending_state
        |> function
        | Some selection -> selection
        | None -> fail "schedule cancellation source was not selectable"
      in
      let cancellation : Keeper_event_queue_state.accepted_cancellation =
        { source = selection.source
        ; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "cancel-schedule-occurrence"
        ; reason = "operator cancelled retained schedule work"
        }
      in
      (match
         Keeper_registry_event_queue.cancel_pending_accepted_result
           ~base_path
           keeper_name
          ~applied_at:203.0
          ~cancellation
       with
       | Ok (Keeper_registry_event_queue.Transition_applied _) -> ()
       | Ok (Keeper_registry_event_queue.Transition_already_applied _) ->
         fail "first schedule cancellation was already recorded"
       | Ok (Keeper_registry_event_queue.Transition_committed_followup_failed _) ->
         fail "schedule cancellation follow-up failed"
       | Error detail -> fail detail);
      let transition_wal_path =
        Filename.concat
          (Filename.concat
             (Common.keepers_runtime_dir_of_base ~base_path)
             keeper_name)
          Keeper_event_queue_schema.transition_wal_filename
      in
      check bool "cancellation WAL survives until projection" true
        (Sys.file_exists transition_wal_path
         && String.trim (read_file transition_wal_path) <> "");
      (* #26074: projection is driven only by the janitor, so ordinary queue
         traffic races it. An enqueue between the transition and the projection
         bumps the snapshot revision; if the transition WAL is still on disk at
         that point, every later load replays a row whose [source_incarnation] no
         longer matches and the owner latches into "reset required" with no
         runtime exit - the projector itself cannot recover because it begins
         with [load_state_unlocked]. Drive that exact interleaving here. *)
      let interleaved_stimulus : Keeper_event_queue.stimulus =
        { post_id = "interleaved-enqueue-during-transition"
        ; urgency = cancellation.source.urgency
        ; payload = Bootstrap
        ; arrived_at = 203.5
        }
      in
      Keeper_registry_event_queue.enqueue ~base_path keeper_name interleaved_stimulus;
      (match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
       | Ok state ->
         check bool "the interleaved stimulus committed before projection" true
           (List.exists (fun (s : Keeper_event_queue_state.pending_selection) ->
             s.source = interleaved_stimulus) (Keeper_event_queue_state.pending_selections state))
       | Error detail ->
         failf "enqueue after transition made the event queue unloadable: %s" detail);
      (* Withdraw the interleaved stimulus so the assertions below still measure
         what the cancelled retry produced rather than what this probe added. *)
      (match
         ack_queued_post_id ~base_path ~keeper_name
           ~post_id:interleaved_stimulus.post_id
       with
       | Ok () -> ()
       | Error message -> fail ("interleaved stimulus drop failed: " ^ message));
      (match
         Keeper_event_queue_recovery.project_owner_result ~base_path ~keeper_name
       with
       | Ok
           ( Keeper_event_queue_recovery.No_pending_transition
           | Keeper_event_queue_recovery.Transition_converged ) ->
         ()
       | Ok Keeper_event_queue_recovery.Claim_busy ->
         fail "scheduled cancellation projection was deferred by a busy owner claim"
       | Error error ->
         fail (Keeper_event_queue_recovery.projection_error_to_string error));
      check string "projected cancellation retires WAL" ""
        (read_file transition_wal_path);
      (match Schedule_store.recover_running_on_startup config ~now:204.0 with
       | Ok (_, 1) -> ()
       | Ok (_, recovered) -> failf "expected one recovered schedule, got %d" recovered
       | Error err -> fail (Schedule_store.store_error_to_string err));
      Keeper_wake_flag.set entry.fiber_wakeup false;
      let retried = tick_ok config ~now:205.0 in
      (match List.hd retried.dispatches with
       | { status = Schedule_runner.Dispatch_succeeded
         ; detail = Some detail
         ; _
         } ->
         check string "retry observes terminal cancellation" "already_cancelled"
           Yojson.Safe.Util.(detail |> member "occurrence_status" |> to_string);
         check string "terminal cancellation needs no activation" "not_required"
           Yojson.Safe.Util.(detail |> member "activation_status" |> to_string)
       | _ -> fail "cancelled retry terminal receipt missing");
      check int "cancelled retry enqueues no second occurrence" 0
        (Keeper_registry_event_queue.snapshot ~base_path keeper_name
         |> Keeper_event_queue.length);
      (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
       | Some stored ->
         check string "cancelled wake was already delivered" "succeeded"
           (Schedule_domain.schedule_status_to_string stored.status)
       | None -> fail "cancelled schedule missing");
      (match
         find_wake
           (Schedule_store.read_state config)
           ~schedule_instance_id:request.schedule_instance_id
           ~schedule_id:request.schedule_id
           ~due_at:request.due_at
           ~payload_digest:(Schedule_domain.payload_digest request.payload)
       with
       | Some wake ->
         check string "cancelled occurrence wake receipt succeeded" "succeeded"
           (Schedule_domain.wake_status_to_string wake.status)
       | None -> fail "cancelled occurrence wake missing");
      let stimulus_id =
        Schedule_occurrence_id.to_string signal.occurrence_id
      in
      match
        Keeper_reaction_ledger.event_queue_reaction_evidence_result
          ~base_path
          ~keeper_name
          ~stimulus_id
      with
      | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
        check bool "reaction ledger preserves terminal cancellation" true
          evidence.event_queue_cancelled_seen
      | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
        fail "cancelled occurrence evidence was quarantined"
      | Error error ->
        fail
          (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
             error))
;;

let test_terminal_retry_repairs_missing_stimulus_ledger () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let keeper_dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "keepers")
      keeper_name
  in
  mkdir_p keeper_dir;
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p (Filename.dirname ledger_dir);
  write_empty_file ledger_dir;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  ignore (create_keeper_wake_schedule config : Schedule_domain.schedule_request);
  let first = tick_ok config ~now:201.0 in
  let stimulus_id = single_occurrence_id first in
  check string "first dispatch is retryable failure" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd first.dispatches).status);
  rm_rf ledger_dir;
  mkdir_p ledger_dir;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let original_stimulus = selection.source in
  (match
     Keeper_registry_event_queue.terminalize_pending_turn_completed_result
       ~base_path
       keeper_name
       ~applied_at:201.5
       ~selection
   with
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          ( Keeper_registry_event_queue.Acked _
          | Keeper_registry_event_queue.Already_acked _ )) -> ()
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Ack_committed_followup_failed
             { detail; _ })) ->
     fail detail
   | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
     fail "turn terminal unexpectedly found its selection withdrawn"
   | Error detail -> fail detail);
  let later_stimulus =
    match original_stimulus.payload with
    | Keeper_event_queue.Schedule_due wake ->
      { original_stimulus with
        post_id = "later-projected-schedule-occurrence"
      ; arrived_at = 201.75
      ; payload =
          Keeper_event_queue.Schedule_due
            { wake with occurrence_id = "later-projected-schedule-occurrence" }
      }
    | _ -> fail "expected the original schedule stimulus"
  in
  Keeper_registry_event_queue.enqueue ~base_path keeper_name later_stimulus;
  let later_selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_registry_event_queue.terminalize_pending_turn_completed_result
       ~base_path
       keeper_name
       ~applied_at:201.8
       ~selection:later_selection
   with
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          ( Keeper_registry_event_queue.Acked _
          | Keeper_registry_event_queue.Already_acked _ )) -> ()
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Ack_committed_followup_failed
             { detail; _ })) ->
     fail detail
   | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
     fail "turn terminal unexpectedly found its selection withdrawn"
   | Error detail -> fail detail);
  (* The older terminal left the queue list, but its exact-id compact witness
     still answers without scanning every row of the reaction ledger. *)
  (match
     Keeper_reaction_ledger.schedule_occurrence_receipt_result
       ~base_path ~keeper_name ~occurrence_id:stimulus_id
   with
   | Ok (Some { kind = Keeper_event_queue_state.Projected_turn_completed; _ }) -> ()
   | Ok (Some _) | Ok None -> fail "older terminal did not leave an exact-id witness"
   | Error detail -> fail detail);
  let conflicting_wake, conflicting_stimulus =
    match original_stimulus.payload with
    | Keeper_event_queue.Schedule_due wake ->
      let changed = { wake with message = "changed message for the same occurrence" } in
      ( changed
      , { original_stimulus with
          arrived_at = 201.9
        ; payload = Keeper_event_queue.Schedule_due changed
        } )
    | _ -> fail "expected the original schedule stimulus"
  in
  (match
     Server_schedule_consumers.accept_keeper_wake_occurrence
       ~base_path
       ~keeper_name
       ~expected_owner:keeper_name
       ~stimulus_id
       ~now:201.9
       ~wake:conflicting_wake
       conflicting_stimulus
   with
   | Error (Schedule_runner.Retryable_dispatch_failure detail) ->
     check bool "changed compact source is rejected explicitly" true
       (String_util.contains_substring detail "compact source conflicts")
   | Error (Schedule_runner.Occurrence_dispatch_rejection detail)
   | Error (Schedule_runner.Terminal_dispatch_rejection detail) ->
     fail ("changed compact source became terminal: " ^ detail)
   | Ok _ -> fail "changed compact source reused the durable occurrence");
  (* Terminal reconciliation does not consult the Keeper store: the retry
     repairs evidence and commits acceptance with the owner's metadata
     gone. *)
  (match Keeper_meta_store.remove_snapshot config ~name:keeper_name with
   | Ok () -> ()
   | Error detail -> fail ("keeper meta removal failed: " ^ detail));
  let retried = tick_ok config ~now:202.0 in
  (match List.hd retried.dispatches with
   | { status = Schedule_runner.Dispatch_succeeded
     ; detail = Some detail
     ; _
     } ->
     check string "retry observes terminal completion" "already_acked"
       Yojson.Safe.Util.(detail |> member "occurrence_status" |> to_string);
     check string "terminal retry needs no activation" "not_required"
       Yojson.Safe.Util.(detail |> member "activation_status" |> to_string)
   | dispatch ->
     failf "terminal retry did not preserve the completed disposition: %s / %s"
       (Schedule_runner.dispatch_status_to_string dispatch.status)
       (match dispatch.error with Some e -> e | None -> "-"));
  check int "terminal retry enqueues no second occurrence" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  let durable_state =
    match Keeper_registry_event_queue.durable_state_result ~base_path keeper_name with
    | Ok state -> state
    | Error detail -> fail detail
  in
  check int "terminal retry retires the reaction outbox" 0
    (Keeper_event_queue_state.transition_outbox durable_state |> List.length);
  let repaired_arrived_at =
    jsonl_rows_under ledger_dir
    |> List.find_map (fun row ->
      let open Yojson.Safe.Util in
      if String.equal (row |> member "record_kind" |> to_string_option |> Option.value ~default:"") "stimulus"
         && String.equal
              (row |> member "stimulus_id" |> to_string_option |> Option.value ~default:"")
              stimulus_id
      then row |> member "stimulus" |> member "arrived_at_unix" |> to_float_option
      else None)
  in
  check (option (float 0.001)) "ledger repair preserves durable source arrival"
    (Some original_stimulus.arrived_at)
    repaired_arrived_at;
  match
    Keeper_reaction_ledger.event_queue_reaction_evidence_result
      ~base_path
      ~keeper_name
      ~stimulus_id
  with
  | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
    check bool "terminal retry repairs missing stimulus" true evidence.stimulus_seen;
    check bool "terminal reaction remains recorded" true evidence.event_queue_ack_seen;
    check int "one stimulus and one terminal reaction remain" 2
      evidence.matched_record_count
  | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
    fail "terminal retry evidence was quarantined"
  | Error error ->
    fail
      (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string error)
;;

let test_terminal_retry_requires_acceptance_commit () =
  with_workspace
  @@ fun config ->
  let keeper_name = "terminal-acceptance-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let ledger_path = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p (Filename.dirname ledger_path);
  write_empty_file ledger_path;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"terminal-acceptance-commit"
      ~keeper_name
  in
  let first = tick_ok config ~now:201.0 in
  let signal =
    match first.emitted with
    | [ signal ] -> signal
    | signals -> failf "expected one terminal retry signal, got %d" (List.length signals)
  in
  Sys.remove ledger_path;
  mkdir_p ledger_path;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_registry_event_queue.terminalize_pending_turn_completed_result
       ~base_path
       keeper_name
       ~applied_at:201.5
       ~selection
   with
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          ( Keeper_registry_event_queue.Acked _
          | Keeper_registry_event_queue.Already_acked _ )) -> ()
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Ack_committed_followup_failed
             { detail; _ })) ->
     fail detail
   | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
     fail "turn terminal unexpectedly found its selection withdrawn"
   | Error detail -> fail detail);
  (match Keeper_meta_store.remove_snapshot config ~name:keeper_name with
   | Ok () -> ()
   | Error detail -> fail ("keeper meta removal failed: " ^ detail));
  let running =
    match
      Schedule_store.start_due_candidate
        config
        ~now:202.0
        ~candidate:request
    with
    | Ok started -> started.request
    | Error error -> fail (Schedule_store.store_error_to_string error)
  in
  let commit_calls = Atomic.make 0 in
  (match
     Server_schedule_consumers.consumer.dispatch
       config
       ~now:202.0
       signal
       running
       ~commit_acceptance:(fun _detail ->
         Atomic.incr commit_calls;
         Error
           (Schedule_runner.Retryable_dispatch_failure
              "terminal acceptance commit probe"))
   with
   | Error (Schedule_runner.Retryable_dispatch_failure detail) ->
     check string "terminal result waits for acceptance commit"
       "terminal acceptance commit probe"
       detail
   | Error (Schedule_runner.Occurrence_dispatch_rejection detail)
   | Error (Schedule_runner.Terminal_dispatch_rejection detail) ->
     fail ("terminal retry became a payload rejection: " ^ detail)
   | Ok _ -> fail "terminal retry returned before acceptance commit");
  check int "terminal retry invokes one acceptance commit" 1
    (Atomic.get commit_calls)
;;

let test_retry_before_terminal_reconciliation_retains_wake () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p ledger_dir;
  Unix.chmod ledger_dir 0o500;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  ignore (create_keeper_wake_schedule config);
  let first = tick_ok config ~now:201.0 in
  Unix.chmod ledger_dir 0o755;
  check string "first dispatch is retryable failure" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd first.dispatches).status);
  rm_rf ledger_dir;
  let retried = tick_ok config ~now:202.0 in
  check string "retry dispatch succeeds" "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd retried.dispatches).status);
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "schedule selection was reconciled as a spent grant replay"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "retry wake remains pending" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let test_interval_wake_retries_acceptance_commit ~complete_before_retry () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config in
  let consumer = Server_schedule_consumers.consumer in
  let first_consumer = { consumer with Schedule_runner.dispatch =
      (fun config ~now signal request ~commit_acceptance:_ ->
         consumer.dispatch config ~now signal request
           ~commit_acceptance:(fun _ ->
             Error (Schedule_runner.Retryable_dispatch_failure "acceptance commit fixture"))) } in
  let first = match Schedule_runner.tick ~pending_settlements:[] ~consumer:first_consumer config ~now:201.0
      ~retention_days:Schedule_store.terminal_schedule_retention_days with
    | Ok result -> result | Error error -> fail (Schedule_runner.tick_failure_to_string error) in
  let occurrence_id = single_occurrence_id first in
  check bool "acceptance failure is retryable" true
    ((List.hd first.dispatches).status = Schedule_runner.Dispatch_failed);
  check int "queue was durably enqueued before acceptance failed" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name |> Keeper_event_queue.length);
  if complete_before_retry then (
    let selection = pending_selection_exn ~base_path ~keeper_name in
    match Keeper_registry_event_queue.terminalize_pending_turn_completed_result
        ~base_path keeper_name ~applied_at:201.5 ~selection with
    | Ok
        (Keeper_registry_event_queue.Turn_source_acked
           ( Keeper_registry_event_queue.Acked _
           | Keeper_registry_event_queue.Already_acked _ )) -> ()
    | Ok
        (Keeper_registry_event_queue.Turn_source_acked
           (Keeper_registry_event_queue.Ack_committed_followup_failed { detail; _ }))
    | Error detail -> fail detail
    | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
      fail "turn terminal unexpectedly found its selection withdrawn");
  let repaired = tick_ok config ~now:202.0 in
  check bool "the next tick commits acceptance" true
    ((List.hd repaired.dispatches).status = Schedule_runner.Dispatch_succeeded);
  check string "repair uses the original occurrence" occurrence_id
    (Schedule_occurrence_id.to_string (List.hd repaired.dispatches).occurrence_id);
  check int "repair emits no duplicate signal" 0 (List.length repaired.emitted);
  check int "repair preserves pending or completed queue disposition"
    (if complete_before_retry then 0 else 1)
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name |> Keeper_event_queue.length);
  if complete_before_retry then (
    match (List.hd repaired.dispatches).detail with
    | Some detail -> check string "repair recognizes the completed occurrence"
        "already_acked"
        Yojson.Safe.Util.(detail |> member "occurrence_status" |> to_string)
    | None -> fail "completed occurrence repair has no receipt");
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | Some stored -> check bool "repaired schedule has advanced" true
       (stored.status = Schedule_domain.Scheduled)
   | None -> fail "schedule disappeared after acceptance repair")
;;

 let test_keeper_wake_ledger_failure_is_retryable () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let keeper_dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "keepers")
      keeper_name
  in
  mkdir_p keeper_dir;
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p (Filename.dirname ledger_dir);
  write_empty_file ledger_dir;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  let occurrence_id = single_occurrence_id result in
  check int "one dispatch" 1 (List.length result.dispatches);
  check string "dispatch reports retryable failure" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing"
   | Some stored ->
     check string "schedule remains due" "due"
       (Schedule_domain.schedule_status_to_string stored.status));
  (match (List.hd result.dispatches).error with
   | Some detail ->
     check bool "ledger failure is explicit" true
       (String_util.contains_substring detail "keeper reaction ledger")
   | None -> fail "ledger failure detail missing");
  Sys.remove ledger_dir;
  mkdir_p ledger_dir;
  let retried = tick_ok config ~now:202.0 in
  check string "retry repairs ledger then succeeds" "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd retried.dispatches).status);
  check int "retry reuses the pending queue entry" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  match
    Keeper_reaction_ledger.event_queue_reaction_evidence_result
      ~base_path
      ~keeper_name
      ~stimulus_id:occurrence_id
  with
  | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
    check int "repair writes one canonical stimulus row" 1 evidence.matched_record_count
  | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
    fail "repaired occurrence evidence was quarantined"
  | Error error ->
    fail
      (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
         error)
;;

let test_unattributed_ledger_damage_does_not_block_occurrences () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let damaged_keeper = "damaged-ledger-keeper" in
  let healthy_keeper = "healthy-ledger-keeper" in
  write_malformed_reaction_ledger_row
    ~base_path
    ~keeper_name:damaged_keeper;
  ignore (persist_keeper_meta config damaged_keeper : Keeper_meta_contract.keeper_meta);
  ignore (persist_keeper_meta config healthy_keeper : Keeper_meta_contract.keeper_meta);
  let damaged =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"damaged-ledger-schedule"
      ~keeper_name:damaged_keeper
  in
  let healthy =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"healthy-ledger-schedule"
      ~keeper_name:healthy_keeper
  in
  let result = tick_ok config ~now:201.0 in
  check int "both due occurrences are dispatched" 2 (List.length result.dispatches);
  let dispatch schedule_id =
    List.find
      (fun (item : Schedule_runner.dispatch_result) ->
        String.equal item.schedule_id schedule_id)
      result.dispatches
  in
  let damaged_dispatch = dispatch damaged.schedule_id in
  let healthy_dispatch = dispatch healthy.schedule_id in
  check string
    "unattributed damage cannot block a new occurrence"
    "succeeded"
    (Schedule_runner.dispatch_status_to_string damaged_dispatch.status);
  check string
    "other keeper lane continues"
    "succeeded"
    (Schedule_runner.dispatch_status_to_string healthy_dispatch.status);
  check int
    "damaged keeper still receives its identified occurrence"
    1
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot ~base_path damaged_keeper));
  check int
    "healthy keeper received its own occurrence"
    1
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot ~base_path healthy_keeper))
;;

(* These fixtures run the production runner/store/consumer composition. They
   do not model a process restart or execute a Keeper/model. *)
let recovery_request config (request : Schedule_domain.schedule_request) =
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | Some current -> current
  | None -> fail "schedule disappeared"
;;

let pause_recovery_keeper config keeper_name =
  let meta = persist_keeper_meta config keeper_name in
  let paused = { meta with
    Keeper_meta_contract.paused = true;
    latched_reason = Some (Keeper_latched_reason.Operator_paused
      { operator_actor = Keeper_latched_reason.operator_actor_directive }) } in
  match Keeper_meta_store.replace_snapshot config paused with
  | Ok () -> () | Error detail -> fail detail
;;

let seed_unsettled_running config ~keeper_name ~now (request : Schedule_domain.schedule_request) =
  let primary = Filename.concat (Workspace.masc_dir config) "schedules.json" in
  let staging = primary ^ ".tmp-atomic" in
  let snapshot = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:config.Workspace.base_path)
         keeper_name) Keeper_event_queue_persistence.snapshot_filename in
  let entered = ref false in
  let concrete = Server_schedule_consumers.consumer in
  let dispatch config ~now signal (running : Schedule_domain.schedule_request) ~commit_acceptance =
    if String.equal running.schedule_id request.Schedule_domain.schedule_id then (
      check bool "concrete consumer receives an actually persisted Running row" true
        ((recovery_request config request).status = Schedule_domain.Running);
      check bool "consumer request retains its original instance" true
        (String.equal running.schedule_instance_id request.schedule_instance_id);
      check bool "one genuine dispatch installs the filesystem faults" false !entered;
      entered := true;
      Unix.mkdir staging 0o755;
      mkdir_p (Filename.dirname snapshot);
      write_file snapshot "unreadable canonical queue snapshot";
      check bool "concrete durable queue read fails" true
        (Result.is_error (Keeper_event_queue_persistence.load_state_result
          ~base_path:config.Workspace.base_path ~keeper_name)));
    concrete.dispatch config ~now signal running ~commit_acceptance
  in
  let result = match Schedule_runner.tick ~pending_settlements:[] ~consumer:{ concrete with dispatch }
      ~clock:(fun () -> now) config ~now ~retention_days:7 with
    | Ok result -> result
    | Error error -> fail (Schedule_runner.tick_failure_to_string error) in
  check bool "production dispatch reached the fault boundary" true !entered;
  let failed = List.find (fun (dispatch : Schedule_runner.dispatch_result) ->
      String.equal dispatch.schedule_id request.schedule_id) result.dispatches in
  check bool "concrete failure plus failed settlement is reported" true
    (failed.status = Schedule_runner.Dispatch_failed && Option.is_some failed.error);
  check bool "failed real settlement leaves its persisted Running row" true
    ((recovery_request config request).status = Schedule_domain.Running);
  (match Schedule_store.last_wake_for_schedule_instance (Schedule_store.read_state config)
      ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id with
   | Some wake -> check bool "the actual running wake remains unsettled" true
       (wake.status = Schedule_contract_values.Wake_running)
   | None -> fail "real runner did not persist a wake");
  staging, snapshot
;;

let test_startup_recovery_retries_before_admitting_dispatch () =
  with_workspace @@ fun config ->
  let now = Unix.gettimeofday () in
  pause_recovery_keeper config "schedule-keeper";
  let original = create_keeper_wake_schedule config in
  let staging, snapshot = seed_unsettled_running config ~keeper_name:"schedule-keeper" ~now original in
  (* Add another genuinely due candidate before treating this durable ledger
     as the next runner session's input. Its dispatch must wait for recovery. *)
  Unix.rmdir staging;
  pause_recovery_keeper config "recovery-control";
  let control = create_named_keeper_wake_schedule config
      ~schedule_id:"recovery-control" ~keeper_name:"recovery-control" in
  Unix.mkdir staging 0o755;
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    Schedule_runner_status.reset_for_test ()) @@ fun () ->
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick
      ~clock:(fun () -> now) config
      ~state:Server_bootstrap_maintenance.initial_schedule_runner_state in
  let failed = Schedule_runner_status.snapshot () in
  check int "recovery I/O failure reaches runner status" 1 failed.failure_count;
  check int "no ordinary tick succeeds while startup is pending" 0 failed.success_count;
  check bool "health's runner status is degraded" true
    (Schedule_runner_status.status ~now failed = Schedule_contract_values.Runner_degraded);
  check bool "the page says startup failed" true
    (page_runner_status (schedule_page config) = Schedule_contract_values.Runner_degraded);
  check bool "failed startup does not advance the other due control" true
    ((recovery_request config control).status = Schedule_domain.Scheduled);
  check int "failed startup creates no control dispatch receipt" 0
    (List.length (Schedule_store.wakes_for_schedule_instance (Schedule_store.read_state config)
       ~schedule_instance_id:control.schedule_instance_id ~schedule_id:control.schedule_id));
  Unix.rmdir staging;
  Sys.remove snapshot;
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick
      ~clock:(fun () -> now +. 1.) config ~state in
  List.iter (fun request ->
    check bool "recovered/control occurrence is accepted after storage restoration" true
      ((recovery_request config request).status = Schedule_domain.Succeeded)) [original; control];
  let recovered_wakes = Schedule_store.wakes_for_schedule_instance (Schedule_store.read_state config)
      ~schedule_instance_id:original.schedule_instance_id ~schedule_id:original.schedule_id in
  check int "recovery preserves failed history and adds one actual new attempt" 2 (List.length recovered_wakes);
  check bool "interrupted wake was settled as failure" true
    (List.exists (fun (wake : Schedule_domain.wake_record) ->
       wake.status = Schedule_contract_values.Wake_failed) recovered_wakes);
  check int "successful recovery enables the normal tick" 1
    (Schedule_runner_status.snapshot ()).success_count;
  check bool "the page says the runner recovered" true
    (page_runner_status (schedule_page config) = Schedule_contract_values.Runner_ok);
  (* A later Running occurrence belongs to this active loop. Do not recover
     it again simply because a normal cadence observes it. *)
  pause_recovery_keeper config "recovery-later";
  let later = create_named_keeper_wake_schedule config
      ~schedule_id:"recovery-later" ~keeper_name:"recovery-later" in
  let staging, snapshot = seed_unsettled_running config ~keeper_name:"recovery-later" ~now later in
  Unix.rmdir staging; Sys.remove snapshot;
  ignore (Server_bootstrap_maintenance.run_schedule_runner_tick ~clock:(fun () -> now +. 2.) config ~state);
  check bool "active cadence cannot reclaim a later live Running occurrence" true
    ((recovery_request config later).status = Schedule_domain.Running)
;;

let test_recovery_success_survives_a_normal_tick_crash () =
  with_workspace @@ fun config ->
  let now = Unix.gettimeofday () in
  pause_recovery_keeper config "schedule-keeper";
  let original = create_keeper_wake_schedule config in
  let staging, snapshot = seed_unsettled_running config ~keeper_name:"schedule-keeper" ~now original in
  Unix.rmdir staging; Sys.remove snapshot;
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    Schedule_runner_status.reset_for_test ()) @@ fun () ->
  let at_normal_tick = ref true in
  let clock () =
    if !at_normal_tick && (recovery_request config original).status = Schedule_domain.Due then (
      at_normal_tick := false;
      raise Exit);
    now
  in
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick ~clock config
      ~state:Server_bootstrap_maintenance.initial_schedule_runner_state in
  check bool "the crash occurs after recovery committed Due" false !at_normal_tick;
  check int "normal tick crash is visible" 1 (Schedule_runner_status.snapshot ()).crash_count;
  check bool "the page says the tick crashed" true
    (page_runner_status (schedule_page config) = Schedule_contract_values.Runner_degraded);
  pause_recovery_keeper config "after-crash";
  let later = create_named_keeper_wake_schedule config
      ~schedule_id:"after-crash" ~keeper_name:"after-crash" in
  let staging, snapshot = seed_unsettled_running config ~keeper_name:"after-crash" ~now later in
  Unix.rmdir staging; Sys.remove snapshot;
  ignore (Server_bootstrap_maintenance.run_schedule_runner_tick
      ~clock:(fun () -> now +. 1.) config ~state);
  check bool "normal crash does not return the runner to global startup recovery" true
    ((recovery_request config later).status = Schedule_domain.Running)
;;

let check_maintenance_retains_failed_settlement ~clock_failure =
  with_workspace @@ fun config ->
  let now = Unix.gettimeofday () in
  let keeper_name = "schedule-keeper" in
  pause_recovery_keeper config keeper_name;
  let request = create_keeper_wake_schedule config in
  let staging = Filename.concat (Workspace.masc_dir config) "schedules.json.tmp-atomic" in
  let wakes () = Schedule_store.wakes_for_schedule_instance
      (Schedule_store.read_state config)
      ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id in
  let latest_wake () = match wakes () with
    | wake :: _ -> wake
    | [] -> fail "maintenance did not persist an actual wake"
  in
  let queue_state () =
    match Keeper_event_queue_persistence.load_state_result
        ~base_path:config.Workspace.base_path ~keeper_name with
    | Ok state -> state
    | Error detail -> fail detail
  in
  let pending_count () =
    Keeper_event_queue.length (Keeper_event_queue_state.pending (queue_state ())) in
  let observed_attempt = ref None in
  (* The runner calls this clock after the concrete consumer durably enqueues
     its stimulus, immediately before acceptance settlement. Observe actual
     persisted authority, not the number or timing of clock calls. *)
  let clock () =
    (* In the compound-failure case every read after fault installation raises:
       both the returned Retry's finish clock and maintenance's post-tick
       observation fail. This is deliberately not a post-tick-only injection. *)
    if clock_failure && Option.is_some !observed_attempt then raise Exit;
    if Option.is_none !observed_attempt
       && (recovery_request config request).status = Schedule_domain.Running then (
      let wake = latest_wake () in
      match wake.attempt_identity, wake.status with
      | Schedule_domain.Identified id, Schedule_contract_values.Wake_running ->
        observed_attempt := Some (Schedule_domain.wake_attempt_id_to_string id);
        Unix.mkdir staging 0o755
      | (Schedule_domain.Unidentified | Schedule_domain.Identified _),
        (Schedule_contract_values.Wake_running | Schedule_contract_values.Wake_succeeded
        | Schedule_contract_values.Wake_failed) ->
        fail "fault boundary did not observe an identified Running attempt");
    now
  in
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    if Sys.file_exists staging && Sys.is_directory staging then Unix.rmdir staging;
    Schedule_runner_status.reset_for_test ()) @@ fun () ->
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick ~clock config
      ~state:Server_bootstrap_maintenance.initial_schedule_runner_state in
  check bool "fault was installed after a genuine identified start" true
    (Option.is_some !observed_attempt);
  check bool "the primary staging path actually rejects file publication" true
    (Sys.is_directory staging);
  check bool "both failed settlements leave the attempt Running" true
    ((recovery_request config request).status = Schedule_domain.Running);
  check int "failed acceptance created only one actual attempt" 1 (List.length (wakes ()));
  check int "post-tick clock failure is recorded without losing returned progress"
    (if clock_failure then 1 else 0) (Schedule_runner_status.snapshot ()).crash_count;
  let failed_progress = Schedule_runner_status.snapshot () in
  check int "returned pending count remains visible even if post-tick observation crashes"
    1 failed_progress.pending_settlement_count;
  check int "returned settlement error survives post-tick observation failure"
    1 (List.length failed_progress.settlement_errors);
  check int "canonical consumer retains its durable stimulus after acceptance error" 1
    (pending_count ());
  let pending_before = Yojson.Safe.to_string (Keeper_event_queue_state.to_yojson (queue_state ())) in
  check bool "unsettled dispatch is visible as degraded" true
    (page_runner_status (schedule_page config) = Schedule_contract_values.Runner_degraded);
  Unix.rmdir staging;
  (* A delayed cadence repairs only the returned Retry verdict. It must neither
     run startup recovery nor redispatch this occurrence in the same cadence. *)
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick
      ~clock:(fun () -> now +. 3600.) config ~state in
  check bool "stored pending verdict returns the original occurrence to Due" true
    ((recovery_request config request).status = Schedule_domain.Due);
  check int "settlement-only replay creates no second dispatch attempt" 1 (List.length (wakes ()));
  let repaired = latest_wake () in
  check bool "replay records the returned retry, not acceptance or startup recovery" true
    (repaired.status = Schedule_contract_values.Wake_failed
     && repaired.settlement_kind = Some Schedule_domain.Retryable_failure);
  check (option (float 0.001))
    (if clock_failure then "replay obtains the first successful finish observation after clock repair"
     else "replay preserves the original finish observation")
    (Some (if clock_failure then now +. 3600. else now)) repaired.finished_at;
  (match repaired.attempt_identity with
   | Schedule_domain.Unidentified -> fail "replay discarded the attempt identity"
   | Schedule_domain.Identified id ->
     check (option string) "replay settles the exact original attempt" !observed_attempt
       (Some (Schedule_domain.wake_attempt_id_to_string id)));
  check string "store-only replay does not mutate the consumer queue" pending_before
    (Yojson.Safe.to_string (Keeper_event_queue_state.to_yojson (queue_state ())));
  check bool "the page says the settlement went through" true
    (page_runner_status (schedule_page config) = Schedule_contract_values.Runner_ok);
  let repaired_progress = Schedule_runner_status.snapshot () in
  check int "repaired cadence clears pending progress" 0 repaired_progress.pending_settlement_count;
  check int "repaired cadence clears settlement errors" 0 (List.length repaired_progress.settlement_errors);
  ignore (Server_bootstrap_maintenance.run_schedule_runner_tick
    ~clock:(fun () -> now +. 3601.) config ~state);
  check bool "a later ordinary cadence reconciles durable consumer acceptance" true
    ((recovery_request config request).status = Schedule_domain.Succeeded);
  check int "ordinary retry adds exactly one new attempt" 2 (List.length (wakes ()));
  let accepted = latest_wake () in
  check bool "fresh attempt has a completed acceptance receipt" true
    (accepted.status = Schedule_contract_values.Wake_succeeded
     && accepted.settlement_kind = Some Schedule_domain.Accepted);
  check bool "fresh dispatch has a different attempt identity" false
    (accepted.attempt_identity = repaired.attempt_identity);
  check int "consumer reconciliation does not duplicate the pending stimulus" 1 (pending_count ())
;;

let test_maintenance_retains_failed_settlement_until_storage_recovers () =
  check_maintenance_retains_failed_settlement ~clock_failure:false
;;

let test_maintenance_retains_pending_across_finish_and_post_tick_clock_failures () =
  check_maintenance_retains_failed_settlement ~clock_failure:true
;;

(* A resolved approval wakes its Keeper so it re-evaluates immediately. Host
   replay consumes the one-shot grant before executing the effect, but that
   transition is terminal only after the replay outcome is durable. *)
let approved_grant_fixture ?(tool_name = "external-effect") ~base_path ~keeper_name ~input () =
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
  let approval_id =
    match
      Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name
        ~tool_name
        ~call_summary:None
        ~input
        ~base_path
        ()
    with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match
     Keeper_approval_queue.resolve_with_policy
       ~base_path
       ~id:approval_id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Human_operator
       ()
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_approval_queue.resolve_error_to_string error));
  approval_id
;;

(* Resolving an approval for a Keeper that holds no live lane persists the
   [Hitl_resolved] wake for replay, which is the exact queue state this
   reconciliation reads. Assert it rather than enqueueing a second copy. *)
let check_single_queued_replay ~base_path ~keeper_name =
  check int "resolution queued exactly one replay" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let replay_result_ref () =
  match
    Tool_output.make_artifact_ref
      ~sha256:(Agent_core_sha256.digest_string "ok")
      ~bytes:2
      ~preview:"ok"
      ~mime:"text/plain"
  with
  | Ok reference -> reference
  | Error detail -> fail (Tool_output.make_error_to_string detail)
;;

(* Labels, not a count. These assertions used to compare [List.length], and a
   count says nothing about which step it is missing: #32869 added a
   [requested] row so the parked call is visible before its answer, and both
   callers went off by one with no hint of what the extra row was. A label
   list names the drift in the failure message. *)
let approval_lifecycle_phases ~base_path ~keeper_name =
  Keeper_chat_store.load_all ~base_dir:base_path ~keeper_name
  |> List.filter_map (fun (message : Keeper_chat_store.chat_message) ->
    Option.map
      (fun lifecycle ->
         Keeper_approval_lifecycle.approval_lifecycle_phase_to_label
           lifecycle.Keeper_chat_store.phase)
      message.approval_lifecycle)
;;

let test_consumed_grant_without_outcome_stays_actionable () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "spent-grant-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let input = `Assoc [ "target", `String "spent-grant" ] in
  let tool_name = Keeper_gate.tool_execute_gate_operation in
  let approval_id = approved_grant_fixture ~tool_name ~base_path ~keeper_name ~input () in
  (match
     Keeper_approval_queue.consume_approved_resolution
       ~base_path
       ~id:approval_id
       ~keeper_name
       ~tool_name
       ~input
   with
   | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
   | Ok Masc.Keeper_approval_queue_result.Consumption_already_committed ->
     fail "grant was already consumed before the test consumed it"
   | Ok Masc.Keeper_approval_queue_result.Consumption_not_matching ->
     fail "exact grant did not match its own request"
   | Error error -> fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
  check_single_queued_replay ~base_path ~keeper_name;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     match selection.Keeper_event_queue_state.source.payload with
     | Keeper_event_queue.Hitl_resolved resolution ->
       Keeper_approval_queue.ensure_settled_continuation_chat_projection
         ~base_path
         ~keeper_name
         ~keep_unused:false
         ~resolution
     | _ -> fail "fixture selection was not an approval resolution"
   with
   | Ok Keeper_approval_queue.Continuation_projection_not_ready -> ()
   | Ok Keeper_approval_queue.Continuation_projection_left_for_next_turn -> fail "the host makes this call"
   | Ok Keeper_approval_queue.Continuation_projection_recorded ->
     fail "continuation was recorded before replay outcome durability"
   | Error detail -> fail detail);
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "consumed replay was discarded before its outcome became durable"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "repairable replay stays queued" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let test_consumed_grant_with_outcome_retires_without_a_turn () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "spent-grant-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let input = `Assoc [ "target", `String "spent-grant" ] in
  let approval_id = approved_grant_fixture ~base_path ~keeper_name ~input () in
  (match
     Keeper_approval_queue.consume_approved_resolution
       ~base_path
       ~id:approval_id
       ~keeper_name
       ~tool_name:"external-effect"
       ~input
   with
   | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
   | Ok Masc.Keeper_approval_queue_result.Consumption_already_committed ->
     fail "grant was already consumed before the test consumed it"
   | Ok Masc.Keeper_approval_queue_result.Consumption_not_matching ->
     fail "exact grant did not match its own request"
   | Error error -> fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
  (match
     Keeper_approval_queue.record_consumed_resolution_replay
       ~base_path
       ~id:approval_id
       ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
           { artifact_ref = replay_result_ref (); retained_artifacts = [] })
   with
   | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
   | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded ->
     fail "replay outcome was already recorded before the test"
   | Error error -> fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
  Keeper_approval_queue.For_testing.reset_runtime_state ();
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
  check_single_queued_replay ~base_path ~keeper_name;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "replay drained before the continuation turn was recorded"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "replay waits for continuation receipt" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  (match
     match selection.Keeper_event_queue_state.source.payload with
     | Keeper_event_queue.Hitl_resolved resolution ->
       Keeper_approval_queue.ensure_settled_continuation_chat_projection
         ~base_path
         ~keeper_name
         ~keep_unused:false
         ~resolution
     | _ -> fail "fixture selection was not an approval resolution"
   with
   | Ok Keeper_approval_queue.Continuation_projection_recorded -> ()
   | Ok (Keeper_approval_queue.Continuation_projection_not_ready | Keeper_approval_queue.Continuation_projection_left_for_next_turn) ->
     fail "durable replay was not ready for continuation projection"
   | Error detail -> fail detail);
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable ->
     fail "durable replay outcome was left at the queue head"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "spent grant replay left the queue" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  check (list string)
    "drain committed request, resolution, replay, and continuation receipts"
    [ "requested"; "resolved_approved"; "replay_applied"; "continuation_recorded" ]
    (approval_lifecycle_phases ~base_path ~keeper_name)
;;

let test_projection_failure_keeps_spent_replay_queued () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "spent-grant-projection-failure" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let input = `Assoc [ "target", `String "projection-failure" ] in
  let approval_id = approved_grant_fixture ~base_path ~keeper_name ~input () in
  (match
     Keeper_approval_queue.consume_approved_resolution
       ~base_path
       ~id:approval_id
       ~keeper_name
       ~tool_name:"external-effect"
       ~input
   with
   | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
   | Ok _ | Error _ -> fail "fixture grant was not consumed");
  (match
     Keeper_approval_queue.record_consumed_resolution_replay
       ~base_path
       ~id:approval_id
       ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
           { artifact_ref = replay_result_ref (); retained_artifacts = [] })
   with
   | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
   | Ok _ | Error _ -> fail "fixture replay outcome was not recorded");
  let chat_path = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
  let channel = open_out_gen [ Open_append; Open_text ] 0o600 chat_path in
  output_string channel
    ({|{"id":"malformed-projection","role":"system","content":"bad","ts":9999999999.0,"delivery_key":{"kind":"approval_lifecycle","approval_id":"appr_bad"}}|}
     ^ "\n");
  close_out channel;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Error _ -> ()
   | Ok _ -> fail "spent replay drained without a readable chat projection receipt");
  check int "projection failure keeps replay queued" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let test_rejected_resolution_projection_precedes_turn_intake () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "rejected-grant-projection" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
  let approval_id =
    match
      Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name
        ~tool_name:"external-effect"
        ~call_summary:None
        ~input:(`Assoc [ "target", `String "reject" ])
        ~base_path
        ()
    with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match
     Keeper_approval_queue.resolve_with_policy
       ~base_path
       ~id:approval_id
       ~decision:(Keeper_approval_queue_rules_types.Decision.Reject "operator denied")
       ~source:Keeper_approval_queue_rules_types.Human_operator
       ()
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_approval_queue.resolve_error_to_string error));
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "rejection was drained before its Keeper turn consumed it"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check (list string) "rejection owns one visible resolution receipt"
    [ "requested"; "resolved_rejected" ]
    (approval_lifecycle_phases ~base_path ~keeper_name);
  (match
     match selection.Keeper_event_queue_state.source.payload with
     | Keeper_event_queue.Hitl_resolved resolution ->
       Keeper_approval_queue.ensure_settled_continuation_chat_projection
         ~base_path
         ~keeper_name
         ~keep_unused:false
         ~resolution
     | _ -> fail "fixture selection was not an approval resolution"
   with
   | Ok Keeper_approval_queue.Continuation_projection_recorded -> ()
   | Ok (Keeper_approval_queue.Continuation_projection_not_ready | Keeper_approval_queue.Continuation_projection_left_for_next_turn) ->
     fail "rejection incorrectly waited for a replay outcome"
   | Error detail -> fail detail);
  check (list string) "completed rejection turn owns a continuation receipt"
    [ "requested"; "resolved_rejected"; "continuation_recorded" ]
    (approval_lifecycle_phases ~base_path ~keeper_name);
  check int "rejection stays queued for the continuation turn" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable ->
     fail "recorded rejection continuation was delivered to a second turn"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "recorded rejection continuation drains after restart" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let test_unconsumed_grant_replay_stays_actionable () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "live-grant-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let input = `Assoc [ "target", `String "live-grant" ] in
  ignore (approved_grant_fixture ~base_path ~keeper_name ~input () : string);
  check_single_queued_replay ~base_path ~keeper_name;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "an unconsumed grant was discarded before its Keeper could use it"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "unconsumed grant replay stays queued" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let suites =
  [ ( "retries and recovery"
    , [ test_case "recover visible Keeper directory rename in registered queue" `Quick
            (test_keeper_wake_reconfirms_unpublished_pending ~workspace_directory:false)
      ; test_case "recover visible workspace directory rename in registered queue" `Quick
            (test_keeper_wake_reconfirms_unpublished_pending ~workspace_directory:true)
      ; test_case "keeper wake durable state failure retries same occurrence" `Quick
            test_keeper_wake_durable_state_failure_retries_same_occurrence
      ; test_case "cancelled occurrence recovery does not enqueue again"
            `Quick
            test_cancelled_occurrence_recovery_does_not_enqueue_again
      ; test_case "terminal retry repairs missing stimulus ledger"
            `Quick
            test_terminal_retry_repairs_missing_stimulus_ledger
      ; test_case "terminal retry requires acceptance commit" `Quick
            test_terminal_retry_requires_acceptance_commit
      ; test_case "retry before terminal reconciliation retains wake"
            `Quick
            test_retry_before_terminal_reconciliation_retains_wake
      ; test_case "interval wake retries acceptance commit"
            `Quick (test_interval_wake_retries_acceptance_commit ~complete_before_retry:false)
      ; test_case "completed interval wake retries acceptance without enqueue"
            `Quick (test_interval_wake_retries_acceptance_commit ~complete_before_retry:true)
      ; test_case "keeper wake ledger failure is retryable" `Quick
            test_keeper_wake_ledger_failure_is_retryable
      ; test_case "unattributed ledger damage does not block occurrences" `Quick
            test_unattributed_ledger_damage_does_not_block_occurrences
      ; test_case "startup recovery retries before admitting any dispatch" `Quick
            test_startup_recovery_retries_before_admitting_dispatch
      ; test_case "successful recovery survives a normal tick crash" `Quick
            test_recovery_success_survives_a_normal_tick_crash
      ; test_case "maintenance retains failed settlement until storage recovers" `Quick
            test_maintenance_retains_failed_settlement_until_storage_recovers
      ; test_case "maintenance retains pending through finish and post-tick clock failures" `Quick
            test_maintenance_retains_pending_across_finish_and_post_tick_clock_failures
      ; test_case "cached owner resolution observes cancellation between occurrences" `Quick
            test_dashboard_cancels_before_next_cached_occurrence
      ; test_case "consumed grant without outcome stays actionable" `Quick
            test_consumed_grant_without_outcome_stays_actionable
      ; test_case "consumed grant with outcome retires without a turn" `Quick
            test_consumed_grant_with_outcome_retires_without_a_turn
      ; test_case "projection failure keeps spent replay queued" `Quick
            test_projection_failure_keeps_spent_replay_queued
      ; test_case "rejection projection precedes turn intake" `Quick
            test_rejected_resolution_projection_precedes_turn_intake
      ; test_case "consumed occurrence retry does not enqueue again" `Quick
            test_consumed_occurrence_retry_does_not_enqueue_again
      ; test_case "unconsumed grant replay stays actionable" `Quick
            test_unconsumed_grant_replay_stays_actionable
      ] )
  ]
