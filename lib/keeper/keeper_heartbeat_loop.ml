(* keeper_heartbeat_loop — the main heartbeat loop body and its helpers:
   presence sync, board event collection, in-turn liveness pulse,
   unified turn dispatch, exact cadence sleep, stage timing recording,
   and [run_heartbeat_loop].

   Extracted from keeper_keepalive.ml. *)

open Keeper_meta_contract
open Keeper_types_profile
module Cycle = Keeper_heartbeat_loop_cycle
module Cadence = Keeper_cycle_laws.Cadence
module Receipt = Keeper_cycle_laws.Receipt
module Checkpoint = Keeper_cycle_laws.Checkpoint
module Turn_exit = Keeper_cycle_laws.Exit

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
  waiting_for_slack : bool;
      (** This snapshot held work pending app verification. *)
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

let turn_intake_admission (meta : keeper_meta) =
  classify_turn_intake_admission
    ~lifecycle:
      (Keeper_lifecycle_admission.admit_autonomous
         (Keeper_lifecycle_admission.state
            ~paused:meta.paused
            ~latched_reason:meta.latched_reason))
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
  | Some (Stimulus_intake.Owner_mention_cable_unread _)
  | Some (Stimulus_intake.Ask_read_failed _)
  | Some (Stimulus_intake.Invalid_verdict _)
  | Some (Stimulus_intake.Completion_rejection_read_failed _)
  | Some (Stimulus_intake.Fork_result_unavailable _) -> true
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
   [Turn_cycle_without_turn]: the cycle ran and no turn did (nothing
   scheduled, phase gate skipped or cancelled the turn, or the Owner is
   shutting down).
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
  | Turn_cycle_busy of Keeper_turn_slot.autonomous_block
  | Turn_cycle_rested

type cycle_turn_result =
  | Cycle_turn_succeeded
  | Cycle_turn_failed

type work_heartbeat_action =
  | Refresh_work_heartbeat
  | Preserve_work_heartbeat

type keepalive_cycle_action =
  | Defer_autonomous_work of Keeper_turn_slot.autonomous_block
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
  | Keeper_owner_registry.Command_rejected Keeper_owner_error.Owner_stopping
  | Keeper_owner_registry.Command_lookup_failed
      Keeper_owner_registry.Inventory_stopping -> Turn_cycle_without_turn
  | Keeper_owner_registry.Command_lookup_failed
      ( Keeper_owner_registry.Inventory_not_installed _
      | Keeper_owner_registry.Owner_not_found _
      | Keeper_owner_registry.Owner_unavailable _
      | Keeper_owner_registry.Owner_initialization_failed _ )
  | Keeper_owner_registry.Command_lifecycle_reserved _
  | Keeper_owner_registry.Command_rejected
      ( Keeper_owner_error.Reducer_rejected _
      | Keeper_owner_error.Operation_rejected _
      | Keeper_owner_error.Store_unavailable _
      | Keeper_owner_error.Store_fenced _
      | Keeper_owner_error.Owner_closed ) -> Turn_cycle_owner_rejected
;;

(* What a failed cycle leaves the next one (RFC-provider-path-rest). A rest
   belongs to the path that received the rate limit or quota answer, so the
   keeper waits only while the path it would send next rests.
   [Continue_on_deferred_lane]: the head of the walk that resumes the deferred
   suffix is not resting, and a pending input runs on it without a sleep. Each
   suffix a resumed turn leaves names fewer candidates than the one it resumed,
   so these cycles end when no candidate is left. After a possible effect the
   suffix gives no such answer ([Keeper_walk_order.deferred_lane_opens_a_turn]).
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
      ; basis : Keeper_walk_rest.wait_basis
      }
  | Turn_stalled of { runtime_id : string }

(* Whether the cycle's turn served a due schedule: the turn ran to its end,
   the cycle acked every queue entry it admitted, and one of them was a due
   schedule. [adaptive_idle_after_cycle] reads it. The channel does not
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

let cadence_status = function
  | Turn_cycle_turn_succeeded -> Cadence.Succeeded
  | Turn_cycle_turn_failed -> Cadence.Failed
  | Turn_cycle_without_turn -> Cadence.Without_turn
  | Turn_cycle_lifecycle_blocked -> Cadence.Blocked
  | Turn_cycle_owner_rejected -> Cadence.Rejected
  | Turn_cycle_interrupted -> Cadence.Interrupted
  | Turn_cycle_crashed -> Cadence.Crashed
  | Turn_cycle_busy _ -> Cadence.Busy
  | Turn_cycle_rested -> Cadence.Rested
;;

let cadence_channel = function
  | None -> Cadence.Undecided
  | Some Keeper_world_observation.Reactive -> Cadence.Reactive
  | Some Keeper_world_observation.Scheduled_autonomous -> Cadence.Scheduled
;;

let due_schedule_service_of_cycle ~cycle_status ~receipts_confirmed ~batch_has_due_schedule =
  if Cadence.served (cadence_status cycle_status) receipts_confirmed batch_has_due_schedule
  then Due_schedule_served
  else No_due_schedule_served
;;

type turn_rollover =
  | Turn_was_rolled_over
  | No_rollover

type keepalive_turn_outcome = {
  meta : keeper_meta;
  cycle_status : keepalive_cycle_status;
  awaiting_slack : bool;
      (** The cycle held a conversation back until the app it came through is
          verified. The sleep after it ends when that settles. *)
  stimuli_acked : bool;
      (** A nonempty batch settled, counting both committed receipts and
          confirmed withdrawals. Only the queue check uses this flag. *)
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

  (* [Held] is a suffix the next turn resumes. [Dispatched] means a dispatch
     consumed it and its cycle has not settled; the file still names the suffix
     that dispatch runs. *)
  type state =
    | Idle
    | Held of Keeper_walk_order.deferred_runtime_lane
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

  (* What the assignment walks now, spare candidates included for an operator
     Keeper, whose recorded suffix may name them. A restart is also how an
     operator applies an edited [runtime.toml], so a suffix frozen before the
     restart may name candidates the walk no longer has. *)
  type lane_now =
    | Lane_candidates of string list
    | Lane_missing

  let current_lane ~keeper_name assignment_id =
    match Runtime.resolve_assignment assignment_id with
    | `Lane lane ->
      Lane_candidates
        (Runtime_lane.walk_ids
           (Runtime.lane_walk ~keeper_name ~spill:(Runtime.spill_of_keeper ~keeper_name) lane))
    | `Missing -> Lane_missing
  ;;

  (* The frozen suffix survives only while every id in it is still a candidate
     of the assignment. Membership, not a positional suffix: the walk that
     froze it had already demoted quota-exhausted candidates. *)
  let stale_reason ~lane_now (hint : Keeper_walk_order.deferred_runtime_lane) =
    match lane_now with
    | Lane_missing ->
      Some (Printf.sprintf "assignment %s is no longer configured" hint.assignment_id)
    | Lane_candidates candidates ->
      List.find_opt
        (fun id -> not (List.mem id candidates))
        (Keeper_walk_order.deferred_runtime_ids hint)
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
     | Ok (Some (restored : Keeper_walk_order.deferred_runtime_lane)) ->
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
    | Held current when Keeper_walk_order.equal_deferred_runtime_lane expected current ->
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
    | Held (hint : Keeper_walk_order.deferred_runtime_lane)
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
   [Keeper_walk_rest.next_dispatch_after_failure], which the chat lane's
   deferred retry also reads; this maps it onto the heartbeat's sleep. The
   assignment is the one a turn without a deferred suffix walks. *)
let after_failure_walking ?keeper_name ~spill ~now ~assignment_id
      (failure : Keeper_unified_turn.turn_failure)
  : after_failure option
  =
  match
    Keeper_walk_rest.next_dispatch_after_failure
      ?keeper_name
      ?failure_release_at:(match failure.source_disposition with
        | Keeper_unified_turn.Follow_failure_route -> None
        | Response_releases_at at -> Some at)
      ~spill
      ~now
      ~route:failure.route
      ~assignment_id
      failure.deferred_runtime_lane
  with
  | None ->
    (* No path rests and no suffix opens the next turn: the turn's input is
       still pending and the plain cadence would run it again. A failure that
       only the clock heals is the one worth running again at once. Only a
       runtime that ran can stall. *)
    (match failure.runtime_id with
     | Some runtime_id when Keeper_runtime_failure_route.route_is_stall failure.route ->
       Some (Turn_stalled { runtime_id })
     | Some _ | None -> None)
  | Some (Keeper_walk_rest.Dispatch_now { runtime_id }) ->
    Some (Continue_on_deferred_lane { next_runtime_id = runtime_id })
  | Some (Keeper_walk_rest.Wait_until { release_at; waiting_on; basis }) ->
    Some (Wait_for_path_release { release_at; waiting_on; basis })
;;

(* A failed turn's next dispatch walks as its Keeper: its spread order and,
   for an operator Keeper, the spare lane. *)
let after_failure ~keeper_name ~now ~assignment_id failure =
  after_failure_walking ~keeper_name ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now
    ~assignment_id failure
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
    (match Keeper_meta_contract.runtime_route ~keeper_name:meta.name with
     | Ok assignment_id ->
       after_failure ~keeper_name:meta.name ~now ~assignment_id failure
     (* Without a route there is no next dispatch. *)
     | Error (_ : Keeper_meta_contract.missing_runtime_route) -> None)
  | Some
      (Cycle.Rested
         { rest = { Keeper_walk_rest.release_at; waiting_on; basis }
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
             ; basis = Keeper_walk_rest.Failure_response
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
   A narrowed stated walk rechecks only the paths it captured.
   A callable candidate outside that walk cannot wake the Keeper. *)
let provider_wait_interrupt
      ~keeper_name ~dispatch_snapshot ~assignment_id ~deferred_runtime_lane ~basis =
  let walk_rest ~now =
    let spill = Runtime.spill_of_keeper ~keeper_name in
    match deferred_runtime_lane with
    | Some lane -> Keeper_walk_rest.deferred_lane_rest ~keeper_name ~spill ~now lane
    | None -> Keeper_walk_rest.assignment_walk_rest ~keeper_name ~spill ~now assignment_id
  in
  let serving now =
    match walk_rest ~now with
    | Keeper_walk_rest.Walk_head_serving _ -> true
    | Keeper_walk_rest.Walk_waits_until _ -> false in
  fun ~now ->
    not
      (Runtime.same_keeper_dispatch dispatch_snapshot
         (Runtime.keeper_dispatch_snapshot ~keeper_name))
    || (match basis with
        | Keeper_walk_rest.Failure_response -> false
        | Keeper_walk_rest.Stated_walk_wait paths ->
          List.exists (Runtime_candidate_standing.path_ready ~now) paths
        | Keeper_walk_rest.Observed_path_rest -> serving now
        | Keeper_walk_rest.Retry_floor { candidate; noted_at; floor } ->
          Runtime_candidate_backpressure.retry_floor_released ~now ~candidate ~noted_at ~floor
          && serving now)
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
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Completion_authority_rejected _
  | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Workspace_message _
  | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
  | Keeper_event_queue.Fork_completed _
  | Keeper_event_queue.Task_outcome _
  | Keeper_event_queue.Patchbay_event _ -> false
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
       | Keeper_event_queue.Bootstrap
       | Keeper_event_queue.Connector_attention _
       | Keeper_event_queue.Completion_authority_rejected _
       | Keeper_event_queue.Task_cancelled _
       | Keeper_event_queue.Workspace_message _
       | Keeper_event_queue.Delegate_completed _
       | Keeper_event_queue.Composition_completed _
       | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
       | Keeper_event_queue.Fork_completed _
       | Keeper_event_queue.Task_outcome _
       | Keeper_event_queue.Patchbay_event _ -> ())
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
  ; awaiting_slack = false
  ; stimuli_acked = false
  ; after_failure = None
  ; due_schedule = No_due_schedule_served
  ; decided_channel
  ; wake
  ; rollover = No_rollover
  }
;;

(* Where a lane that has run no turn yet rests from: no turn of this lane has
   failed, and the queue decides whether the next cycle starts at once. *)
let no_turn_yet ~(meta : keeper_meta) =
  { meta
  ; cycle_status = Turn_cycle_without_turn
  ; awaiting_slack = false
  ; stimuli_acked = true
  ; after_failure = None
  ; due_schedule = No_due_schedule_served
  ; decided_channel = None
  ; wake = Keeper_world_observation.Attention_wake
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
    ; awaiting_slack = false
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
  ; terminal : Receipt.terminal
  }

(* How one admitted entry's turn-end terminal leaves the batch. A withdrawn
   entry is no longer pending under its identity and this attempt has no
   receipt: something removed it while the turn ran (a schedule cancel or
   supersede, a transfer, another terminal, or a removal that writes no
   receipt). Nothing is left for this turn to settle, nothing re-delivers it
   because it is not pending, and it is not a queue failure. *)
let terminal_settlement ?queue_failure terminal =
  { settled = Receipt.ended terminal; queue_failure; terminal }
;;

let turn_terminal_settlement ~label result =
  match result with
  | Error message -> terminal_settlement ~queue_failure:message Receipt.Retained
  | Ok Keeper_registry_event_queue.Turn_selection_withdrawn -> terminal_settlement Withdrawn
  | Ok
      (Keeper_registry_event_queue.Turn_source_acked
         ( Keeper_registry_event_queue.Acked _
         | Keeper_registry_event_queue.Already_acked _ )) ->
    terminal_settlement Confirmed
  | Ok
      (Keeper_registry_event_queue.Turn_source_acked
         (Keeper_registry_event_queue.Ack_committed_followup_failed
            { stage; detail; _ })) ->
    let stage = Keeper_event_queue_persistence.followup_stage_to_string stage in
    terminal_settlement Followup_failed
      ~queue_failure:(Printf.sprintf "%s receipt committed but %s follow-up failed: %s"
                        label stage detail)
;;

type batch_settlement =
  { receipts : Receipt.batch
  ; has_schedule : bool
  }

let settle_turn_batch ~complete selections =
  (* [complete] writes the receipts. Finish every eligible sibling before
     the pure summary, even when an earlier row was retained or withdrawn. *)
  let terminals =
    List.map (fun selection ->
      match complete selection with
      | None -> Receipt.Retained
      | Some settlement -> settlement.terminal)
      selections
  in
  { receipts = Receipt.summarize terminals
  ; has_schedule = batch_has_due_schedule selections
  }
;;

let batch_settled batch = Receipt.settled batch.receipts

let due_schedule_service_of_batch ~cycle_status batch =
  due_schedule_service_of_cycle
    ~cycle_status
    ~receipts_confirmed:(Receipt.complete batch.receipts)
    ~batch_has_due_schedule:batch.has_schedule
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
type batch_disposition = Turn_exit.disposition =
  | Batch_ack_completed
  | Batch_ack_attention_only
  | Batch_no_action

let checkpoint_source_policy : Keeper_event_queue.stimulus_payload -> Checkpoint.source = function
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _ | Keeper_event_queue.Tool_result_ready _
  | Keeper_event_queue.Check_run_finished _ | Keeper_event_queue.Fork_completed _
  | Keeper_event_queue.Workspace_message _ | Keeper_event_queue.Ask_answered _
  | Keeper_event_queue.Completion_authority_rejected _ | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Task_outcome _ | Keeper_event_queue.Schedule_due _
  (* Work the Keeper has yet to take up: a rotated session may have lost the
     request that carried the sentence. *)
  | Keeper_event_queue.Patchbay_event _ -> Preserve_and_rotate
  | Keeper_event_queue.Bootstrap | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Hitl_resolved _ -> Attention_delivered
;;

let checkpoint_source_may_ack payload = Checkpoint.may_ack (checkpoint_source_policy payload)

(* A checkpoint can lose request-only context on provider/session replacement.
   Keep original messages/results until a completed turn, and rotate retained
   sources so old batches cannot exclude every later ready source. Connector
   conversations move as a whole to preserve their unadmitted suffix's FIFO.
   A failed rotation still retains the source; it never authorizes an ACK. *)
let checkpoint_withdrawals ~base_path ~keeper_name selections =
  let preserved = List.filter
    (fun (selection : Keeper_event_queue_state.pending_selection) ->
      not (checkpoint_source_may_ack selection.source.payload))
    selections in
  match preserved with
  | [] -> Ok []
  | _ :: _ ->
    match Keeper_registry_event_queue.retain_checkpoint_batch_report
            ~base_path keeper_name ~selections:preserved with
    | Error _ as error -> error
    | Ok { failures = []; withdrawn } -> Ok withdrawn
    | Ok { failures = (_ :: _ as failures); withdrawn = _ } ->
      let details = List.map (fun (selection, detail) ->
        let post_id = selection.Keeper_event_queue_state.source.post_id in
        Log.Keeper.error
          "turn exit: checkpoint continuation retention failed event_id=%s keeper=%s: %s"
          post_id keeper_name detail;
        post_id ^ ": " ^ detail) failures in
      Error (String.concat "\n" details)
;;

let settle_checkpoint_batch ~base_path ~keeper_name ~record_failure ~complete selections =
  let withdrawn =
    match checkpoint_withdrawals ~base_path ~keeper_name selections with
    | Ok rows -> rows
    | Error detail ->
      record_failure ("checkpoint continuation retention failed: " ^ detail);
      []
  in
  (* [withdrawn] is a subset of the original selections, captured under the
     retention lock. A later queue read could see a different incarnation. *)
  let finish (selection : Keeper_event_queue_state.pending_selection) =
    let gone = List.exists (fun prior ->
      Keeper_event_queue_state.same_entry selection prior
      && Int64.equal selection.admitted_revision prior.admitted_revision) withdrawn in
    match Checkpoint.decide (checkpoint_source_policy selection.source.payload) gone with
    | Attempt_ack -> complete selection
    | Keep_pending -> None
    | Release_withdrawn -> Some (terminal_settlement Withdrawn)
  in
  settle_turn_batch ~complete:finish selections
;;

(* Preserve the distinction between a durable checkpoint and roll-over.
   The reaction ledger can report both as checkpointed. Only the first
   permits an attention ACK, which is still subject to the individual
   continuation receipt (#32479). The next turn needs the whole batch on
   roll-over. A checkpoint says nothing about whether provider-specific
   request text survives a resume. *)
let turn_exit :
    Cycle.cycle_outcome option ->
    (keeper_meta, Keeper_runtime_failure_route.route) Turn_exit.outcome = function
  | Some (Cycle.Completed { meta }) -> Completed meta
  | Some (Cycle.Checkpointed _) -> Checkpointed
  | Some (Cycle.Rolled_over _) -> Rolled_over
  | Some (Cycle.Input_required _) -> Input_required
  | Some (Cycle.Failed { failure; _ }) -> Failed failure.route
  | Some (Cycle.Rested _) -> Rested
  | Some (Cycle.Cancelled _ | Cycle.Skipped _) | None -> Without_turn
;;

let batch_disposition_of_cycle_outcome outcome = Turn_exit.batch (turn_exit outcome)
let batch_disposition_records_continuation = Turn_exit.records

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
let continuation_settlement exit =
  match Turn_exit.continuation Keeper_runtime_failure_route.response_observed exit with
  | Recorded -> Continuation_settled_recorded
  | After_answer route -> Continuation_settled_failed { route }
  | Pending -> Continuation_unsettled
;;

let continuation_settlement_of_cycle_outcome outcome =
  continuation_settlement (turn_exit outcome)
;;

let cycle_report exit ~queue_failed =
  match Turn_exit.finish exit queue_failed with
  | Success announcement -> Turn_cycle_turn_succeeded, announcement
  | Failure -> Turn_cycle_turn_failed, None
  | Rest -> Turn_cycle_rested, None
  | Inactive -> Turn_cycle_without_turn, None
  | Queue_failure -> Turn_cycle_crashed, None
;;

(* Whether a turn on [route] can make the call of this decision, where [None]
   is the lane of the Keeper itself. The Gate lets a reviewed call through only
   on the route where it was asked ([Keeper_gate.decide_review]). An approval
   that cannot be read counts as one of those. *)
let usable_on ~base_path ~keeper_name ~route (resolution : Keeper_event_queue.hitl_resolution) =
  let reviewed =
    match resolution.decision with
    | Keeper_event_queue.Hitl_rejected _ -> false
    | Keeper_event_queue.Hitl_approved ->
      (match
         Keeper_approval_queue.approved_resolution_delivery ~base_path
           ~id:resolution.approval_id
       with
       | Ok { request; progress = _ } -> Keeper_gate_types.is_scoped_review request.tool_name
       | Error _ -> true)
  in
  (not reviewed)
  ||
  match route with
  | None -> Keeper_continuation_channel.is_lane_of ~keeper_name resolution.channel
  | Some route -> Keeper_continuation_channel.same_route resolution.channel route
;;

(* The approvals that a turn carries ([Composition.Grant] of the keeper_fork
   proofs). *)
let select_hitl_resolutions ~base_path ~keeper_name ~turn_input ~peek =
  let stimuli = Keeper_heartbeat_source_batch.(stimuli (sources turn_input)) in
  match List.filter_map Keeper_event_queue.hitl_resolution stimuli with
  | [] when List.exists (fun s -> Option.is_some (Keeper_event_queue.fork_completion s)) stimuli ->
    Ok Keeper_hitl_resolution_batch.empty
  | [] ->
    (* A pending grant from another thread must not enter this turn via
       the fallback lookup. Its row opens a turn of that thread
       ([Keeper_heartbeat_stimulus_intake.source_scope]). A row of a person's
       Keeper opens none, so there the grant is lent as it is. *)
    let conversation = Keeper_continuation_channel.has_own_turn in
    let conversation_batch = List.exists (fun (s : Keeper_event_queue.stimulus) ->
        Option.exists conversation (Keeper_event_queue.continuation_channel_of_payload s.payload)) stimuli in
    let goes_to_its_own_turn (resolution : Keeper_event_queue.hitl_resolution) =
      conversation resolution.channel
      || ((not (Keeper_person_wake.owned_by_a_person ~keeper_name))
          &&
          let route =
            Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
              (Keeper_heartbeat_source_batch.wake turn_input)
          in
          not (usable_on ~base_path ~keeper_name ~route resolution))
    in
    if conversation_batch then Ok Keeper_hitl_resolution_batch.empty
    else
      (match peek () with
       | Some resolution
         when Keeper_fork_laws.allow_peek conversation_batch (goes_to_its_own_turn resolution) ->
         Ok (Keeper_hitl_resolution_batch.singleton resolution)
       | Some _ | None -> Ok Keeper_hitl_resolution_batch.empty)
  | _ :: _ as resolutions ->
    Keeper_hitl_resolution_batch.of_resolutions ~base_path ~keeper_name resolutions
;;

let settle_hitl_continuations ~base_path ~keeper_name ~exit ~resolutions =
  (* Read before any approval of this turn is closed. One that does not read may
     have let its call through, so no other is closed on its account. Its own
     settlement reports the error. *)
  let used_one = lazy (List.exists (fun resolution ->
    match Keeper_approval_queue.approval_is_spent ~base_path resolution with
    | Ok spent -> spent
    | Error _ -> true) resolutions) in
  let project_each ~goes_on write = List.mapi (fun place resolution ->
    let result =
      try
        write resolution
          ~keep_unused:(Approved_effect_laws.keeps_unused goes_on (Lazy.force used_one) (place = 0))
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Error (Printexc.to_string exn) in
    resolution, result) resolutions in
  match continuation_settlement exit with
  | Continuation_unsettled -> []
  | Continuation_settled_recorded ->
    (* A turn that stopped at a checkpoint goes on in the next one, and an
       approval that it did not use goes along: its row stays in the queue. *)
    let goes_on =
      match exit with
      | Turn_exit.Checkpointed -> true
      | Completed _ | Rolled_over | Input_required | Failed _ | Rested | Without_turn -> false
    in
    project_each ~goes_on (fun resolution ~keep_unused ->
      Keeper_approval_queue.ensure_settled_continuation_chat_projection
      ~base_path ~keeper_name ~keep_unused ~resolution)
  | Continuation_settled_failed { route } ->
    project_each ~goes_on:false (fun resolution ~keep_unused ->
      Keeper_approval_queue.ensure_failed_continuation_chat_projection
      ~base_path ~keeper_name ~keep_unused ~resolution ~route)
;;

(* [acknowledge] ends the row. The row of an approval ends with its recorded
   continuation. One that is left for the next turn stays in the queue, and the
   batch says so: the next turn starts without waiting for the tick. *)
let settle_hitl_selection ~projections ~acknowledge
    (selection : Keeper_event_queue_state.pending_selection) =
  match selection.source.payload with
  | Keeper_event_queue.Hitl_resolved resolution ->
    (match
       List.find_opt (fun ((projected : Keeper_event_queue.hitl_resolution), _) ->
         String.equal projected.approval_id resolution.approval_id) projections
     with
     | Some (_, Ok Keeper_approval_queue.Continuation_projection_recorded) ->
       acknowledge ~selection
     | Some (_, Ok Keeper_approval_queue.Continuation_projection_left_for_next_turn) ->
       Some (terminal_settlement Receipt.Left_for_next)
     | Some (_, (Ok Keeper_approval_queue.Continuation_projection_not_ready | Error _))
     | None -> None)
  | Keeper_event_queue.Bootstrap | Board_routing_pending _ | Board_signal _
  | Board_attention _ | Schedule_due _ | Connector_attention _
  | Ask_answered _ | Completion_authority_rejected _ | Task_cancelled _
  | Workspace_message _ | Delegate_completed _ | Composition_completed _
  | Tool_result_ready _ | Check_run_finished _ | Fork_completed _ | Task_outcome _ | Patchbay_event _ ->
    acknowledge ~selection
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
        | Keeper_registry.Turn_effect_review _
        | Keeper_registry.Turn_configuration_error _
        | Keeper_registry.Fiber_unresolved _
        | Keeper_registry.Exception _
        | Keeper_registry.Operator_interrupt ) -> current
;;

let refresh_failure_reason_after_turn ~registry_entry ~turn_fail_count =
  if turn_fail_count > 0
  then (
    let result =
      Keeper_registry.update_entry_exact registry_entry (fun latest ->
        let reason = failure_reason_after_turn_status ~turn_fail_count latest.last_failure_reason in
        if Option.equal (=) reason latest.last_failure_reason
        then latest
        else Keeper_registry_error_tracking.with_failure_reason latest reason)
    in
    let _committed =
      Keeper_registry.exact_update_succeeded
        registry_entry
        ~site:"post_turn_failure_reason_refresh"
        result
    in
    ())
;;

(* Only defer a wake once a cycle armed the verification wake check.
   A cycle interrupted before intake still needs its ordinary tick. *)
let pending_when ~ctx ~keeper_name ~waiting_for_slack matches =
  let base_path = ctx.config.base_path in
  let opens_a_turn = Keeper_person_wake.opens_a_turn ~keeper_name in
  let rows =
    if waiting_for_slack then
      Stimulus_intake.available_selections ~base_path ~keeper_name |> Result.map fst
    else Keeper_registry_event_queue.peek_deliverable_result ~base_path keeper_name
  in
  Result.map
    (fun rows ->
       List.to_seq rows
       |> Seq.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source)
       |> Seq.filter (fun row -> opens_a_turn row && matches row)
       |> Keeper_channel_row.opening ~base_path ~keeper_name)
    rows
;;

(* Whether the event queue still holds a pending entry that warrants an
   immediate follow-up turn ([Steer] or [FollowUp]). [Coalesce] entries
   wait cleanly for the staggered tick or periodic boundary instead of
   spinning back-to-back turns. *)
let pending_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack =
  match pending_when ~ctx ~keeper_name ~waiting_for_slack Keeper_arrived_stimuli.follows_up_at_once with
  | Ok Keeper_channel_row.Opens -> true
  | Ok Keeper_channel_row.Opens_nothing -> false
  | Ok (Keeper_channel_row.Not_read error) ->
    (* The next cycle reads the log again. If it finds nothing it can take, it
       sleeps, so one failed read asks for one cycle. *)
    Log.Keeper.warn
      ~keeper_name
      "channel messages not read after a settled batch; the next cycle reads them again: %s"
      (Keeper_external_attention.read_error_to_string error);
    true
  | Error detail ->
    Log.Keeper.warn
      ~keeper_name
      "event queue peek after settled batch failed; sleeping the cadence: %s"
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
let pending_at_tick_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack =
  match pending_when ~ctx ~keeper_name ~waiting_for_slack Keeper_arrived_stimuli.wakes_at_tick with
  (* The cycle of the tick reads a log that did not answer again. *)
  | Ok (Keeper_channel_row.Opens | Keeper_channel_row.Not_read _) -> true
  | Ok Keeper_channel_row.Opens_nothing | Error _ -> false
;;

(* A serving deferred suffix is the failed turn's unfinished input, so it
   starts the next cycle without an Event Queue row. A path wait and the
   plain cadence require a settled batch and more immediate work. A wake
   does not cut a resting path's wait short (#34653). *)
let rolled_over = function Turn_was_rolled_over -> true | No_rollover -> false

let next_cycle_starts_now ~after_failure ~rollover ~stimuli_acked ~pending_stimulus =
  let route =
    match after_failure with
    | Some (Continue_on_deferred_lane _) -> Cadence.Resume
    | Some (Wait_for_path_release _ | Turn_stalled _) -> Cadence.Waiting
    | None -> Cadence.Ordinary
  in
  match Cadence.next_cycle route (rolled_over rollover) stimuli_acked with
  | Immediately -> true
  | Inspect_pending -> pending_stimulus ()
  | Sleep -> false
;;

let cycle_wake ~periodic_due ~deferred_runtime_lane =
  match deferred_runtime_lane with
  | Some hint when Keeper_walk_order.deferred_lane_opens_a_turn hint ->
    Keeper_world_observation.Deferred_runtime_lane { periodic_due }
  | Some _ | None ->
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

(* RFC keeper-reaction-and-queue §4.4 and #54338. Serving a schedule
   consumes the boundary, including on a reactive turn. The next self-wake
   must also see that reaction. Both facts survive one extracted step. *)
let adaptive_idle_after_cycle
      ?(rollover = No_rollover)
      ?(stall_retry_pending = false)
      ~wake
      ~cycle_status
      ~decided_channel
      ~due_schedule
      ~now
      state
  =
  let delivered =
    match due_schedule with Due_schedule_served -> true | No_due_schedule_served -> false
  in
  let action =
    Cadence.settle (rolled_over rollover) stall_retry_pending
      (Keeper_world_observation.cycle_source wake)
      (cadence_status cycle_status) (cadence_channel decided_channel) delivered
  in
  Keeper_keepalive_signal.adaptive_idle_apply ~now action state
;;

(* A reaction turn that took its batch and did not finish leaves that batch in
   the queue. [adaptive_idle_after_cycle] has already pulled the next self-wake
   within one start interval, and the batch retries there. Capping the sleep at
   the next tick would retry it every tick (RFC keeper-reaction-and-queue
   §4.4). Any other cycle keeps the tick cap. *)
let sleeps_to_the_pulled_boundary ~cycle_status ~decided_channel =
  Cadence.retry_at_boundary (cadence_status cycle_status) (cadence_channel decided_channel)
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

(* Gate continuations are reconciled at the head of a cycle that lifecycle
   admission let through, and not on the chores clock. A wake such as an
   approval lands on this fiber, so the cycle it starts resolves the Gate at
   once. Reconciliation also reads the session checkpoint, and here it never
   overlaps this Keeper's own autonomous turn. A lane that starts at rest runs
   it before that rest. *)
let reconcile_gate_continuations ~(ctx : _ context) ~(meta : keeper_meta) =
  match Keeper_direct_gate_continuation.reconcile ~config:ctx.config ~meta with
  | Ok () -> ()
  | Error Keeper_direct_gate_continuation.Owner_stopping ->
    (* The shutdown boundary of [owner_turn_rejection_cycle_status]. *)
    Log.Keeper.debug
      ~keeper_name:meta.name
      "Gate continuation reconciliation left to the next start: the Owner is stopping"
  | Error (Keeper_direct_gate_continuation.Not_reconciled detail) ->
    Log.Keeper.warn ~keeper_name:meta.name "Gate continuation reconciliation: %s" detail
;;

(* The suffix kept for the route the Keeper has now. A Keeper without a route
   has none to walk on. *)
let suffix_of_current_route
      ~(deferred_runtime_lane :
          assignment_id:string -> Keeper_walk_order.deferred_runtime_lane option)
      ~keeper_name
  =
  match Keeper_meta_contract.runtime_route ~keeper_name with
  | Ok assignment_id -> deferred_runtime_lane ~assignment_id
  | Error (_ : Keeper_meta_contract.missing_runtime_route) -> None
;;

let run_keepalive_unified_turn
      ~(periodic_due : unit -> bool)
      ~(ctx : _ context)
      ~(registry_entry : Keeper_registry.registry_entry)
      ~(meta_after_triage : keeper_meta)
      ~(stop : bool Atomic.t)
      ~(shared_context : Agent_core.Context.t)
      ~(deferred_runtime_lane :
          assignment_id:string -> Keeper_walk_order.deferred_runtime_lane option)
      ~(on_deferred_runtime_consumed : Keeper_walk_order.deferred_runtime_lane -> unit)
      ~(settle_deferred_runtime_lane :
          Keeper_walk_order.deferred_runtime_lane option -> unit)
  : keepalive_turn_outcome
  =
  reconcile_gate_continuations ~ctx ~meta:meta_after_triage;
    (* Why the cycle runs, from the periodic boundary and the suffix kept for
       [meta]'s runtime assignment as they stand now. *)
    let wake_now (meta : keeper_meta) =
      let deferred_runtime_lane =
        suffix_of_current_route ~deferred_runtime_lane ~keeper_name:meta.name
      in
      deferred_runtime_lane, cycle_wake ~periodic_due:(periodic_due ()) ~deferred_runtime_lane
    in
    (* The outcome's wake. A turn that starts reads it again. *)
    let outcome_wake = ref (snd (wake_now meta_after_triage)) in
    (* Only a reactive turn that actually opens can pull the next self-wake
       forward. Admission and HITL revalidation can still end the cycle. *)
    let decided_channel = ref None in
    (* A cycle whose turn started looks at the Keeper's group once the Owner
       has answered for the turn, whether the turn completed, failed or was
       interrupted by the operator. The rows the turn carried are
       acknowledged or left for another turn by then, so the queue shows only
       what still waits; at the turn's own end they were all still in it and
       the Keeper read as busy to its group. A cycle that opened no turn can
       have retired the last of those rows, so it asks for the idle events that
       were held back. A cycle whose turn the Owner stopped does not look, and
       neither does one cancelled from outside: the Keeper or the server is
       stopping. *)
    let turn_started = ref false in
    let look_at_group outcome =
      let look =
        if !turn_started
        then Patchbay_runtime.on_keeper_rows_settled
        else Patchbay_runtime.on_keeper_cycle_without_turn
      in
      look ~config:ctx.config ~keeper_name:meta_after_triage.name;
      outcome
    in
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
      let event_intake = Stimulus_intake.intake_for_wake ~wake ~ctx ~meta_after_triage in
      source_batch := event_intake.source_batch;
      let waiting_for_slack = ref event_intake.waiting_for_slack in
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
      let obs =
        Keeper_world_observation.observe
          ~pending_board_events:event_intake.pending_board_events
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
          (* fd/disk pressure is pre-checked
             by [classify_turn_intake_admission] in [run_heartbeat_loop] BEFORE
             stimulus intake, so a stimulus is never consumed and requeued under
             pressure, and this branch is reached only when a turn is admitted. *)
          (* Captured before dispatch: a source withdrawn after intake leaves
             [source_batch] there, and its turn-entry reaction still gets its
             closing half below. *)
          let turn_stimuli = Keeper_heartbeat_source_batch.stimuli !source_batch in
          let turn_input =
            Keeper_heartbeat_source_batch.for_turn
              ~on_verification_pending:(fun () -> waiting_for_slack := true)
              ~channel:turn_decision.channel !source_batch
          in
          let event_bus = Event_bus_slots.get_keeper () in
          (* Preserve the typed resolution as input to the originating
             Keeper's external-effect Gate. It is not an AGENT_CORE approval. *)
          let hitl_resolutions = select_hitl_resolutions
            ~base_path:ctx.config.base_path ~keeper_name:meta_after_triage.name
            ~turn_input
            ~peek:(fun () ->
              let peeked = Stimulus_intake.ready_hitl_resolution_peek
                ~base_path:ctx.config.base_path ~keeper_name:meta_after_triage.name in
              Option.iter (fun (resolution : Keeper_event_queue.hitl_resolution) ->
                Log.Keeper.info
                  "hitl resolution candidate from pending queue approval=%s decision=%s (keeper=%s)"
                  resolution.approval_id
                  (Keeper_event_queue.hitl_resolution_decision_to_string resolution.decision)
                  meta_after_triage.name) peeked;
              peeked)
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
                    turn_started := true;
                    Keeper_wake_flag.set registry_entry.cycle_before_turn false;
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
        Some settlement
      in
      let terminalize_completed_selection ~selection =
        Keeper_registry_event_queue.terminalize_pending_turn_completed_result
          ~base_path:ctx.config.base_path
          meta_after_triage.name
          ~applied_at:(Time_compat.now ())
          ~selection
        |> record_terminal_selection_result ~label:"turn completion" ~selection
      in
      let exit = turn_exit !cycle_outcome_ref in
      (match exit with
       | Failed route ->
         (match Keeper_client_tool_outbox_wake.after_failure ~entry:registry_entry ~route
                  ~selections:(Keeper_heartbeat_source_batch.selections !source_batch) with
          | Ok () -> ()
          | Error detail -> record_event_queue_failure ("tool result wake hold: " ^ detail))
       | Completed _ | Checkpointed | Rolled_over | Input_required | Rested | Without_turn -> ());
      let projections = settle_hitl_continuations
        ~base_path:ctx.config.base_path ~keeper_name:meta_after_triage.name
        ~exit ~resolutions:!hitl_resolutions_for_cycle in
      List.iter (fun ((resolution : Keeper_event_queue.hitl_resolution), result) ->
        match result with
        | Ok
            ( Keeper_approval_queue.Continuation_projection_recorded
            | Keeper_approval_queue.Continuation_projection_not_ready
            | Keeper_approval_queue.Continuation_projection_left_for_next_turn ) -> ()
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
      let selections = Keeper_heartbeat_source_batch.selections !source_batch in
      let batch =
        let complete =
          settle_hitl_selection ~projections ~acknowledge:terminalize_completed_selection
        in
        match Turn_exit.batch exit with
        | Batch_ack_completed -> settle_turn_batch ~complete selections
        | Batch_ack_attention_only ->
          settle_checkpoint_batch
            ~base_path:ctx.config.base_path
            ~keeper_name:meta_after_triage.name
            ~record_failure:record_event_queue_failure ~complete selections
        | Batch_no_action ->
          settle_turn_batch ~complete:(fun _ -> None) selections
      in
      let cycle_status, announcement = cycle_report exit ~queue_failed:!event_queue_failed in
      Option.iter (fun (meta : keeper_meta) ->
        Keeper_turn_broadcast.succeeded
          ~keeper_name:meta.name ~elapsed_ms:meta.runtime.usage.last_latency_ms)
        announcement;
      { meta = meta_after_cycle
      ; cycle_status
      ; awaiting_slack = !waiting_for_slack
      ; stimuli_acked = batch_settled batch
      ; after_failure =
          after_failure_of_cycle_outcome
            ~now:(Time_compat.now ())
            !cycle_outcome_ref
      ; due_schedule = due_schedule_service_of_batch ~cycle_status batch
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
  | Ok (`Ran outcome) -> look_at_group outcome
  | Ok `Interrupted ->
    look_at_group
      (interrupted_cycle_outcome
         ~meta:meta_after_triage
         ~decided_channel:!decided_channel
         ~wake:!outcome_wake)
  | Ok (`Busy ((Keeper_turn_slot.Turn_busy (Some in_flight)) as block)) ->
    Log.Keeper.info
      ~keeper_name:meta_after_triage.name
      "keeper owner busy before stimulus intake: %s"
      (Keeper_turn_slot.autonomous_block_to_string
         (Keeper_turn_slot.Turn_busy (Some in_flight)));
    { meta = meta_after_triage
    ; cycle_status = Turn_cycle_busy block
    ; awaiting_slack = false
    ; stimuli_acked = false
    ; after_failure = None
    ; due_schedule = No_due_schedule_served
    ; decided_channel = None
    ; wake = !outcome_wake
    ; rollover = No_rollover
    }
  | Ok
      (`Busy
        (( Keeper_turn_slot.Turn_busy None
         | Keeper_turn_slot.Admission_paused
         | Keeper_turn_slot.Shutdown_requested _ ) as block)) ->
    { meta = meta_after_triage
    ; cycle_status = Turn_cycle_busy block
    ; awaiting_slack = false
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
    ; awaiting_slack = false
    ; stimuli_acked = false
    ; after_failure = None
    ; due_schedule = No_due_schedule_served
    ; decided_channel = None
    ; wake = !outcome_wake
    ; rollover = No_rollover
    }
;;

let refresh_work_as_heartbeat = Keeper_heartbeat_loop_refresh_work.refresh_work_as_heartbeat


(* KeeperHeartbeatLaws.hb_step models signal accounting. A successful
   wakeup compare-and-set in [interruptible_sleep] returns [Woken] to the
   loop. A wake offers an opportunity to run. Admission, stop and the
   provider can still prevent a turn. KeeperCycleLaws decides the channel
   after intake and its Cadence module advances the idle state from the
   actual outcome. See docs/guides/KEEPER-CYCLE-MODEL-CORRESPONDENCE.md. *)

let run_heartbeat_loop
      ~(first_self_wake : Keeper_keepalive_signal.first_self_wake)
      ~(registry_entry : Keeper_registry.registry_entry)
      (ctx : _ context)
      (m : keeper_meta)
      (stop : bool Atomic.t)
      ~(wakeup : Keeper_wake_flag.t)
      ~(cadence_sleeping : bool Atomic.t)
  : unit
  =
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
     size is read once at lane start, and a changed size reaches a lane after
     the server restarts. *)
  let stage_timing = Keeper_keepalive_signal.create_stage_timing () in
  let work_as_hb = Env_config_keeper.WorkAsHeartbeat.enabled in
  (* Persistent AGENT_CORE Context.t — created once per keeper lifecycle.
     AGENT_CORE Context.t is a mutable cross-turn state container for values
     written directly into the shared context. This preserves shared
     metadata across turns, but per-turn context_injector-local timing
     and tool-call counters are recreated inside run_turn and therefore
     do not accumulate for the full keeper lifecycle. *)
  let shared_context = Agent_core.Context.create () in
  let deferred_runtime_lane_slot =
    Deferred_lane_slot.restore
      ~lane_now:(Deferred_lane_slot.current_lane ~keeper_name:m.name)
      ~base_path:ctx.config.base_path
      ~keepers_dir:(Workspace.keepers_runtime_dir ctx.config)
      ~keeper_name:m.name
  in
  (* Mtime-based change detection for keeper meta disk reads.
     Avoids re-parsing the JSON file on every heartbeat cycle when
     no operator has modified it.  Initialized to 0.0 so the first
     cycle always reads. *)
  let cadence_clock = Monotonic_deadline.start () in
  let cadence_now () = Monotonic_deadline.elapsed_seconds cadence_clock in
  let base_interval_sec () =
    float_of_int (Keeper_heartbeat_snapshot.keepalive_interval_sec ())
  in
  (* Consecutive turns that failed on a silent stream or a dropped connection,
     read and written by [settle_stall_retry] once per cycle. Single-fiber
     owned, like the other loop-local refs above. *)
  let stalled_turns = ref 0 in
  let launched = cadence_now () in
  let launched_at = Time_compat.now () in
  let tick_after wall =
    Keeper_keepalive_signal.next_self_wake_tick
      ~now:wall
      ~keeper_name:m.name
      ~base_interval_sec:(base_interval_sec ())
  in
  let on_cadence_clock wall = launched +. (wall -. launched_at) in
  let first_tick = tick_after launched_at in
  let adaptive_idle =
    ref
      (Keeper_keepalive_signal.adaptive_idle_init
         ~first_due:
           (match first_self_wake with
            | Keeper_keepalive_signal.At_launch -> launched
            | Keeper_keepalive_signal.At_next_tick -> on_cadence_clock first_tick))
  in
  let periodic_due () =
    Keeper_keepalive_signal.adaptive_idle_is_due
      ~base_interval_sec:(base_interval_sec ())
      ~now:(cadence_now ())
      !adaptive_idle
  in
  (* A deferred suffix belongs to the model order it was cut from. *)
  let drop_suffix_of_a_changed_order ~dispatch_snapshot =
    if not
         (Runtime.same_keeper_dispatch dispatch_snapshot
            (Runtime.keeper_dispatch_snapshot ~keeper_name:m.name))
    then Deferred_lane_slot.invalidate deferred_runtime_lane_slot
  in
  (* Between two cycles: none at all while the queue holds more work for this
     Keeper at once, and otherwise a sleep until such work, a tick or its own
     next self-wake comes. *)
  let rest_until_next_cycle ~dispatch_snapshot (turn_outcome : keepalive_turn_outcome) =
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
        (match Keeper_meta_contract.runtime_route ~keeper_name:m.name with
         (* The Keeper has no route any more, so no path is left to wait
            for. *)
         | Error (_ : Keeper_meta_contract.missing_runtime_route) -> (fun () -> true)
         | Ok assignment_id ->
           let deferred_runtime_lane =
             Deferred_lane_slot.for_assignment deferred_runtime_lane_slot ~assignment_id
           in
           let invalidated =
             provider_wait_interrupt ~keeper_name:m.name ~dispatch_snapshot
               ~assignment_id ~deferred_runtime_lane ~basis
           in
           (fun () -> invalidated ~now:(Time_compat.now ())))
      | Some (Continue_on_deferred_lane _ | Turn_stalled _) | None ->
        (fun () ->
          (* The verification can settle during intake, another turn or
             sleep. Use the existing wake check without polling the queue or
             shortening a provider's mandatory rest. *)
          (turn_outcome.awaiting_slack
           && not (Slack_apps.verification_pending ~keeper_name:m.name))
          || Keeper_keepalive_signal.at_tick_due
            ~base_path:ctx.config.base_path
            ~keeper_name:m.name
            ~now:(Time_compat.now ()))
    in
    (* The cadence handshake stays offered while a path rests. A cadence
       change taken during a wait is honoured when the wait ends; the
       producer is told its signal was taken, which is true, only later
       than the outcome vocabulary can say. *)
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
             ~waiting_for_slack:turn_outcome.awaiting_slack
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
          pending_stimulus_remains ~ctx ~keeper_name:m.name
             ~waiting_for_slack:turn_outcome.awaiting_slack)
    in
    if not next_cycle_now
    then (
      match
        Keeper_keepalive_signal.interruptible_sleep
          ~cadence_sleeping
          ~wake_policy
          ~interrupt_when
          ~clock:ctx.clock
          ~stop
          ~wakeup
          sleep_duration
      with
      (* The next cycle decides why it runs from what it finds. *)
      | Keeper_keepalive_signal.Stopped
      | Keeper_keepalive_signal.Woken
      | Keeper_keepalive_signal.Timeout -> ());
    (* The wake that ended the sleep is consumed, and the invalidation
       below can suspend. The next cycle is before its turn from here. A
       stop leaves through the [finally] that clears this. *)
    Keeper_wake_flag.set registry_entry.cycle_before_turn true;
    drop_suffix_of_a_changed_order ~dispatch_snapshot
  in
  let rec loop () =
    if Atomic.get stop
    then ()
    else (
      (* The cycle is before its turn from here until the turn starts or the
         cycle ends without one. Set ahead of the yield: the wake that started
         this cycle is already consumed, and the Keeper's group reads this in
         its place ([Patchbay_group_rosters.keeper_status]). *)
      Keeper_wake_flag.set registry_entry.cycle_before_turn true;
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
        let t_board_start = Time_compat.now () in
        (* Lifecycle state is evaluated before durable stimulus intake. Resource
           pressure remains observable but cannot pre-empt every Keeper lane;
           concrete I/O boundaries report their own failures explicitly. *)
        let intake_admission = turn_intake_admission meta_current in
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
        if admitted_turn
        then collect_keepalive_board_events ~ctx ~meta_current;
        let t_board_end = Time_compat.now () in
        let t_turn_start = t_board_end in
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
            ; awaiting_slack = false
            ; stimuli_acked = false
            ; after_failure = None
            ; due_schedule = No_due_schedule_served
            ; decided_channel = None
            ; wake =
                cycle_wake
                  ~periodic_due:(periodic_due ())
                  ~deferred_runtime_lane:
                    (suffix_of_current_route ~deferred_runtime_lane
                       ~keeper_name:meta_current.name)
            ; rollover = No_rollover
            })
          else (
            (* Cycle 43: [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v]
               [Hb_turn_complete] bracket — the [turn_running] flag toggles
               around the dispatch and the pre/post guards mirror [hb_turn]
               transition [Hb_running -> Hb_idle]. *)
            turn_running := true;
            let r =
              run_keepalive_unified_turn
                ~periodic_due
                ~ctx
                ~registry_entry
                ~meta_after_triage:meta_current
                ~stop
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
        Keeper_wake_flag.set registry_entry.cycle_before_turn false;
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
                  ^ Keeper_turn_slot.autonomous_block_kind block
                ];
            Log.Keeper.info
              ~keeper_name:m.name
              "Keeper Owner deferred autonomous work: %s; this keepalive cycle \
               records no turn status, crash, or work-health refresh"
              (Keeper_turn_slot.autonomous_block_to_string block)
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
        (* A nonempty batch can settle at a checkpoint if every admitted
           source has a receipt or a confirmed withdrawal. The queue can
           then supply the next cycle's input at once. Any retained source
           keeps that path closed so the loop does not repeat unfinished work
           back to back.

           A failed cycle follows [turn_outcome.after_failure]
           (RFC-provider-path-rest). When the driver deferred the input to a
           path that is not resting, a pending input runs on it at once: the
           next turn is that path, not the same turn again. After a possible
           effect it waits for the ordinary cadence instead. When the path the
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
        adaptive_idle :=
          adaptive_idle_after_cycle
            ~rollover:turn_outcome.rollover
            ~stall_retry_pending
            ~wake:turn_outcome.wake
            ~cycle_status:turn_outcome.cycle_status
            ~decided_channel:turn_outcome.decided_channel
            ~due_schedule:turn_outcome.due_schedule
            ~now:cycle_now
            !adaptive_idle;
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
        rest_until_next_cycle ~dispatch_snapshot turn_outcome;
      if Atomic.get stop then () else loop ())
  in
  (* A resolved approval belongs to the request that waits for it, and handing
     it over needs no turn of this lane. *)
  let hand_over_approvals () =
    let meta = current_keepalive_meta ~ctx ~fallback:m in
    match turn_intake_admission meta with
    | Intake_admitted -> reconcile_gate_continuations ~ctx ~meta
    | Intake_lifecycle_blocked _ -> ()
  in
  (* A turn keeps the tools it opened with. After a server start the Add-ons
     come up some seconds after the Keepers do, so the first turn waits for the
     ones this Keeper reads. Which those are is known once the server has gone
     through the declarations, so until then every Keeper waits. *)
  let addons_are_starting () =
    Keeper_lane_addon_runtime.still_starting ~config:ctx.config ~keeper_name:m.name
  in
  (* True when something woke the lane before they were up. *)
  let rec woken_before_addons_are_up ~until =
    if Atomic.get stop || not (addons_are_starting ())
    then false
    else if cadence_now () >= until
    then (
      Log.Keeper.warn
        ~keeper_name:m.name
        "%s: the server has not finished starting the Add-ons; this Keeper's turns open without the tools of those still missing"
        m.name;
      false)
    else (
      match
        Keeper_keepalive_signal.interruptible_sleep
          ~clock:ctx.clock
          ~stop
          ~wakeup
          Env_config.KeeperKeepalive.sleep_chunk_sec
      with
      | Keeper_keepalive_signal.Woken -> true
      | Keeper_keepalive_signal.Stopped | Keeper_keepalive_signal.Timeout ->
        woken_before_addons_are_up ~until)
  in
  (* An approval can be resolved before the start and while the lane waits. A
     wake taken here still owes its cycle, so the answer says whether there was
     one. *)
  let rec await_addons ~until ~woken =
    hand_over_approvals ();
    if woken_before_addons_are_up ~until
    then (
      (* The wake is consumed, and the cycle it owes comes after the wait. *)
      Keeper_wake_flag.set registry_entry.cycle_before_turn true;
      await_addons ~until ~woken:true)
    else woken
  in
  let start () =
    match first_self_wake with
    | Keeper_keepalive_signal.At_launch -> loop ()
    | Keeper_keepalive_signal.At_next_tick ->
      let dispatch_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name:m.name in
      if addons_are_starting ()
      then
        Log.Keeper.info
          ~keeper_name:m.name
          "%s: the first turn waits for the Add-ons to start, at most until this Keeper's second tick"
          m.name;
      (* The first tick can come before the Add-ons do. The second does not
         wait for one that never starts. *)
      if await_addons ~until:(on_cadence_clock (tick_after first_tick)) ~woken:false
      then drop_suffix_of_a_changed_order ~dispatch_snapshot
      else (
        (* As after a cycle that settled all its rows: what waits in the queue
           starts a cycle by its own kind of wake, and nothing else does before
           the first tick. The producer of a saved row noted its tick in a
           process that is gone. With the tick off the row is due now. *)
        if pending_at_tick_stimulus_remains ~ctx ~keeper_name:m.name ~waiting_for_slack:false
        then
          Keeper_keepalive_signal.notify_at_tick_pending
            ~base_path:ctx.config.base_path
            ~keeper_name:m.name
            ~now:(Time_compat.now ())
            ();
        rest_until_next_cycle ~dispatch_snapshot
          (no_turn_yet ~meta:(current_keepalive_meta ~ctx ~fallback:m)));
      loop ()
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
          Keeper_wake_flag.set registry_entry.cycle_before_turn false;
          Keeper_keepalive_signal.clear_at_tick_pending
            ~base_path:ctx.config.base_path
            ~keeper_name:m.name)
        start)
;;

module For_testing = struct
  let select_hitl_resolutions = select_hitl_resolutions
  let cycle_report ~queue_failed outcome = cycle_report (turn_exit outcome) ~queue_failed
  let settle_hitl_continuations ~base_path ~keeper_name ~cycle_outcome ~resolutions =
    settle_hitl_continuations ~base_path ~keeper_name ~exit:(turn_exit cycle_outcome) ~resolutions
  ;;
  let settle_hitl_selection = settle_hitl_selection

  let record_replay_owned_turn_started_reactions =
    record_replay_owned_turn_started_reactions

  let provider_wait_interrupt = provider_wait_interrupt
  let retain_checkpoint_continuations ~base_path ~keeper_name selections =
    checkpoint_withdrawals ~base_path ~keeper_name selections |> Result.map ignore
  ;;
  let settle_checkpoint_batch = settle_checkpoint_batch
  let pending_stimulus_remains = pending_stimulus_remains
  let pending_at_tick_stimulus_remains = pending_at_tick_stimulus_remains
  let checkpoint_source_may_ack = checkpoint_source_may_ack
  type deferred_lane_slot = Deferred_lane_slot.t

  type deferred_lane_now = Deferred_lane_slot.lane_now =
    | Lane_candidates of string list
    | Lane_missing

  let restore_deferred_lane_slot = Deferred_lane_slot.restore
  let current_deferred_lane = Deferred_lane_slot.current_lane
  let record_deferred_lane = Deferred_lane_slot.record
  let consume_deferred_lane = Deferred_lane_slot.consume
  let settle_deferred_lane = Deferred_lane_slot.settle
  let deferred_lane_for_assignment = Deferred_lane_slot.for_assignment
  let run_cycle_and_settle_lane = run_cycle_and_settle_lane
  let batch_disposition_records_continuation =
    batch_disposition_records_continuation
  ;;

  let after_failure ~now ~assignment_id failure =
    after_failure_walking ~spill:Runtime.Own_assignment_only ~now ~assignment_id failure
  ;;
  let settle_stall_retry = settle_stall_retry
  let next_cycle_starts_now = next_cycle_starts_now
  let cycle_wake = cycle_wake
  let periodic_cadence_after_cycle = periodic_cadence_after_cycle
  let adaptive_idle_after_cycle = adaptive_idle_after_cycle
  let sleeps_to_the_pulled_boundary = sleeps_to_the_pulled_boundary
  let log_keepalive_meta_lookup_error = log_keepalive_meta_lookup_error
end
