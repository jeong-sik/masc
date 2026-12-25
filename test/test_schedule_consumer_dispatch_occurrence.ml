open Alcotest
open Masc
open Test_schedule_consumer_dispatch_fixture

let with_retry_source f =
  with_workspace @@ fun config ->
  let request = create_keeper_wake_schedule config in
  let base_path = config.Workspace_utils.base_path in
  let stimulus_id = Schedule_occurrence_id.make ~schedule_id:request.schedule_id
      ~schedule_instance_id:request.schedule_instance_id ~due_at:request.due_at
      ~payload_digest:(Schedule_domain.payload_digest request.payload)
    |> Schedule_occurrence_id.to_string in
  let keeper_name, source =
    match Keeper_schedule_input.for_occurrence ~request
        ~occurrence_id:stimulus_id ~due_at:request.due_at ~arrived_at:201. with
    | Ok pair -> pair
    | Error detail -> fail detail in
  let wake = match Keeper_event_queue.scheduled_wake source with
    | None -> fail "expected keeper wake"
    | Some wake -> wake in
  let enqueue row =
    match Keeper_event_queue_persistence.enqueue_stimulus_if_absent_result
        ~base_path ~keeper_name row with
    | Ok Enqueued -> ()
    | Error message -> fail message
    | Ok Already_present -> fail "expected a new row in the fixture" in
  let accept () =
    Server_schedule_consumers.accept_keeper_wake_occurrence ~base_path ~keeper_name
      ~expected_owner:keeper_name ~stimulus_id ~now:202. ~wake {source with arrived_at = 202.} in
  f ~base_path ~keeper_name ~source ~wake ~enqueue ~accept

let test_invalid_replacement ?(now=202.) ?(seed=true) ~declared ~enqueued ~arrival () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept:_ ->
  let earlier = {wake with occurrence_id="previous"} in
  let pending = {source with post_id=earlier.occurrence_id; payload=Schedule_due earlier} in
  let before =
    if seed then (
      enqueue pending;
      [pending_selection_exn ~base_path ~keeper_name])
    else []
  in
  let request = {wake with due_at=declared} in
  let replacement = {source with arrived_at=arrival; payload=Schedule_due {wake with due_at=enqueued}} in
  let result = Server_schedule_consumers.accept_keeper_wake_occurrence ~base_path ~keeper_name
      ~expected_owner:keeper_name ~stimulus_id:source.post_id ~now ~wake:request replacement in
  let rows = match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
    | Ok selections -> selections
    | Error msg -> fail msg in
  check bool "invalid request leaves pending occurrences unchanged" true (rows = before);
  check bool "invalid replacement received no acceptance" true (Result.is_error result)

let restore_schedule_row ~base_path ~keeper_name source =
  match Keeper_event_queue_persistence.For_testing.checkpoint_with_sync ~base_path ~keeper_name
      ~sync:Fs_compat.sync_file_and_parent_strict (`Add source) with
  | Ok () -> ()
  | Error reason -> fail reason

let test_blank_wake () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept:_ ->
  enqueue source;
  let prior = pending_selection_exn ~base_path ~keeper_name in
  List.iter (fun occurrence_id ->
    let request = {wake with occurrence_id} in
    let next = {source with post_id=occurrence_id; payload=Schedule_due request} in
    let accepted = Server_schedule_consumers.accept_keeper_wake_occurrence
        ~base_path ~keeper_name ~expected_owner:keeper_name ~stimulus_id:occurrence_id
        ~now:205. ~wake:request next in
    check bool "blank occurrence cannot replace an earlier wake" true (Result.is_error accepted);
    check bool "the previous occurrence is untouched" true
      (prior = pending_selection_exn ~base_path ~keeper_name)) [""; "  "]

let test_changed_post () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept:_ ->
  let module P = Keeper_event_queue_persistence in
  let require = function Ok value -> value | Error reason -> fail reason in
  enqueue source;
  check int "the original was withdrawn" 1
    (Keeper_registry_event_queue.cancel_scheduled_wakes_result ~base_path keeper_name
       ~applied_at:202. ~schedule_ids:[wake.schedule_id] ~reason:"withdraw" |> require);
  let altered = {source with post_id="different"} in
  restore_schedule_row ~base_path ~keeper_name altered;
  let selected = pending_selection_exn ~base_path ~keeper_name in
  let sibling = batch_wake ~schedule_id:"independent" ~occurrence_id:"sibling" in
  enqueue sibling;
  P.For_testing.reset_snapshot_cache_for_testing ();
  let view = P.delivery_view_result ~base_path ~keeper_name ~order:`Intake |> require in
  check bool "only the mismatched identity is in dispute" true
    (List.map fst view.held = [selected]
     && List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source)
          view.deliverable = [sibling]);
  check bool "a new post cannot spend the original payload" true
    (Result.is_error (P.terminalize_pending_turn_completed_result ~base_path ~keeper_name
      ~selection:selected ~applied_at:203. ()));
  check bool "the scheduler also withholds the mismatched identity" true
    (Result.is_error (Schedule_wake_evidence.resolve
      ~base_path ~keeper_name ~stimulus_id:altered.post_id))

let test_schedule_admission_address () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept:_ ->
  let module P = Keeper_event_queue_persistence in
  let different = {source with post_id="different"} in
  let absent = {source with post_id=""; payload=Schedule_due {wake with occurrence_id=""}} in
  let routed = {source with payload=Schedule_due {wake with occurrence_id="";
    result_delivery=Some (radio_channel ())}} in
  List.iter (fun row ->
    check bool "ordinary insertion refuses a broken reference" true
      (Result.is_error (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name row));
    check bool "queue replacement checks a new reference" true
      (Result.is_error (P.update_result ~base_path ~keeper_name (fun queue ->
        Keeper_event_queue.enqueue queue row)));
    let transfer : P.accepted_transfer = {source=row; source_incarnation=1L; from_keeper="source";
      to_keeper=keeper_name; target_trace_id=Result.get_ok (Keeper_id.Trace_id.of_string "to");
      operator_operation_id="transfer"} in
    check bool "transfer preflight checks the receiving source" true
      (Result.is_error (P.check_fresh_transfer_result ~base_path ~keeper_name ~transfer
        ~history:(Keeper_reaction_ledger.transfer_history ~base_path ~keeper_name))))
      [different; absent; routed];
  enqueue source;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  check bool "a bare ACK cannot erase a schedule's history" true
    (Result.is_error (P.ack_pending_result ~base_path ~keeper_name ~selection ()));
  check bool "guarded bare ACK also needs a terminal receipt" true
    (Result.is_error (P.ack_pending_unless_result ~base_path ~keeper_name ~selection
       ~withhold:(fun () -> Ok None) ()));
  check bool "the selection can still be completed" true
    (pending_selection_exn ~base_path ~keeper_name = selection);
  check_turn_acked "completion through the schedule transition"
    (complete_turn ~base_path ~keeper_name ~applied_at:205.0 selection)

let test_conflicting_wake ~terminal change () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept ->
  let changed = change wake in
  let altered = {source with payload = Schedule_due changed} in
  if String.equal wake.occurrence_id changed.occurrence_id then enqueue altered
  else restore_schedule_row ~base_path ~keeper_name altered;
  if terminal then (
    let selection = pending_selection_exn ~base_path ~keeper_name in
    match Keeper_registry_event_queue.terminalize_pending_turn_completed_result
        ~base_path keeper_name ~selection ~applied_at:201.5 with
    | Ok (Turn_source_acked (Acked _)) -> ()
    | _ -> fail "expected terminal source");
  (match accept () with
   | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
   | _ -> fail "another scheduled payload cannot authorize acceptance");
  match Keeper_reaction_ledger.event_queue_reaction_evidence_result
          ~base_path ~keeper_name ~stimulus_id:source.post_id with
  | Ok (Evidence_complete evidence) -> check bool "no false stimulus repair" false evidence.stimulus_seen
  | _ -> fail "unreadable fixture ledger"

let new_destination (wake : Keeper_event_queue.scheduled_wake) =
  match Keeper_continuation_channel.dashboard ~thread_id:"changed-thread" with
  | Ok channel -> {wake with result_delivery = Some channel}
  | Error detail -> fail detail

let different_priority (source : Keeper_event_queue.stimulus) =
  { source with urgency = (match source.urgency with Immediate -> Low | Normal | Low -> Immediate) }

let test_duplicate_pending_priority () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept ->
  enqueue source;
  let other = different_priority source in
  check bool "new producers cannot create two priorities" true
    (Result.is_error (Keeper_event_queue_persistence.enqueue_stimulus_if_absent_result
       ~base_path ~keeper_name other));
  (* The resolver still has to handle snapshots from earlier producers. *)
  (match Keeper_event_queue_persistence.For_testing.checkpoint_with_sync
           ~sync:Fs_compat.sync_file_and_parent_strict ~base_path ~keeper_name (`Add other) with
   | Ok () -> ()
   | Error detail -> fail detail);
  let sibling = {source with post_id = "independent";
      payload = Schedule_due {wake with occurrence_id = "independent"}} in
  enqueue sibling;
  let view = match Keeper_event_queue_persistence.delivery_view_result
          ~base_path ~keeper_name ~order:`Intake with
    | Ok view -> view
    | Error message -> fail message in
  check int "both generations withheld" 2 (List.length view.held);
  let module P = Keeper_event_queue_persistence in
  let load () = match P.pending_selections_result ~base_path ~keeper_name with
    | Ok rows -> rows | Error detail -> fail detail in
  let before = load () and published = ref false in
  let chosen = List.find (fun (s : Keeper_event_queue_state.pending_selection) ->
    s.source = source) before in
  check bool "a queue replacement cannot erase a held neighbor" true
    (Result.is_error (P.update_result ~base_path ~keeper_name
      ~after_commit:(fun () -> published := true)
      (fun _ -> Keeper_event_queue.enqueue (Keeper_event_queue.enqueue
        Keeper_event_queue.empty source) sibling)));
  check bool "changing the priority cannot erase a held neighbor" true
    (Result.is_error (P.reprioritize_pending_result ~base_path ~keeper_name
      ~after_commit:(fun _ -> published := true) ~selection:chosen ~urgency:other.urgency ()));
  P.For_testing.reset_snapshot_cache_for_testing ();
  check bool "no priority change was published" false !published;
  check bool "both priorities and the sibling survive" true (before = load ());
  check bool "only the independent schedule remains actionable" true
    (List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source)
        view.deliverable = [sibling]);
  let resolve stimulus_id = Schedule_wake_evidence.resolve
      ~base_path ~keeper_name ~stimulus_id in
  check bool "duplicate priorities are not one entry" true (Result.is_error (resolve source.post_id));
  (match resolve sibling.post_id with
   | Ok (Pending_at {source; _}) -> check bool "unrelated post is still usable" true (source = sibling)
   | _ -> fail "duplicate priorities blocked unrelated work");
  match accept () with
  | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
  | _ -> fail "two pending entries for one occurrence cannot authorize acceptance"

let test_retry_compatible ~old () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept ->
  let stored =
    if old then {source with payload = Schedule_due {wake with occurrence_id = ""}}
    else different_priority source in
  enqueue stored;
  enqueue {post_id = "unrelated"; urgency = Low; arrived_at = infinity; payload = Bootstrap};
  (match accept () with
   | Ok (Already_pending name) -> check string "owner unchanged" keeper_name name
   | _ -> fail "retry lost an existing compatible pending wake");
  match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
  | Ok [first; second] ->
    check bool "preserve exact original source" true (first.source = stored);
    check bool "unrelated arrival untouched" true (Float.is_infinite second.source.arrived_at)
  | _ -> fail "retry rewrote the pending entries"

let test_retry_dashboard_source () =
  with_workspace @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  ignore (tick_ok config ~now:201. |> single_occurrence_id);
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let urgency = (different_priority selection.source).urgency in
  (match Keeper_registry_event_queue.reprioritize_pending_result ~base_path keeper_name
           ~selection ~urgency with
   | Ok _ -> ()
   | Error detail -> fail detail);
  let status () =
    let row = schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id in
    Yojson.Safe.Util.(row |> member "keeperQueueEvidence" |> member "status" |> to_string) in
  check string "dashboard accepts a changed priority" "MATCHED_PENDING" (status ());
  let updated = pending_selection_exn ~base_path ~keeper_name in
  let wake = Option.get (Keeper_event_queue.scheduled_wake updated.source) in
  (* Exercise pre-upgrade and damaged queue snapshots independently of
     the admission rules that now prevent replacing a scheduled source. *)
  let overwrite payload =
    let module P = Keeper_event_queue_persistence in
    let path =
      match files_named base_path P.snapshot_filename with
      | [ path ] -> path
      | _ -> fail "expected one queue snapshot"
    in
    let state = match P.load_state_result ~base_path ~keeper_name with
      | Ok state -> state
      | Error detail -> fail detail in
    let queue = Keeper_event_queue.enqueue Keeper_event_queue.empty
        {updated.source with payload = Schedule_due payload} in
    write_file path (Keeper_event_queue_snapshot_codec.encode_state
                       (Keeper_event_queue_state.with_pending queue state));
    P.For_testing.reset_snapshot_cache_for_testing ()
  in
  overwrite {wake with occurrence_id = ""};
  check string "dashboard recognizes pre-upgrade occurrence" "MATCHED_PENDING" (status ());
  overwrite (new_destination wake);
  check string "dashboard rejects a changed recipient" "EVIDENCE_INVALID" (status ())

let test_interval_retry ~nested () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace_utils.base_path and keeper_name = "schedule-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config in
  let dispatch _ ~now (signal : Schedule_runner.wake_signal)
        (request : Schedule_domain.schedule_request) ~commit_acceptance:_ =
    let occurrence_id = Schedule_occurrence_id.to_string signal.occurrence_id in
    let source = match Keeper_schedule_input.for_occurrence
          ~request ~occurrence_id ~due_at:request.due_at ~arrived_at:now with
      | Ok (_, source) -> source
      | Error detail -> fail detail in
    let wake = Option.get (Keeper_event_queue.scheduled_wake source) in
    let stored = {source with payload = Schedule_due {wake with occurrence_id = nested}} in
    restore_schedule_row ~base_path ~keeper_name stored;
    Error (Schedule_runner.Retryable_dispatch_failure "before acceptance") in
  let consumer = { Server_schedule_consumers.consumer with Schedule_runner.dispatch } in
  let first = tick_ok ~consumer config ~now:201. in
  let id = single_occurrence_id first in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  check string "the enclosing post identifies this occurrence" id selection.source.post_id;
  let retry = tick_ok config ~now:202. in
  check int "the current occurrence is never held as a predecessor" 0 (List.length retry.held);
  check int "no second signal" 0 (List.length retry.emitted);
  check bool "selection survived the retry" true
    (selection = pending_selection_exn ~base_path ~keeper_name);
  let result = match retry.dispatches with [result] -> result | _ -> fail "expected one retry" in
  check string "the same occurrence was retried" id (Schedule_occurrence_id.to_string result.occurrence_id);
  if String.equal nested "" then (
    check bool "legacy delivery accepted" true (result.status = Schedule_runner.Dispatch_succeeded);
    let advanced = Option.get (Schedule_store.get_schedule config ~schedule_id:request.schedule_id) in
    check (float 0.001) "next due" 260. advanced.due_at;
    let next = tick_ok config ~now:261. in
    check int "the following occurrence still waits" 1 (List.length next.held);
    check int "nothing fired past the old source" 0 (List.length next.emitted))
  else
    check bool "a contradictory id must reach the retryable failure path" true
      (result.status = Schedule_runner.Dispatch_failed)

let suites =
  [ ( "occurrence_source"
    , [ test_case "nonfinite due time cannot supersede" `Quick
            (test_invalid_replacement ~declared:infinity ~enqueued:infinity ~arrival:202.)
      ; test_case "nonfinite arrival cannot supersede" `Quick
            (test_invalid_replacement ~declared:200. ~enqueued:200. ~arrival:infinity)
      ; test_case "nonfinite cancellation time cannot supersede" `Quick
            (test_invalid_replacement ~now:infinity ~declared:200. ~enqueued:200. ~arrival:202.)
      ; test_case "an empty queue cannot admit an invalid dispatch time" `Quick
            (test_invalid_replacement ~seed:false ~now:infinity ~declared:200. ~enqueued:200. ~arrival:202.)
      ; test_case "different due time representations cannot supersede" `Quick
            (test_invalid_replacement ~declared:0. ~enqueued:(-0.) ~arrival:202.)
      ; test_case "pending message conflict" `Quick
            (test_conflicting_wake ~terminal:false (fun w -> {w with message = "other"}))
      ; test_case "completed message conflict" `Quick
            (test_conflicting_wake ~terminal:true (fun w -> {w with message = "other"}))
      ; test_case "reject blank ids before superseding a wake" `Quick test_blank_wake
      ; test_case "a restored wake cannot change its post" `Quick test_changed_post
      ; test_case "insertion and retirement need the same address" `Quick test_schedule_admission_address
      ; test_case "nested occurrence conflicts with the enclosing post" `Quick
            (test_conflicting_wake ~terminal:false (fun w -> {w with occurrence_id = "other"}))
      ; test_case "different result destination" `Quick
            (test_conflicting_wake ~terminal:false new_destination)
      ; test_case "different priorities are ambiguous" `Quick test_duplicate_pending_priority
      ; test_case "pre-upgrade row beside a nonfinite source" `Quick
            (test_retry_compatible ~old:true)
      ; test_case "priority change beside a nonfinite source" `Quick
            (test_retry_compatible ~old:false)
      ; test_case "dashboard and retry compare the same source" `Quick test_retry_dashboard_source
      ; test_case "legacy interval retry before the next due" `Quick (test_interval_retry ~nested:"")
      ; test_case "conflicting interval id reaches dispatch" `Quick (test_interval_retry ~nested:"bad")
      ] )
  ]
