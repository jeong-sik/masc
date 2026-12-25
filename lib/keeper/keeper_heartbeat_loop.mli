open Keeper_meta_contract
open Keeper_types_profile

val effective_keepalive_meta :
  base_path:string ->
  fallback:keeper_meta ->
  disk_meta_opt:keeper_meta option ->
  keeper_meta

val sync_keeper_presence :
  ctx:'a context ->
  registry_entry:Keeper_registry.registry_entry ->
  meta_current:keeper_meta ->
  consecutive_failures:int ref ->
  keeper_meta

val collect_keepalive_board_events :
  ctx:'a context ->
  meta_current:keeper_meta ->
  proactive_warmup_elapsed:bool ->
  unit

type heartbeat_event_intake = {
  pending_board_events : Keeper_world_observation.pending_board_event list;
  source_batch : Keeper_heartbeat_source_batch.t;
  diagnostic_selection : Keeper_event_queue_state.pending_selection option;
  event_queue_intake_error :
    Keeper_heartbeat_stimulus_intake.event_queue_intake_error option;
  event_queue_triggers : Keeper_world_observation.event_queue_trigger list;
  waiting_for_slack : bool;
      (** This snapshot held work pending app verification. *)
}

(** Closed pre-intake lifecycle result. *)
type turn_intake_admission =
  | Intake_admitted
  | Intake_lifecycle_blocked of Keeper_lifecycle_admission.autonomous_denial

val classify_turn_intake_admission :
  lifecycle:Keeper_lifecycle_admission.autonomous_admission ->
  turn_intake_admission

(** Source-authority gate applied after world scheduling. A durable selection
    failure blocks dispatch. Unread, missing or unanswered Ask sources and
    unread or missing Connector sources retain their selections while
    preserving independent world scheduling. *)
val should_run_turn_after_event_intake :
  scheduled:bool ->
  event_queue_intake_error:
    Keeper_heartbeat_stimulus_intake.event_queue_intake_error option ->
  bool

type keepalive_scheduling_decision = Keeper_heartbeat_loop_scheduling.keepalive_scheduling_decision = {
  turn_decision : Keeper_world_observation.keeper_cycle_decision;
  should_run_turn : bool;
  verdict_reasons : string list;
  channel : string;
}

val decide_keepalive_scheduling :
  ?wake:Keeper_world_observation.cycle_wake ->
  ?event_queue_triggers:Keeper_world_observation.event_queue_trigger list ->
  stop:bool Atomic.t ->
  meta:keeper_meta ->
  Keeper_world_observation.world_observation ->
  keepalive_scheduling_decision

(** Closed accounting status for one keepalive cycle: whether a turn ran in
    this cycle and how it ended. The stored failure streak takes no part in
    it, so a cycle that ran no turn cannot report a failed one (#34673).
    Admission busy performs no turn accounting, crash accounting, or
    work-health refresh. *)
type keepalive_cycle_status =
  | Turn_cycle_turn_succeeded
      (** The turn ran and completed, checkpointed, or asked for input. *)
  | Turn_cycle_turn_failed  (** The turn ran and failed. *)
  | Turn_cycle_without_turn
      (** The cycle ran and no turn did: warmup not elapsed, nothing
          scheduled, the phase gate skipped or cancelled the turn, or the
          Owner is shutting down. *)
  | Turn_cycle_lifecycle_blocked
      (** Lifecycle admission denied intake before the cycle body. *)
  | Turn_cycle_owner_rejected
      (** The Owner registry refused the autonomous turn outside shutdown.
          No turn ran and nothing advanced the failure streak. *)
  | Turn_cycle_interrupted
  | Turn_cycle_crashed
  | Turn_cycle_busy of Keeper_turn_slot.autonomous_block
  | Turn_cycle_rested
      (** The turn ended as {!Keeper_unified_turn.Turn_rested}: the provider
          stated when its quota resets and the refused attempt had no tool
          effect. *)

(** How the turn that ran in this cycle ended. Only a cycle that ran a turn,
    or crashed, has one. *)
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
      (** No turn status and no work-health refresh; the refusing site
          already logged its reason. *)
  | Record_turn_status of cycle_turn_result * work_heartbeat_action
  | Refresh_without_turn_status

val decide_keepalive_cycle_action :
  keepalive_cycle_status -> keepalive_cycle_action
(** Total accounting decision used by the heartbeat effect shell. Only a
    cycle whose turn ran, or that crashed, records a turn status: a succeeded
    or failed turn records and refreshes, a crashed cycle records the failure
    while preserving the existing lease. A cycle without a turn and a rested
    cycle refresh the lease and record neither a success nor a failure, so
    the Keeper's failure observations and registry failure cause stay as
    they were. Lifecycle-blocked and Owner-rejected cycles record no turn
    status and do not refresh the lease, and neither do operator-interrupted
    cycles. Busy cycles retain their typed admission block without recording
    a turn. *)

val owner_turn_rejection_cycle_status :
  Keeper_owner_registry.command_error -> keepalive_cycle_status
(** Total: the cycle status an Owner-registry rejection of the autonomous
    turn records. [Command_rejected Owner_stopping] and
    [Command_lookup_failed Inventory_stopping] are the shutdown boundary and
    yield [Turn_cycle_without_turn]; every other rejection yields
    [Turn_cycle_owner_rejected]. No other status is returned. *)

(** Outcome of one keepalive cycle evaluation.

    [Turn_cycle_interrupted] is an expected operator cancellation: it does not
    record success or failure and leaves selected stimuli pending.
    [Turn_cycle_crashed] means the cycle's catch-all swallowed an exception to
    keep the keeper fiber alive (T6 audit), or a durable event-queue transition
    did not commit. The failure has already been recorded via the durable
    [Keeper_turn_failure_streak] boundary, so the caller dispatches
    [Turn_failed]. [Turn_cycle_busy] preserves its typed admission reason and
    must not dispatch either turn status or refresh the work-as-heartbeat
    lease. *)
(** What a failed cycle leaves the next one (RFC-provider-path-rest). A rest
    belongs to the path that received the rate limit or quota answer; the
    keeper waits only while the path it would send next rests.
    [Continue_on_deferred_lane] names the head of the walk that resumes the
    deferred suffix ({!Keeper_walk_order.resumed_head}), which is not
    resting; a pending input runs on it without a sleep. A resumed turn leaves
    a suffix only after attempting a candidate of the suffix it resumed, and
    that suffix names only the candidates of it the turn did not reach, so
    consecutive immediate cycles walk a shrinking candidate set and end when
    it is empty. A suffix that opens no turn
    ({!Keeper_walk_order.deferred_lane_opens_a_turn}) gives no such cycle.
    [Wait_for_path_release] sleeps until [release_at]; [waiting_on] names the
    runtime or assignment whose release that is. A wakeup does not cut it
    short (#34653).
    [Turn_stalled] is a turn that failed because the provider stream went
    silent or the connection dropped or did not open, with no path resting and
    no suffix deferred. The plain cadence would run its pending input again in minutes.
    While the keeper's consecutive stalled turns stay within
    [stall_retry_max], the loop turns it into a [Wait_for_path_release] of
    [stall_retry_interval_sec] and the next cycle runs the same input from its
    start; after that it stays a plain cadence. *)
type after_failure =
  | Continue_on_deferred_lane of { next_runtime_id : string }
  | Wait_for_path_release of
      { release_at : float
      ; waiting_on : string
      ; basis : Keeper_walk_rest.wait_basis
      }
  | Turn_stalled of { runtime_id : string }

(** Whether the cycle's turn served a due schedule. *)
type due_schedule_service =
  | Due_schedule_served
  | No_due_schedule_served

val due_schedule_service_of_cycle :
  cycle_status:keepalive_cycle_status ->
  receipts_confirmed:bool ->
  batch_has_due_schedule:bool ->
  due_schedule_service
(** [Due_schedule_served] only when the turn ran to its end
    ([Turn_cycle_turn_succeeded]), every admitted entry has a confirmed
    receipt and one was a due schedule. [receipts_confirmed] excludes
    withdrawals even when the batch settled. The channel does not
    matter. Every other cycle status, and a batch the cycle did not finish,
    answers [No_due_schedule_served]: the periodic boundary is also how soon
    a turn that made no progress is tried again. *)

val batch_has_due_schedule : Keeper_event_queue_state.pending_selection list -> bool
(** Whether the cycle's admitted batch holds a due schedule
    ({!Keeper_event_queue.scheduled_wake} answers [Some]). The loop passes it
    to {!due_schedule_service_of_cycle}. *)

(** Whether the cycle's turn rolled over at the input limit (RFC
    turn-rolls-over-when-one-turn-overflows-the-window, R4). *)
type turn_rollover =
  | Turn_was_rolled_over
      (** The next cycle starts at once, and the cadence boundary the turn was
          serving stays as it was for the turn that takes the work up. *)
  | No_rollover

(** What held work back in a cycle. *)
type awaited =
  | Slack_verification
      (** A conversation, until the app it came through is verified. *)
  | Addon_start
      (** A Patchbay delivery during the startup delay, until the Add-ons this
          Keeper reads have started ({!Keeper_lane_addon_runtime.still_starting}). *)

type keepalive_turn_outcome = {
  meta : keeper_meta;
  cycle_status : keepalive_cycle_status;
  awaiting : awaited option;
      (** The sleep after the cycle ends when this settles. *)
  stimuli_acked : bool;
      (** The nonempty batch settled. This historical field also counts
          entries withdrawn while the turn ran. It controls the next queue
          check. Only confirmed receipts can establish [due_schedule]. *)
  after_failure : after_failure option;
      (** What the cycle's turn failure or provider rest leaves the next
          cycle; [None] keeps the plain cadence. A rested cycle carries the
          [Wait_for_path_release] its rest names. *)
  due_schedule : due_schedule_service;
      (** The loop advances the periodic boundary on service. A reaction
          that served a schedule also counts for the next self-wake. *)
  decided_channel : Keeper_world_observation.keeper_cycle_channel option;
      (** The opened turn's channel, or the scheduled channel for an empty
          self-wake. A rejection before dispatch has no channel. *)
  wake : Keeper_world_observation.cycle_wake;
      (** Why the cycle ran: read when its turn started, or when the cycle
          ended without one. The loop's next self-wake follows from it. *)
  rollover : turn_rollover;
}

(** Record a swallowed keepalive-cycle exception as a turn failure:
    increments the registry turn-failure counter (shared with
    [Keeper_unified_turn_failure]), bumps the CycleExceptions counter
    and logs at ERROR. Does not raise. *)
val record_crashed_cycle_failure :
  ?record_pulse:bool ->
  registry_entry:Keeper_registry.registry_entry ->
  cause:Keeper_turn_pulse.cause option ->
  exn ->
  unit
(** A cycle failure without an opened turn has no known turn cause. A
    settlement failure after the pulse was recorded does not count twice. *)

(** Convert an exception escaping one autonomous cycle into its accounting
    outcome. Operator interrupts are expected cancellation and do not mutate
    the turn-failure counter; every other exception is recorded as a crash.
    [decided_channel] carries a scheduled decision or an opened reaction. *)
val handle_cycle_exception :
  ?record_pulse:bool ->
  registry_entry:Keeper_registry.registry_entry ->
  meta:keeper_meta ->
  decided_channel:Keeper_world_observation.keeper_cycle_channel option ->
  wake:Keeper_world_observation.cycle_wake ->
  cause:Keeper_turn_pulse.cause option ->
  exn -> keepalive_turn_outcome

type turn_terminal_settlement =
  { settled : bool
  ; queue_failure : string option
  ; terminal : Keeper_cycle_laws.Receipt.terminal
  }

val turn_terminal_settlement :
  label:string ->
  (Keeper_registry_event_queue.turn_ack_result, string) result ->
  turn_terminal_settlement
(** How one admitted entry's turn-end terminal leaves the batch: [settled]
    when a receipt committed or replayed, or when the entry was withdrawn
    while the turn ran ([Turn_selection_withdrawn] is neither a failure nor a
    reason to deliver it again). [queue_failure] carries the detail the loop
    records as an event-queue failure. [terminal] distinguishes withdrawals
    and failing follow-ups from confirmed delivery to the turn. *)

type batch_settlement

val settle_turn_batch :
  complete:(Keeper_event_queue_state.pending_selection -> turn_terminal_settlement option) ->
  Keeper_event_queue_state.pending_selection list -> batch_settlement
(** Visit each admitted source once in order. [None] retains a source
    (including checkpoint continuations). An earlier incomplete terminal
    does not prevent a later source from committing its own receipt. *)

val batch_settled : batch_settlement -> bool
(** The loop may check the next row at once: no selection failed to end, and
    one ended. The others can be left for the next turn on purpose. *)

val due_schedule_service_of_batch :
  cycle_status:keepalive_cycle_status -> batch_settlement -> due_schedule_service
(** A successful turn must have every receipt, including at least one due
    schedule. A concurrent withdrawal cannot supply a receipt. *)

type batch_disposition =
  | Batch_ack_completed
  | Batch_ack_attention_only
  | Batch_no_action

val batch_disposition_of_cycle_outcome :
  Keeper_heartbeat_loop_cycle.cycle_outcome option -> batch_disposition
(** The queue action a turn's [cycle_outcome] implies. A completed turn ACKs
    its whole admitted batch, Connector attention included, whatever its
    continuation route: the turn projected every row and chose its actions
    with them in view, and whether it answered is not a reason to deliver
    the same rows again (#34655). Whether it answered is not durably
    recorded. Every typed checkpoint (durable stimulus arrived, loop guard,
    Gate-deferred tool call) ACKs attention-only
    sources after preserving the continuation, because each one is produced
    after a model round ran with the admitted batch projected. Continuation
    persistence does not imply that every provider retains dynamic observation
    text in canonical history: OpenAI-compatible context is request-only, and
    official-client session replacement may lose its prior context. Delivery
    ACK does not certify model-level answer continuity. Connector attention,
    messages, producer/decision outcomes and scheduled work stay pending until
    a turn completes. Checkpointed messages/outcomes and scheduled occurrences
    rotate within their original urgency lane so later sources remain
    admissible. A HITL resolution
    stays pending until its continuation receipt is recorded. Every failed,
    cancelled, input-required, or skipped outcome leaves the whole batch
    pending. Provider/runtime failure is not authority to discard input. *)

type continuation_settlement =
  | Continuation_settled_recorded
  | Continuation_settled_failed of
      { route : Keeper_runtime_failure_route.route }
  | Continuation_unsettled

val continuation_settlement_of_cycle_outcome :
  Keeper_heartbeat_loop_cycle.cycle_outcome option -> continuation_settlement
(** How the turn settles the HITL continuation it was handed.
    [Continuation_settled_recorded] follows the batch disposition above: a
    completed or checkpointed turn. [Continuation_settled_failed] is a failed
    turn whose route satisfies {!Keeper_runtime_failure_route.response_observed}:
    the provider answered the request that carried the replay evidence, so
    the evidence is not carried into the next cycle (#32956). Every other
    failure, and every cancelled, input-required, skipped, or rested outcome,
    leaves the continuation unsettled. The queue disposition of a failed turn stays
    [Batch_no_action] either way. *)

val after_failure_of_cycle_outcome :
  now:float ->
  Keeper_heartbeat_loop_cycle.cycle_outcome option ->
  after_failure option
(** What a cycle leaves the next one. A failed turn's next dispatch is decided
    at [now] from its route ({!Keeper_walk_rest.next_dispatch_after_failure}).
    A rested turn waits for the release its rest names, decided when the turn
    ended. Every other outcome keeps the plain cadence ([None]). *)

val failure_reason_after_turn_status :
  turn_fail_count:int ->
  Keeper_registry.failure_reason option ->
  Keeper_registry.failure_reason option
(** Preserve the current failure cause when the post-turn heartbeat records
    its status. Refresh a turn-failure count only when that is the current
    reason or no reason exists. Preserve a heartbeat-failure count from
    the current workspace I/O failure. Failure producers replace the reason
    when a new failure occurs. *)

val refresh_failure_reason_after_turn :
  registry_entry:Keeper_registry.registry_entry -> turn_fail_count:int -> unit
(** Refresh the registry cause after the loop dispatches turn status.
    The exact originating lane is updated from its latest immutable entry, so
    a concurrent cause is preserved and a same-name replacement is untouched.
    A nonpositive turn-failure count does not write a reason. *)

(** Runs one keepalive turn (event intake, scheduling, optional cycle dispatch).
    The caller classifies lifecycle state and fd/disk pressure
    with {!classify_turn_intake_admission} BEFORE this is invoked, so this
    function must not re-add inline admission gates: doing so would reinstate
    the consume-before-gate churn that hoisting the decision removed.

    It first reconciles Gate continuations, before it asks for a turn, so a
    wake such as an approval resolves the Gate in the cycle it starts.

    The cycle is the event line's request (RFC
    a-keeper-takes-every-waiting-message-in-one-turn 4.1-3): it may wait for
    the Owner while a chat turn holds the slot. So the turn reads what can
    change meanwhile when it starts: the Keeper's meta, [periodic_due] and the
    deferred runtime suffix kept for the meta's runtime assignment. The wake
    follows from those two, and a suffix dropped meanwhile no longer names
    the turn's cause. *)
val run_keepalive_unified_turn :
  periodic_due:(unit -> bool) ->
  ctx:'a context ->
  registry_entry:Keeper_registry.registry_entry ->
  meta_after_triage:keeper_meta ->
  stop:bool Atomic.t ->
  proactive_warmup_elapsed:bool ->
  shared_context:Agent_core.Context.t ->
  deferred_runtime_lane:
    (assignment_id:string -> Keeper_walk_order.deferred_runtime_lane option) ->
  on_deferred_runtime_consumed:(Keeper_walk_order.deferred_runtime_lane -> unit) ->
  settle_deferred_runtime_lane:
    (Keeper_walk_order.deferred_runtime_lane option -> unit) ->
  keepalive_turn_outcome

val refresh_work_as_heartbeat :
  ctx:'a context ->
  meta_after_proactive:keeper_meta ->
  proactive_warmup_elapsed:bool ->
  work_as_hb:(unit -> bool) ->
  consecutive_failures:int ref ->
  unit

(** The heartbeat loop body, extracted for reuse by the supervisor. Runs
    until [stop] becomes true: the event line requester on the calling fiber
    and the chores clock ({!Keeper_heartbeat_chores_clock}) beside it. *)
val run_heartbeat_loop :
  proactive_warmup_sec:int -> registry_entry:Keeper_registry.registry_entry ->
  'a context -> keeper_meta -> bool Atomic.t ->
  wakeup:Keeper_wake_flag.t -> cadence_sleeping:bool Atomic.t -> unit

module For_testing : sig
  val select_hitl_resolutions :
    proactive_warmup_elapsed:bool ->
    base_path:string -> keeper_name:string ->
    turn_input:Keeper_heartbeat_source_batch.turn_input ->
    peek:(unit -> Keeper_event_queue.hitl_resolution option) ->
    (Keeper_hitl_resolution_batch.t, Keeper_hitl_resolution_batch.join_error) result
  (** Revalidate the actual admitted HITL vector before effects. A contextual
      peek supplies at most one input only when that vector is empty and
      the ordinary startup delay has elapsed. Slack and Discord approvals, and
      those of a reviewed call that was asked on another route, enter only
      through their actual selected cohort. *)

  val cycle_report :
    queue_failed:bool -> Keeper_heartbeat_loop_cycle.cycle_outcome option ->
    keepalive_cycle_status * keeper_meta option
  (** Final status and optional success announcement after queue settlement. *)

  val settle_hitl_continuations :
    base_path:string -> keeper_name:string ->
    cycle_outcome:Keeper_heartbeat_loop_cycle.cycle_outcome option ->
    resolutions:Keeper_event_queue.hitl_resolution list ->
    (Keeper_event_queue.hitl_resolution *
     (Keeper_approval_queue.continuation_projection_result, string) result) list
  (** Project each input's own settlement. A non-cancellation failure is
      returned beside that input and does not skip independent siblings. An
      approval that the turn did not use can stay for a later one
      ([Approved_effect_laws.keeps_unused]):
      [Continuation_projection_left_for_next_turn] leaves its row in the
      queue. *)

  val settle_hitl_selection :
    projections:(Keeper_event_queue.hitl_resolution *
      (Keeper_approval_queue.continuation_projection_result, string) result) list ->
    acknowledge:(selection:Keeper_event_queue_state.pending_selection ->
      turn_terminal_settlement option) ->
    Keeper_event_queue_state.pending_selection -> turn_terminal_settlement option
  (** HITL requires its own successful projection before [acknowledge] ends its
      row, and a row left for the next turn says so. Other source families keep
      their existing disposition policy; queue terminalization still checks
      the original pending selection and incarnation. *)

  val record_replay_owned_turn_started_reactions :
    ctx:'a context -> keeper_name:string -> Keeper_event_queue.stimulus list -> unit
  (** Production turn-entry recording for the admitted source batch. *)

  val provider_wait_interrupt :
    keeper_name:string ->
    dispatch_snapshot:Runtime.keeper_dispatch_snapshot ->
    assignment_id:string ->
    deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane option ->
    basis:Keeper_walk_rest.wait_basis ->
    (now:float -> bool)
  (** Revalidate a provider wait against its dispatch and observed path rest. *)
  (** The production checkpoint retention pass. Counts are observations only.
      Connector conversations rotate with their entire pending suffix in FIFO
      order. Messages, producer/decision outcomes and scheduled occurrences
      retain their original payload and execution scope while rotating to the
      tail of their urgency lane. No source is acknowledged. Failures remain
      explicit; independent selected sources are still attempted. *)
  val retain_checkpoint_continuations :
    base_path:string -> keeper_name:string ->
    Keeper_event_queue_state.pending_selection list -> (unit, string) result

  val settle_checkpoint_batch :
    base_path:string ->
    keeper_name:string ->
    record_failure:(string -> unit) ->
    complete:(Keeper_event_queue_state.pending_selection -> turn_terminal_settlement option) ->
    Keeper_event_queue_state.pending_selection list -> batch_settlement
  (** Use the same owner-locked withdrawal evidence as production. Only
      attention sources may reach [complete]. *)

  val pending_stimulus_remains :
    ctx:'a context -> keeper_name:string -> waiting_for_slack:bool -> bool
  (** Check for immediate work after a settled batch. *)

  val pending_at_tick_stimulus_remains :
    ctx:'a context -> keeper_name:string -> waiting_for_slack:bool -> bool
  (** Check for work that can shorten the adaptive idle period. *)

  val checkpoint_source_may_ack : Keeper_event_queue.stimulus_payload -> bool
  (** The same source policy used by post-checkpoint acknowledgement. *)

  (** Whether post-turn HITL settlement may project a continuation before its
      queue source is acknowledged. *)
  val batch_disposition_records_continuation : batch_disposition -> bool

  (** {!Keeper_walk_rest.next_dispatch_after_failure} mapped onto the
      heartbeat sleep. [assignment_id] is what a turn without a deferred suffix
      walks. The walk names no Keeper, so it keeps to the assignment; the loop
      itself walks as the failed turn's Keeper. *)
  val after_failure :
    now:float ->
    assignment_id:string ->
    Keeper_unified_turn.turn_failure ->
    after_failure option

  (** The stall retry. [limits ()] is the retry interval in seconds and the
      most consecutive stalled turns it runs again, read only for a
      [Turn_stalled] cycle. Returns the keeper's consecutive stalled turns
      after the cycle and the after_failure its sleep follows: a
      [Wait_for_path_release] of the interval while that count is within the
      limit, the [Turn_stalled] itself after it. A turn that ran and did not
      stall resets the count; a cycle that ran no turn keeps it. *)
  val settle_stall_retry :
    now:float ->
    limits:(unit -> float * int) ->
    stalled_turns:int ->
    cycle_status:keepalive_cycle_status ->
    after_failure option ->
    int * after_failure option

  (** Whether the loop starts another cycle without sleeping. A serving
      deferred suffix is itself unfinished input and starts immediately, and
      so does the turn that takes up a rolled-over one. A path wait and the
      plain cadence start one only when the batch settled and more
      immediate work is pending. *)
  val next_cycle_starts_now :
    after_failure:after_failure option ->
    rollover:turn_rollover ->
    stimuli_acked:bool ->
    pending_stimulus:(unit -> bool) ->
    bool

  (** Scheduling authority chosen from the loop's exact state. A deferred
      runtime suffix takes precedence over cadence because it is unfinished
      input. It carries the periodic due fact through the decision and the
      cadence transition so both duties are served in the same cycle. A suffix
      that opens no turn ({!Keeper_walk_order.deferred_lane_opens_a_turn})
      leaves the cadence as it is without a suffix, and the turn that something
      else opens resumes it. *)
  val cycle_wake :
    periodic_due:bool ->
    deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane option ->
    Keeper_world_observation.cycle_wake

  val periodic_cadence_after_cycle :
    periodic_due:bool ->
    due_schedule:due_schedule_service ->
    now:float ->
    Keeper_keepalive_signal.periodic_cadence ->
    Keeper_keepalive_signal.periodic_cadence
  (** Advance a due cadence boundary after the cycle even when another wake
      label, including {!Keeper_world_observation.Deferred_runtime_lane},
      authorized the turn. A cycle that served a due schedule advances the
      boundary before it is due, so the next periodic turn comes one
      interval after that turn. *)

  val adaptive_idle_after_cycle :
    ?proactive_warmup_elapsed:bool ->
    ?rollover:turn_rollover ->
    ?stall_retry_pending:bool ->
    wake:Keeper_world_observation.cycle_wake ->
    cycle_status:keepalive_cycle_status ->
    decided_channel:Keeper_world_observation.keeper_cycle_channel option ->
    due_schedule:due_schedule_service ->
    now:float ->
    Keeper_keepalive_signal.adaptive_idle_state ->
    Keeper_keepalive_signal.adaptive_idle_state
  (** An early delivery keeps the initial boundary. After warmup, this is
      the one transition of the next self-wake (RFC keeper-reaction-and-queue
      §4.4). A reaction turn is a turn opened on the reactive channel, whether
      it finished, failed, crashed or was interrupted. A self-wake at the due
      boundary backs off unless a reaction turn ran since the previous one; a
      reaction turn at the boundary serves it and counts as that reaction; a
      completed due schedule serves it and preserves any simultaneous
      reaction. Other reactions off the boundary can only pull the next
      self-wake earlier. A deferred suffix or an undecided cycle holds the
      stage. A rollover or pending stall retry preserves the whole state. *)

  val sleeps_to_the_pulled_boundary :
    cycle_status:keepalive_cycle_status ->
    decided_channel:Keeper_world_observation.keeper_cycle_channel option ->
    bool
  (** Whether the cycle was a reaction turn that took its batch and did not
      finish (failed, crashed or interrupted). Such a cycle sleeps to the
      pulled-in periodic boundary instead of the next tick. *)

  (** The loop's deferred hint together with its durable file
      ({!Keeper_deferred_runtime_lane_store}). The production loop builds one
      with {!restore_deferred_lane_slot} at start and writes the hint only
      through the functions below, so a restart resumes the frozen suffix. *)
  type deferred_lane_slot

  (** What an assignment walks now, as the restore check sees it. Production
      reads {!current_deferred_lane}. *)
  type deferred_lane_now =
    | Lane_candidates of string list
    | Lane_missing

  (** The [lane_now] production passes for [keeper_name]: the candidates that
      Keeper's walk of the assignment calls, spare candidates included for an
      operator Keeper. *)
  val current_deferred_lane : keeper_name:string -> string -> deferred_lane_now

  (** Load the durable hint for [keeper_name] under [keepers_dir]. A missing file is no hint; a
      store error is logged with its path and also yields no hint, leaving the
      file in place as evidence. A suffix naming an id the assignment no
      longer has as a candidate, or an assignment no longer configured, is
      dropped and its file removed, so an edited [runtime.toml] wins. *)
  val restore_deferred_lane_slot :
    lane_now:(string -> deferred_lane_now) ->
    base_path:string ->
    keepers_dir:string ->
    keeper_name:string ->
    deferred_lane_slot

  (** Persist, then hold, the suffix a failed cycle left behind. *)
  val record_deferred_lane :
    deferred_lane_slot -> Keeper_walk_order.deferred_runtime_lane -> unit

  (** Dispatch consumed [expected]: the in-process hint is cleared when it is
      still the held one, but its file stays until the cycle settles, so a
      restart while the next runtime runs resumes on it. *)
  val consume_deferred_lane :
    deferred_lane_slot -> Keeper_walk_order.deferred_runtime_lane -> unit

  (** End of cycle: the suffix the cycle left behind replaces the file, or,
      when it left none, the file of a suffix it dispatched is removed. *)
  val settle_deferred_lane :
    deferred_lane_slot -> Keeper_walk_order.deferred_runtime_lane option -> unit

  (** The held hint when it was recorded for [assignment_id]. A hint for
      another assignment is dropped and its file removed, as a lane restart
      does. *)
  val deferred_lane_for_assignment :
    deferred_lane_slot ->
    assignment_id:string ->
    Keeper_walk_order.deferred_runtime_lane option

  (** Run one cycle and settle the deferred lane from its outcome. A raising
      cycle settles [None] so the slot and its durable file agree that no
      suffix is running; the exception propagates with its backtrace. *)
  val run_cycle_and_settle_lane :
    run:(unit -> 'outcome) ->
    settle:('lane option -> unit) ->
    lane_of_outcome:('outcome -> 'lane option) ->
    'outcome

  (** Log an Owner lookup failure from [current_keepalive_meta]:
      [Inventory_stopping] logs at debug; every other lookup failure logs at
      error. *)
  val log_keepalive_meta_lookup_error :
    keeper_name:string -> Keeper_owner_registry.lookup_error -> unit
end
