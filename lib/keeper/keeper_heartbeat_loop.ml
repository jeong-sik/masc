(* keeper_heartbeat_loop — the main heartbeat loop body and its helpers:
   presence sync, board event collection, in-turn liveness pulse,
   unified turn dispatch, exact cadence sleep, stage timing recording,
   and [run_heartbeat_loop].

   Extracted from keeper_keepalive.ml. *)

open Keeper_meta_contract
open Keeper_types_profile
open Keeper_keepalive_signal
module Cycle = Keeper_heartbeat_loop_cycle

(* Presence/identity sync extracted to
   [Keeper_heartbeat_loop_presence] (godfile decomp). *)
let effective_keepalive_meta = Keeper_heartbeat_loop_presence.effective_keepalive_meta
let sync_keeper_presence = Keeper_heartbeat_loop_presence.sync_keeper_presence

(* Pending board-event collection extracted to
   [Keeper_heartbeat_loop_board_events] (godfile decomp). *)
let collect_keepalive_board_events = Keeper_heartbeat_loop_board_events.collect_keepalive_board_events

(* Event-Layer stimulus intake extracted to [Keeper_heartbeat_stimulus_intake]
   (godfile decomp). The type is re-exported as a transparent alias so
   callers (incl. .mli consumers) stay byte-identical. *)
module Stimulus_intake = Keeper_heartbeat_stimulus_intake

let record_event_queue_stimulus_turn_started =
  Stimulus_intake.record_event_queue_stimulus_turn_started
;;

type heartbeat_event_intake = Stimulus_intake.heartbeat_event_intake = {
  pending_board_events : Keeper_world_observation.pending_board_event list;
  source_batch : Keeper_heartbeat_source_batch.t;
  diagnostic_selection : Keeper_event_queue_state.pending_selection option;
  event_queue_intake_error : Stimulus_intake.event_queue_intake_error option;
  event_queue_triggers : Keeper_world_observation.event_queue_trigger list;
}

type turn_intake_admission =
  | Intake_admitted
  | Intake_lifecycle_blocked of Keeper_lifecycle_admission.autonomous_denial

let classify_turn_intake_admission ~lifecycle =
  match lifecycle with
  | Keeper_lifecycle_admission.Autonomous_denied denial ->
    Intake_lifecycle_blocked denial
  | Keeper_lifecycle_admission.Autonomous_admitted -> Intake_admitted
;;

(* Keepalive scheduling decision (record + decide function) extracted to
   [Keeper_heartbeat_loop_scheduling] (godfile decomp). *)
type keepalive_scheduling_decision = Keeper_heartbeat_loop_scheduling.keepalive_scheduling_decision = {
  turn_decision : Keeper_world_observation.keeper_cycle_decision;
  should_run_turn : bool;
  verdict_reasons : string list;
  channel : string;
}

let decide_keepalive_scheduling = Keeper_heartbeat_loop_scheduling.decide_keepalive_scheduling

let should_run_turn_after_event_intake
      ~scheduled
      ~event_queue_intake_error
  =
  scheduled
  &&
  match event_queue_intake_error with
  | None | Some (Stimulus_intake.Board_unavailable _)
  | Some (Stimulus_intake.Connector_read_failed _)
  | Some (Stimulus_intake.Connector_item_missing _)
  | Some (Stimulus_intake.Ask_read_failed _)
  | Some (Stimulus_intake.Completion_rejection_read_failed _)
  | Some (Stimulus_intake.Job_result_unavailable _) -> true
  | Some (Stimulus_intake.Pending_selection_failed _) -> false
;;

(* #10008 fm3: canonical metric name for proactive-scheduler skip
   reasons. Labels: [("keeper", <name>); ("reason", <skip_reason>)]. *)
let proactive_skip_reason_metric = Keeper_metrics.(to_string ProactiveSkip)


(** Run keeper cycle with holder diagnostics. *)
let run_keeper_cycle = Cycle.run_keeper_cycle

(* What one keepalive cycle did with a turn. The status says whether a turn
   ran in this cycle and how it ended; the stored failure streak takes no part
   in it. A cycle that ran no turn has a status of its own, so the first cycle
   of a fiber that inherited a nonzero streak cannot report a failed turn
   (#34673).

   [Turn_cycle_turn_succeeded] / [Turn_cycle_turn_failed]: the turn ran and
   ended that way.
   [Turn_cycle_without_turn]: the cycle ran and no turn did (warmup not
   elapsed, nothing scheduled, phase gate skipped or cancelled the turn, or
   the Owner is shutting down).
   [Turn_cycle_lifecycle_blocked]: lifecycle admission denied intake before
   the cycle body.
   [Turn_cycle_owner_rejected]: the Owner registry refused the autonomous
   turn outside shutdown. No turn ran and no failure was added to the streak.
   [Turn_cycle_crashed] (T6 audit): the catch-all in
   [run_keepalive_unified_turn] swallowed an exception to keep the keeper
   fiber alive, or event-queue work did not complete. That failure was
   recorded through [Keeper_turn_failure_streak.increment_for_entry], the same streak
   [Keeper_unified_turn_failure] advances. Such a cycle must NOT refresh the
   work-as-heartbeat lease. *)
type keepalive_cycle_status =
  | Turn_cycle_turn_succeeded
  | Turn_cycle_turn_failed
  | Turn_cycle_without_turn
  | Turn_cycle_lifecycle_blocked
  | Turn_cycle_owner_rejected
  | Turn_cycle_interrupted
  | Turn_cycle_crashed
  | Turn_cycle_busy of Keeper_owner.autonomous_block
  | Turn_cycle_rested

type cycle_turn_result =
  | Cycle_turn_succeeded
  | Cycle_turn_failed

type work_heartbeat_action =
  | Refresh_work_heartbeat
  | Preserve_work_heartbeat

type keepalive_cycle_action =
  | Defer_autonomous_work of Keeper_owner.autonomous_block
  | Skip_interrupted_turn
  | Skip_unadmitted_cycle
  | Record_turn_status of cycle_turn_result * work_heartbeat_action
  | Refresh_without_turn_status

let decide_keepalive_cycle_action = function
  | Turn_cycle_turn_succeeded ->
    Record_turn_status (Cycle_turn_succeeded, Refresh_work_heartbeat)
  | Turn_cycle_turn_failed ->
    Record_turn_status (Cycle_turn_failed, Refresh_work_heartbeat)
  | Turn_cycle_without_turn | Turn_cycle_rested -> Refresh_without_turn_status
  | Turn_cycle_lifecycle_blocked | Turn_cycle_owner_rejected ->
    Skip_unadmitted_cycle
  | Turn_cycle_interrupted -> Skip_interrupted_turn
  | Turn_cycle_crashed ->
    Record_turn_status (Cycle_turn_failed, Preserve_work_heartbeat)
  | Turn_cycle_busy block -> Defer_autonomous_work block
;;

(* Which cycle status an Owner-registry rejection of the autonomous turn
   records. The Owner stopping and its inventory stopping are the same
   shutdown boundary: the turn was never admitted, so the cycle ends without
   a turn. Every other rejection is [Turn_cycle_owner_rejected]: it is logged
   at ERROR and leaves the work-health lease alone, and it is not a failed
   turn, because no turn ran and nothing advanced the streak. Both sums are
   closed and matched in full, so a new constructor is named here at compile
   time (audit S9: [Inventory_stopping] was logged at ERROR and counted as a
   crash once per Keeper per shutdown, 39 times in five days). *)
let owner_turn_rejection_cycle_status
    (error : Keeper_owner_registry.command_error)
  : keepalive_cycle_status
  =
  match error with
  | Keeper_owner_registry.Command_rejected Keeper_owner.Owner_stopping
  | Keeper_owner_registry.Command_lookup_failed
      Keeper_owner_registry.Inventory_stopping -> Turn_cycle_without_turn
  | Keeper_owner_registry.Command_lookup_failed
      ( Keeper_owner_registry.Inventory_not_installed _
      | Keeper_owner_registry.Owner_not_found _
      | Keeper_owner_registry.Owner_unavailable _
      | Keeper_owner_registry.Owner_initialization_failed _ )
  | Keeper_owner_registry.Command_lifecycle_reserved _
  | Keeper_owner_registry.Command_rejected
      ( Keeper_owner.Reducer_rejected _
      | Keeper_owner.Operation_rejected _
      | Keeper_owner.Store_unavailable _
      | Keeper_owner.Store_fenced _
      | Keeper_owner.Owner_closed ) -> Turn_cycle_owner_rejected
;;

(* What a failed cycle leaves the next one (RFC-provider-path-rest). A rest
   belongs to the path that received the rate limit or quota answer, so the
   keeper waits only while the path it would send next rests.
   [Continue_on_deferred_lane]: the head of the walk that resumes the deferred
   suffix is not resting, and a pending input runs on it without a sleep. Each
   suffix a resumed turn leaves names fewer candidates than the one it resumed,
   so these cycles end when no candidate is left.
   [Wait_for_path_release]: the sleep lasts until [release_at]; [waiting_on]
   names the runtime or assignment whose release that is. A wakeup does not
   cut the wait short (#34653).
   [Turn_stalled]: the turn failed because the provider stream went silent or
   the connection dropped or did not open, no path rests, and no suffix was
   deferred. The
   plain cadence would run the pending input again in minutes; [settle_stall_retry]
   turns this into a [Wait_for_path_release] of the stall retry interval while
   the keeper's consecutive stalled turns stay within [stall_retry_max], and
   leaves it as it is, a plain cadence, after that. *)
type after_failure =
  | Continue_on_deferred_lane of { next_runtime_id : string }
  | Wait_for_path_release of
      { release_at : float
      ; waiting_on : string
      ; basis : Keeper_turn_driver.wait_basis
      }
  | Turn_stalled of { runtime_id : string }

(* Whether the cycle's turn served a due schedule: the turn ran to its end,
   the cycle acked every queue entry it admitted, and one of them was a due
   schedule. [periodic_cadence_after_cycle] reads it. The channel does not
   matter, so a schedule that shared a reactive turn counts too. A failed,
   checkpointed, skipped or busy cycle does not count: the periodic boundary
   is also how soon a turn that made no progress is tried again. *)
type due_schedule_service =
  | Due_schedule_served
  | No_due_schedule_served

let batch_has_due_schedule (selections : Keeper_event_queue_state.pending_selection list) =
  List.exists
    (fun (selection : Keeper_event_queue_state.pending_selection) ->
       Option.is_some (Keeper_event_queue.scheduled_wake selection.source))
    selections
;;

let due_schedule_service_of_cycle ~cycle_status ~stimuli_acked ~batch_has_due_schedule =
  match cycle_status with
  | Turn_cycle_turn_succeeded ->
    if stimuli_acked && batch_has_due_schedule
    then Due_schedule_served
    else No_due_schedule_served
  | Turn_cycle_turn_failed
  | Turn_cycle_without_turn
  | Turn_cycle_lifecycle_blocked
  | Turn_cycle_owner_rejected
  | Turn_cycle_interrupted
  | Turn_cycle_crashed
  | Turn_cycle_busy _
  | Turn_cycle_rested -> No_due_schedule_served
;;

type turn_rollover =
  | Turn_was_rolled_over
  | No_rollover

type keepalive_turn_outcome = {
  meta : keeper_meta;
  cycle_status : keepalive_cycle_status;
  stimuli_acked : bool;
      (** The cycle admitted at least one event-queue stimulus and acked
          every entry of that batch on completion. *)
  after_failure : after_failure option;
      (** What the cycle's turn failure or provider rest leaves the next
          cycle; [None] keeps the plain cadence. *)
  due_schedule : due_schedule_service;
      (** Whether the cycle's turn served a due schedule. *)
  decided_channel : Keeper_world_observation.keeper_cycle_channel option;
      (** A scheduled decision or an opened reactive turn. A reactive
          admission failure has no channel for idle accounting. *)
  wake : Keeper_world_observation.cycle_wake;
      (** Read when the turn started, or when the cycle ended without one. *)
  rollover : turn_rollover;
      (** The next cycle starts at once after a rolled-over turn (RFC
          turn-rolls-over-when-one-turn-overflows-the-window, R4). *)
}

(* The loop-local hint is the in-process view of
   [Keeper_deferred_runtime_lane_store]. The provider checkpoint the suffix
   escapes survives a restart, so the suffix must too: without the file a
   restarted keeper walks its assignment from the head and hands the input back
   to the runtime whose response was just rejected. Every write to the hint goes
   through here so the file and the ref move together. A store error is logged
   with its path and never replaced by a fresh default; the in-process hint
   keeps serving this process either way. *)
module Deferred_lane_slot = struct
  module Store = Keeper_deferred_runtime_lane_store

  (* [Held] is a suffix the next cycle resumes. [Dispatched] means a dispatch
     consumed it and its cycle has not settled; the file still names the suffix
     that dispatch runs. *)
  type state =
    | Idle
    | Held of Keeper_turn_driver.deferred_runtime_lane
    | Dispatched

  type t =
    { base_path : string
    ; keepers_dir : string
    ; keeper_name : string
    ; state : state ref
    }

  let log_store_error slot ~action error =
    Log.Keeper.warn
      ~keeper_name:slot.keeper_name
      "deferred runtime lane %s failed at %s: %s"
      action
      (Store.path_for ~keepers_dir:slot.keepers_dir ~keeper_name:slot.keeper_name)
      (Store.error_to_string error)
  ;;

  let clear_durable slot =
    match
      Store.clear
        ~base_path:slot.base_path
        ~keepers_dir:slot.keepers_dir
        ~keeper_name:slot.keeper_name
    with
    | Ok () -> ()
    | Error error -> log_store_error slot ~action:"clear" error
  ;;

  (* What the assignment walks now. A restart is also how an operator applies
     an edited [runtime.toml], so a suffix frozen before the restart may name
     candidates the lane no longer has. *)
  type lane_now =
    | Lane_candidates of string list
    | Lane_missing
    | Lane_unavailable

  let current_lane assignment_id =
    match Runtime.resolve_assignment assignment_id with
    | `Lane lane -> Lane_candidates (Runtime_lane.ordered_candidates lane)
    | `Missing -> Lane_missing
    | `Unavailable _ -> Lane_unavailable
  ;;

  (* The frozen suffix survives only while every id in it is still a candidate
     of the assignment. Membership, not a positional suffix: the walk that
     froze it had already demoted quota-exhausted candidates. An unavailable
     catalog entry says nothing about lane membership, so it keeps the hint and
     the walk reports that entry as it would without one. *)
  let stale_reason ~lane_now (hint : Keeper_turn_driver.deferred_runtime_lane) =
    match lane_now with
    | Lane_unavailable -> None
    | Lane_missing ->
      Some (Printf.sprintf "assignment %s is no longer configured" hint.assignment_id)
    | Lane_candidates candidates ->
      List.find_opt
        (fun id -> not (List.mem id candidates))
        (Keeper_turn_driver.deferred_runtime_ids hint)
      |> Option.map (fun id ->
        Printf.sprintf
          "%s is no longer a candidate of %s"
          id
          hint.assignment_id)
  ;;

  let restore ~lane_now ~base_path ~keepers_dir ~keeper_name =
    let slot =
      { base_path; keepers_dir; keeper_name; state = ref Idle }
    in
    (match Store.load ~keepers_dir ~keeper_name with
     | Ok None -> ()
     | Ok (Some (restored : Keeper_turn_driver.deferred_runtime_lane)) ->
       (match stale_reason ~lane_now:(lane_now restored.assignment_id) restored with
        | Some reason ->
          Log.Keeper.info
            ~keeper_name
            "dropped restored deferred runtime lane next=%s: %s"
            restored.next_runtime_id
            reason;
          clear_durable slot
        | None ->
          Log.Keeper.info
            ~keeper_name
            "restored deferred runtime lane assignment=%s failed=%s next=%s"
            restored.assignment_id
            restored.failed_runtime_id
            restored.next_runtime_id;
          slot.state := Held restored)
     | Error error ->
       (* The file is kept as evidence, so this warning repeats on every
          start until an operator acts on it or the next deferral replaces
          it; name that action in the line itself. *)
       Log.Keeper.warn
         ~keeper_name
         "deferred runtime lane restore failed at %s: %s; this start walks \
          the assignment from its head. Delete the file to start without a \
          hint; the next deferred lane replaces it otherwise"
         (Store.path_for ~keepers_dir ~keeper_name)
         (Store.error_to_string error));
    slot
  ;;

  let record slot hint =
    (match
       Store.save
         ~base_path:slot.base_path
         ~keepers_dir:slot.keepers_dir
         ~keeper_name:slot.keeper_name
         hint
     with
     | Ok () -> ()
     | Error error -> log_store_error slot ~action:"save" error);
    slot.state := Held hint
  ;;

  (* The driver consumes the hint at dispatch, before the next runtime is
     called. The file stays until that cycle settles: a restart while B runs
     must still start from B, not walk back to the runtime just rejected. *)
  let consume slot expected =
    match !(slot.state) with
    | Held current when Keeper_turn_driver.equal_deferred_runtime_lane expected current ->
      slot.state := Dispatched
    | Held _ | Idle | Dispatched -> ()
  ;;

  (* Once the cycle ends, the suffix it ran is either replaced by the one it
     left behind or settled. *)
  let settle slot left_behind =
    match left_behind, !(slot.state) with
    | Some hint, (Idle | Held _ | Dispatched) -> record slot hint
    | None, Dispatched ->
      clear_durable slot;
      slot.state := Idle
    | None, (Idle | Held _) -> ()
  ;;

  (* A hint was recorded for one runtime assignment. A config update that
     changes [runtime_id] while a turn holds the slot does not restart the
     lane, so the hint can outlive its assignment; the next cycle would keep
     walking the old assignment's candidates. It is dropped, file and all,
     once the current assignment differs, as a lane restart does. *)
  let for_assignment slot ~assignment_id =
    match !(slot.state) with
    | Held (hint : Keeper_turn_driver.deferred_runtime_lane)
      when String.equal hint.assignment_id assignment_id -> Some hint
    | Held _ ->
      clear_durable slot;
      slot.state := Idle;
      None
    | Idle | Dispatched -> None
  ;;

  let invalidate slot =
    clear_durable slot;
    slot.state := Idle
  ;;
end

(* The next dispatch after a failed turn. The decision is
   [Keeper_turn_driver.next_dispatch_after_failure], which the chat lane's
   deferred retry also reads; this maps it onto the heartbeat's sleep. The
   assignment is the one a turn without a deferred suffix walks. *)
let after_failure ?keeper_name ~now ~assignment_id (failure : Keeper_unified_turn.turn_failure)
  : after_failure option
  =
  match
    Keeper_turn_driver.next_dispatch_after_failure
      ?keeper_name
      ~now
      ~route:failure.route
      ~assignment_id
      failure.deferred_runtime_lane
  with
  | None ->
    (* No path rests and no suffix is deferred: the turn's input is still
       pending and the plain cadence would run it again. A failure that only
       the clock heals is the one worth running again at once. *)
    if Keeper_runtime_failure_route.route_is_stall failure.route
    then Some (Turn_stalled { runtime_id = failure.runtime_id })
    else None
  | Some (Keeper_turn_driver.Dispatch_now { runtime_id }) ->
    Some (Continue_on_deferred_lane { next_runtime_id = runtime_id })
  | Some (Keeper_turn_driver.Wait_until { release_at; waiting_on; basis }) ->
    Some (Wait_for_path_release { release_at; waiting_on; basis })
;;

(* What a cycle leaves the next one. A failed turn's next dispatch is decided
   here from its route. A rested turn carries the wait
   [next_dispatch_after_failure] gave when the turn ended, so it is not
   decided again. *)
let after_failure_of_cycle_outcome ~now
      (cycle_outcome : Keeper_heartbeat_loop_cycle.cycle_outcome option)
  : after_failure option
  =
  match cycle_outcome with
  | Some (Cycle.Failed { failure; meta }) ->
    after_failure
      ~keeper_name:meta.name
      ~now
      ~assignment_id:(Keeper_meta_contract.runtime_id_of_meta meta)
      failure
  | Some
      (Cycle.Rested
         { rest = { Keeper_turn_driver.release_at; waiting_on; basis }
         ; meta = _
         ; deferred_runtime_lane = _
         }) ->
    Some (Wait_for_path_release { release_at; waiting_on; basis })
  | Some
      ( Cycle.Completed _
      | Cycle.Checkpointed _
      | Cycle.Rolled_over _
      | Cycle.Input_required _
      | Cycle.Cancelled _
      | Cycle.Skipped _ )
  | None -> None
;;

(* The stall retry. A turn that failed on a silent stream or a dropped
   connection did not run to its end, so its input runs again from the start
   after [interval_sec], at most [max_retries] times in a row. The input is
   still in the event queue (a failed cycle acks nothing), so the next cycle
   takes the same stimuli into a new turn; nothing is resumed.
   Returns the keeper's consecutive stalled turns after this cycle and the
   after_failure the sleep follows. A turn that ran and did not stall ends the
   run of stalls; a cycle that ran no turn leaves the count where it was.
   [limits] is read only for a stall, so a setting nobody uses is never read. *)
let settle_stall_retry ~now ~limits ~stalled_turns ~cycle_status after_failure =
  match after_failure with
  | Some (Turn_stalled { runtime_id }) ->
    let interval_sec, max_retries = limits () in
    let stalled_turns = stalled_turns + 1 in
    if stalled_turns <= max_retries
    then
      ( stalled_turns
      , Some
          (Wait_for_path_release
             { release_at = now +. interval_sec
             ; waiting_on = runtime_id
             ; basis = Keeper_turn_driver.Failure_response
             }) )
    else stalled_turns, after_failure
  | Some (Continue_on_deferred_lane _ | Wait_for_path_release _) | None ->
    (match cycle_status with
     | Turn_cycle_turn_succeeded | Turn_cycle_turn_failed -> 0, after_failure
     | Turn_cycle_without_turn | Turn_cycle_lifecycle_blocked | Turn_cycle_owner_rejected
     | Turn_cycle_interrupted | Turn_cycle_crashed | Turn_cycle_busy _ | Turn_cycle_rested ->
       stalled_turns, after_failure)
;;

exception Event_queue_cycle_failed of string

(* A provider wait belongs to the dispatch that failed. The runtime snapshot
   includes same-named lane/binding edits, not only the assignment label.
   A fresh success can also release an observed path without a config edit.
   Route-only waits and K3 stated walk waits retain their deadline unless the
   dispatch snapshot changes. *)
let provider_wait_interrupt
      ~keeper_name ~dispatch_snapshot ~assignment_id ~deferred_runtime_lane ~basis =
  let walk_rest ~now =
    match deferred_runtime_lane with
    | Some lane -> Keeper_turn_driver.deferred_lane_rest ~keeper_name ~now lane
    | None -> Keeper_turn_driver.assignment_walk_rest ~keeper_name ~now assignment_id
  in
  fun ~now ->
    not
      (Runtime.same_keeper_dispatch dispatch_snapshot
         (Runtime.keeper_dispatch_snapshot ~keeper_name))
    || (match basis with
        | Keeper_turn_driver.Failure_response
        | Keeper_turn_driver.Stated_walk_wait -> false
        | Keeper_turn_driver.Observed_path_rest ->
          match walk_rest ~now with
          | Keeper_turn_driver.Walk_head_serving _ -> true
          | Keeper_turn_driver.Walk_waits_until _ -> false)
;;

(* Pre-turn provider standing check (#58306): read the walk rest before
   opening an autonomous turn. When every candidate in the Keeper's
   effective walk (deferred suffix or assignment walk) is already resting
   from a prior rate-limit, usage-limit, or account-quota refusal — whether
   recorded by another Keeper, a direct chat turn, or an earlier cycle —
   rest until the earliest release without opening a doomed turn. When any
   candidate can serve, return [None] so the turn dispatches directly to the
   serving head. *)
let pre_turn_provider_rest ~now ~keeper_name ~assignment_id ~deferred_runtime_lane =
  let walk =
    match deferred_runtime_lane with
    | Some lane -> Keeper_turn_driver.deferred_lane_rest ~keeper_name ~now lane
    | None -> Keeper_turn_driver.assignment_walk_rest ~keeper_name ~now assignment_id
  in
  match walk with
  | Keeper_turn_driver.Walk_head_serving _ -> None
  | Keeper_turn_driver.Walk_waits_until
      { release_at; release_basis = _; resting_runtime_id } ->
    Some
      { Keeper_turn_driver.release_at
      ; waiting_on = resting_runtime_id
      ; basis = Keeper_turn_driver.Observed_path_rest
      }
;;


(* Which stimuli own a turn-entry reaction. Both halves of the turn read this
   one predicate: a finish row for a stimulus that never wrote a start row would
   be evidence of a turn nobody recorded entering. *)
let stimulus_owns_turn_reaction (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload with
  (* Same shape as the HITL resolution beside it: an async thing this keeper was
     waiting on came back, and the turn's cause should say so. *)
  | Keeper_event_queue.Schedule_due _
  | Keeper_event_queue.Hitl_resolved _
  | Keeper_event_queue.Ask_answered _ -> true
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Fusion_completed _
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Completion_authority_rejected _
  | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Workspace_message _
  | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _
  | Keeper_event_queue.Task_outcome _ -> false
;;

let record_replay_owned_turn_finished_reactions ~ctx ~keeper_name ~disposition stimuli =
  List.iter
    (fun stimulus ->
       if stimulus_owns_turn_reaction stimulus
       then
         Stimulus_intake.record_event_queue_stimulus_turn_finished ~ctx ~keeper_name
           ~disposition stimulus)
    stimuli
;;

let record_replay_owned_turn_started_reactions ~ctx ~keeper_name stimuli =
  List.iter
    (fun (stimulus : Keeper_event_queue.stimulus) ->
       match stimulus.payload with
       (* Same shape as the HITL resolution beside it: an async thing this
          keeper was waiting on came back, and the turn's cause should say so. *)
       | ( Keeper_event_queue.Schedule_due _
         | Keeper_event_queue.Hitl_resolved _
         | Keeper_event_queue.Ask_answered _ ) ->
         record_event_queue_stimulus_turn_started ~ctx ~keeper_name stimulus
       | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
       | Keeper_event_queue.Board_attention _
       | Keeper_event_queue.Fusion_completed _
       | Keeper_event_queue.Bootstrap
       | Keeper_event_queue.Connector_attention _
       | Keeper_event_queue.Completion_authority_rejected _
       | Keeper_event_queue.Task_cancelled _
       | Keeper_event_queue.Workspace_message _
       | Keeper_event_queue.Delegate_completed _
       | Keeper_event_queue.Composition_completed _
       | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _
       | Keeper_event_queue.Task_outcome _ -> ())
    stimuli
;;



(* T6 audit: record a swallowed cycle exception as a turn failure.

   Catch-and-survive is intentional (the fiber must outlive the
   crash); the bug being fixed is that the crash was invisible to the
   scheduling/observation layer. Incrementing the registry counter routes the
   crash through the same [Turn_failed] telemetry channel as other failures. *)
let record_crashed_cycle_failure
      ?(record_pulse = true)
      ~(registry_entry : Keeper_registry.registry_entry)
      ~cause
      exn
  =
  (* Capture the backtrace before any other call can clobber it. *)
  let backtrace = Printexc.get_backtrace () in
  let base_path = registry_entry.base_path in
  let keeper_name = registry_entry.name in
  let detail = Keeper_types_profile.short_preview (Printexc.to_string exn) in
  let current_lane =
    Keeper_registry.set_failure_reason_exact
      registry_entry
      ~site:"crashed_cycle_failure"
      (Some (Keeper_registry.Exception detail))
  in
  if current_lane
  then (
    let _turn_fail_count =
      Keeper_turn_failure_streak.increment_for_entry registry_entry
    in
    Health.record_failure ~agent_name:keeper_name ~reason:detail;
    if record_pulse
    then
      Keeper_turn_pulse.record
        ~base_path
        ~keeper_name
        ~at:(Time_compat.now ())
        ?cause
        Keeper_turn_pulse.Turn_failed;
    Keeper_row_broadcast.changed ~keeper_name);
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string CycleExceptions)
    ~labels:[ "keeper", keeper_name ]
    ();
  Log.Keeper.error
    "%s: keeper cycle exception (recorded as turn failure): %s%s"
    keeper_name
    (Printexc.to_string exn)
    (if String.equal backtrace "" then "" else "\n" ^ backtrace)
;;

let interrupted_cycle_outcome ~(meta : keeper_meta) ~decided_channel ~wake =
  Log.Keeper.info
    ~keeper_name:meta.name
    "%s: keeper cycle interrupted by operator; no turn failure recorded"
    meta.name;
  { meta
  ; cycle_status = Turn_cycle_interrupted
  ; stimuli_acked = false
  ; after_failure = None
  ; due_schedule = No_due_schedule_served
  ; decided_channel
  ; wake
  ; rollover = No_rollover
  }
;;

let handle_cycle_exception
      ?(record_pulse = true)
      ~registry_entry
      ~(meta : keeper_meta)
      ~decided_channel
      ~wake
      ~cause
      exn
  =
  if Keeper_registry_types.is_operator_interrupt exn
  then interrupted_cycle_outcome ~meta ~decided_channel ~wake
  else (
    record_crashed_cycle_failure
      ~record_pulse
      ~registry_entry
      ~cause
      exn;
    { meta
    ; cycle_status = Turn_cycle_crashed
    ; stimuli_acked = false
    ; after_failure = None
    ; due_schedule = No_due_schedule_served
    ; decided_channel
    ; wake
    ; rollover = No_rollover
    })
;;




type turn_terminal_settlement =
  { settled : bool
  ; queue_failure : string option
  }

(* How one admitted entry's turn-end terminal leaves the batch. A withdrawn
   entry is no longer pending under its identity and this attempt has no
   receipt: something removed it while the turn ran (a schedule cancel or
   supersede, a transfer, another terminal, or a removal that writes no
   receipt). Nothing is left for this turn to settle, nothing re-delivers it
   because it is not pending, and it is not a queue failure. *)
let turn_terminal_settlement ~label = function
  | Error message -> { settled = false; queue_failure = Some message }
  | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
    { settled = true; queue_failure = None }
  | Ok
      (Keeper_registry_event_queue.Turn_source_acked
         ( Keeper_registry_event_queue.Acked _
         | Keeper_registry_event_queue.Already_acked _ )) ->
    { settled = true; queue_failure = None }
  | Ok
      (Keeper_registry_event_queue.Turn_source_acked
         (Keeper_registry_event_queue.Ack_committed_followup_failed
            { stage; detail; _ })) ->
    let stage =
      match stage with
      | `Checkpoint -> "checkpoint"
      | `Wal_compaction -> "wal_compaction"
      | `Projection -> "projection"
    in
    { settled = true
    ; queue_failure =
        Some
          (Printf.sprintf
             "%s receipt committed but %s follow-up failed: %s"
             label
             stage
             detail)
    }
;;

(* The queue records attention that a Keeper must observe, not provider health.
   A source normally leaves only after a completed turn has observed the
   admitted batch. Every typed checkpoint is the other case: attention-only
   rows advance after the continuation is durably preserved, because each
   checkpoint reason is produced after a model round ran with the batch
   projected. Provider/config/context failures therefore leave every source
   untouched; otherwise one runtime failure can terminally discard an
   arbitrary batch of unrelated Board, Schedule, Task, or
   completion-authority facts. *)
type batch_disposition =
  | Batch_ack_completed
  | Batch_ack_attention_only
  | Batch_no_action

type checkpoint_source_policy =
  | Attention_delivered
  | Preserve_and_rotate

let checkpoint_source_policy : Keeper_event_queue.stimulus_payload -> checkpoint_source_policy = function
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Fusion_completed _ | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _ | Keeper_event_queue.Tool_result_ready _
  | Keeper_event_queue.Owned_job_completed _
  | Keeper_event_queue.Workspace_message _ | Keeper_event_queue.Ask_answered _
  | Keeper_event_queue.Completion_authority_rejected _ | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Task_outcome _ | Keeper_event_queue.Schedule_due _ -> Preserve_and_rotate
  | Keeper_event_queue.Bootstrap | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Hitl_resolved _ -> Attention_delivered
;;

let checkpoint_source_may_ack payload =
  match checkpoint_source_policy payload with
  | Attention_delivered -> true
  | Preserve_and_rotate -> false
;;

(* A checkpoint can lose request-only context on provider/session replacement.
   Keep original messages/results until a completed turn, and rotate retained
   sources so old batches cannot exclude every later ready source. Connector
   conversations move as a whole to preserve their unadmitted suffix's FIFO.
   A failed rotation still retains the source; it never authorizes an ACK. *)
let retain_checkpoint_continuations ~base_path ~keeper_name selections =
  let selections = List.filter
    (fun (selection : Keeper_event_queue_state.pending_selection) ->
      match checkpoint_source_policy selection.source.payload with
      | Attention_delivered -> false
      | Preserve_and_rotate -> true)
    selections in
  let retained = match selections with
    | [] -> Ok []
    | _ :: _ -> Keeper_registry_event_queue.retain_checkpoint_batch_result
        ~base_path keeper_name ~selections in
  match retained with
  | Error _ as error -> error
  | Ok failures ->
    List.iter (fun (selection, detail) ->
        Log.Keeper.error
          "turn exit: checkpoint continuation retention failed event_id=%s keeper=%s: %s"
          selection.Keeper_event_queue_state.source.post_id keeper_name detail) failures;
    match failures with
    | [] -> Ok ()
    | _ :: _ -> Error (String.concat "\n" (List.map
        (fun (selection, detail) -> selection.Keeper_event_queue_state.source.post_id ^ ": " ^ detail)
        failures))
;;

let batch_disposition_of_cycle_outcome
      (cycle_outcome : Keeper_heartbeat_loop_cycle.cycle_outcome option)
  : batch_disposition
  =
  match cycle_outcome with
  | Some (Cycle.Completed _) ->
    (* A completed turn projected every admitted row and chose its actions
       with them in view; that is what the queue delivered and what the ack
       records. Whether the keeper answered is not the queue's question. The
       message itself stays in the external-attention store. *)
    Batch_ack_completed
  | Some (Cycle.Checkpointed _) ->
    (* The admitted batch is an attention layer, not the continuation store.
       A checkpoint is produced after at least one model round ran with the
       admitted attention projected and a newer durable source arrived. On
       the agent-core lane the checkpoint preserves canonical turn state,
       while provider-specific dynamic context can remain request-only (in
       particular on OpenAI-compatible requests). On an official-client lane
       a session replacement can lose prior context. This delivery ACK is not
       a guarantee that observation text survives in resumed model input.
       Retaining the batch replays the same attention into the
       continuation. For a HITL resolution the cost was a full turn per wake:
       the intake admitted one resolution per turn and the resumed turn ended
       on the same deferred call, so a spent grant at the queue head was
       re-delivered on every cycle and the resolutions behind it never
       reached the model (edgar.a.poe, 2026-09-02, eight turns on one
       Execute; docs/audits/keeper-fleet-waiting-audit-20260902.md §13.4 in
       #32479). The ACK below still requires the HITL continuation receipt,
       so an unconsumed grant is retained. Connector attention, messages,
       producer/decision outcomes and scheduled work remain pending until a
       completed turn; transiently observing an answer is not a durable
       consumer handoff. A scheduled occurrence is work, not an attention
       delivery: its checkpoint cannot certify completion. *)
    Batch_ack_attention_only
  | Some
      ( Cycle.Failed _
      | Cycle.Rested _
      (* The turn that takes the work up receives the whole batch again,
         attention included (RFC turn-rolls-over-when-one-turn-overflows-the-window,
         R6). *)
      | Cycle.Rolled_over _
      | Cycle.Input_required _
      | Cycle.Cancelled _
      | Cycle.Skipped _ )
  | None ->
    Batch_no_action
;;

let batch_disposition_records_continuation = function
  | Batch_ack_completed | Batch_ack_attention_only -> true
  | Batch_no_action -> false
;;

type continuation_settlement =
  | Continuation_settled_recorded
  | Continuation_settled_failed of
      { route : Keeper_runtime_failure_route.route }
  | Continuation_unsettled

(* How a turn's outcome settles the HITL continuation it was handed. A
   completed or checkpointed turn records it, through the batch disposition
   above. A failed turn settles it only when the provider answered the
   request that carried the replay evidence: the model saw the evidence and
   what failed came after it (#32956: with no receipt from a failed turn the
   same approval was re-delivered for 24 turns, each ending at MaxTokens). A
   failure before any answer leaves the continuation unsettled so the
   evidence reaches a fresh turn. The queue disposition of a failed turn is
   unchanged: [Batch_no_action]. *)
let continuation_settlement_of_cycle_outcome
      (cycle_outcome : Keeper_heartbeat_loop_cycle.cycle_outcome option)
  : continuation_settlement
  =
  match cycle_outcome with
  | Some (Cycle.Failed { failure; meta = _ }) ->
    if
      Keeper_runtime_failure_route.response_observed
        failure.Keeper_unified_turn.route
    then Continuation_settled_failed { route = failure.Keeper_unified_turn.route }
    else Continuation_unsettled
  | Some (Cycle.Rested _) ->
    (* The provider refused the request that carried the evidence, so the
       model never saw it; a fresh turn after the rest carries it again. *)
    Continuation_unsettled
  | Some (Cycle.Rolled_over _) ->
    (* The turn that takes the work up carries the evidence again and
       settles it when it ends. *)
    Continuation_unsettled
  | Some
      ( Cycle.Completed _
      | Cycle.Checkpointed _
      | Cycle.Input_required _
      | Cycle.Cancelled _
      | Cycle.Skipped _ )
  | None ->
    if
      batch_disposition_records_continuation
        (batch_disposition_of_cycle_outcome cycle_outcome)
    then Continuation_settled_recorded
    else Continuation_unsettled
;;

let select_hitl_resolutions ~base_path ~keeper_name ~stimuli ~peek =
  let resolutions = List.filter_map
    (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Hitl_resolved resolution -> Some resolution
      | Keeper_event_queue.Bootstrap | Board_routing_pending _ | Board_signal _
      | Board_attention _ | Fusion_completed _ | Schedule_due _ | Connector_attention _
      | Ask_answered _ | Completion_authority_rejected _ | Task_cancelled _
      | Workspace_message _ | Delegate_completed _ | Composition_completed _
      | Tool_result_ready _ | Owned_job_completed _ | Task_outcome _ -> None)
    stimuli in
  match resolutions with
  | [] -> Ok (Option.fold ~none:Keeper_hitl_resolution_batch.empty
      ~some:Keeper_hitl_resolution_batch.singleton (peek ()))
  | _ :: _ -> Keeper_hitl_resolution_batch.of_resolutions ~base_path ~keeper_name resolutions
;;

let settle_hitl_continuations ~base_path ~keeper_name ~cycle_outcome ~resolutions =
  let project_each write = List.map (fun resolution ->
    let result = try write resolution with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Error (Printexc.to_string exn) in
    resolution, result) resolutions in
  match continuation_settlement_of_cycle_outcome cycle_outcome with
  | Continuation_unsettled -> []
  | Continuation_settled_recorded ->
    project_each (fun resolution -> Keeper_approval_queue.ensure_settled_continuation_chat_projection
      ~base_path ~keeper_name ~resolution)
  | Continuation_settled_failed { route } ->
    project_each (fun resolution -> Keeper_approval_queue.ensure_failed_continuation_chat_projection
      ~base_path ~keeper_name ~resolution ~route)
;;

let hitl_selection_has_recorded_continuation ~projections
    (selection : Keeper_event_queue_state.pending_selection) =
  match selection.source.payload with
  | Keeper_event_queue.Hitl_resolved resolution ->
    List.exists (fun ((projected : Keeper_event_queue.hitl_resolution), result) ->
      String.equal projected.approval_id resolution.approval_id
      && match result with
         | Ok Keeper_approval_queue.Continuation_projection_recorded -> true
         | Ok Keeper_approval_queue.Continuation_projection_not_ready | Error _ -> false)
      projections
  | Keeper_event_queue.Bootstrap | Board_routing_pending _ | Board_signal _
  | Board_attention _ | Fusion_completed _ | Schedule_due _ | Connector_attention _
  | Ask_answered _ | Completion_authority_rejected _ | Task_cancelled _
  | Workspace_message _ | Delegate_completed _ | Composition_completed _
  | Tool_result_ready _ | Owned_job_completed _ | Task_outcome _ -> true
;;


let failure_reason_after_turn_status ~turn_fail_count current =
  if turn_fail_count <= 0
  then current
  else
    match current with
    | Some (Keeper_registry.Turn_consecutive_failures _) | None ->
      Some (Keeper_registry.Turn_consecutive_failures turn_fail_count)
    | Some
        ( Keeper_registry.Provider_runtime_error _
        | Keeper_registry.Turn_configuration_error _
        | Keeper_registry.Official_client_recovery_required _
        | Keeper_registry.Fiber_unresolved _
        | Keeper_registry.Exception _
        | Keeper_registry.Operator_interrupt ) -> current
;;

let refresh_failure_reason_after_turn ~registry_entry ~turn_fail_count =
  if turn_fail_count > 0
  then (
    let result =
      Keeper_registry.update_entry_exact registry_entry (fun latest ->
        { latest with
          last_failure_reason =
            failure_reason_after_turn_status
              ~turn_fail_count
              latest.last_failure_reason
        ; last_failure_at =
            (let reason =
               failure_reason_after_turn_status
                 ~turn_fail_count
                 latest.last_failure_reason
             in
             if Option.equal (=) reason latest.last_failure_reason
             then latest.last_failure_at
             else Option.map (fun _ -> Time_compat.now ()) reason)
        })
    in
    let _committed =
      Keeper_registry.exact_update_succeeded
        registry_entry
        ~site:"post_turn_failure_reason_refresh"
        result
    in
    ())
;;

(* Whether the event queue still holds a pending entry that warrants an
   immediate follow-up turn ([Steer] or [FollowUp]). [Coalesce] entries
   wait cleanly for the staggered tick or periodic boundary instead of
   spinning back-to-back turns. *)
let pending_stimulus_remains ~ctx ~keeper_name =
  match
    Keeper_registry_event_queue.peek_when_result
      ~base_path:ctx.config.base_path
      keeper_name
      ~now:(Time_compat.now ())
      ~ready:(fun (stimulus : Keeper_event_queue.stimulus) ->
        match Keeper_arrived_stimuli.inbound_mode_of_stimulus stimulus with
        | Keeper_arrived_stimuli.Steer | Keeper_arrived_stimuli.FollowUp -> true
        | Keeper_arrived_stimuli.Coalesce -> false)
  with
  | Ok (Some _) -> true
  | Ok None -> false
  | Error detail ->
    Log.Keeper.warn
      ~keeper_name
      "event queue peek after acked cycle failed; sleeping the cadence: %s"
      detail;
    false
;;

(* Shutdown sibling of [owner_turn_rejection_cycle_status] (audit S9): when the
   Owner inventory is already stopping, a concurrent keepalive chores tick or
   cycle start observes [Inventory_stopping] and falls back to the last known
   meta. That boundary stays at debug; every other lookup failure is an error. *)
let log_keepalive_meta_lookup_error
    ~keeper_name
    (error : Keeper_owner_registry.lookup_error)
  =
  match error with
  | Keeper_owner_registry.Inventory_stopping ->
    Log.Keeper.debug
      "%s: owner projection unavailable for keepalive meta during shutdown: %s"
      keeper_name
      (Keeper_owner_registry.lookup_error_to_string error)
  | Keeper_owner_registry.Inventory_not_installed _
  | Keeper_owner_registry.Owner_not_found _
  | Keeper_owner_registry.Owner_unavailable _
  | Keeper_owner_registry.Owner_initialization_failed _ ->
    Log.Keeper.error
      "%s: owner projection unavailable for keepalive meta: %s"
      keeper_name
      (Keeper_owner_registry.lookup_error_to_string error)
;;

(* The Keeper's meta as its Owner holds it now. The chores clock, each
   requester cycle and each autonomous turn read it at their own start: the
   Owner can hold a request while a chat turn runs, and that turn commits meta
   of its own. *)
let current_keepalive_meta ~(ctx : _ context) ~(fallback : keeper_meta) =
  let owner_meta =
    match
      Keeper_owner_registry.get ~base_path:ctx.config.base_path ~keeper_name:fallback.name
    with
    | Ok owner -> (Keeper_owner.projection owner).meta
    | Error error ->
      log_keepalive_meta_lookup_error ~keeper_name:fallback.name error;
      None
  in
  effective_keepalive_meta
    ~base_path:ctx.config.base_path
    ~fallback
    ~disk_meta_opt:owner_meta
;;

(* Whether the event queue holds an [At_tick] coalesced entry (non-Low
   urgency) that should wake on this Keeper's deterministic staggered tick
   grid rather than sleeping the full adaptive idle interval. *)
let pending_at_tick_stimulus_remains ~ctx ~keeper_name =
  match
    Keeper_registry_event_queue.peek_when_result
      ~base_path:ctx.config.base_path
      keeper_name
      ~now:(Time_compat.now ())
      ~ready:(fun (stimulus : Keeper_event_queue.stimulus) ->
        match Keeper_stimulus_wake_policy.effective_urgency stimulus with
        | Keeper_event_queue.Immediate | Keeper_event_queue.Normal -> true
        | Keeper_event_queue.Low -> false)
  with
  | Ok (Some _) -> true
  | Ok None -> false
  | Error _ -> false
;;

(* A serving deferred suffix is the failed turn's unfinished input, so it
   starts the next cycle without an Event Queue row. A path wait and the
   plain cadence start one only when the cycle acked its batch and more
   stimuli are pending; a wake does not cut a resting path's wait short
   (#34653). *)
let next_cycle_starts_now ~after_failure ~rollover ~stimuli_acked ~pending_stimulus =
  match after_failure, rollover with
  | Some (Continue_on_deferred_lane _), (Turn_was_rolled_over | No_rollover) -> true
  (* The turn that takes up a rolled-over one runs at once (RFC
     turn-rolls-over-when-one-turn-overflows-the-window, R4). A rolled-over
     cycle leaves no wait; one that did would keep it. *)
  | None, Turn_was_rolled_over -> true
  | Some (Wait_for_path_release _ | Turn_stalled _), (Turn_was_rolled_over | No_rollover)
  | None, No_rollover ->
    stimuli_acked && pending_stimulus ()
;;

let cycle_wake ~periodic_due ~deferred_runtime_lane =
  match deferred_runtime_lane with
  | Some _ -> Keeper_world_observation.Deferred_runtime_lane { periodic_due }
  | None ->
    if periodic_due
    then Keeper_world_observation.Periodic_tick
    else Keeper_world_observation.Attention_wake
;;

(* Wake labels choose why this turn runs; cadence accounting answers whether
   the periodic boundary was served. A deferred suffix wins the label but
   must not leave the same periodic boundary due for the next cycle.

   A turn that served a due schedule also serves the boundary, before it
   falls due. That turn is work the Keeper asked for, so the next periodic
   turn comes one interval after it, and a Keeper with a recurring
   self-schedule runs on one clock instead of two. A wake hint serves
   nothing, so it still cannot starve the due tick. *)
let periodic_cadence_after_cycle ~periodic_due ~due_schedule ~now cadence =
  match periodic_due, due_schedule with
  | true, (Due_schedule_served | No_due_schedule_served)
  | false, Due_schedule_served -> Keeper_keepalive_signal.consume_periodic ~now
  | false, No_due_schedule_served -> cadence
;;

(* RFC keeper-reaction-and-queue §4.4: a reaction turn is a turn the decision
   opened on the reactive channel, whether it finished, failed, crashed or was
   interrupted. A reactive decision whose turn never ran (the phase gate
   cancelled or skipped it, or the provider rests) is not one. *)
type idle_cycle =
  | Reaction_turn
  | Not_a_reaction
  | Undecided

let idle_cycle_of ~cycle_status ~decided_channel =
  match decided_channel with
  | None -> Undecided
  | Some Keeper_world_observation.Scheduled_autonomous -> Not_a_reaction
  | Some Keeper_world_observation.Reactive ->
    (match cycle_status with
     | Turn_cycle_turn_succeeded
     | Turn_cycle_turn_failed
     | Turn_cycle_crashed
     | Turn_cycle_interrupted -> Reaction_turn
     (* Lifecycle block, owner rejection and a busy owner end the cycle before
        a decision, so they arrive with [None]; they are listed for the
        exhaustive match. *)
     | Turn_cycle_without_turn
     | Turn_cycle_rested
     | Turn_cycle_lifecycle_blocked
     | Turn_cycle_owner_rejected
     | Turn_cycle_busy _ -> Not_a_reaction)
;;

(* The one transition of the next self-wake. The wake label separates a
   deferred suffix from a self-wake at the same boundary. A self-wake backs off
   whether its turn finished, failed or never opened; a reaction that failed
   leaves its rows in the queue for the pulled-in boundary to retry.
   The same wake passed to the decision carries the boundary for accounting. *)
let adaptive_idle_after_cycle
      ~(wake : Keeper_world_observation.cycle_wake)
      ~cycle_status
      ~decided_channel
      ~due_schedule
      ~now
      (state : Keeper_keepalive_signal.adaptive_idle_state)
  =
  match due_schedule with
  | Due_schedule_served ->
    (* #54338: a completed due schedule fills the boundary. *)
    Keeper_keepalive_signal.adaptive_idle_after_served_boundary ~now state
  | No_due_schedule_served ->
    let open Keeper_world_observation in
    (match wake, idle_cycle_of ~cycle_status ~decided_channel with
     | (Periodic_tick | Deferred_runtime_lane { periodic_due = true }), Reaction_turn ->
       Keeper_keepalive_signal.adaptive_idle_after_reaction_at_boundary ~now
     | Periodic_tick, Not_a_reaction ->
       Keeper_keepalive_signal.adaptive_idle_after_self_wake ~now state
     | Periodic_tick, Undecided
     | Deferred_runtime_lane { periodic_due = true }, (Not_a_reaction | Undecided) ->
       Keeper_keepalive_signal.adaptive_idle_hold_stage ~now state
     | (Attention_wake | Deferred_runtime_lane { periodic_due = false }), Reaction_turn ->
       Keeper_keepalive_signal.adaptive_idle_pull_in_on_reactive ~now state
     | (Attention_wake | Deferred_runtime_lane { periodic_due = false }), (Not_a_reaction | Undecided) ->
       state)
;;

(* A reaction turn that took its batch and did not finish leaves that batch in
   the queue. [adaptive_idle_after_cycle] has already pulled the next self-wake
   within one start interval, and the batch retries there. Capping the sleep at
   the next tick would retry it every tick (RFC keeper-reaction-and-queue
   §4.4). Any other cycle keeps the tick cap. *)
let sleeps_to_the_pulled_boundary ~cycle_status ~decided_channel =
  let left_its_batch =
    match cycle_status with
    | Turn_cycle_turn_failed | Turn_cycle_crashed | Turn_cycle_interrupted -> true
    | Turn_cycle_turn_succeeded
    | Turn_cycle_without_turn
    | Turn_cycle_lifecycle_blocked
    | Turn_cycle_owner_rejected
    | Turn_cycle_busy _
    | Turn_cycle_rested -> false
  in
  match left_its_batch, idle_cycle_of ~cycle_status ~decided_channel with
  | true, Reaction_turn -> true
  | true, (Not_a_reaction | Undecided)
  | false, (Reaction_turn | Not_a_reaction | Undecided) -> false
;;

(* A cycle that raises leaves no outcome to settle the deferred lane from.
   Settle empty instead of skipping: the slot and its durable file then agree
   that no suffix is running, so the next cycle walks from the head
   in-process and after a restart alike. Skipping leaves the slot Dispatched
   with the suffix file behind, and a restart resurrects a suffix the
   in-process next cycle never sees. *)
let run_cycle_and_settle_lane ~run ~settle ~lane_of_outcome =
  match run () with
  | outcome ->
    settle (lane_of_outcome outcome);
    outcome
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    settle None;
    Printexc.raise_with_backtrace exn backtrace
;;

let run_keepalive_unified_turn
      ~(periodic_due : unit -> bool)
      ~(ctx : _ context)
      ~(registry_entry : Keeper_registry.registry_entry)
      ~(meta_after_triage : keeper_meta)
      ~pending_board_events
      ~(stop : bool Atomic.t)
      ~(proactive_warmup_elapsed : bool)
      ~(reactive_wake : bool)
      ~(shared_context : Agent_core.Context.t)
      ~(deferred_runtime_lane :
          assignment_id:string -> Keeper_turn_driver.deferred_runtime_lane option)
      ~(on_deferred_runtime_consumed : Keeper_turn_driver.deferred_runtime_lane -> unit)
      ~(settle_deferred_runtime_lane :
          Keeper_turn_driver.deferred_runtime_lane option -> unit)
  : keepalive_turn_outcome
  =
  (* Gate continuations are reconciled here, at the head of a cycle that
     lifecycle admission let through, and not on the chores clock. A wake
     such as an approval lands on this fiber, so the cycle it starts resolves
     the Gate at once. Reconciliation also reads the session checkpoint, and
     here it never overlaps this Keeper's own autonomous turn. *)
  (match Keeper_direct_gate_continuation.reconcile ~config:ctx.config ~meta:meta_after_triage with
   | Ok () -> ()
   | Error detail -> Log.Keeper.warn "Gate continuation reconciliation: %s" detail);
  (* Why the cycle runs, from the periodic boundary and the suffix kept for
     [meta]'s runtime assignment as they stand now. *)
  let wake_now (meta : keeper_meta) =
    let deferred_runtime_lane =
      deferred_runtime_lane ~assignment_id:(Keeper_meta_contract.runtime_id_of_meta meta)
    in
    deferred_runtime_lane, cycle_wake ~periodic_due:(periodic_due ()) ~deferred_runtime_lane
  in
  (* The outcome's wake. A turn that starts reads it again. *)
  let outcome_wake = ref (snd (wake_now meta_after_triage)) in
  if not proactive_warmup_elapsed
  then (
    { meta = meta_after_triage
    ; cycle_status = Turn_cycle_without_turn
    ; stimuli_acked = false
    ; after_failure = None
    ; due_schedule = No_due_schedule_served
    ; decided_channel = None
    ; wake = !outcome_wake
    ; rollover = No_rollover
    })
  else
    (* Only a reactive turn that actually opens can pull the next self-wake
       forward. Admission and HITL revalidation can still end the cycle. *)
    let decided_channel = ref None in
    match
      Keeper_owner_registry.run_autonomous_turn
        ~base_path:ctx.config.base_path
        ~keeper_name:meta_after_triage.name
        (* Keep the caller's Tool/HTTP observer bindings captured before the
           Owner forks its child. *)
        (Keeper_tool_call_log.capture_commit_observer
         @@ Llm_provider.Http_request_observer.capture (fun () ->
           Keeper_turn_dispatch_authority.run (fun admission_token ->
    let meta_after_triage = current_keepalive_meta ~ctx ~fallback:meta_after_triage in
    (* The request may have waited behind a chat turn, so the wake is read
       again here. A runtime assignment that changed meanwhile keeps no suffix
       recorded for the old one, and a dropped suffix no longer names this
       turn's cause. Kept, the old label would skip the proactive gate and run
       a scheduled turn for a suffix the turn no longer has (#46120 review
       P2-3). A periodic boundary that fell due meanwhile counts. *)
    let deferred_runtime_lane, wake = wake_now meta_after_triage in
    outcome_wake := wake;
    let on_deferred_runtime_consumed () =
      Option.iter on_deferred_runtime_consumed deferred_runtime_lane
    in
    let source_batch = ref Keeper_heartbeat_source_batch.empty in
    let pulse_cause = ref None in
    let diagnostic_selection = ref None in
    let cycle_outcome_ref = ref None in
    let hitl_resolutions_for_cycle = ref [] in
    let selection_acked = ref false in
    let stimuli_acked = ref false in
    let event_queue_failed = ref false in
    (* At most one pulse entry per autonomous cycle: once [run_keeper_cycle] or
       an earlier queue/crash failure has counted this cycle in
       [Keeper_turn_pulse], subsequent settlement failures surface in registry
       state and logs without adding duplicate [Turn_failed] rows. *)
    let pulse_recorded = ref false in
    let turn_opened () = Option.is_some !pulse_cause in
    let record_event_queue_failure message =
      event_queue_failed := true;
      match !cycle_outcome_ref with
      | Some (Cycle.Failed _) ->
        (* The failed turn already recorded its failure counter. The queue
           error remains explicit in the log and durable pending state. *)
        ()
      | Some
          ( Cycle.Completed _
          | Cycle.Checkpointed _
          | Cycle.Rolled_over _
          | Cycle.Input_required _
          | Cycle.Cancelled _
          | Cycle.Skipped _
          | Cycle.Rested _
          )
      | None ->
        let should_record_pulse = turn_opened () && not !pulse_recorded in
        if should_record_pulse then pulse_recorded := true;
        record_crashed_cycle_failure
          ~record_pulse:should_record_pulse
          ~registry_entry
          ~cause:!pulse_cause
          (Event_queue_cycle_failed message)
    in
    try
      (match
         Keeper_board_attention_worker.settle_completed_snapshot
           ~base_path:ctx.config.base_path
           ~keeper_name:meta_after_triage.name
           ()
       with
       | Error detail ->
         Log.Keeper.error
           ~keeper_name:meta_after_triage.name
           "Board attention completion remains pending; it did not block this Keeper turn: %s"
           detail
       | Ok Keeper_board_attention_worker.No_completed_partition ->
         ()
       | Ok
           (Keeper_board_attention_worker.Completed_partitions_held
              { held = (_ : int); continuation_wake = _ }) ->
         (* The walk logged each held completion as an error. *)
         ()
       | Ok
           (Keeper_board_attention_worker.Partition_settled
              { candidate_id; continuation_wake = _ }) ->
         Log.Keeper.info
           "Board attention completed snapshot settled on owner lane keeper=%s last_candidate=%s"
           meta_after_triage.name
           candidate_id);
      let event_intake =
        Stimulus_intake.heartbeat_event_intake
          ~ctx
          ~meta_after_triage
          ~pending_board_events
      in
      source_batch := event_intake.source_batch;
      diagnostic_selection := event_intake.diagnostic_selection;
      let selected_source_authority () =
        match
          Keeper_meta_store.read_effective_meta
            ctx.config
            meta_after_triage.name
        with
        | Error message ->
          Error ("keeper meta read failed before dispatch: " ^ message)
        | Ok None -> Error "keeper meta disappeared before dispatch"
        | Ok (Some current) when current.paused ->
          Error "keeper paused before dispatch"
        | Ok (Some _) ->
          (match
             Keeper_heartbeat_source_batch.validate
               ~diagnostic:!diagnostic_selection
               ~standing:(fun selection ->
                 Keeper_registry_event_queue.admitted_selection_standing_result
                   ~base_path:ctx.config.base_path
                   meta_after_triage.name
                   ~selection)
               !source_batch
           with
           | Error _ as error -> error
           | Ok (admitted, withdrawn) ->
             (* These entries stopped being pending after intake: a schedule
                cancel or supersede, a transfer, another terminal, or a removal
                that writes no receipt. The turn still runs on the prompt it
                was given; they only leave the batch it settles at turn end,
                so the rest of the batch is not failed with them. *)
             List.iter
               (fun (selection : Keeper_event_queue_state.pending_selection) ->
                  Log.Keeper.info
                    ~keeper_name:meta_after_triage.name
                    "provider dispatch found a source withdrawn after intake post_id=%s kind=%s"
                    selection.source.post_id
                    (Keeper_event_queue.payload_kind_label selection.source.payload))
               withdrawn;
             source_batch := admitted;
             Ok ())
      in
      (match
         Keeper_turn_dispatch_authority.install
           admission_token
           selected_source_authority
       with
       | Ok () -> ()
       | Error message -> failwith message);
      (match event_intake.event_queue_intake_error with
       | None -> ()
       | Some error
         when
           Stimulus_intake.event_queue_intake_error_counts_as_cycle_failure
             error ->
         record_event_queue_failure
           (Stimulus_intake.event_queue_intake_error_to_string error)
       | Some _ -> ());
      let pending_board_events = event_intake.pending_board_events in
      let obs =
        Keeper_world_observation.observe
          ~pending_board_events:(Some pending_board_events)
          ~config:ctx.config
          ~meta:meta_after_triage
      in
      let scheduling =
        decide_keepalive_scheduling ~wake
          ~event_queue_triggers:event_intake.event_queue_triggers
          ~stop
          ~meta:meta_after_triage
          obs
      in
      let turn_decision = scheduling.turn_decision in
      (* A selected reactive source can still fail revalidation before the
         unified turn opens. Only its actual opening starts a reaction. *)
      (match turn_decision.channel with
       | Keeper_world_observation.Scheduled_autonomous ->
         decided_channel := Some Keeper_world_observation.Scheduled_autonomous
       | Keeper_world_observation.Reactive -> ());
      let should_run_turn =
        should_run_turn_after_event_intake
          ~scheduled:scheduling.should_run_turn
          ~event_queue_intake_error:event_intake.event_queue_intake_error
      in
      let verdict_strs =
        match event_intake.event_queue_intake_error with
        | None -> scheduling.verdict_reasons
        | Some error ->
          Stimulus_intake.event_queue_intake_error_reason_label error
          :: scheduling.verdict_reasons
      in
      let channel_str = scheduling.channel in
      if not should_run_turn
      then (
        (* #10008 fm3: emit per-reason skip counter so operators can
           see why proactive scheduler never fires for a given keeper.
           two Keepers stayed at [proactive_count_total=0,
           last_proactive_ts=0.0] for 45+ min despite
           proactive_enabled=true — the info log alone buried the
           reason across many lines.  Labelled counter lets Grafana
           split [keeper_paused] vs [reactive_disabled] vs
           [scheduled_autonomous_disabled] so the bootstrap problem
           ("need signals to fire, need to fire to generate signals")
           is visible fleet-wide. *)
        List.iter
          (fun reason_str ->
             Otel_metric_store.inc_counter proactive_skip_reason_metric
               ~labels:[ "keeper", meta_after_triage.name; "reason", reason_str ]
               ())
          verdict_strs;
        (* #10940 follow-up — Otel_metric_store counters aggregate skip reasons
           across time, but operators need recent skip verdict context
           when diagnosing idle/quiet keepers. Stamping the registry on
           every skip preserves that local context. *)
        Keeper_registry.record_skip_reasons
          ~base_path:ctx.config.base_path
          meta_after_triage.name
          ~reasons:verdict_strs;
        Keeper_registry.touch_last_turn_ts
          ~base_path:ctx.config.base_path
          meta_after_triage.name;
        let paused_info =
          if meta_after_triage.paused
          then (
            let paused_since_sec =
              match
                Workspace_resilience.Time.parse_iso8601_opt meta_after_triage.updated_at
              with
              | Some ts -> int_of_float (max 0.0 (Time_compat.now () -. ts))
              | None -> -1
            in
            Printf.sprintf " paused_since=%ds" paused_since_sec)
          else ""
        in
        let log_not_scheduled =
          match turn_decision.verdict with
          | Keeper_world_observation.Skip _ -> Log.Keeper.debug
          | Keeper_world_observation.Run _ -> Log.Keeper.info
        in
        log_not_scheduled
          "keepalive turn not scheduled for %s: should_run=%b channel=%s reasons=[%s] \
           idle=%ds since_last=%s%s"
          meta_after_triage.name
          should_run_turn
          channel_str
          (String.concat "," verdict_strs)
          obs.idle_seconds
          (Keeper_keepalive_signal.format_since_last_scheduled_autonomous
             turn_decision.since_last_scheduled_autonomous)
          paused_info);
      if should_run_turn
      then
        Log.Keeper.info
          "keepalive turn scheduled for %s: channel=%s reasons=%s"
          meta_after_triage.name
          channel_str
          (String.concat "," verdict_strs);
      let tool_usage_entries =
        Keeper_registry.tool_usage_of
          ~base_path:ctx.config.base_path
          meta_after_triage.name
      in
      let available_tools =
        Keeper_tool_policy.keeper_model_tool_names ()
      in
      let tool_diversity_summary =
        let stats = Keeper_tool_diversity.stats_of_registry_entries tool_usage_entries in
        Keeper_tool_diversity.compute_diversity ~available_tools stats
      in
      Keeper_tool_diversity.record_underused_tool_metrics
        ~keeper_name:meta_after_triage.name
        tool_diversity_summary;
      let audit_wall_clock = Time_compat.now () in
      let tool_diversity_entropy =
        if tool_usage_entries = []
        then None
        else Some tool_diversity_summary.normalized_entropy
      in
      Keeper_decision_audit.append
        ~keeper_name:meta_after_triage.name
        (Keeper_decision_audit.make
           ~cycle_id:
             (Printf.sprintf
                "cycle-%s-%Ld"
                meta_after_triage.name
                (Int64.of_float (audit_wall_clock *. 1000.0)))
           ~keeper_name:meta_after_triage.name
           ~turn_verdict:turn_decision.verdict
           ~wall_clock:audit_wall_clock
           ?tool_diversity_entropy
           ());
      Keeper_decision_audit.flush_if_needed
        ~base_path:ctx.config.base_path
        ~keeper_name:meta_after_triage.name;
      let meta_after_cycle =
        if Atomic.get stop
        then meta_after_triage
        else if should_run_turn
        then (
          let pre_turn_now = Time_compat.now () in
          match
            pre_turn_provider_rest
              ~now:pre_turn_now
              ~keeper_name:meta_after_triage.name
              ~assignment_id:(Keeper_meta_contract.runtime_id_of_meta meta_after_triage)
              ~deferred_runtime_lane
          with
          | Some ({ Keeper_turn_driver.release_at; waiting_on; basis = _ } as rest) ->
            Log.Keeper.info
              ~keeper_name:meta_after_triage.name
              "%s: deferring scheduled turn before dispatch; %s rests until %.0f \
               (remaining %.0fs)"
              meta_after_triage.name
              waiting_on
              release_at
              (Float.max 0.0 (release_at -. pre_turn_now));
            cycle_outcome_ref :=
              Some
                (Cycle.Rested { meta = meta_after_triage; rest; deferred_runtime_lane });
            meta_after_triage
          | None ->
          (* fd/disk pressure is pre-checked
             by [classify_turn_intake_admission] in [run_heartbeat_loop] BEFORE
             stimulus intake, so a stimulus is never consumed and requeued under
             pressure, and this branch is reached only when a turn is admitted. *)
          (* Captured before dispatch: a source withdrawn after intake leaves
             [source_batch] there, and its turn-entry reaction still gets its
             closing half below. *)
          let turn_stimuli = Keeper_heartbeat_source_batch.stimuli !source_batch in
          let event_bus = Event_bus_slots.get_keeper () in
          (* Preserve the typed resolution as input to the originating
             Keeper's external-effect Gate. It is not an AGENT_CORE approval. *)
          let hitl_resolutions = select_hitl_resolutions
            ~base_path:ctx.config.base_path ~keeper_name:meta_after_triage.name
            ~stimuli:turn_stimuli
            ~peek:(fun () ->
              let peeked = Stimulus_intake.ready_hitl_resolution_peek
                ~base_path:ctx.config.base_path ~keeper_name:meta_after_triage.name in
              Option.iter (fun (resolution : Keeper_event_queue.hitl_resolution) ->
                Log.Keeper.info
                  "hitl resolution projected from pending queue approval=%s decision=%s (keeper=%s)"
                  resolution.approval_id
                  (Keeper_event_queue.hitl_resolution_decision_to_string resolution.decision)
                  meta_after_triage.name) peeked;
              peeked)
          in
          let turn_input =
            Keeper_heartbeat_source_batch.for_turn ~reactive:reactive_wake !source_batch
          in
          let run_fresh_cycle () =
            match hitl_resolutions with
            | Error error ->
              (* No host replay or provider dispatch may start on a changed
                 admitted vector. Every exact wake remains pending for intake
                 to classify again; a peek never repairs a nonempty vector. *)
              record_event_queue_failure
                ("HITL input revalidation failed: " ^ Keeper_hitl_resolution_batch.join_error_to_string error);
              Cycle.Skipped meta_after_triage
            | Ok hitl_resolutions ->
              hitl_resolutions_for_cycle := Keeper_hitl_resolution_batch.resolutions hitl_resolutions;
              let outcome =
                run_keeper_cycle
                  ~on_turn_started:(fun () ->
                    decided_channel := Some turn_decision.channel;
                    pulse_cause := Keeper_turn_pulse.cause_of_decision turn_decision;
                    record_replay_owned_turn_started_reactions
                      ~ctx ~keeper_name:meta_after_triage.name turn_stimuli)
                  ~admission_token
                  ~record_pulse:(not !pulse_recorded)
                  ?deferred_runtime_lane
                  ~on_deferred_runtime_consumed
                  ?event_bus
                  ~hitl_resolutions
                  ~ctx
                  ~meta_after_triage
                  ~stop
                  ~obs
                  ~turn_decision
                  ~shared_context
                  ~turn_input
                  ()
              in
              if Cycle.recorded_pulse ~turn_started:(turn_opened ()) outcome then pulse_recorded := true;
              outcome
          in
          let run_cycle () = run_fresh_cycle () in
          let cycle_outcome =
            run_cycle_and_settle_lane
              ~run:run_cycle
              ~settle:settle_deferred_runtime_lane
              ~lane_of_outcome:Cycle.deferred_runtime_lane
          in
          cycle_outcome_ref := Some cycle_outcome;
          (* What the next turn is told about this one moved into
             [Keeper_heartbeat_loop_cycle.run_keeper_cycle]: every lane runs
             through that wrapper, so the stop reason crosses lanes now
             instead of living in this loop's ref. *)
          (* The closing half of the turn-entry reactions written above. The
             stimulus's evidence otherwise ends at "a turn started", and what
             the turn did is recovered by comparing that clock against the
             keeper's calls. *)
          if turn_opened () then record_replay_owned_turn_finished_reactions
            ~ctx
            ~keeper_name:meta_after_triage.name
            ~disposition:(Cycle.turn_disposition cycle_outcome)
            turn_stimuli;
          Cycle.meta cycle_outcome)
        else meta_after_triage
      in
      let record_terminal_selection_result
            ~label
            ~(selection : Keeper_event_queue_state.pending_selection)
            result
        =
        (match result with
         | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
           Log.Keeper.info
             ~keeper_name:meta_after_triage.name
             "%s found its admitted source withdrawn from the queue post_id=%s kind=%s"
             label
             selection.source.post_id
             (Keeper_event_queue.payload_kind_label selection.source.payload)
         | Ok (Keeper_registry_event_queue.Turn_source_acked _) | Error _ -> ());
        let settlement = turn_terminal_settlement ~label result in
        Option.iter record_event_queue_failure settlement.queue_failure;
        if settlement.settled then selection_acked := true;
        settlement.settled
      in
      let terminalize_completed_selection ~selection =
        match Stimulus_intake.complete_selected_source ~config:ctx.config
                ~keeper_name:meta_after_triage.name ~selection with
        | Ok None -> false
        | Ok (Some result) -> record_terminal_selection_result ~label:"turn completion" ~selection (Ok result)
        | Error _ as error -> record_terminal_selection_result ~label:"turn completion" ~selection error
      in
      let disposition =
        batch_disposition_of_cycle_outcome !cycle_outcome_ref
      in
      let projections = settle_hitl_continuations
        ~base_path:ctx.config.base_path ~keeper_name:meta_after_triage.name
        ~cycle_outcome:!cycle_outcome_ref ~resolutions:!hitl_resolutions_for_cycle in
      List.iter (fun ((resolution : Keeper_event_queue.hitl_resolution), result) ->
        match result with
        | Ok Keeper_approval_queue.Continuation_projection_recorded
        | Ok Keeper_approval_queue.Continuation_projection_not_ready -> ()
        | Error detail ->
          Log.Keeper.warn ~keeper_name:meta_after_triage.name
            "approval continuation projection failed approval=%s: %s" resolution.approval_id detail;
          record_event_queue_failure
            ("approval continuation projection failed approval=" ^ resolution.approval_id ^ ": " ^ detail))
        projections;
      (* Every entry admitted into this turn (the primary plus any
         Connector_attention batch companions) shares the turn's outcome. A
         completed turn acknowledges delivered members; each HITL member
         additionally needs its own continuation receipt. Failed turns retain
         their existing quarantine/defer/preserve disposition. *)
      (match Keeper_heartbeat_source_batch.selections !source_batch with
       | [] -> ()
       | (_ :: _) as selections ->
           let remove_completed_selections ~should_ack =
             let should_ack selection =
               should_ack selection
               && hitl_selection_has_recorded_continuation
                    ~projections selection
             in
             let selections_to_ack, retained_selections =
               List.partition should_ack selections
             in
             let all_acked =
               List.fold_left
                 (fun all_acked selection ->
                    let acked = terminalize_completed_selection ~selection in
                    all_acked && acked)
                 true
                 selections_to_ack
             in
             stimuli_acked := all_acked && List.is_empty retained_selections
           in
           match disposition with
           | Batch_ack_completed ->
             remove_completed_selections ~should_ack:(fun _ -> true)
           | Batch_ack_attention_only ->
             (match retain_checkpoint_continuations
                ~base_path:ctx.config.base_path
                ~keeper_name:meta_after_triage.name selections with
              | Ok () -> ()
              | Error detail -> record_event_queue_failure
                  ("checkpoint continuation retention failed: " ^ detail));
             (* Source policy is shared with retention: a failed rotation
                cannot turn an unread result/message into delivered attention. *)
             remove_completed_selections
               ~should_ack:(fun selection ->
                 checkpoint_source_may_ack
                   selection.Keeper_event_queue_state.source.payload)
           | Batch_no_action -> ());
      let cycle_status =
        if !event_queue_failed
        then Turn_cycle_crashed
        else
          match !cycle_outcome_ref with
          | Some (Cycle.Rested _) -> Turn_cycle_rested
          | Some (Cycle.Completed { meta }) ->
            Keeper_turn_broadcast.succeeded
              ~keeper_name:meta.name ~elapsed_ms:meta.runtime.usage.last_latency_ms;
            Turn_cycle_turn_succeeded
          | Some (Cycle.Checkpointed _ | Cycle.Rolled_over _ | Cycle.Input_required _) ->
            Turn_cycle_turn_succeeded
          | Some (Cycle.Failed _) -> Turn_cycle_turn_failed
          (* The phase gate ended the cycle before a turn ran. *)
          | Some (Cycle.Cancelled _ | Cycle.Skipped _)
          | None -> Turn_cycle_without_turn
      in
      { meta = meta_after_cycle
      ; cycle_status
      ; stimuli_acked = !stimuli_acked
      ; after_failure =
          after_failure_of_cycle_outcome
            ~now:(Time_compat.now ())
            !cycle_outcome_ref
      ; due_schedule =
          due_schedule_service_of_cycle
            ~cycle_status
            ~stimuli_acked:!stimuli_acked
            ~batch_has_due_schedule:
              (batch_has_due_schedule
                 (Keeper_heartbeat_source_batch.selections !source_batch))
      ; decided_channel = !decided_channel
      ; wake
      ; rollover =
          (match !cycle_outcome_ref with
           | Some (Cycle.Rolled_over _) -> Turn_was_rolled_over
           | Some
               ( Cycle.Completed _
               | Cycle.Checkpointed _
               | Cycle.Input_required _
               | Cycle.Cancelled _
               | Cycle.Skipped _
               | Cycle.Failed _
               | Cycle.Rested _ )
           | None -> No_rollover)
      }
    with
    | exn when Keeper_registry_types.is_operator_interrupt exn ->
      (* The Owner failed the child switch with this exception, so
         [Switch.run] re-raises it whatever this body returns. Let it
         propagate; [run_autonomous_turn] answers [`Interrupted] and the
         outcome is built once, below. *)
      let backtrace = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace exn backtrace
    | Eio.Cancel.Cancelled _ as e ->
      let backtrace = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace e backtrace
    | Keeper_registry.Keeper_fiber_crash as e ->
      let backtrace = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace e backtrace
    | exn ->
      (* T6 audit: keep the fiber alive, but surface the crash as a
         turn failure so the caller does not record a success for a
         cycle that never completed. *)
      handle_cycle_exception
        ~record_pulse:(turn_opened () && not !pulse_recorded)
        ~registry_entry
        ~meta:meta_after_triage
        ~decided_channel:!decided_channel
        ~wake
        ~cause:!pulse_cause
        exn)))
    with
  | Ok (`Ran outcome) -> outcome
  | Ok `Interrupted ->
    interrupted_cycle_outcome
      ~meta:meta_after_triage
      ~decided_channel:!decided_channel
      ~wake:!outcome_wake
  | Ok (`Busy ((Keeper_owner.Turn_busy (Some in_flight)) as block)) ->
    Log.Keeper.info
      ~keeper_name:meta_after_triage.name
      "keeper owner busy before stimulus intake: %s"
      (Keeper_owner.autonomous_block_to_string
         (Keeper_owner.Turn_busy (Some in_flight)));
    { meta = meta_after_triage
    ; cycle_status = Turn_cycle_busy block
    ; stimuli_acked = false
    ; after_failure = None
    ; due_schedule = No_due_schedule_served
    ; decided_channel = None
    ; wake = !outcome_wake
    ; rollover = No_rollover
    }
  | Ok
      (`Busy
        (( Keeper_owner.Turn_busy None
         | Keeper_owner.Admission_paused
         | Keeper_owner.Shutdown_requested _ ) as block)) ->
    { meta = meta_after_triage
    ; cycle_status = Turn_cycle_busy block
    ; stimuli_acked = false
    ; after_failure = None
    ; due_schedule = No_due_schedule_served
    ; decided_channel = None
    ; wake = !outcome_wake
    ; rollover = No_rollover
    }
  | Error error ->
    let cycle_status = owner_turn_rejection_cycle_status error in
    (match cycle_status with
     | Turn_cycle_owner_rejected ->
       Log.Keeper.error
         ~keeper_name:meta_after_triage.name
         "keeper owner rejected autonomous turn: %s"
         (Keeper_owner_registry.command_error_to_string error)
     | Turn_cycle_turn_succeeded | Turn_cycle_turn_failed
     | Turn_cycle_without_turn | Turn_cycle_lifecycle_blocked
     | Turn_cycle_interrupted | Turn_cycle_crashed | Turn_cycle_busy _
     | Turn_cycle_rested -> ());
    { meta = meta_after_triage
    ; cycle_status
    ; stimuli_acked = false
    ; after_failure = None
    ; due_schedule = No_due_schedule_served
    ; decided_channel = None
    ; wake = !outcome_wake
    ; rollover = No_rollover
    }
;;

let refresh_work_as_heartbeat = Keeper_heartbeat_loop_refresh_work.refresh_work_as_heartbeat


(* Formal contract anchor (OCaml -> Rocq) — plan §19 Cycle 27 anchor for
   B1 (Heartbeat).  Authoritative contract is
   proofs/keeper_heartbeat/KeeperHeartbeatLaws.v (replacing the former
   KeeperHeartbeat.tla).

   The proof suite models [run_heartbeat_loop]'s heartbeat signal protocol:

   Action mapping (Rocq -> OCaml):
     WakeupSignal     external code sets [wakeup] Atomic to true
                      (e.g., wakeup_keeper / operator_resume).
     HeartbeatTick    [Keeper_keepalive_signal.interruptible_sleep]
                      consumes the wakeup via
                      [Atomic.compare_and_set wakeup true false], then
                      the loop body services the pending event.
     TurnComplete     turn body finishes; loop returns to next sleep
                      cycle.
     MissedWakeup     bug action — the wakeup is observed and cleared
                      but the loop fails to start a turn.  In OCaml
                      this would be a regression where the
                      compare_and_set succeeds but the surrounding
                      branch returns early without dispatching.  The
                      spec's NoMissedSignals invariant catches that
                      drift; in code, the structural invariant is
                      that every successful compare_and_set returns [Woken]
                      and recurs directly into dispatch without another
                      policy decision or sleep. *)

let run_heartbeat_loop
      ~proactive_warmup_sec
      ~(registry_entry : Keeper_registry.registry_entry)
      (ctx : _ context)
      (m : keeper_meta)
      (stop : bool Atomic.t)
      ~(wakeup : bool Atomic.t)
      ~(cadence_sleeping : bool Atomic.t)
  : unit
  =
  let keepalive_started_ts = Time_compat.now () in
  let last_snapshot_ts = ref 0.0 in
  (* The presence failure count. The chores clock raises and clears it, and
     a work-health refresh here clears it (see
     {!Keeper_heartbeat_chores_clock.tick}). *)
  let consecutive_failures = ref 0 in
  (* Cycle 43: [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v] [hb_turn_state]
     mirror. Single-fiber by construction — only this loop body reads/writes
     the ref. *)
  let turn_running = ref false in
  (* Phase 0: per-stage timing rings, shared with the chores clock. The ring
     size is read once at lane start, so a changed size applies at the next
     lane start. *)
  let stage_timing = Keeper_keepalive_signal.create_stage_timing () in
  let work_as_hb () = Runtime_params.get Runtime_settings.keeper_work_as_hb_enabled in
  (* Persistent AGENT_CORE Context.t — created once per keeper lifecycle.
     AGENT_CORE Context.t is a mutable cross-turn state container for values
     written directly into the shared context. This preserves shared
     metadata across turns, but per-turn context_injector-local timing
     and tool-call counters are recreated inside run_turn and therefore
     do not accumulate for the full keeper lifecycle. *)
  let shared_context = Agent_core.Context.create () in
  let deferred_runtime_lane_slot =
    Deferred_lane_slot.restore
      ~lane_now:Deferred_lane_slot.current_lane
      ~base_path:ctx.config.base_path
      ~keepers_dir:(Workspace.keepers_runtime_dir ctx.config)
      ~keeper_name:m.name
  in
  (* Mtime-based change detection for keeper meta disk reads.
     Avoids re-parsing the JSON file on every heartbeat cycle when
     no operator has modified it.  Initialized to 0.0 so the first
     cycle always reads. *)
  (* Wake-source carry (thundering-herd fix). Records whether the most recent
     sleep ended via an external broadcast wakeup ([Woken]) or this keeper's own
     cadence timer ([Timeout]). Read at turn dispatch so a broadcast-driven early
     wake does not let the GLOBAL task backlog drive a turn on every keeper at
     once. Single-fiber owned, like the other loop-local refs above. *)
  let last_wake_source = ref Keeper_keepalive_signal.Timeout in
  let cadence_clock = Monotonic_deadline.start () in
  let cadence_now () = Monotonic_deadline.elapsed_seconds cadence_clock in
  let base_interval_sec () =
    float_of_int (Keeper_heartbeat_snapshot.keepalive_interval_sec ())
  in
  (* Consecutive turns that failed on a silent stream or a dropped connection,
     read and written by [settle_stall_retry] once per cycle. Single-fiber
     owned, like the other loop-local refs above. *)
  let stalled_turns = ref 0 in
  let adaptive_idle =
    ref
      (Keeper_keepalive_signal.adaptive_idle_init
         ~now:(cadence_now ())
         ~warmup_sec:(float_of_int (max 0 proactive_warmup_sec)))
  in
  let rec loop () =
    if Atomic.get stop
    then ()
    else (
      (* Yield before each heartbeat cycle to prevent N keeper fibers
               from monopolizing the Eio scheduler during CPU-bound phases
               (tool filtering, snapshot construction, prompt building). *)
      Eio_guard.fair_yield ();
      Keeper_keepalive_signal.clear_at_tick_pending
        ~base_path:ctx.config.base_path
        ~keeper_name:m.name;
      let meta_current = current_keepalive_meta ~ctx ~fallback:m in
      (* A live lane evaluates every configured heartbeat tick. Busy/idle
         labels, observer count, and prior activity never suppress the cycle;
         an explicit wake atomically cuts the sleep for this Keeper only.
         Presence and the snapshot run on the chores clock, so a cycle that
         waits for its turn does not hold them back. Gate reconciliation runs
         at the head of the admitted cycle (see run_keepalive_unified_turn). *)
        let now_ts = Time_compat.now () in
        let t_board_start = now_ts in
        (* Compute warmup state BEFORE board collection so cursor
                 is not advanced while keeper cannot act on events. *)
        let proactive_warmup_elapsed =
          proactive_warmup_sec <= 0
          || now_ts -. keepalive_started_ts >= float_of_int proactive_warmup_sec
        in
        (* Lifecycle state is evaluated before durable stimulus intake. Resource
           pressure remains observable but cannot pre-empt every Keeper lane;
           concrete I/O boundaries report their own failures explicitly. *)
        let lifecycle_state =
          Keeper_lifecycle_admission.state
            ~paused:meta_current.paused
            ~latched_reason:meta_current.latched_reason
        in
        let intake_admission =
          classify_turn_intake_admission
            ~lifecycle:
              (Keeper_lifecycle_admission.admit_autonomous lifecycle_state)
        in
        let admitted_turn =
          match intake_admission with
          | Intake_admitted -> true
          | Intake_lifecycle_blocked _ -> false
        in
        (match intake_admission with
         | Intake_admitted -> ()
         | Intake_lifecycle_blocked denial ->
           let reason =
             Keeper_lifecycle_admission.autonomous_denial_to_wire denial
           in
           Otel_metric_store.inc_counter
             Keeper_metrics.(to_string LifecycleDispatchRejections)
             ~labels:
               [ "keeper", meta_current.name
               ; "event", "heartbeat_pre_intake"
               ; "reason", reason
               ]
             ();
           Keeper_registry.record_skip_reasons
             ~base_path:ctx.config.base_path
             meta_current.name
             ~reasons:[ "lifecycle_" ^ reason ];
           Log.Keeper.info
             "%s: heartbeat intake denied by lifecycle admission: %s"
             meta_current.name
             reason;
           (* [autonomous_denial] carries one variant, an ordinary pause, which
              keeps the lane parked so an explicit resume stays local. The loop
              therefore never stops itself here. *)
           Keeper_registry.touch_last_turn_ts
             ~base_path:ctx.config.base_path
             meta_current.name
         );
        let pending_board_events, meta_after_triage =
          if admitted_turn
          then
            collect_keepalive_board_events
              ~ctx
              ~meta_current
              ~proactive_warmup_elapsed
          else [], meta_current
        in
        let t_board_end = Time_compat.now () in
        let t_turn_start = t_board_end in
        (* Read again when the turn starts: the request can wait while the
           periodic boundary falls due. *)
        let periodic_due () =
          Keeper_keepalive_signal.adaptive_idle_is_due
            ~base_interval_sec:(base_interval_sec ())
            ~now:(cadence_now ())
            !adaptive_idle
        in
        let deferred_runtime_lane ~assignment_id =
          Deferred_lane_slot.for_assignment deferred_runtime_lane_slot ~assignment_id
        in
        let dispatch_snapshot =
          Runtime.keeper_dispatch_snapshot ~keeper_name:m.name
        in
        let turn_outcome =
          if not admitted_turn
          then (
            { meta = meta_current
            ; cycle_status = Turn_cycle_lifecycle_blocked
            ; stimuli_acked = false
            ; after_failure = None
            ; due_schedule = No_due_schedule_served
            ; decided_channel = None
            ; wake =
                cycle_wake
                  ~periodic_due:(periodic_due ())
                  ~deferred_runtime_lane:
                    (deferred_runtime_lane
                       ~assignment_id:
                         (Keeper_meta_contract.runtime_id_of_meta meta_current))
            ; rollover = No_rollover
            })
          else (
            (* Cycle 43: [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v]
               [Hb_turn_complete] bracket — the [turn_running] flag toggles
               around the dispatch and the pre/post guards mirror [hb_turn]
               transition [Hb_running -> Hb_idle]. *)
            turn_running := true;
            (* [Woken] => this cycle was triggered by an external broadcast, not
               the keeper's own cadence. The distinction is recorded as the
               turn's wake reason. *)
            let reactive_wake =
              match !last_wake_source with
              | Keeper_keepalive_signal.Woken -> true
              | Keeper_keepalive_signal.Timeout | Keeper_keepalive_signal.Stopped ->
                false
            in
            let r =
              run_keepalive_unified_turn
                ~periodic_due
                ~ctx
                ~registry_entry
                ~meta_after_triage
                ~pending_board_events
                ~stop
                ~proactive_warmup_elapsed
                ~reactive_wake
                ~shared_context
                ~deferred_runtime_lane
                ~on_deferred_runtime_consumed:
                  (Deferred_lane_slot.consume deferred_runtime_lane_slot)
                ~settle_deferred_runtime_lane:
                  (Deferred_lane_slot.settle deferred_runtime_lane_slot)
            in
            Keeper_keepalive_signal.pre_turn_complete_heartbeat ~turn_running;
            turn_running := false;
            Keeper_keepalive_signal.post_turn_complete_heartbeat ~turn_running;
            r)
        in
        let turn_outcome, stall_retry_pending =
          let count, after_failure =
            settle_stall_retry
              ~now:(Time_compat.now ())
              ~limits:(fun () ->
                ( Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec ()
                , Env_config_keeper.KeeperKeepalive.stall_retry_max () ))
              ~stalled_turns:(!stalled_turns)
              ~cycle_status:turn_outcome.cycle_status
              turn_outcome.after_failure
          in
          stalled_turns := count;
          let stall_retry_pending =
            match turn_outcome.after_failure, after_failure with
            | Some (Turn_stalled { runtime_id }), Some (Wait_for_path_release { release_at; _ }) ->
              Log.Keeper.info
                ~keeper_name:m.name
                "%s: %s stalled; the pending input runs again from its start in %.0fs \
                 (stalled turn %d in a row)"
                m.name
                runtime_id
                (Float.max 0.0 (release_at -. Time_compat.now ()))
                count;
              true
            | ( ( Some (Turn_stalled _ | Continue_on_deferred_lane _ | Wait_for_path_release _)
                | None )
              , ( Some (Turn_stalled _ | Continue_on_deferred_lane _ | Wait_for_path_release _)
                | None ) ) -> false
          in
          { turn_outcome with after_failure }, stall_retry_pending
        in
        let meta_after_proactive = turn_outcome.meta in
        (match decide_keepalive_cycle_action turn_outcome.cycle_status with
         | Defer_autonomous_work block ->
            Keeper_registry.record_skip_reasons
              ~base_path:ctx.config.base_path
              m.name
              ~reasons:
                [ "keeper_owner_"
                  ^ Keeper_owner.autonomous_block_kind block
                ];
            Log.Keeper.info
              ~keeper_name:m.name
              "Keeper Owner deferred autonomous work: %s; this keepalive cycle \
               records no turn status, crash, or work-health refresh"
              (Keeper_owner.autonomous_block_to_string block)
         | Skip_interrupted_turn ->
           Log.Keeper.info
             ~keeper_name:m.name
             "%s: operator-interrupted cycle records no turn status or work-health refresh"
             m.name
         | Skip_unadmitted_cycle ->
           (* Lifecycle admission or the Owner registry refused the cycle
              where it arose, and that site logged it. No turn ran, so the
              cycle records no turn status and leaves the work-health lease
              as it was. *)
           ()
         | Refresh_without_turn_status ->
           (* No turn ran in this cycle, or the provider stated when its
              quota resets and the turn had no effect: it neither succeeded
              nor failed, so the Keeper's failure observations stay as they
              were. The cycle itself ran, so it renews the work-health
              lease. *)
           refresh_work_as_heartbeat
             ~ctx
             ~meta_after_proactive
             ~proactive_warmup_elapsed
             ~work_as_hb
             ~consecutive_failures
         | Record_turn_status (turn_result, work_heartbeat_action) ->
             (* The turn's own outcome already wrote the turn failure
                observation; the lifecycle phase does not record it. A
                failed turn refreshes the failure cause from the stored
                streak. *)
             (match turn_result with
              | Cycle_turn_failed ->
                let turn_fail_count =
                  Keeper_registry.get_turn_failures
                    ~base_path:ctx.config.base_path
                    m.name
                in
                refresh_failure_reason_after_turn
                  ~registry_entry
                  ~turn_fail_count
              | Cycle_turn_succeeded -> ());
             (* Phase 1: work-as-heartbeat — renew point (b).
                After turn, call Workspace.heartbeat to prove workspace I/O health.
                On success: reset consecutive_failures.
                T6 audit: a crashed cycle proves nothing about health — do not
                reset consecutive_failures for it. *)
             (match work_heartbeat_action with
              | Refresh_work_heartbeat ->
               refresh_work_as_heartbeat
                 ~ctx
                 ~meta_after_proactive
                 ~proactive_warmup_elapsed
                 ~work_as_hb
                 ~consecutive_failures
              | Preserve_work_heartbeat ->
               Log.Keeper.info
                 "%s: skipping work-as-heartbeat refresh after crashed keepalive cycle"
                 m.name));
        let t_turn_end = Time_compat.now () in
        (* Phase 0: record this fiber's stages; the chores clock records its
           own. *)
        Keeper_keepalive_signal.(
          record_stage stage_timing.board ~started:t_board_start ~finished:t_board_end;
          record_stage stage_timing.turn ~started:t_turn_start ~finished:t_turn_end);
        (* Carry the inter-cycle sleep result into the next iteration so the
           turn evaluator can distinguish a broadcast wakeup ([Woken]) from this
           keeper's configured cadence ([Timeout]).

           A cycle that acked its stimulus batch and left more entries pending
           does not sleep the cadence: the queue is the wake signal, and the
           next cycle dispatches as [Woken]. A checkpointed, failed, or busy
           cycle keeps the cadence so a turn that made no progress is not
           re-run back to back.

           A failed cycle follows [turn_outcome.after_failure]
           (RFC-provider-path-rest). When the driver deferred the input to a
           path that is not resting, a pending input runs on it at once: the
           next turn is that path, not the same turn again. When the path the
           input goes to next rests, the sleep lasts until its release, and a
           rate limit or quota wait is not cut short by a stimulus: every wake
           that cut it short re-ran the same refused call (183 failed turns in
           41 minutes, 2026-09-09, #34653). The queue keeps the stimulus; the
           wakeup is consumed when the wait ends. *)
        let cycle_now = cadence_now () in
        (* A rolled-over turn did not finish the work its wake was for. The
           boundary stays as it was, so the turn that takes the work up at once
           runs under the same wake. *)
        (* The same holds for a stalled turn that runs again: a periodic turn
           with an empty queue finds nothing to run once its boundary is
           consumed, so the retry would end in a cycle without a turn. *)
        (match turn_outcome.rollover, stall_retry_pending with
         | Turn_was_rolled_over, (true | false) | No_rollover, true -> ()
         | No_rollover, false ->
           adaptive_idle :=
             adaptive_idle_after_cycle
               ~wake:turn_outcome.wake
               ~cycle_status:turn_outcome.cycle_status
               ~decided_channel:turn_outcome.decided_channel
               ~due_schedule:turn_outcome.due_schedule
               ~now:cycle_now
               !adaptive_idle);
        (match turn_outcome.after_failure with
         | Some (Continue_on_deferred_lane { next_runtime_id }) ->
           Log.Keeper.info
             ~keeper_name:m.name
             "%s: the failed turn deferred its input to %s, which is not resting; \
              the next cycle takes it without waiting"
             m.name
             next_runtime_id
         | Some (Wait_for_path_release { release_at; waiting_on; basis = _ })
           when not stall_retry_pending ->
           Log.Keeper.warn
             ~keeper_name:m.name
             "%s: the next dispatch waits %.0fs for %s to be released at %.0f; \
              stimuli queued meanwhile are served when it ends"
             m.name
             (Float.max 0.0 (release_at -. Time_compat.now ()))
             waiting_on
             release_at
         | Some (Wait_for_path_release _) -> ()
         | Some (Turn_stalled { runtime_id }) ->
           Log.Keeper.warn
             ~keeper_name:m.name
             "%s: %s stalled again, %d stalled turns in a row; the stall retry \
              stops here and the pending input runs again on the plain cadence"
             m.name
             runtime_id
             !stalled_turns
         | None -> ());
        let wake_policy =
          match turn_outcome.after_failure with
          | Some (Wait_for_path_release _) ->
            Keeper_keepalive_signal.Serve_wakeup_after_duration
          | Some (Continue_on_deferred_lane _ | Turn_stalled _) | None ->
            Keeper_keepalive_signal.Interrupt_on_wakeup
        in
        let interrupt_when =
          match turn_outcome.after_failure with
          | Some (Wait_for_path_release { basis; release_at = _; waiting_on = _ }) ->
            let assignment_id = Keeper_meta_contract.runtime_id_of_meta turn_outcome.meta in
            let deferred_runtime_lane =
              Deferred_lane_slot.for_assignment deferred_runtime_lane_slot ~assignment_id
            in
            let invalidated =
              provider_wait_interrupt ~keeper_name:m.name ~dispatch_snapshot
                ~assignment_id ~deferred_runtime_lane ~basis
            in
            (fun () -> invalidated ~now:(Time_compat.now ()))
          | Some (Continue_on_deferred_lane _ | Turn_stalled _) | None ->
            (fun () ->
              Keeper_keepalive_signal.at_tick_due
                ~base_path:ctx.config.base_path
                ~keeper_name:m.name
                ~now:(Time_compat.now ()))
        in
        (* The cadence handshake stays offered while a path rests: it is also
           how [Keeper_status_runtime.keeper_metric_producer_active] knows a
           failing lane is in its legitimate sleep, and withholding it (#34670)
           marked the keeper's metric source stale once a wait outlived the
           freshness SLO. A cadence change taken during a wait is honoured
           when the wait ends; the producer is told its signal was taken,
           which is true, only later than the outcome vocabulary can say. *)
        let sleep_duration () =
          match turn_outcome.after_failure with
          | Some (Wait_for_path_release { release_at; waiting_on = _; basis = _ }) ->
            Float.max 0.0 (release_at -. Time_compat.now ())
          | Some (Continue_on_deferred_lane _ | Turn_stalled _) | None ->
            let periodic_wait =
              Keeper_keepalive_signal.adaptive_idle_remaining
                ~base_interval_sec:(base_interval_sec ())
                ~now:(cadence_now ())
                !adaptive_idle
            in
            if (not
                  (sleeps_to_the_pulled_boundary
                     ~cycle_status:turn_outcome.cycle_status
                     ~decided_channel:turn_outcome.decided_channel))
               && pending_at_tick_stimulus_remains ~ctx ~keeper_name:m.name
            then
              let wall_now = Time_compat.now () in
              Keeper_keepalive_signal.wait_with_pending_at_tick ~now:wall_now
                ~next_tick:
                  (Keeper_keepalive_signal.next_turn_tick_opt ~now:wall_now
                     ~keeper_name:m.name)
                ~periodic_wait
            else periodic_wait
        in
        let next_cycle_now =
          next_cycle_starts_now
            ~after_failure:turn_outcome.after_failure
            ~rollover:turn_outcome.rollover
            ~stimuli_acked:turn_outcome.stimuli_acked
            ~pending_stimulus:(fun () ->
              pending_stimulus_remains ~ctx ~keeper_name:m.name)
        in
        last_wake_source :=
          (if next_cycle_now
           then Keeper_keepalive_signal.Woken
           else
             Keeper_keepalive_signal.interruptible_sleep
               ~cadence_sleeping
               ~on_cadence_sleeping_changed:(fun () ->
                 Dashboard_observation_commit.written ~base_path:ctx.config.base_path
                   ~scope:`Workspace `Telemetry)
               ~wake_policy
               ~interrupt_when
               ~clock:ctx.clock
               ~stop
               ~wakeup
               sleep_duration);
        if not
             (Runtime.same_keeper_dispatch dispatch_snapshot
                (Runtime.keeper_dispatch_snapshot ~keeper_name:m.name))
        then Deferred_lane_slot.invalidate deferred_runtime_lane_slot;
      if Atomic.get stop then () else loop ())
  in
  Keeper_heartbeat_chores_clock.alongside
    ~clock:ctx.clock
    ~interval_sec:(fun () ->
      (* An idle Keeper's chores spread out on the adaptive ladder, as its
         cycles do. A wake starts a cycle at once but does not bring the next
         chores round forward. *)
      Keeper_keepalive_signal.adaptive_idle_interval
        ~base_interval_sec:(base_interval_sec ())
        (Keeper_keepalive_signal.adaptive_idle_stage !adaptive_idle))
    ~stop
    ~chores:(fun () ->
      Keeper_heartbeat_chores_clock.tick
        ~ctx
        ~registry_entry
        ~meta:(fun () -> current_keepalive_meta ~ctx ~fallback:m)
        ~consecutive_failures
        ~last_snapshot_ts
        ~stage_timing)
    (fun () ->
      Fun.protect
        ~finally:(fun () ->
          Keeper_keepalive_signal.clear_at_tick_pending
            ~base_path:ctx.config.base_path
            ~keeper_name:m.name)
        loop)
;;

module For_testing = struct
  let select_hitl_resolutions = select_hitl_resolutions
  let settle_hitl_continuations = settle_hitl_continuations
  let hitl_selection_has_recorded_continuation = hitl_selection_has_recorded_continuation

  let record_replay_owned_turn_started_reactions =
    record_replay_owned_turn_started_reactions

  let provider_wait_interrupt = provider_wait_interrupt
  let pre_turn_provider_rest = pre_turn_provider_rest
  let retain_checkpoint_continuations = retain_checkpoint_continuations
  let checkpoint_source_may_ack = checkpoint_source_may_ack
  type deferred_lane_slot = Deferred_lane_slot.t

  type deferred_lane_now = Deferred_lane_slot.lane_now =
    | Lane_candidates of string list
    | Lane_missing
    | Lane_unavailable

  let restore_deferred_lane_slot = Deferred_lane_slot.restore
  let record_deferred_lane = Deferred_lane_slot.record
  let consume_deferred_lane = Deferred_lane_slot.consume
  let settle_deferred_lane = Deferred_lane_slot.settle
  let deferred_lane_for_assignment = Deferred_lane_slot.for_assignment
  let run_cycle_and_settle_lane = run_cycle_and_settle_lane
  let batch_disposition_records_continuation =
    batch_disposition_records_continuation
  ;;

  let after_failure ~now ~assignment_id failure =
    after_failure ~now ~assignment_id failure
  ;;
  let settle_stall_retry = settle_stall_retry
  let next_cycle_starts_now = next_cycle_starts_now
  let cycle_wake = cycle_wake
  let periodic_cadence_after_cycle = periodic_cadence_after_cycle
  let adaptive_idle_after_cycle = adaptive_idle_after_cycle
  let sleeps_to_the_pulled_boundary = sleeps_to_the_pulled_boundary
  let log_keepalive_meta_lookup_error = log_keepalive_meta_lookup_error
end
