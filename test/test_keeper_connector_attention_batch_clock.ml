open Alcotest
open Masc
open Test_keeper_connector_attention_batch_fixture

module Q = Keeper_event_queue

let test_scheduled_continuation_withdrawal_and_reinsertion () =
  with_ctx "schedule-continuation-withdraw" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Batch = Keeper_heartbeat_source_batch in
    let require = function Ok value -> value | Error detail -> fail detail in
    let original = scheduled_wake_stimulus ~occurrence:1 ~arrived_at:1. in
    enqueue_exn ~base_path keeper_name original;
    let intake () = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    let captured = (intake ()).source_batch in
    Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
      ~base_path ~keeper_name (Batch.selections captured) |> require;
    check bool "checkpoint cannot ACK scheduled work" false
      (List.exists (fun (s : Keeper_event_queue_state.pending_selection) ->
         Keeper_heartbeat_loop.For_testing.checkpoint_source_may_ack s.source.payload)
         (Batch.selections captured));
    let cancelled = Keeper_registry_event_queue.cancel_scheduled_wakes_result
      ~base_path keeper_name ~applied_at:20. ~schedule_ids:["schedule-batch"]
      ~reason:"owned fixture cancellation" |> require in
    check int "cancellation withdraws the retained occurrence" 1 cancelled;
    Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
      ~base_path ~keeper_name (Batch.selections captured) |> require;
    Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
    check int "cold intake does not resurrect cancelled work" 0
      (Batch.count (intake ()).source_batch);
    let validate batch = Batch.validate ~diagnostic:None
      ~standing:(fun selection -> Keeper_registry_event_queue.admitted_selection_standing_result
        ~base_path keeper_name ~selection) batch in
    let admitted, withdrawn = validate captured |> require in
    check int "absent cancelled source is no longer admitted" 0 (Batch.count admitted);
    check int "absent cancelled source is explicitly withdrawn" 1 (List.length withdrawn);
    check bool "an ordinary enqueue cannot reopen a cancellation" true
      (Result.is_error
         (Keeper_registry_event_queue.enqueue_durable_result ~base_path keeper_name original));
    (* A snapshot written by an earlier producer can contain this
       replacement. The captured turn still has no authority over it. *)
    Keeper_event_queue_persistence.For_testing.checkpoint_with_sync
      ~base_path ~keeper_name ~sync:Fs_compat.sync_file_and_parent_strict
      (`Add original) |> require;
    let reinserted = Keeper_registry_event_queue.pending_selections_result
      ~base_path keeper_name |> require in
    check int "reinserted occurrence is pending once" 1 (List.length reinserted);
    (match validate captured with
     | Error detail ->
       check string "replacement strictly rejects old incarnation authority"
         "event queue pending selection incarnation changed" detail
     | Ok _ -> fail "reinserted source accepted old incarnation authority");
    (match Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
        ~base_path ~keeper_name (Batch.selections captured) with
     | Error _ -> ()
     | Ok () -> fail "checkpoint retention accepted the replaced incarnation");
    Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
    let current = Keeper_registry_event_queue.pending_selections_result
      ~base_path keeper_name |> require in
    check bool "stale validation leaves the exact replacement pending" true
      (current = reinserted);
    let module P = Keeper_event_queue_persistence in
    let module Queue = Keeper_registry_event_queue in
    let replacement = match current with [s] -> s | _ -> fail "expected one replacement" in
    let close selection =
      Queue.terminalize_pending_turn_completed_result ~base_path keeper_name ~selection
        ~applied_at:30. in
    let held () =
      P.For_testing.reset_snapshot_cache_for_testing ();
      check bool "operator can still see the held row" true
        (Queue.pending_selections_result ~base_path keeper_name |> require = current);
      check int "conflict does not become a new turn" 0 (Batch.count (intake ()).source_batch);
      check bool "no immediate wake loop" false
        (Keeper_heartbeat_loop.For_testing.pending_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack:false);
      check bool "a turn captured before upgrade must recheck" true
        (Result.is_error (validate (Batch.of_selections current)));
      check bool "checkpoint cannot retain a conflicting generation" true
        (Result.is_error (Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
                            ~base_path ~keeper_name current));
      check bool "a stale worker cannot finish it" true (Result.is_error (close replacement));
      check bool "a plain ACK cannot remove the evidence" true
        (Result.is_error (Queue.ack_pending_result ~base_path keeper_name ~selection:replacement));
      let before = P.load_state_result ~base_path ~keeper_name |> require in
      check int "no conflicting transition in the outbox" 0
        (List.length (Keeper_event_queue_state.transition_outbox before))
    in
    held ();
    List.iter (fun occurrence ->
      let next = scheduled_wake_stimulus ~occurrence ~arrived_at:(float_of_int occurrence +. 20.) in
      enqueue_exn ~base_path keeper_name next;
      let batch = (intake ()).source_batch in
      check bool "only the independent occurrence reaches the prompt" true
        (Batch.stimuli batch = [next]);
      let selected = match Batch.selections batch with
        | [s] -> s | _ -> fail "expected one ready sibling" in
      (match close selected with
       | Ok (Queue.Turn_source_acked (Queue.Acked _)) -> ()
       | Error message -> fail message
       | Ok _ -> fail "an unrelated terminal could not project");
      held ())
      [2; 3])
;;

let test_clock_after_settlement () =
  let module Loop = Keeper_heartbeat_loop.For_testing in
  let module Queue = Keeper_registry_event_queue in
  let require = function Ok x -> x | Error detail -> fail detail in
  with_ctx "retained-clock" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let schedule = scheduled_wake_stimulus ~occurrence:1 ~arrived_at:Float.infinity in
    let wake = { schedule with arrived_at = 1. } in
    let damaged = { wake with post_id = "damaged"; arrived_at = Float.nan; payload = Q.Bootstrap } in
    let valid = { damaged with post_id = "ready"; arrived_at = 3. } in
    let row : Q.task_outcome =
      { to_task_id = "old"; to_verification_id = "verification"; to_producer = " old "
      ; to_authority = Masc_domain.Human_operator {operator_id = "judge"} } in
    let legacy = { valid with post_id = Q.task_outcome_post_id row; payload = Q.Task_outcome row } in
    List.iter (enqueue_exn ~base_path keeper_name) [wake; damaged; legacy; valid];
    let decisions () =
      Loop.pending_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack:false,
      Loop.pending_at_tick_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack:false
    in
    check (pair bool bool) "a healthy Immediate input still wakes" (true, true) (decisions ());
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta in
    let selection = match Keeper_heartbeat_source_batch.selections intake.source_batch with
      | [entry] when entry.source = valid -> entry
      | _ -> fail "expected the only healthy input" in
    ignore (require (Queue.terminalize_pending_turn_completed_result
                       ~base_path keeper_name ~selection ~applied_at:4.));
    Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
    check (pair bool bool) "damaged inputs cannot request a follow-up or a tick"
      (false, false) (decisions ());
    check int "bad times and the ambiguous producer stay durable" 3
      (List.length (require (Queue.pending_selections_result ~base_path keeper_name))))
;;

(* The owner may put a schedule on their own Keeper, and a schedule opens no
   turn on a person's Runtime ([Keeper_person_wake]). Its row stays queued, so
   it must not ask for cycle after cycle, and a group must not see the Keeper
   as busy for as long as the row is there. What a cycle is started for is the
   decision's own case (test_keeper_lifecycle_global_gate). *)
let test_a_row_that_opens_no_turn_asks_for_no_cycle () =
  with_ctx "schedule-at-a-persons" (fun ~base_path ~keeper_name ~meta:_ ~ctx ->
    enqueue_exn ~base_path keeper_name (scheduled_wake_stimulus ~occurrence:1 ~arrived_at:1.);
    let decisions () =
      let module Loop = Keeper_heartbeat_loop.For_testing in
      [ "follow-up", Loop.pending_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack:false
      ; "tick", Loop.pending_at_tick_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack:false
      ; ( "busy"
        , match Patchbay_group_rosters.keeper_status ~base_path keeper_name with
          | Patchbay_engine.Member_busy -> true
          | Patchbay_engine.Member_idle -> false
          | Patchbay_engine.Member_stopped -> fail "the Keeper of this case runs" )
      ]
    in
    let each answer = [ "follow-up", answer; "tick", answer; "busy", answer ] in
    check (list (pair string bool)) "an operator's Keeper has work to run" (each true)
      (decisions ());
    Masc_test_rbac_fixture.with_fixture ~base_path (fun people ->
      Masc_test_rbac_fixture.create_person_keeper people ~owner:people.worker_user_id
        ~keeper_id:"reviewer" ~engine_name:keeper_name;
      check (list (pair string bool)) "a person's Keeper has none" (each false)
        (decisions ())))
;;

(* The same rule for a cable. A patch without authority over a person's Keeper
   leaves its row queued, and the row asks for nothing. *)
let test_a_cable_without_authority_asks_for_no_cycle () =
  let cable id ~admitted : Q.stimulus =
    let event : Q.patchbay_event =
      { pe_event_id = "webhook:" ^ String.make 64 id
      ; pe_sentence = "The add-on live committed an output."
      ; pe_operator_summary = None
      ; pe_outcome = None
      ; pe_receiver_admitted = admitted
      ; pe_cue = None
      }
    in
    { post_id = Q.patchbay_event_post_id event
    ; urgency = Q.Immediate
    ; arrived_at = 1.
    ; payload = Q.Patchbay_event event
    }
  in
  with_ctx "cable-at-a-persons" (fun ~base_path ~keeper_name ~meta:_ ~ctx ->
    let waiting () =
      Keeper_heartbeat_loop.For_testing.pending_stimulus_remains ~ctx ~keeper_name
        ~waiting_for_slack:false
    in
    enqueue_exn ~base_path keeper_name (cable 'e' ~admitted:false);
    check bool "an operator's Keeper starts for it" true (waiting ());
    Masc_test_rbac_fixture.with_fixture ~base_path (fun people ->
      Masc_test_rbac_fixture.create_person_keeper people ~owner:people.worker_user_id
        ~keeper_id:"reviewer" ~engine_name:keeper_name;
      check bool "a person's Keeper does not" false (waiting ());
      enqueue_exn ~base_path keeper_name (cable 'f' ~admitted:true);
      check bool "it starts for the owner's patch behind it" true (waiting ())))
;;

let test_checkpoint_releases_a_withdrawn_schedule () =
  let module Loop = Keeper_heartbeat_loop in
  let module Batch = Keeper_heartbeat_source_batch in
  let module Queue = Keeper_registry_event_queue in
  let require = function Ok x -> x | Error detail -> fail detail in
  let run ?(immediate = true) schedule_first admission =
    with_ctx "checkpoint-schedule-settlement" (fun ~base_path ~keeper_name ~meta ~ctx ->
      let schedule = scheduled_wake_stimulus ~occurrence:1
          ~arrived_at:(if schedule_first then 1. else 2.) in
      let attention : Q.stimulus =
        { post_id = "admitted-attention"; urgency = Immediate
        ; arrived_at = (if schedule_first then 2. else 1.); payload = Bootstrap }
      in
      let rows = if schedule_first then [schedule; attention] else [attention; schedule] in
      List.iter (enqueue_exn ~base_path keeper_name) rows;
      let intake () = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta in
      let admitted = (intake ()).source_batch in
      let ids = List.map (fun (source : Q.stimulus) -> source.post_id) in
      check (list string) "the dispatched batch has both inputs in order"
        (ids rows) (ids (Batch.stimuli admitted));
      let withdrawn () =
        Queue.cancel_scheduled_wakes_result ~base_path keeper_name ~applied_at:3.
          ~schedule_ids:["schedule-batch"] ~reason:"cancelled before checkpoint"
        |> require |> check int "one withdrawal" 1
      in
      (match admission with
       | `Retained -> ()
       | `Withdrawn -> withdrawn ()
       | `Reprioritized ->
         let change urgency =
           let selection = Queue.pending_selections_result ~base_path keeper_name |> require
             |> List.find (fun (s : Keeper_event_queue_state.pending_selection) ->
               String.equal s.source.post_id schedule.post_id) in
           ignore (Queue.reprioritize_pending_result ~base_path keeper_name
                     ~selection ~urgency |> require : int64)
         in
         change Q.Low;
         change schedule.urgency);
      (* A later ready source is already queued without a second wake hint. *)
      let follow =
        if immediate then scheduled_wake_stimulus ~occurrence:2 ~arrived_at:4.
        else board_distractor_stimulus ~post_id:"ambient-board" ~arrived_at:4.
      in
      enqueue_exn ~base_path keeper_name follow;
      let failures = ref [] and visits = ref [] in
      let record_failure message = failures := message :: !failures in
      let complete (selection : Keeper_event_queue_state.pending_selection) =
        visits := selection.source.post_id :: !visits;
        let result = Queue.terminalize_pending_turn_completed_result
            ~base_path keeper_name ~selection ~applied_at:5. in
        let terminal = Loop.turn_terminal_settlement ~label:"checkpoint" result in
        Option.iter record_failure terminal.queue_failure;
        Some terminal
      in
      let settled = Loop.For_testing.settle_checkpoint_batch
          ~base_path ~keeper_name ~record_failure ~complete (Batch.selections admitted) in
      check (list string) "only attention can be acknowledged" [attention.post_id] !visits;
      check bool "replacement is never mistaken for a withdrawal"
        (admission = `Reprioritized) (not (List.is_empty !failures));
      let released = Loop.batch_settled settled in
      check bool "only confirmed withdrawal releases the remaining batch"
        (admission = `Withdrawn) released;
      check bool "a checkpoint cannot certify the schedule" true
        (Loop.due_schedule_service_of_batch ~cycle_status:Loop.Turn_cycle_turn_succeeded
           settled = Loop.No_due_schedule_served);
      let reads = ref 0 in
      let starts = Loop.For_testing.next_cycle_starts_now
          ~after_failure:None ~rollover:Loop.No_rollover ~stimuli_acked:released
          ~pending_stimulus:(fun () ->
            incr reads;
            Loop.For_testing.pending_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack:false) in
      check bool "a settled batch still needs an immediate follow-up"
        (immediate && admission = `Withdrawn) starts;
      check int "inspect the next row exactly when released"
        (if admission = `Withdrawn then 1 else 0) !reads;
      Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
      let pending = Queue.pending_selections_result ~base_path keeper_name |> require in
      let remaining = List.map (fun (s : Keeper_event_queue_state.pending_selection) ->
        s.source.post_id, s.checkpoint_retentions) pending in
      let expected =
        match admission with
        | `Withdrawn -> [follow.post_id, 0]
        | `Retained -> [follow.post_id, 0; schedule.post_id, 1]
        | `Reprioritized -> [schedule.post_id, 0; follow.post_id, 0]
      in
      check (list (pair string int)) "only the original pending entry can rotate"
        expected remaining;
      if starts then
        check (list string) "only the successor runs next" [follow.post_id]
          (ids (Batch.stimuli (intake ()).source_batch)))
  in
  List.iter (fun order ->
    List.iter (run order) [`Withdrawn; `Retained; `Reprioritized];
    run ~immediate:false order `Withdrawn) [true; false]
;;

let test_checkpoint_after_schedule_supersession_preserves_live_sources () =
  with_ctx "schedule-superseded-checkpoint" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Batch = Keeper_heartbeat_source_batch in
    let module Persistence = Keeper_event_queue_persistence in
    let require = function Ok value -> value | Error detail -> fail detail in
    let original = scheduled_wake_stimulus ~occurrence:1 ~arrived_at:1. in
    let result : Q.stimulus =
      { post_id = "live-result"; urgency = Q.Immediate; arrived_at = 2.
      ; payload = Q.Delegate_completed
          { dc_operation_id = "live-result"; dc_keeper = "delegate"
          ; dc_terminal = Q.Delegate_replied "uncompleted result"
          ; dc_writers = None } } in
    List.iter (enqueue_exn ~base_path keeper_name) [original; result];
    let captured = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    let admitted = Batch.selections captured.source_batch in
    check int "the running turn admitted the old schedule and live result" 2
      (List.length admitted);
    let cancelled = Keeper_registry_event_queue.cancel_scheduled_wakes_result
      ~base_path keeper_name ~applied_at:3. ~schedule_ids:["schedule-batch"]
      ~reason:"superseded by the next occurrence" |> require in
    check int "the next occurrence withdraws the running schedule source" 1 cancelled;
    let successor = scheduled_wake_stimulus ~occurrence:2 ~arrived_at:4. in
    enqueue_exn ~base_path keeper_name successor;
    Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
      ~base_path ~keeper_name admitted |> require;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let pending = Persistence.pending_selections_result ~base_path ~keeper_name |> require in
    check (list string) "the successor runs before the retained live result"
      [successor.post_id; result.post_id]
      (List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id) pending);
    List.iter (fun (s : Keeper_event_queue_state.pending_selection) ->
      let expected = if s.source.post_id = result.post_id then 1 else 0 in
      check int "only the exact live admitted source counts the checkpoint"
        expected s.checkpoint_retentions) pending;
    let next = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    check (list string) "next intake retains both obligations without reviving the old schedule"
      [successor.post_id; result.post_id]
      (List.map (fun (s : Q.stimulus) -> s.post_id) (Batch.stimuli next.source_batch)))
;;

let test_checkpoint_retention_preserves_unsettled_sources () =
  with_ctx "connector-retention-settlement" (fun ~base_path ~keeper_name ~meta:_ ~ctx:_ ->
    let module Persistence = Keeper_event_queue_persistence in
    let require label = function
      | Ok value -> value
      | Error detail -> failf "%s: %s" label detail
    in
    let first = connector_attention_stimulus
      ~base_path ~keeper_name ~channel_id:"chan-retained"
      ~message_id:"first" ~arrived_at:1.0 ~content:"Still needs a reply" in
    let second = connector_attention_stimulus
      ~base_path ~keeper_name ~channel_id:"chan-retained"
      ~message_id:"second" ~arrived_at:2.0 ~content:"Independent pending reply" in
    let board = { (board_distractor_stimulus ~post_id:"board-retained" ~arrived_at:3.0)
                  with urgency=Q.Normal } in
    List.iter (enqueue_exn ~base_path keeper_name) [first; second; board];
    let pending () =
      Persistence.For_testing.reset_snapshot_cache_for_testing ();
      Persistence.pending_selections_result ~base_path ~keeper_name
      |> require "reload exact durable sources"
    in
    let original = pending () in
    let identities selections = List.map
      (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id)
      selections in
    (* The first yield and a run longer than the former count boundary must
       preserve the same requests. These are fixture observations, not gates. *)
    for cycle = 1 to 12 do
      Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
        ~base_path ~keeper_name (pending ())
      |> require "retain checkpointed conversation";
      let retained = pending () in
      check (list string) "yield retains every exact input identity"
        (identities original) (identities retained);
      List.iter (fun (selection : Keeper_event_queue_state.pending_selection) ->
        let expected = match selection.source.payload with
          | Q.Connector_attention _ -> cycle
          | _ -> 0 in
        check int "retention count survives a cold durable reload"
          expected selection.checkpoint_retentions)
        retained
    done;
    let retained = pending () in
    let selected = List.find
      (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id = first.post_id)
      retained in
    let (_ : Keeper_registry_event_queue.turn_ack_result) =
      Keeper_registry_event_queue.terminalize_pending_turn_completed_result
        ~base_path keeper_name ~applied_at:1000.0 ~selection:selected
      |> require "explicit completion settles the exact source" in
    check (list string) "completion leaves other outstanding inputs intact"
      [board.post_id; second.post_id] (identities (pending ())))
;;

let test_checkpoint_rotates_whole_connector_conversation_after_boundary () =
  Masc_test_deps.with_file_owned_values
    [ Env_config_keeper.KeeperAdmissionBounds.max_events_env_key, "2" ]
  @@ fun () ->
  with_ctx "checkpoint-conversation-rotation" (fun ~base_path ~keeper_name ~meta ~ctx ->
    (match Keeper_owner_registry.install_from_store
        ~sw:ctx.sw ~operation_runner:None ctx.config with
     | Ok _ -> ()
     | Error error -> fail (Keeper_owner_registry.install_error_to_string error));
    (match Keeper_owner_registry.create_meta ~base_path meta with
     | Ok (Some _) -> ()
     | Ok None -> fail "conversation rotation fixture metadata disappeared"
     | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
    let require = function Ok value -> value | Error detail -> fail detail in
    let make channel message arrived_at = connector_attention_stimulus
      ~base_path ~keeper_name ~channel_id:channel ~message_id:message ~arrived_at
      ~content:("Original content " ^ message) in
    let a1 = make "conversation-A" "a1" 1.
    and a2 = make "conversation-A" "a2" 2.
    and a3 = make "conversation-A" "a3" 3. in
    List.iter (enqueue_exn ~base_path keeper_name) [a1;a2;a3];
    let intake () = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    let module Batch = Keeper_heartbeat_source_batch in
    let original = (intake ()).source_batch in
    let ids selections = List.map (fun (s : Keeper_event_queue_state.pending_selection) ->
      s.source.post_id) selections in
    check (list string) "bounded intake admits A's prefix in FIFO order"
      [a1.post_id;a2.post_id] (ids (Batch.selections original));
    let admitted = Batch.selections original in
    let b1 = make "conversation-B" "b1" 4. in
    enqueue_exn ~base_path keeper_name b1;
    let pending () =
      Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
      Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name |> require in
    let before_rotation = pending () in
    Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
      ~base_path ~keeper_name admitted |> require;
    let rotated = pending () in
    check (list string) "whole A conversation moves behind B without reversing its suffix"
      [b1.post_id;a1.post_id;a2.post_id;a3.post_id] (ids rotated);
    List.iter (fun (s : Keeper_event_queue_state.pending_selection) ->
      let admitted = s.source.post_id=a1.post_id || s.source.post_id=a2.post_id in
      check int "only exact admitted sources count the checkpoint" (if admitted then 1 else 0)
        s.checkpoint_retentions;
      let original = List.find (fun (source : Q.stimulus) -> source.post_id=s.source.post_id)
        [a1;a2;a3;b1] in
      check bool "conversation rotation retains the exact original payload" true
        (original=s.source);
      let previous = List.find (fun (p : Keeper_event_queue_state.pending_selection) ->
        p.source.post_id=s.source.post_id) before_rotation in
      check (option (float 0.)) "first admission survives whole-conversation rotation"
        previous.first_admitted_at s.first_admitted_at;
      check bool "unselected B keeps its incarnation while A receives new queue authority"
        (s.source.post_id=b1.post_id)
        (Int64.equal previous.admitted_revision s.admitted_revision)) rotated;
    let selected_b = (intake ()).source_batch |> Batch.selections in
    check (list string) "actual next intake selects B instead of checkpointed A"
      [b1.post_id] (ids selected_b);
    let complete selections = List.iter (fun selection ->
      Keeper_registry_event_queue.terminalize_pending_turn_completed_result
        ~base_path keeper_name ~applied_at:10. ~selection |> require |> ignore) selections in
    complete selected_b;
    let resumed_a = (intake ()).source_batch |> Batch.selections in
    check (list string) "A resumes its original prefix after B completes"
      [a1.post_id;a2.post_id] (ids resumed_a);
    complete resumed_a;
    check (list string) "A's original unadmitted suffix remains next"
      [a3.post_id] (ids ((intake ()).source_batch |> Batch.selections)))
;;

let test_stale_connector_member_preserves_fifo_and_independent_progress () =
  with_ctx "checkpoint-stale-conversation" (fun ~base_path ~keeper_name ~meta:_ ~ctx:_ ->
    let require = function Ok value -> value | Error detail -> fail detail in
    let make channel message arrived_at = connector_attention_stimulus
      ~base_path ~keeper_name ~channel_id:channel ~message_id:message ~arrived_at
      ~content:("Original " ^ message) in
    let a1 = make "conversation-A" "a1" 1.
    and a2 = make "conversation-A" "a2" 2.
    and b1 = make "conversation-B" "b1" 3. in
    List.iter (enqueue_exn ~base_path keeper_name) [a1;a2;b1];
    let pending () =
      Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
      Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name |> require in
    let admitted = pending () in
    Keeper_event_queue_persistence.retain_checkpoint_batch_result
      ~base_path ~keeper_name ~selections:[ List.hd admitted ] () |> require |> ignore;
    (* Retaining one member retains its whole conversation, so both A rows
       now carry a newer incarnation than the [admitted] snapshot. *)
    let entry_of post_id = List.find
      (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id = post_id) in
    let stale_current = entry_of a1.post_id (pending ()) in
    let c1 = make "conversation-C" "c1" 4. in
    enqueue_exn ~base_path keeper_name c1;
    let failures = (Keeper_registry_event_queue.retain_checkpoint_batch_report
      ~base_path keeper_name ~selections:admitted |> require).Keeper_event_queue_persistence.failures in
    check (list string) "stale exact sources are reported, never silently accepted"
      [a1.post_id;a2.post_id] (List.map (fun ((s : Keeper_event_queue_state.pending_selection), _) ->
        s.source.post_id) failures);
    let current = pending () in
    check (list string) "stale A stays ordered while independent B moves behind C"
      [a1.post_id;a2.post_id;c1.post_id;b1.post_id]
      (List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id) current);
    check bool "stale source's current state remains exactly unchanged" true
      (entry_of a1.post_id current=stale_current);
    (* Only the selected a1 was counted by the first retention; a2 moved with
       its conversation, and C was never admitted. *)
    List.iter (fun (s : Keeper_event_queue_state.pending_selection) ->
      check int "retention counts only admitted, valid selections"
        (if s.source.post_id=c1.post_id || s.source.post_id=a2.post_id then 0 else 1)
        s.checkpoint_retentions) current)
;;

(* A completed, addressed turn settles the entire admitted batch through the
   existing exact-source terminalization path. *)
let test_checkpoint_preserves_results_and_services_successors () =
  with_ctx "result-checkpoint-retention" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Persistence = Keeper_event_queue_persistence in
    let require label = function
      | Ok value -> value | Error detail -> failf "%s: %s" label detail in
    let channel = Keeper_continuation_channel.unrouted "checkpoint fixture" in
    let authority = Masc_domain.System_llm_agent {agent_run_id="original-verifier"} in
    let payloads =
      [ Q.Delegate_completed {dc_operation_id="original-delegate";dc_keeper="delegate";
                              dc_terminal=Delegate_replied "complete original answer";
                              dc_writers=None}
      ; Q.Composition_completed {cc_request_id="original-composition";cc_tool="keeper_compose_original";
                                 cc_terminal=Composition_succeeded}
      ; Q.Check_run_finished {cr_run_id="original-check";cr_sentence="original check sentence";
                              cr_channel=channel}
      ; Q.Workspace_message {wmsg_request_id="original-message";wmsg_from="another-keeper"}
      ; Q.Ask_answered {ask_id="original-ask";channel}
      ; Q.Completion_authority_rejected {car_task_id="original-task";car_verification_id="rejected";
                                         car_reason="original reason";car_authority=authority}
      ; Q.Task_cancelled {tc_task_id="cancelled-task";tc_cancelled_by="original-owner";tc_reason=Some "cancelled"}
      ; Q.Task_outcome {to_task_id="approved-task";to_verification_id="approved";
                        to_producer=keeper_name;to_authority=authority}
      ; Q.Patchbay_event {pe_event_id="original-event";pe_sentence="original sentence";
                         pe_operator_summary=None;pe_outcome=None;pe_receiver_admitted=false;pe_cue=None} ] in
    let originals = List.mapi (fun index payload ->
      let post_id = Printf.sprintf "original-%d" index in
      let source : Q.stimulus = {post_id;urgency=Immediate;arrived_at=1.;payload} in
      Q.stimulus_to_yojson source |> Q.stimulus_of_yojson
      |> require "validate original source coordinates before enqueue") payloads in
    List.iter (enqueue_exn ~base_path keeper_name) originals;
    let selections () =
      Persistence.For_testing.reset_snapshot_cache_for_testing ();
      Persistence.pending_selections_result ~base_path ~keeper_name |> require "cold queue reload" in
    let admitted = selections () in
    let successor : Q.stimulus =
      {post_id="independent-successor";urgency=Immediate;arrived_at=2.;
       payload=Delegate_completed {dc_operation_id="independent-operation";dc_keeper="another-delegate";
                                    dc_terminal=Delegate_replied "independent answer";
                                    dc_writers=None}} in
    enqueue_exn ~base_path keeper_name successor;
    Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
      ~base_path ~keeper_name admitted |> require "checkpoint retains and rotates original results";
    let retained = selections () in
    check (list string) "independent successor precedes retained original results"
      (successor.post_id::List.map (fun (s : Q.stimulus) -> s.post_id) originals)
      (List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id) retained);
    List.iter (fun (selection : Keeper_event_queue_state.pending_selection) ->
      if selection.source.post_id<>successor.post_id then (
        let original = List.find (fun (s : Q.stimulus) -> s.post_id=selection.source.post_id) originals in
        check bool "original complete payload and source identity survive cold reload" true
          (Q.stimulus_identity_equal original selection.source);
        check int "checkpoint retention is durable" 1 selection.checkpoint_retentions;
        check bool "post-checkpoint ACK policy cannot discard the result" false
          (Keeper_heartbeat_loop.For_testing.checkpoint_source_may_ack selection.source.payload))) retained;
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    (match Keeper_heartbeat_source_batch.selections intake.source_batch with
     | first :: _ -> check string "actual next intake services independent successor"
         successor.post_id first.source.post_id
     | [] -> fail "checkpoint retention blocked the independent successor");
    let final = List.find
      (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id=(List.hd originals).post_id)
      (selections ()) in
    Keeper_registry_event_queue.terminalize_pending_turn_completed_result
      ~base_path keeper_name ~applied_at:3. ~selection:final
    |> require "completed consumer can settle its exact original result" |> ignore;
    check bool "explicit completion removes only its original result" false
      (List.exists (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id=final.source.post_id)
         (selections ())))
;;

let test_checkpoint_stale_source_does_not_discard_healthy_sibling () =
  with_ctx "stale-checkpoint-retention" (fun ~base_path ~keeper_name ~meta:_ ~ctx:_ ->
    let module Persistence = Keeper_event_queue_persistence in
    let require = function Ok value -> value | Error detail -> fail detail in
    let make post_id : Q.stimulus =
      {post_id;urgency=Immediate;arrived_at=1.;
       payload=Delegate_completed {dc_operation_id=post_id;dc_keeper="delegate";
                                    dc_terminal=Delegate_replied "original result";
                                    dc_writers=None}} in
    List.iter (enqueue_exn ~base_path keeper_name) [make "stale";make "healthy"];
    let pending () =
      Persistence.For_testing.reset_snapshot_cache_for_testing ();
      Persistence.pending_selections_result ~base_path ~keeper_name |> require in
    let admitted = pending () in
    let first = List.hd admitted in
    Persistence.retain_checkpoint_batch_result ~base_path ~keeper_name ~selections:[ first ] ()
      |> require |> ignore;
    enqueue_exn ~base_path keeper_name (make "independent");
    (match Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
        ~base_path ~keeper_name admitted with
     | Error _ -> () | Ok () -> fail "stale checkpoint authority was silently accepted");
    let current = pending () in
    check (list string) "healthy sibling commits rotation despite stale peer"
      ["stale";"independent";"healthy"]
      (List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id) current);
    List.iter (fun (s : Keeper_event_queue_state.pending_selection) ->
      let expected = if s.source.post_id="independent" then 0 else 1 in
      check int "stale source unchanged and healthy retention committed" expected s.checkpoint_retentions)
      current)
;;

let suites =
  [ ( "which rows ask for a cycle"
    , [ test_case "scheduled continuation cancellation and reinsertion remain exact" `Quick
            test_scheduled_continuation_withdrawal_and_reinsertion
      ; test_case "retained invalid clocks cannot request another cycle" `Quick
            test_clock_after_settlement
      ; test_case "a row that opens no turn asks a person's Keeper for no cycle" `Quick
            test_a_row_that_opens_no_turn_asks_for_no_cycle
      ; test_case "a cable without authority asks for no cycle" `Quick
            test_a_cable_without_authority_asks_for_no_cycle
      ; test_case "withdrawal during a checkpoint releases the immediate follow-up" `Quick
            test_checkpoint_releases_a_withdrawn_schedule
      ] )
  ; ( "checkpoints keep the batch"
    , [ test_case "checkpoint survives schedule supersession and preserves live sources" `Quick
            test_checkpoint_after_schedule_supersession_preserves_live_sources
      ; test_case "checkpoint yields preserve requests until exact settlement" `Quick
            test_checkpoint_retention_preserves_unsettled_sources
      ; test_case "checkpoint retains the entire old conversation in FIFO order" `Quick
            test_checkpoint_rotates_whole_connector_conversation_after_boundary
      ; test_case "stale connector member preserves FIFO and independent progress" `Quick
            test_stale_connector_member_preserves_fifo_and_independent_progress
      ; test_case "checkpoint retains original results and admits independent successors" `Quick
            test_checkpoint_preserves_results_and_services_successors
      ; test_case "stale checkpoint source preserves healthy sibling progress" `Quick
            test_checkpoint_stale_source_does_not_discard_healthy_sibling
      ] )
  ]
