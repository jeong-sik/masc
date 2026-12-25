open Alcotest
open Masc
open Test_schedule_consumer_dispatch_fixture

let test_one_call_cancels_every_pending_occurrence_of_a_schedule () =
  (* The live shape of 2026-09-14 18:20: two occurrences of one schedule
     pending at once, cancelled in one call. The first tick was refused as an
     "accepted cancellation operation conflict" because both entries carried
     the same two-decimal wall-clock operation id; the 22 retries after it
     were refused with "cannot cancel pending work while an outbox transition
     exists" because the first commit's receipt sat in the outbox until the
     maintenance sweep. Both folds now derive the id from the entry's address
     and project each receipt right after its commit. *)
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let schedule_id = "sched-piled" in
  let occurrence n : Keeper_event_queue.stimulus =
    let wake : Keeper_event_queue.scheduled_wake =
      { occurrence_id = Printf.sprintf "piled-occurrence-%d" n
      ; schedule_instance_id = "piled-instance"
      ; schedule_id
      ; due_at = 200.0 +. float_of_int n
      ; payload_digest = "piled-digest"
      ; title = None
      ; message = "piled wake"
      ; result_delivery = None
      }
    in
    { post_id = wake.occurrence_id
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = wake.due_at
    ; payload = Keeper_event_queue.Schedule_due wake
    }
  in
  let enqueue stimulus =
    match
      Keeper_registry_event_queue.enqueue_stimulus_durable_result
        ~base_path
        keeper_name
        stimulus
    with
    | Keeper_registry_event_queue.Stimulus_enqueued -> ()
    | Keeper_registry_event_queue.Stimulus_already_present ->
      fail "piled occurrence already present in a fresh workspace"
    | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
      fail (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
    | Keeper_registry_event_queue.Stimulus_storage_error detail -> fail detail
  in
  enqueue (occurrence 1);
  enqueue (occurrence 2);
  (match
     Keeper_registry_event_queue.cancel_scheduled_wakes_result
       ~base_path
       keeper_name
       ~applied_at:203.0
       ~schedule_ids:[ schedule_id ]
       ~reason:"superseded by occurrence piled-occurrence-3 of the same schedule"
   with
   | Ok 2 -> ()
   | Ok n -> failf "expected both occurrences cancelled in one call, got %d" n
   | Error detail -> fail ("one-call cancellation failed: " ^ detail));
  let state =
    match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
    | Ok state -> state
    | Error detail -> fail detail
  in
  check int "nothing of the schedule stays pending" 0
    (Keeper_event_queue.length (Keeper_event_queue_state.pending state));
  (match Keeper_event_queue_state.transition_outbox state with
   | [] -> ()
   | _ :: _ ->
     fail "a cancellation receipt stayed in the outbox; the keeper's next ack would be refused");
  (* #38527: un-re-askable cancellation receipts no longer stay in the
     projected-dispositions list -- the reaction ledger each projection
     wrote is where a cancelled occurrence stays answerable, so each
     occurrence's own cancellation is asserted there. *)
  List.iter
    (fun occurrence_id ->
       match
         Keeper_reaction_ledger.event_queue_reaction_evidence_result
           ~base_path
           ~keeper_name
           ~stimulus_id:occurrence_id
       with
       | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
         check bool
           (Printf.sprintf "occurrence %s left its own durable cancellation"
              occurrence_id)
           true
           evidence.event_queue_cancelled_seen
       | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
         fail "cancellation evidence was quarantined"
       | Error error ->
         fail
           (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
              error))
    [ "piled-occurrence-1"; "piled-occurrence-2" ];
  (* Nothing of the schedule is pending any more, so a second call has
     nothing to cancel and refuses nothing. *)
  match
    Keeper_registry_event_queue.cancel_scheduled_wakes_result
      ~base_path
      keeper_name
      ~applied_at:204.0
      ~schedule_ids:[ schedule_id ]
      ~reason:"superseded again"
  with
  | Ok 0 -> ()
  | Ok n -> failf "second call should cancel nothing, got %d" n
  | Error detail -> fail ("second one-call cancellation failed: " ^ detail)
;;

let test_reused_schedule_id_does_not_match_pruned_terminal_receipt () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let first = create_named_keeper_wake_schedule config ~schedule_id:"reused-id" ~keeper_name in
  let first_tick = tick_ok config ~now:201.0 in
  let first_signal =
    match first_tick.emitted with
    | [ signal ] -> signal
    | signals -> failf "expected one first signal, got %d" (List.length signals)
  in
  let first_selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_registry_event_queue.terminalize_pending_turn_completed_result
       ~base_path
       keeper_name
       ~applied_at:202.0
       ~selection:first_selection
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
  (match
     Keeper_event_queue_recovery.project_owner_result
       ~base_path
       ~keeper_name
   with
   | Ok Keeper_event_queue_recovery.No_pending_transition -> ()
   | Ok _ -> fail "owner terminalization left a transition for recovery"
   | Error error ->
     fail (Keeper_event_queue_recovery.projection_error_to_string error));
  (match Schedule_store.prune_completed config with
   | Ok (_, 1) -> ()
   | Ok (_, count) -> failf "expected one pruned schedule, got %d" count
   | Error error -> fail (Schedule_store.store_error_to_string error));
  let second =
    create_named_keeper_wake_schedule config ~schedule_id:"reused-id" ~keeper_name
  in
  check bool "schedule recreation gets a new durable instance" false
    (String.equal first.schedule_instance_id second.schedule_instance_id);
  let second_tick = tick_ok config ~now:201.0 in
  let second_signal =
    match second_tick.emitted with
    | [ signal ] -> signal
    | signals -> failf "expected one second signal, got %d" (List.length signals)
  in
  check bool "recreated occurrence has a new identity" false
    (String.equal
       (Schedule_occurrence_id.to_string first_signal.occurrence_id)
       (Schedule_occurrence_id.to_string second_signal.occurrence_id));
  match
    find_wake
      (Schedule_store.read_state config)
      ~schedule_instance_id:second.schedule_instance_id
      ~schedule_id:second.schedule_id
      ~due_at:second.due_at
      ~payload_digest:(Schedule_domain.payload_digest second.payload)
  with
  | Some wake ->
    check string "recreated wake gets its own successful receipt"
      "succeeded"
      (Schedule_domain.wake_status_to_string wake.status)
  | None -> fail "recreated wake missing"
;;

let test_cancelled_schedule_enqueued_wake_is_removed_at_cancel_boundary () =
  (* task-370 live evidence: 17 cancelled schedules' enqueued wakes sat in
     awaiting_ack for up to 22.8 days, surviving four restarts and three
     builds. A cancelled schedule has no future occurrence that could consume
     its leftover wake, so the queue-evidence projection must classify the
     match as a retained terminal remainder, never as [matched_pending]. *)
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  (* Recurring, as in the live evidence (all 17 retained samples were
     hourly/daily/cron/interval): a one-shot that fired is already Succeeded
     and not cancellable, so it cannot produce this retained shape. *)
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  (* Fire the occurrence: the wake is enqueued to the keeper queue and its
     receipt lands in the schedule ledger (awaiting_ack, never consumed). *)
  let _ = tick_ok config ~now:201.0 in
  check int "wake is enqueued before cancellation" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  (match Server_schedule_consumers.cancel_keeper_schedules config ~keeper_name with
   | Ok () -> ()
   | Error error -> fail (Schedule_store.store_error_to_string error));
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | Some stored ->
     check string "schedule is cancelled" "cancelled"
       (Schedule_domain.schedule_status_to_string stored.status)
   | None -> fail "cancelled schedule missing");
  (* Cancel propagation (task-370 contract item 2): the cancel boundary must
     remove the cancelled schedule's already-enqueued utterance from the
     durable keeper queue. Retaining it produced the live evidence this test
     used to assert: 17 cancelled schedules' enqueued wakes sat in
     awaiting_ack for up to 22.8 days, surviving four restarts and three
     builds, re-visited every maintenance cycle. A cancelled schedule has no
     future occurrence that could consume its leftover wake. *)
  check int "cancel boundary removes the enqueued wake" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  let row = schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id in
  let open Yojson.Safe.Util in
  let queue_evidence = row |> member "keeperQueueEvidence" in
  (* Cancel propagation: the queue evidence must now report the cancelled
     schedule with no pending remainder — the enqueued utterance left the
     durable queue at the cancel boundary. *)
  check string "cancelled schedule wake has durable cancellation evidence"
    "MATCHED_TERMINAL_CANCELLED"
    (queue_evidence |> member "status" |> to_string);
  check string "the row says the schedule is cancelled" "CANCELLED"
    (row |> member "status" |> to_string);
  (* The exact retired receipt remains visible after pending removal. *)
  check int "retained wake no longer counts in pending" 0
    (queue_evidence |> member "pendingCount" |> to_int);
  (* Disposition at the cancel boundary (task-1198): the in-flight wake row
     itself must be terminal, not left [Wake_running] forever. In this
     scenario the runner already settled the occurrence to [succeeded]
     before the cancel landed, so the row is terminal via the runner's own
     disposition; a still-running row would have been disposed by the
     cancel boundary with the same detail preserved. *)
  let state = Schedule_store.read_state config in
  let settled =
    List.find_opt
      (fun (w : Schedule_domain.wake_record) ->
         String.equal w.schedule_id request.schedule_id)
      state.Schedule_store.wakes
  in
  (match settled with
   | None -> fail "cancelled schedule's wake row missing from ledger"
   | Some w ->
     check bool "cancelled schedule's wake is terminal" true
       (match w.status with
        | Wake_running -> false
        | Wake_succeeded | Wake_failed -> true))
;;

(* masc_schedule_cancel, the one path the HTTP route and the TUI both call,
   used to settle only the ledger rows. The wake an earlier occurrence had
   already queued stayed, so a paused Keeper would still run the cancelled
   occurrence when resumed and could answer its origin; the reason and the
   canceller the call carried were echoed back and never stored. *)
let test_schedule_cancel_tool_withdraws_the_queued_wake_and_stores_the_cancellation () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let meta = persist_keeper_meta config keeper_name in
  (match Keeper_meta_store.replace_snapshot config { meta with paused = true } with
   | Ok () -> ()
   | Error detail -> fail ("paused keeper meta write failed: " ^ detail));
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let _ = tick_ok config ~now:201.0 in
  check int "the fired occurrence waits in the paused keeper's queue" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  let ctx : Tool_schedule.context =
    { config
    ; caller = Tool_schedule.Operator_caller "dashboard-operator"
    ; stamp_keeper_wake_result_delivery = (fun ~payload -> Ok payload)
    ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Sent_to_client
    }
  in
  let reason = "the operator stopped this wake" in
  let result =
    Tool_schedule.handle_cancel ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~tool_name:"masc_schedule_cancel"
      ~start_time:(Tool_timing.start ())
      ctx
      (`Assoc
        [ "schedule_id", `String request.schedule_id; "reason", `String reason ])
  in
  check bool "cancel succeeds" true (Tool_result.is_success result);
  check int "the queued wake is withdrawn" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | None -> fail "cancelled schedule missing"
  | Some stored ->
    check string "schedule is cancelled" "cancelled"
      (Schedule_domain.schedule_status_to_string stored.status);
    (match stored.cancellation with
     | None -> fail "the ledger row does not carry the cancellation"
     | Some cancellation ->
       check string "the stored canceller is the caller" "dashboard-operator"
         cancellation.cancelled_by.id;
       check string "the stored canceller kind" "human_operator"
         (Schedule_domain.actor_kind_to_string cancellation.cancelled_by.kind);
       check string "the stored reason" reason cancellation.reason)
;;

(* The cancel may run inside the turn the schedule woke: a Keeper cancelling
   its own interval schedule, or the operator cancelling from the TUI while
   that turn runs. The cancel withdraws every pending occurrence of the
   schedule, the one the running turn was given included, and does not wait
   for the turn. The turn finishes its batch, and its terminal answers
   [Turn_selection_withdrawn] instead of committing a receipt. *)
let test_schedule_cancel_mid_turn_withdraws_the_running_turns_wake () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let taken_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  check string "the turn takes the fired occurrence" taken_id selection.source.post_id;
  Keeper_reaction_ledger.record_event_queue_turn_started
    ~base_path
    ~keeper_name
    selection.source;
  let untaken : Keeper_event_queue.scheduled_wake =
    { occurrence_id = "untaken-occurrence"
    ; schedule_instance_id = request.schedule_instance_id
    ; schedule_id = request.schedule_id
    ; due_at = 261.0
    ; payload_digest = "untaken-digest"
    ; title = None
    ; message = "untaken wake"
    ; result_delivery = None
    }
  in
  (match
     Keeper_registry_event_queue.enqueue_stimulus_durable_result
       ~base_path
       keeper_name
       { post_id = untaken.occurrence_id
       ; urgency = Keeper_event_queue.Normal
       ; arrived_at = untaken.due_at
       ; payload = Keeper_event_queue.Schedule_due untaken
       }
   with
   | Keeper_registry_event_queue.Stimulus_enqueued -> ()
   | Keeper_registry_event_queue.Stimulus_already_present ->
     fail "untaken occurrence already present in a fresh workspace"
   | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
     fail (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
   | Keeper_registry_event_queue.Stimulus_storage_error detail -> fail detail);
  let ctx : Tool_schedule.context =
    { config
    ; caller = Tool_schedule.Named_caller keeper_name
    ; stamp_keeper_wake_result_delivery = (fun ~payload -> Ok payload)
    ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Sent_to_client
    }
  in
  let result =
    Tool_schedule.handle_cancel ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~tool_name:"masc_schedule_cancel"
      ~start_time:(Tool_timing.start ())
      ctx
      (`Assoc
        [ "schedule_id", `String request.schedule_id
        ; "reason", `String "the keeper stops its own schedule"
        ])
  in
  check bool "cancel from inside the turn succeeds" true (Tool_result.is_success result);
  check int "the cancel withdraws both occurrences, the running turn's too" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  complete_turn ~base_path ~keeper_name ~applied_at:262.0 selection
  |> check_turn_terminal_finds_withdrawn ~base_path ~keeper_name ~selection;
  (* A repeated terminal for the same entry answers the same way and never
     turns into an error. *)
  complete_turn ~base_path ~keeper_name ~applied_at:263.0 selection
  |> check_turn_terminal_finds_withdrawn ~base_path ~keeper_name ~selection;
  check int "the queue stays empty after the turn's terminal" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | None -> fail "cancelled schedule missing"
  | Some stored ->
    check string "schedule is cancelled" "cancelled"
      (Schedule_domain.schedule_status_to_string stored.status)
;;

(* Keeper retirement cancels every schedule the keeper owns and withdraws
   their queued wakes, including one a turn started on and then left pending
   when it failed without an ACK. *)
let test_retirement_cancel_withdraws_the_wake_a_failed_turn_left_pending () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let taken_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  check string "the turn takes the fired occurrence" taken_id selection.source.post_id;
  Keeper_reaction_ledger.record_event_queue_turn_started
    ~base_path
    ~keeper_name
    selection.source;
  Keeper_reaction_ledger.record_event_queue_turn_finished
    ~base_path
    ~keeper_name
    ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed
    selection.source;
  (match Server_schedule_consumers.cancel_keeper_schedules config ~keeper_name with
   | Ok () -> ()
   | Error error -> fail (Schedule_store.store_error_to_string error));
  check int "retirement withdraws the failed turn's wake" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  complete_turn ~base_path ~keeper_name ~applied_at:202.0 selection
  |> check_turn_terminal_finds_withdrawn ~base_path ~keeper_name ~selection;
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | None -> fail "cancelled schedule missing"
  | Some stored ->
    check string "schedule is cancelled" "cancelled"
      (Schedule_domain.schedule_status_to_string stored.status)
;;

(* The same two wakes can be withdrawn before or after the dispatch check. *)
let with_two_schedule_wakes test =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  List.iter
    (fun stimulus ->
       match
         Keeper_registry_event_queue.enqueue_stimulus_durable_result
           ~base_path
           keeper_name
           stimulus
       with
       | Keeper_registry_event_queue.Stimulus_enqueued -> ()
       | Keeper_registry_event_queue.Stimulus_already_present ->
         fail "batched wake already present in a fresh workspace"
       | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
         fail (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
       | Keeper_registry_event_queue.Stimulus_storage_error detail -> fail detail)
    [ batch_wake ~schedule_id:"cancelled-schedule" ~occurrence_id:"cancelled-occurrence"
    ; batch_wake ~schedule_id:"kept-schedule" ~occurrence_id:"kept-occurrence"
    ];
  let selections =
    match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
    | Ok selections -> selections
    | Error detail -> fail detail
  in
  check int "intake admits both wakes" 2 (List.length selections);
  test ~base_path ~keeper_name selections
;;

let cancel_one_wake ~base_path ~keeper_name =
  match
     Keeper_registry_event_queue.cancel_scheduled_wakes_result
       ~base_path
       keeper_name
       ~applied_at:202.0
       ~schedule_ids:[ "cancelled-schedule" ]
       ~reason:"cancelled after intake"
   with
   | Ok 1 -> ()
   | Ok n -> failf "expected one wake withdrawn, got %d" n
   | Error detail -> fail detail
;;

let test_dispatch_drops_a_wake_withdrawn_after_intake () =
  with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
  let batch = Keeper_heartbeat_source_batch.of_selections selections in
  cancel_one_wake ~base_path ~keeper_name;
  let admitted, withdrawn =
    match
      Keeper_heartbeat_source_batch.validate
        ~diagnostic:None
        ~standing:(fun selection ->
          Keeper_registry_event_queue.admitted_selection_standing_result
            ~base_path
            keeper_name
            ~selection)
        batch
    with
    | Ok checked -> checked
    | Error detail -> fail ("dispatch refused the batch: " ^ detail)
  in
  let post_ids =
    List.map (fun (selection : Keeper_event_queue_state.pending_selection) ->
      selection.source.post_id)
  in
  check (list string) "the cancelled wake leaves the batch" [ "cancelled-occurrence" ]
    (post_ids withdrawn);
  check (list string) "the other wake stays admitted" [ "kept-occurrence" ]
    (post_ids (Keeper_heartbeat_source_batch.selections admitted));
  let module Loop = Keeper_heartbeat_loop in
  let complete selection =
    let result = complete_turn ~base_path ~keeper_name ~applied_at:203.0 selection in
    check_turn_acked "the admitted wake settles" result;
    Some (Loop.turn_terminal_settlement ~label:"dispatch" result)
  in
  let batch = Loop.settle_turn_batch ~complete (Keeper_heartbeat_source_batch.selections admitted) in
  check bool "the final admitted batch has every receipt" true
    (Loop.due_schedule_service_of_batch ~cycle_status:Loop.Turn_cycle_turn_succeeded batch
     = Loop.Due_schedule_served);
  check int "nothing stays pending" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

(* Both entries were present at dispatch. A concurrent cancellation then
   settles one without a receipt, while its sibling commits normally. *)
let test_withdrawal_after_dispatch_keeps_the_next_boundary () =
  let module Loop = Keeper_heartbeat_loop in
  let module Queue = Keeper_registry_event_queue in
  let post_id (s : Keeper_event_queue_state.pending_selection) = s.source.post_id in
  let run order =
    with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
    let selections = order selections in
    let admitted, withdrawn =
      match Keeper_heartbeat_source_batch.validate ~diagnostic:None
              ~standing:(fun selection ->
                Keeper_registry_event_queue.admitted_selection_standing_result
                  ~base_path keeper_name ~selection)
              (Keeper_heartbeat_source_batch.of_selections selections) with
      | Ok checked -> checked
      | Error detail -> fail detail
    in
    check int "both dispatched before cancellation" 0 (List.length withdrawn);
    let admitted = Keeper_heartbeat_source_batch.selections admitted in
    check (list string) "dispatch keeps both identities"
      (List.map post_id selections) (List.map post_id admitted);
    cancel_one_wake ~base_path ~keeper_name;
    let visits = ref [] in
    let complete selection =
      let id = post_id selection in
      visits := id :: !visits;
      let result = complete_turn ~base_path ~keeper_name ~applied_at:203.0 selection in
      (match result with
       | Ok Queue.Turn_selection_withdrawn -> check string "withdrawn" "cancelled-occurrence" id
       | Ok (Queue.Turn_source_acked _) ->
         check string "confirmed" "kept-occurrence" id;
         check_turn_acked "other wake gets its own receipt" result
       | Error detail -> fail detail);
      Some (Loop.turn_terminal_settlement ~label:"mixed" result)
    in
    let batch = Loop.settle_turn_batch ~complete admitted in
    check (list string) "each terminal called exactly once"
      (List.map post_id admitted) (List.rev !visits);
    check bool "no withdrawn row is retried" true (Loop.batch_settled batch);
    let service = Loop.due_schedule_service_of_batch
        ~cycle_status:Loop.Turn_cycle_turn_succeeded batch in
    check bool "a partial set of receipts cannot serve the boundary" true
      (service = Loop.No_due_schedule_served);
    let module Signal = Keeper_keepalive_signal in
    let idle = Signal.adaptive_idle_init ~now:0. ~warmup_sec:220. in
    let after channel =
      Loop.For_testing.adaptive_idle_after_cycle
        ~wake:Keeper_world_observation.Attention_wake
        ~cycle_status:Loop.Turn_cycle_turn_succeeded ~decided_channel:(Some channel)
        ~due_schedule:service ~now:203. idle
    in
    check bool "the pending boundary remains" true
      (after Keeper_world_observation.Scheduled_autonomous = idle);
    check (float 0.) "a real reaction cannot postpone the pending boundary" 17.
      (Signal.adaptive_idle_remaining ~now:203. ~base_interval_sec:1800.
         (after Keeper_world_observation.Reactive));
    check int "neither row needs redelivery" 0
      (Keeper_registry_event_queue.snapshot ~base_path keeper_name |> Keeper_event_queue.length)
  in
  run Fun.id;
  run List.rev
;;

let test_turn_batch_fences_reprioritized_schedule () =
  let module Queue = Keeper_registry_event_queue in
  let module Loop = Keeper_heartbeat_loop in
  let run stale_first =
    with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
    let changed (s : Keeper_event_queue_state.pending_selection) =
      String.equal s.source.post_id "cancelled-occurrence"
    in
    let stale, sibling =
      match List.partition changed selections with
      | [ stale ], [ sibling ] -> stale, sibling
      | _ -> fail "expected the selected pair"
    in
    let pending () =
      Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
      match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
      | Ok entries -> entries
      | Error detail -> fail detail
    in
    let change selection urgency =
      match Queue.reprioritize_pending_result ~base_path keeper_name ~selection ~urgency with
      | Error detail -> fail detail
      | Ok _ -> List.find changed (pending ())
    in
    (* A priority round trip changes only the incarnation. *)
    let elevated = change stale Keeper_event_queue.Immediate in
    let module P = Keeper_event_queue_persistence in
    let cancellation : P.accepted_cancellation =
      { source = stale.source; source_incarnation = stale.admitted_revision; reason="superseded"
      ; operator_operation_id = Keeper_event_queue_state.schedule_cancel_operation_id
          ~keeper_name ~admitted_revision:stale.admitted_revision stale.source } in
    check bool "a higher priority does not mean that the wake has left" true
      (Result.is_error (P.cancel_pending_if_present_result ~base_path ~keeper_name
         ~applied_at:202. ~cancellation ()));
    check bool "a stale terminal cannot report the newer admission withdrawn" true
      (Result.is_error (complete_turn ~base_path ~keeper_name ~applied_at:202. stale));
    check bool "the live admission survives both stale requests" true (List.mem elevated (pending ()));
    let replacement = change elevated Keeper_event_queue.Normal in
    check bool "only the generation changed" true
      (not (Int64.equal stale.admitted_revision replacement.admitted_revision)
       && { stale with admitted_revision = replacement.admitted_revision } = replacement);
    let finish = complete_turn ~base_path ~keeper_name ~applied_at:203.0 in
    let complete selection =
      let result = finish selection in
      if changed selection then check bool "stale selection refused" true (Result.is_error result)
      else check_turn_acked "sibling was acknowledged" result;
      Some (Loop.turn_terminal_settlement ~label:"turn completion" result)
    in
    let admitted = if stale_first then [ stale; sibling ] else [ sibling; stale ] in
    let batch = Loop.settle_turn_batch ~complete admitted in
    check bool "incomplete even with a committed sibling" false (Loop.batch_settled batch);
    check bool "the old batch cannot serve the boundary" true
      (Loop.due_schedule_service_of_batch ~cycle_status:Loop.Turn_cycle_turn_succeeded batch
       = Loop.No_due_schedule_served);
    check bool "only the new incarnation survives" true (pending () = [ replacement ]);
    (match finish sibling with
     | Ok (Queue.Turn_source_acked (Queue.Already_acked _)) -> ()
     | Ok _ -> fail "no exact replay for the sibling"
     | Error detail -> fail detail);
    check_turn_acked "replacement owns its own terminal" (finish replacement);
    check bool "the new selection is complete" true (List.is_empty (pending ()));
    let later = batch_wake ~schedule_id:"another-schedule" ~occurrence_id:"later-occurrence" in
    (match Queue.enqueue_stimulus_durable_result ~base_path keeper_name later with
     | Queue.Stimulus_enqueued -> ()
     | Queue.Stimulus_already_present -> fail "the next occurrence must be fresh"
     | Queue.Stimulus_shutdown_reserved op -> fail (Queue.shutdown_reserved_detail op)
     | Queue.Stimulus_storage_error detail -> fail detail);
    let third = match pending () with [ one ] -> one | _ -> fail "expected one pending" in
    check_turn_acked "a later occurrence can displace the receipt" (finish third);
    check bool "all three occurrences retired" true (List.is_empty (pending ()));
    (match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
     | Error detail -> fail detail
     | Ok state -> check int "projection drained" 0
         (List.length (Keeper_event_queue_state.transition_outbox state)));
    List.iter
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         match Schedule_wake_evidence.resolve
                 ~base_path ~keeper_name ~stimulus_id:selection.source.post_id with
         | Ok (Schedule_wake_evidence.Terminal_completed_at (owner, _, _)) ->
           check string "resolution after displacement" keeper_name owner
         | Error detail -> fail detail
         | Ok _ -> fail "lost a completed occurrence after displacement")
      [ replacement; sibling; third ];
    (match Keeper_reaction_ledger.schedule_occurrence_receipt_result ~base_path ~keeper_name
             ~occurrence_id:replacement.source.post_id with
     | Error detail -> fail detail
     | Ok None -> fail "missing displaced receipt"
     | Ok (Some receipt) ->
       check int64 "only the replacement generation is archived"
         replacement.admitted_revision receipt.source_incarnation)
  in
  run true;
  run false
;;

(* A producer can observe absence and reach the queue after another
   worker has completed or cancelled the occurrence. The third ACK
   displaces a receipt and must not be poisoned by a second generation. *)
let test_ordinary_admission_respects_schedule_history () =
  let module P = Keeper_event_queue_persistence in
  let module Queue = Keeper_registry_event_queue in
  let require = function Ok x -> x | Error detail -> fail detail in
  let run ~via_alias cancelled =
    with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
    let victim, sibling =
      match List.partition (fun (s : Keeper_event_queue_state.pending_selection) ->
          String.equal s.source.post_id "cancelled-occurrence") selections with
      | [ victim ], [ sibling ] -> victim, sibling
      | _ -> fail "expected two independent occurrences"
    in
    let source = victim.source in
    let alias = Common.masc_dir_from_base_path ~base_path in
    let projection_base = if via_alias then alias else base_path in
    let state () =
      P.For_testing.reset_snapshot_cache_for_testing ();
      P.load_state_result ~base_path ~keeper_name |> require
    in
    let finish selection = complete_turn ~base_path ~keeper_name ~applied_at:204.0 selection in
    let check_final base_path =
      match Schedule_wake_evidence.resolve ~base_path ~keeper_name
              ~stimulus_id:source.post_id with
      | Ok (Terminal_cancelled_at (owner, _, _, Terminal_evidence_recorded)) when cancelled ->
        check string "cancellation belongs to the owner" keeper_name owner
      | Ok (Terminal_completed_at (owner, _, Terminal_evidence_recorded)) when not cancelled ->
        check string "completion belongs to the owner" keeper_name owner
      | Error detail -> fail detail
      | Ok _ -> fail "lost the original disposition"
    in
    let refused base_path =
      let before = state () in
      let published _ = fail "a rejected insertion was published" in
      (match Queue.enqueue_stimulus_durable_result ~base_path keeper_name source with
       | Queue.Stimulus_storage_error _ -> ()
       | _ -> fail "the regular path reopened a terminal occurrence");
      check bool "a callback cannot reinsert the occurrence" true
        (Result.is_error (P.update_checked_result ~base_path ~keeper_name ~after_commit:published
           (fun q -> Ok (Keeper_event_queue.enqueue q source))));
      check bool "one-shot delivery cannot bypass the queue history" true
        (Result.is_error (P.enqueue_stimulus_once_result ~base_path ~keeper_name
           ~after_commit:published ~already_delivered:(fun () -> Ok false) source));
      check bool "locked admission cannot bypass the queue history" true
        (Result.is_error (P.with_stimulus_admission ~base_path ~keeper_name
           ~after_commit:published (fun insert -> insert source) |> require));
      check bool "no queue mutation on refusal" true (before = state ());
      check_final base_path
    in
    if cancelled then cancel_one_wake ~base_path ~keeper_name
    else check_turn_acked "complete the original" (finish victim);
    refused base_path;
    check_turn_acked "unrelated sibling still completes"
      (complete_turn ~base_path:projection_base ~keeper_name ~applied_at:204.0 sibling);
    let archived = Keeper_reaction_ledger.schedule_occurrence_receipt_result
        ~base_path ~keeper_name ~occurrence_id:source.post_id |> require in
    check bool "the first receipt was displaced" true (Option.is_some archived);
    refused base_path;
    refused alias;
    let later = batch_wake ~schedule_id:"cancelled-schedule" ~occurrence_id:"next-firing" in
    (match Queue.enqueue_stimulus_durable_result ~base_path keeper_name later with
     | Queue.Stimulus_enqueued -> ()
     | Queue.Stimulus_storage_error detail -> fail detail
     | _ -> fail "another occurrence of the same schedule must remain usable");
    check_turn_acked "a later firing can retire" (finish (pending_selection_exn ~base_path ~keeper_name));
    let current = state () in
    check int "no pending item" 0 (List.length (Keeper_event_queue_state.pending_selections current));
    check int "no blocked follow-up" 0 (List.length (Keeper_event_queue_state.transition_outbox current));
    check_final base_path;
    check_final alias
  in
  List.iter (fun via_alias -> run ~via_alias false; run ~via_alias true) [ false; true ]
;;

let test_schedule_receipts_and_incomplete_terminals () =
  with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
  let module Loop = Keeper_heartbeat_loop in
  let module Queue = Keeper_registry_event_queue in
  let classify result = Loop.turn_terminal_settlement ~label:"completed" result in
  let service batch =
    Loop.due_schedule_service_of_batch ~cycle_status:Loop.Turn_cycle_turn_succeeded batch
  in
  let verify label ~settled ~served batch =
    check bool (label ^ " queue check") settled (Loop.batch_settled batch);
    check bool (label ^ " cadence") served (service batch = Loop.Due_schedule_served)
  in
  let finish selection =
    let result = complete_turn ~base_path ~keeper_name ~applied_at:203.0 selection in
    check_turn_acked "the selected occurrence has a receipt" result;
    result
  in
  let terminal selection = Some (classify (finish selection)) in
  verify "empty" ~settled:false ~served:false (Loop.settle_turn_batch ~complete:terminal []);
  let saved = ref [] in
  let capture selection =
    let result = finish selection in
    (match result with
     | Ok (Queue.Turn_source_acked (Queue.Acked receipt)) -> saved := receipt :: !saved
     | Ok (Queue.Turn_source_acked (Queue.Already_acked _ | Queue.Ack_committed_followup_failed _))
     | Ok Queue.Turn_selection_withdrawn | Error _ -> fail "expected a fresh receipt");
    Some (classify result)
  in
  verify "new receipts" ~settled:true ~served:true
    (Loop.settle_turn_batch ~complete:capture selections);
  let replay selection =
    match finish selection with
    | Ok (Queue.Turn_source_acked (Queue.Already_acked receipt)) -> receipt
    | Ok (Queue.Turn_source_acked (Queue.Acked _ | Queue.Ack_committed_followup_failed _))
    | Ok Queue.Turn_selection_withdrawn | Error _ -> fail "expected an idempotent terminal"
  in
  let first, sibling = match selections with
    | [a; b] -> a, b
    | _ -> fail "expected a two-entry batch"
  in
  (* Projection retires a displaced turn receipt with no standing asker
     (#38527). The summary for the original batch retained both ACKs.
     A later call can still replay the newest receipt. It has no receipt
     for the older row and must not certify that batch a second time. *)
  let receipt = match !saved with
    | [latest; earlier] ->
      check bool "latest receipt replayed exactly" true (latest = replay sibling);
      earlier
    | _ -> fail "expected independent receipts"
  in
  verify "current receipt" ~settled:true ~served:true
    (Loop.settle_turn_batch ~complete:terminal [sibling]);
  let after_projection selection =
    let result = complete_turn ~base_path ~keeper_name ~applied_at:204.0 selection in
    Some (classify result)
  in
  verify "displaced receipt" ~settled:true ~served:false
    (Loop.settle_turn_batch ~complete:after_projection selections);
  let check_partial label ~settled missing =
    let visits = ref 0 in
    let complete selection =
      incr visits;
      if !visits = 1 then missing else terminal selection
    in
    verify label ~settled ~served:false (Loop.settle_turn_batch ~complete [first; sibling]);
    check int "a missing ACK never short-circuits its sibling" 2 !visits
  in
  check_partial "retained" ~settled:false None;
  let write_error = classify (Error "write failed") in
  check bool "a write failure is reported" true (Option.is_some write_error.queue_failure);
  check_partial "unwritten" ~settled:false (Some write_error);
  List.iter (fun stage ->
    let failed = classify (Ok (Queue.Turn_source_acked
        (Queue.Ack_committed_followup_failed { receipt; stage; detail = "follow-up" }))) in
    check bool "a failed follow-up is reported" true (Option.is_some failed.queue_failure);
    check_partial "receipt with failed follow-up" ~settled:true (Some failed))
    [ `Checkpoint; `Wal_compaction; `Projection ]
;;

(* A withdrawal reads the pending list once and then cancels entry by entry,
   each under its own queue lock. A turn terminal that settles an entry in
   between leaves nothing for that cancellation: it answers
   [Cancellation_source_withdrawn] and writes nothing, so the withdrawal goes
   on to the next entry instead of failing. *)
let test_withdrawal_skips_an_entry_a_turn_settled_first () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let _occurrence_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let cancellation =
    { Keeper_event_queue_state.source = selection.source
    ; source_incarnation = selection.admitted_revision
    ; operator_operation_id =
        Keeper_event_queue_state.schedule_cancel_operation_id ~keeper_name
          ~admitted_revision:selection.admitted_revision selection.source
    ; reason = "schedule cancelled after its turn already settled the wake"
    }
  in
  complete_turn ~base_path ~keeper_name ~applied_at:202.0 selection
  |> check_turn_acked "the turn settles its wake first";
  (match
     Keeper_event_queue_persistence.cancel_pending_if_present_result
       ~base_path
       ~keeper_name
       ~applied_at:203.0
       ~cancellation
       ()
   with
   | Ok Keeper_event_queue_persistence.Cancellation_source_withdrawn -> ()
   | Ok (Keeper_event_queue_persistence.Cancellation_committed _) ->
     fail "the cancellation committed a receipt for an entry already settled"
   | Error detail -> fail ("the cancellation failed on a settled entry: " ^ detail));
  (match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
   | Error detail -> fail detail
   | Ok state ->
     (match Keeper_event_queue_state.transition_outbox state with
      | [] -> ()
      | _ :: _ -> fail "the skipped cancellation left a transition in the outbox"));
  match
    Keeper_registry_event_queue.cancel_scheduled_wakes_result
      ~base_path
      keeper_name
      ~applied_at:204.0
      ~schedule_ids:[ request.schedule_id ]
      ~reason:"schedule cancelled"
  with
  | Ok 0 -> ()
  | Ok n -> failf "nothing was pending, yet %d wake(s) were withdrawn" n
  | Error detail -> fail ("withdrawal after the turn settled failed: " ^ detail)
;;

let test_keeper_purge_cancels_future_schedule_intent () =  with_workspace
  @@ fun config ->
  let keeper_name = "purged-keeper" in
  let request =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"future-purge-schedule"
      ~keeper_name
  in
  (match Server_schedule_consumers.cancel_keeper_schedules config ~keeper_name with
   | Ok () -> ()
   | Error error -> fail (Schedule_store.store_error_to_string error));
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | Some stored ->
    check string "future wake is cancelled" "cancelled"
      (Schedule_domain.schedule_status_to_string stored.status)
  | None -> fail "cancelled future schedule missing"
;;

let test_shutdown_fence_rejects_schedule_intake_before_enqueue () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path
       ~keeper_name
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Keeper_shutdown_intake_fence.Already_reserved _ ->
     fail "fresh shutdown fence was already reserved");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Keeper_shutdown_intake_fence.rollback_shutdown
           ~base_path
           ~keeper_name
           ~operation_id
         : Keeper_shutdown_intake_fence.rollback_result))
    (fun () ->
       let request = create_keeper_wake_schedule config in
       let result = tick_ok config ~now:201.0 in
       check int "a fenced target is not dispatched" 0 (List.length result.dispatches);
       (match result.held with
        | [ { reason = Schedule_runner.Target_intake_fenced { target; fence_owner }; _ } ] ->
          check string "hold names the fenced keeper" keeper_name target;
          check string "hold names the exact fence owner"
            (Keeper_shutdown_types.Operation_id.to_string operation_id)
            fence_owner
        | _ -> fail "shutdown-fenced schedule was not held on its fence");
       check int "shutdown-fenced dispatch writes no queue entry" 0
         (Keeper_registry_event_queue.snapshot ~base_path keeper_name
          |> Keeper_event_queue.length);
       match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
       | Some stored ->
         check string "shutdown-fenced schedule stays due, not running" "due"
           (Schedule_domain.schedule_status_to_string stored.status)
       | None -> fail "shutdown-fenced schedule disappeared")
;;

let fenced_purge_operation
    ?(completion = Keeper_shutdown_types.Completion_pending Dashboard_keeper_purged)
    config
    ~keeper_name
    meta
  =
  let trace_id =
    match Keeper_id.Trace_id.of_string ("trace-" ^ keeper_name) with
    | Ok trace_id -> trace_id
    | Error detail -> fail detail
  in
  let evidence : Keeper_shutdown_types.finalization_evidence =
    { cleanup =
        { settled_task_ids = []
        ; pending_confirms_removed = 0
        ; meta_snapshot_digest = Keeper_meta_json.Snapshot_digest.of_meta meta
        }
    ; meta_removed = true
    ; session_removed = true
    ; registry_unregistered = true
    ; completion
    }
  in
  let operation : Keeper_shutdown_types.t =
    { schema_version = Keeper_shutdown_types.schema_version
    ; revision = 1
    ; operation_id = Keeper_shutdown_types.Operation_id.generate ()
    ; keeper_name
    ; lane_ownership = Dormant_meta
    ; trace_id
    ; actor = "operator"
    ; cleanup_intent =
        { reason = Dashboard_keeper_purge { requested_name = keeper_name }
        ; remove_session = true
        }
    ; turn_disposition = No_inflight_turn
    ; expected_backlog_version = 0
    ; owned_task_ids = []
    ; join_evidence = None
    ; phase = Finalized evidence
    ; created_at = Masc_domain.now_iso ()
    ; updated_at = Masc_domain.now_iso ()
    }
  in
  (match Keeper_shutdown_store.persist_new ~config operation with
   | Ok () -> ()
   | Error error -> fail (Keeper_shutdown_store.error_to_string error));
  operation
;;

let test_fenced_purge_settles_on_the_first_tick_after_its_blocker_is_repaired () =
  with_workspace
  @@ fun config ->
  let keeper_name = "purged-under-bad-queue" in
  let base_path = config.Workspace_utils.base_path in
  let meta = (register_keeper config keeper_name).Keeper_registry_types.meta in
  let request =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"purge-fenced-interval"
      ~keeper_name
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
  in
  (* A second schedule on the same Keeper: holding two must still ask the
     fence owner once per tick. *)
  let sibling =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"purge-fenced-sibling"
      ~keeper_name
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
  in
  (* One wake is enqueued before the purge, as on 2026-09-22, so the
     completion has a pending wake to withdraw. *)
  let first = tick_ok config ~now:201.0 in
  check (list string) "the wakes before the purge are delivered"
    [ "succeeded"; "succeeded" ]
    (List.map
       (fun (dispatch : Schedule_runner.dispatch_result) ->
          Schedule_runner.dispatch_status_to_string dispatch.status)
       first.dispatches);
  let snapshot_path =
    match
      files_named base_path Keeper_event_queue_persistence.snapshot_filename
      |> List.filter (fun path -> String_util.contains_substring path keeper_name)
    with
    | [ path ] -> path
    | paths -> failf "expected one queue snapshot, found %d" (List.length paths)
  in
  let readable_snapshot = read_file snapshot_path in
  let operation = fenced_purge_operation config ~keeper_name meta in
  let operation_label =
    Keeper_shutdown_types.Operation_id.to_string operation.operation_id
  in
  (match
     Keeper_owner_registry.begin_shutdown
       ~base_path
       ~keeper_name
       ~operation_id:operation.operation_id
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
  let completion_attempts = ref 0 in
  Keeper_shutdown_finalize.register_completion_handler
    (fun config operation _action ->
       incr completion_attempts;
       Server_schedule_consumers.cancel_keeper_schedules
         config
         ~keeper_name:operation.Keeper_shutdown_types.keeper_name
       |> Result.map_error Schedule_store.store_error_to_string);
  Fun.protect
    ~finally:(fun () ->
      Keeper_shutdown_finalize.For_testing.reset_completion_handler ();
      Keeper_process_switch.For_testing.clear ())
    (fun () ->
       (* Each tick runs under its own process switch so the finalization it
          asks for has finished before the tick is judged. *)
       let tick now =
         Eio.Switch.run (fun sw ->
           Keeper_process_switch.set sw;
           let result = tick_ok config ~now in
           Server_schedule_consumers.resume_fenced_owners config
             ~newly_held:result.held result.held;
           result)
       in
       let fence () =
         Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name
         |> Option.map Keeper_shutdown_types.Operation_id.to_string
       in
       let stored_phase () =
         match
           Keeper_shutdown_store.load ~config ~keeper_name operation.operation_id
         with
         | Ok stored -> stored.phase
         | Error error -> fail (Keeper_shutdown_store.error_to_string error)
       in
       write_file snapshot_path "{\"schema\":\"keeper.event_queue.state.v18\"}";
       let blocked_ticks = [ 261.0; 262.0; 263.0 ] in
       let log_cursor =
         match Log.Ring.recent ~limit:1 () with
         | [] -> -1
         | entry :: _ -> entry.Log.Ring.seq
       in
       List.iteri
         (fun index now ->
            let result = tick now in
            let label = Printf.sprintf "blocked tick %d" (index + 1) in
            check int (label ^ ": nothing is dispatched into the fence") 0
              (List.length result.dispatches);
            check (list string) (label ^ ": both schedules are held on the purge's fence")
              [ operation_label; operation_label ]
              (List.map
                 (fun ({ reason; _ } : Schedule_runner.held) ->
                    match reason with
                    | Schedule_runner.Target_intake_fenced { fence_owner; _ } -> fence_owner
                    | Schedule_runner.Waiting_until _ -> "next delivery boundary"
                    | Schedule_runner.Previous_occurrence_unconsumed ->
                      "previous occurrence"
                    | Schedule_runner.Target_not_started _ -> "not started")
                 result.held);
            check int (label ^ ": the fence owner is asked once per tick")
              (index + 1) !completion_attempts;
            check (option string) (label ^ ": the fence stays") (Some operation_label)
              (fence ());
            (match stored_phase () with
             | Finalized { completion = Completion_delivery_failed _; _ } -> ()
             | phase ->
               failf "%s: a failed walk changed the phase to %s" label
                 (Keeper_shutdown_types.phase_to_string phase));
            match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
            | Some stored ->
              check string (label ^ ": the held schedule stays due") "due"
                (Schedule_domain.schedule_status_to_string stored.status)
            | None -> fail (label ^ ": schedule disappeared"))
         blocked_ticks;
       (* The stop is news once. Later ticks that stop on the same recorded
          reason are not errors, or they would bury every other line. *)
       check int "a stop on an unchanged reason is an error only once" 1
         (Log.Ring.recent ~since_seq:log_cursor ~min_level:(Log.level_to_int Log.Error) ()
          |> List.filter (fun (entry : Log.Ring.entry) ->
            String_util.contains_substring entry.message
              "re-driven shutdown finalization stopped")
          |> List.length);
       (* The repair happens outside the process; nothing tells the process. *)
       write_file snapshot_path readable_snapshot;
       let repaired = tick 264.0 in
       check int "repaired tick: nothing is dispatched" 0
         (List.length repaired.dispatches);
       check int "repaired tick: the purge is walked once more"
         (List.length blocked_ticks + 1) !completion_attempts;
       check (option string) "repaired tick: the fence is released" None (fence ());
       List.iter
         (fun (schedule : Schedule_domain.schedule_request) ->
            match Schedule_store.get_schedule config ~schedule_id:schedule.schedule_id with
            | Some stored ->
              check string "repaired tick: the purge cancelled the schedule" "cancelled"
                (Schedule_domain.schedule_status_to_string stored.status)
            | None -> fail "cancelled schedule disappeared")
         [ request; sibling ];
       let after = tick 265.0 in
       check int "after: nothing is held" 0 (List.length after.held);
       check int "after: nothing is dispatched" 0 (List.length after.dispatches);
       check int "after: the settled purge is not walked again"
         (List.length blocked_ticks + 1) !completion_attempts)
;;

(* #38629: the purge receipt is delivered but the fence release failed, so the
   fence stays until the next restart. The re-drive retries only the release,
   and only while the fence is this operation's. *)
let test_delivered_purge_releases_only_its_own_fence () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let delivered = Keeper_shutdown_types.Completion_delivered Dashboard_keeper_purged in
  let fence keeper_name =
    Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name
    |> Option.map Keeper_shutdown_types.Operation_id.to_string
  in
  let tick now =
    Eio.Switch.run (fun sw ->
      Keeper_process_switch.set sw;
      let result = tick_ok config ~now in
      Server_schedule_consumers.resume_fenced_owners config
        ~newly_held:result.held result.held;
      result)
  in
  Fun.protect
    ~finally:(fun () -> Keeper_process_switch.For_testing.clear ())
    (fun () ->
       let own = "delivered-own-fence" in
       let own_meta = (register_keeper config own).Keeper_registry_types.meta in
       ignore
         (create_named_keeper_wake_schedule config ~schedule_id:"delivered-own"
            ~keeper_name:own
          : Schedule_domain.schedule_request);
       let own_operation =
         fenced_purge_operation ~completion:delivered config ~keeper_name:own own_meta
       in
       (match
          Keeper_owner_registry.begin_shutdown ~base_path ~keeper_name:own
            ~operation_id:own_operation.operation_id
        with
        | Ok _ -> ()
        | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
       let other = "delivered-other-fence" in
       let other_meta = (register_keeper config other).Keeper_registry_types.meta in
       ignore
         (create_named_keeper_wake_schedule config ~schedule_id:"delivered-other"
            ~keeper_name:other
          : Schedule_domain.schedule_request);
       let other_operation =
         fenced_purge_operation ~completion:delivered config ~keeper_name:other
           other_meta
       in
       let newer = Keeper_shutdown_types.Operation_id.generate () in
       (match
          Keeper_owner_registry.begin_shutdown ~base_path ~keeper_name:other
            ~operation_id:newer
        with
        | Ok _ -> ()
        | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
       (match
          Keeper_shutdown_runtime.redrive_finalization ~config ~keeper_name:other
            ~operation_id:other_operation.operation_id
        with
        | Ok
            (Keeper_shutdown_runtime.Redrive_not_in_process
              (Keeper_shutdown_types.Finalized _)) -> ()
        | Ok _ -> fail "a delivered purge with another fence owner was reported as walked"
        | Error error ->
          fail (Keeper_shutdown_runtime.redrive_error_to_string error));
       let first = tick 201.0 in
       check int "both fenced schedules are held" 2 (List.length first.held);
       check (option string) "the delivered purge releases its own fence" None
         (fence own);
       check (option string) "a fence another operation holds is left alone"
         (Some (Keeper_shutdown_types.Operation_id.to_string newer))
         (fence other);
       let second = tick 202.0 in
       check (list string) "only the other keeper stays held" [ "delivered-other" ]
         (List.map
            (fun ({ signal; _ } : Schedule_runner.held) -> signal.schedule_id)
            second.held))
;;

let test_shutdown_fence_covers_direct_durable_queue_producers () =
  with_workspace
  @@ fun config ->
  let keeper_name = "direct-queue-producer-fenced" in
  let base_path = config.Workspace_utils.base_path in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = "direct-queue-producer-fenced-stimulus"
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = 201.0
    ; payload = Keeper_event_queue.Bootstrap
    }
  in
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path
       ~keeper_name
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Keeper_shutdown_intake_fence.Already_reserved _ ->
     fail "fresh direct-producer shutdown fence was already reserved");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Keeper_shutdown_intake_fence.rollback_shutdown
           ~base_path
           ~keeper_name
           ~operation_id
         : Keeper_shutdown_intake_fence.rollback_result))
    (fun () ->
       let expected_rejection =
         Printf.sprintf
           "keeper durable intake rejected by shutdown operation=%s"
           (Keeper_shutdown_types.Operation_id.to_string operation_id)
       in
       (match
          Keeper_registry_event_queue.enqueue_durable_result
            ~base_path
            keeper_name
            stimulus
        with
        | Error detail ->
          check string "direct durable enqueue reports shutdown fence"
            expected_rejection
            detail
        | Ok () -> fail "direct durable enqueue bypassed shutdown fence");
       (match
          Keeper_registry_event_queue.enqueue_stimulus_durable_result
            ~base_path
            keeper_name
            stimulus
        with
        | Keeper_registry_event_queue.Stimulus_shutdown_reserved reserved_by ->
          check bool "direct stimulus enqueue names the shutdown operation" true
            (Keeper_shutdown_types.Operation_id.equal operation_id reserved_by)
        | Keeper_registry_event_queue.Stimulus_storage_error detail ->
          fail
            ("direct stimulus enqueue reported the shutdown fence as a storage \
              failure: "
             ^ detail)
        | Keeper_registry_event_queue.Stimulus_enqueued
        | Keeper_registry_event_queue.Stimulus_already_present ->
          fail "direct stimulus enqueue bypassed shutdown fence");
       Keeper_registry_event_queue.enqueue ~base_path keeper_name stimulus;
       check int "direct enqueue writes no queue entry" 0
         (Keeper_registry_event_queue.snapshot ~base_path keeper_name
          |> Keeper_event_queue.length))
;;

let test_transferred_retry_uses_resolved_owner_shutdown_fence () =
  with_workspace
  @@ fun config ->
  let source_keeper = "schedule-transfer-source" in
  let target_keeper = "schedule-transfer-target" in
  let base_path = config.Workspace_utils.base_path in
  let source_ledger = reaction_ledger_dir ~base_path ~keeper_name:source_keeper in
  mkdir_p (Filename.dirname source_ledger);
  write_empty_file source_ledger;
  ignore (persist_keeper_meta config source_keeper : Keeper_meta_contract.keeper_meta);
  let request =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"resolved-owner-fence"
      ~keeper_name:source_keeper
  in
  let first = tick_ok config ~now:201.0 in
  check string "first dispatch remains retryable" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd first.dispatches).status);
  Sys.remove source_ledger;
  mkdir_p source_ledger;
  let selection = pending_selection_exn ~base_path ~keeper_name:source_keeper in
  let target_meta = persist_keeper_meta config target_keeper in
  let transfer : Keeper_registry_event_queue.accepted_transfer =
    { source = selection.source
    ; source_incarnation = selection.admitted_revision
    ; operator_operation_id = "resolved-owner-fence-transfer"
    ; from_keeper = source_keeper
    ; to_keeper = target_keeper
    ; target_trace_id = target_meta.runtime.trace_id
    }
  in
  (match
     Keeper_registry_event_queue.transfer_pending_accepted_result
       ~base_path
       source_keeper
       ~applied_at:201.5
       ~transfer
   with
   | Ok (Keeper_registry_event_queue.Transition_applied _) -> ()
   | Ok (Keeper_registry_event_queue.Transition_already_applied _) ->
     fail "first resolved-owner transfer was already applied"
   | Ok
       (Keeper_registry_event_queue.Transition_committed_followup_failed
          { detail; _ }) ->
     fail detail
   | Error detail ->
     fail (Keeper_registry_event_queue.transfer_pending_error_to_string detail));
  (match
     Keeper_event_queue_recovery.project_owner_result
       ~base_path
       ~keeper_name:source_keeper
   with
   | Ok Keeper_event_queue_recovery.Transition_converged -> ()
   | Ok _ -> fail "resolved-owner transfer projection did not converge"
   | Error error ->
     fail (Keeper_event_queue_recovery.projection_error_to_string error));
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path
       ~keeper_name:target_keeper
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Keeper_shutdown_intake_fence.Already_reserved _ ->
     fail "fresh target shutdown fence was already reserved");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Keeper_shutdown_intake_fence.rollback_shutdown
           ~base_path
           ~keeper_name:target_keeper
           ~operation_id
         : Keeper_shutdown_intake_fence.rollback_result))
    (fun () ->
       let retried = tick_ok config ~now:202.0 in
       (match retried.dispatches with
        | [ { status = Schedule_runner.Dispatch_failed
            ; error = Some detail
            ; _
            } ] ->
          check string
            "retry reports the resolved owner fence"
            (Printf.sprintf
               "retryable schedule dispatch failure: scheduled keeper wake rejected by shutdown fence keeper=%s operation=%s; schedule returned to due for retry"
               target_keeper
               (Keeper_shutdown_types.Operation_id.to_string operation_id))
            detail
        | _ -> fail "transferred retry bypassed the resolved owner fence");
       check int "target occurrence remains durable" 1
         (Keeper_registry_event_queue.snapshot ~base_path target_keeper
          |> Keeper_event_queue.length);
       match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
       | Some stored ->
         check string "resolved-owner fence leaves retry due" "due"
           (Schedule_domain.schedule_status_to_string stored.status)
       | None -> fail "resolved-owner schedule disappeared")
;;

let test_shutdown_join_waits_for_inflight_schedule_intake () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let signal =
    match Schedule_runner.tick ~pending_settlements:[] config ~now:201.0
      ~retention_days:Schedule_store.terminal_schedule_retention_days with
    | Ok { emitted = [ signal ]; _ } -> signal
    | Ok _ -> fail "expected one durable schedule signal"
    | Error error -> fail (Schedule_runner.tick_failure_to_string error)
  in
  let running =
    match
      Schedule_store.start_due_candidate
        config
        ~now:201.5
        ~candidate:request
    with
    | Ok started -> started.request
    | Error error -> fail (Schedule_store.store_error_to_string error)
  in
  let intake_started, intake_started_u = Eio.Promise.create () in
  let release_intake, release_intake_u = Eio.Promise.create () in
  let join_completed, join_completed_u = Eio.Promise.create () in
  Eio.Fiber.both
    (fun () ->
       match
         Server_schedule_consumers.consumer.dispatch
           config
           ~now:202.0
           signal
           running
           ~commit_acceptance:(fun _detail ->
             Eio.Promise.resolve intake_started_u ();
             Eio.Promise.await release_intake;
             Error
               (Schedule_runner.Retryable_dispatch_failure
                  "test releases schedule acceptance"))
       with
       | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
       | Error (Schedule_runner.Occurrence_dispatch_rejection detail)
       | Error (Schedule_runner.Terminal_dispatch_rejection detail) ->
         fail ("schedule intake became terminal: " ^ detail)
       | Ok _ -> fail "test acceptance unexpectedly committed")
    (fun () ->
       Eio.Promise.await intake_started;
       (match
          Keeper_shutdown_intake_fence.begin_shutdown
            ~base_path
            ~keeper_name
            ~operation_id
        with
        | Keeper_shutdown_intake_fence.Reserved _ -> ()
        | Keeper_shutdown_intake_fence.Already_reserved _ ->
          fail "fresh shutdown fence was already reserved");
       Fun.protect
         ~finally:(fun () ->
           ignore
             (Keeper_shutdown_intake_fence.rollback_shutdown
                ~base_path
                ~keeper_name
                ~operation_id
              : Keeper_shutdown_intake_fence.rollback_result))
         (fun () ->
            Eio.Fiber.both
              (fun () ->
                 Keeper_shutdown_intake_fence.await_idle_after_shutdown
                   ~base_path
                   ~keeper_name;
                 Eio.Promise.resolve join_completed_u ())
              (fun () ->
                 Eio.Fiber.yield ();
                 check bool "shutdown join waits for durable intake" true
                   (Option.is_none (Eio.Promise.peek join_completed));
                 Eio.Promise.resolve release_intake_u ();
                 Eio.Promise.await join_completed)))
;;

let suites =
  [ ( "cancellation and withdrawal"
    , [ test_case
            "one call cancels every pending occurrence of a schedule"
            `Quick
            test_one_call_cancels_every_pending_occurrence_of_a_schedule
      ; test_case "reused schedule id does not match pruned terminal receipt"
            `Quick
            test_reused_schedule_id_does_not_match_pruned_terminal_receipt
      ; test_case "keeper purge cancels future schedule intent" `Quick
            test_keeper_purge_cancels_future_schedule_intent
      ; test_case "cancelled schedule enqueued wake leaves queue at cancel boundary"
            `Quick
            test_cancelled_schedule_enqueued_wake_is_removed_at_cancel_boundary
      ; test_case
            "schedule cancel tool withdraws the queued wake and stores the cancellation"
            `Quick
            test_schedule_cancel_tool_withdraws_the_queued_wake_and_stores_the_cancellation
      ; test_case
            "schedule cancel mid-turn withdraws the running turn's wake"
            `Quick
            test_schedule_cancel_mid_turn_withdraws_the_running_turns_wake
      ; test_case
            "retirement cancel withdraws the wake a failed turn left pending"
            `Quick
            test_retirement_cancel_withdraws_the_wake_a_failed_turn_left_pending
      ; test_case "dispatch drops a wake withdrawn after intake" `Quick
            test_dispatch_drops_a_wake_withdrawn_after_intake
      ; test_case "a mid-turn withdrawal preserves the boundary in either batch order" `Quick
            test_withdrawal_after_dispatch_keeps_the_next_boundary
      ; test_case "a replacement fences one receipt without suppressing a sibling" `Quick
            test_turn_batch_fences_reprioritized_schedule
      ; test_case "ordinary writes respect current and archived dispositions" `Quick
            test_ordinary_admission_respects_schedule_history
      ; test_case "only confirmed receipts can serve a schedule" `Quick
            test_schedule_receipts_and_incomplete_terminals
      ; test_case "withdrawal skips an entry a turn settled first" `Quick
            test_withdrawal_skips_an_entry_a_turn_settled_first
      ; test_case "shutdown fence rejects schedule intake before enqueue" `Quick
            test_shutdown_fence_rejects_schedule_intake_before_enqueue
      ; test_case "fenced purge settles on the first tick after its blocker is repaired"
            `Quick
            test_fenced_purge_settles_on_the_first_tick_after_its_blocker_is_repaired
      ; test_case "delivered purge releases only its own fence" `Quick
            test_delivered_purge_releases_only_its_own_fence
      ; test_case "shutdown fence covers direct durable queue producers" `Quick
            test_shutdown_fence_covers_direct_durable_queue_producers
      ; test_case "transferred retry uses resolved owner shutdown fence" `Quick
            test_transferred_retry_uses_resolved_owner_shutdown_fence
      ; test_case "shutdown join waits for in-flight schedule intake" `Quick
            test_shutdown_join_waits_for_inflight_schedule_intake
      ] )
  ]
