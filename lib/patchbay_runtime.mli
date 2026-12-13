(** Patchbay_runtime — Stage 2 live runtime executor for the unified MASC
    modular patchbay.

    Owns cooperatively lock-serialized atomic persistence of
    [<config_root>/patchbay-state.json] via {!File_lock_eio} and
    {!Fs_compat.save_file_atomic_strict},
    evaluates {!Patchbay_engine.step_trigger} and
    {!Patchbay_engine.drain_group_on_member_idle} against live workspace
    rosters, goals, approvals, and task ownership, and dispatches resulting
    effects strictly outside the state lock:
    - [Wake_keeper] with [Wake_now] -> one-shot [masc.keeper_wake] schedule due
      at [now] via {!Keeper_schedule_creation_admission.run} +
      {!Schedule_service.create} ([System_request], [One_shot]).
    - [Wake_keeper] with [Wake_steer] -> the same one-shot request with an
      immediate queue priority and an explicit active-turn cue on its receipt.
    - [Wake_keeper] with [Wake_at_tick] -> same schedule path due at the
      receiving Keeper's next tick boundary
      ([Keeper_keepalive_signal.next_turn_tick]), on the tick length the
      [keeper.turn_tick_sec] setting names.
    - [Wake_keeper] with [Wake_carry] -> durable atomic receipt appended to
      [<config_root>/patchbay-carry/<keeper>.json] with no immediate schedule.
    - [Trigger_addon_refresh] -> live [Observe] dispatch via
      {!Lane_addon_runtime} (non-fatal if no worker is running).
    - [Trigger_addon_act] -> one [Act] to the add-on's live worker through
      {!Patchbay_addon_host}, recorded in a receipt under
      [<masc_dir>/patchbay/addon-receipts]. Nothing is sent unless exactly one
      live instance belongs to the add-on. When the worker confirms the
      action, [addon:<run_id>/<installation_id>.out.action_completed:<action_id>]
      is published as a routing pass of its own.

    After {!install}, an observation a declared add-on commits is published as
    [addon:<run_id>/<installation_id>.out.<output_id>] for each output its
    package declares.
    - Announces {!Workspace_dataset_event.Patchbay} after durable state
      changes.

    No numeric hop or turn caps are imposed. *)

val wake_requester_id : patch_id:string -> cable_id:string -> string
(** The requester a cable's wake schedule names: [patchbay:<patch_id>/<cable_id>].
    Each (patch, cable) pair has its own id, so a reader finds a cable's wakes
    by comparing this id, never by taking a requester id apart. *)

val matches_wake_schedule :
  keeper_name:string -> schedule_id:string -> due_at:float ->
  Patchbay_engine.wake_receipt -> bool
(** Match the same Keeper, primary cable, event and due second used by the
    producer's stable schedule ID. *)

val boot_nonce : string
(** 16-character lowercase hex nonce sampled once at process boot ([RFC §7.6]). *)

val fresh_boot_nonce : unit -> string
(** Draw a fresh 16-character lowercase hex boot nonce (8 random bytes). *)

val state_file_path : config_root:string -> string
(** Canonical durable engine state path: [<config_root>/patchbay-state.json]. *)

val goal_producer_file_path : config_root:string -> string
(** What the Goal ledger producer has read, kept apart from the engine state:
    [<config_root>/patchbay-goal-producer.json] ({!Patchbay_goal_producer}). *)

val carry_file_path :
  config_root:string -> keeper_name:string -> (string, string) result
(** Validated carry-receipt path: [<config_root>/patchbay-carry/<keeper>.json].
    Refuses invalid or traversal-bearing [keeper_name] values via
    {!Keeper_id.Keeper_name.of_string}. *)

(** Why {!emit_trigger} did not route an event. Each leaves
    [<config_root>/patchbay-state.json] as it was. *)
type emit_refusal =
  | Routing_inputs_unavailable
      (** A required declaration could not be read or a queued observation
          cannot supply a valid Keeper deadline. Only that source waits. *)
  | Task_input_unavailable
  | Webhook_input_unavailable
  | Terminal_routes_unavailable
  | Addon_output_unavailable
  | Keeper_recipient_unavailable
  | State_lock_failed  (** Its directory or its lock could not be had. *)
  | State_unreadable  (** It could not be read. *)
  | State_malformed  (** Invalid persisted state or an inconsistent new plan. *)
  | State_unsaved  (** The routed state could not be written. *)

type emit_error = { refusal : emit_refusal; detail : string }

val all_of_emit_refusal : emit_refusal list
val emit_refusal_to_string : emit_refusal -> string
val emit_refusal_of_string : string -> emit_refusal option
val equal_emit_refusal : emit_refusal -> emit_refusal -> bool
val emit_error_to_string : emit_error -> string

val emit_trigger :
  config:Workspace.config ->
  ?now:float ->
  Patchbay_signal.trigger_envelope ->
  (Patchbay_engine.dispatched_effect list, emit_error) result
(** Route [envelope] across all active enabled patches, atomically persist
    updated engine state to [<config_root>/patchbay-state.json], execute
    dispatched effects outside the durable state lock, and broadcast an SSE refresh
    event when state changed or effects were dispatched. When routing, [now]
    and new schedule deadlines must fit the scheduler's Unix seconds range.

    Returns [Ok []] immediately without locking or reading
    [<config_root>/patchbay-state.json] when a complete patch scan has no active
    enabled patches. A failed declaration or authority read is demanded only
    when the actual source/recipient/gate/owner lookup needs it; that routing
    pass returns [Routing_inputs_unavailable] without consuming its input.
    Otherwise returns [Error] if [<config_root>/patchbay-state.json] is
    corrupt / unreadable or cannot be persisted atomically, without overwriting
    the file. *)

val receive_committed_task : config:Workspace.config -> Patchbay_task_input.committed -> (unit, emit_error) result
(** Transfer the original Task source to the engine once, before domain acknowledgement. *)

val receive_webhook_source : config:Workspace.config -> Lane_webhook_ingress_store.row -> (unit, emit_error) result
(** The original authenticated row becomes a queued Add-on output atomically with its receipt checkpoint. *)

val offer_webhook_sources : config:Workspace.config -> (unit, emit_error) result
(** Transfer pending webhook custody then wake the existing source drainer.
    The service recovery pass also transfers pending custody after restart. *)

val retry_pending_deliveries : config:Workspace.config -> (unit, emit_error) result
(** Offer durable routing obligations to their receiver outside the engine
    lock. A retry batch announces the Patchbay dataset once if any delivery
    changed on disk, including before a later delivery failed to save.
    A recorded but unconfirmed action is reconciled by identity. Once
    all terminal Fusion receivers have accepted, wait for any current publisher
    before attempting the native ACK under its execution claim. *)

val emit_goal_row :
  config:Workspace.config -> now:float -> ?goal_input:Patchbay_goal_input.t -> Patchbay_signal.trigger_envelope ->
  (Patchbay_engine.dispatched_effect list, emit_error) result
(** The sequential Goal ledger producer's entrypoint. The last routed row and
    its pending deliveries commit together before its separate cursor is acknowledged. *)

type schedule_pass = Preview | Claimed
type schedule_tick = {
  decision : Patchbay_engine.schedule_decision;
  newly_routed : bool;
}
(** [newly_routed] is true only for the claim that saved this occurrence.
    Previews and retries reuse the decision without recording activity. *)

val schedule_wake_message : occurrence_id:string -> message:string -> string
(** The occurrence identifier stays visible to the Keeper for replay-safe work. *)

val emit_schedule_tick :
  config:Workspace.config -> pass:schedule_pass -> now:float -> due_at:float ->
  schedule_id:string -> occurrence_id:string -> keeper_name:string -> message:string ->
  needs_reply:bool -> (schedule_tick, string) result
(** [Preview] reads the current decision without firing a cable. [Claimed]
    freezes it for this occurrence. An active inbox cable returns its routing
    evidence to the original scheduler, which owns queue admission, retries,
    supersession and cancellation. It announces newly recorded cable activity
    and accepted wakes together after intake. A carry remains a passive note.
    An active deadline may precede dispatch [now], but must equal or follow
    the occurrence's original [due_at]. *)

val on_group_membership_changed : config:Workspace.config -> unit
(** Reconsider durable group inputs after an authoritative membership change. *)

val on_keeper_idle :
  config:Workspace.config -> ?now:float -> ?causes:Patchbay_signal.causal_root list -> keeper_name:string -> unit -> unit
(** Drain at most one eligible pending work-stealing inbox item for
    [keeper_name]'s resolved group via
    {!Patchbay_engine.drain_group_on_member_idle}, persisting the updated state
    before dispatching any resulting [Wake_keeper] effect. When no item is
    drained, the group's durable inbox is empty, and all live members of the
    group are [Member_idle], emits [Group_all_idle] on [group:<id>.out.all_idle].
    Non-fatal on error (logs a warning). *)

val chain_task_created :
  (Workspace.config ->
  created_by:string option ->
  task_id:string ->
  goal_id:string option ->
  unit) ->
  Workspace.config ->
  created_by:string option ->
  task_id:string ->
  goal_id:string option ->
  unit
(** [chain_task_created prev] is the task-creation hook {!install} puts in
    place of [prev]. It runs [prev], then drains the primary Task outbox. *)

val install : unit -> unit
(** Idempotently chain workspace lifecycle hooks
    ({!Workspace_hooks.prepare_task_publication_fn}, {!Workspace_hooks.observe_task_created_fn} with
    {!chain_task_created},
    {!Workspace_hooks.verification_notify_verdict_fn}) preserving any previously
    installed hooks first, register the {!Tool_dispatch} dispatch observer, and
    install the Lane add-on runtime's action-settled and observation-committed
    observers. *)

val recover_addon_acts : config:Workspace.config -> unit
(** Settles every add-on act receipt a stopped server left open: a confirmed
    action publishes its completed signal, and a request the worker never
    received or can no longer answer for is closed without being sent again.
    Non-fatal on error (logs a warning). *)

val register_active_config : Workspace.config -> unit
(** Record the active server workspace configuration observed by process-wide
    tool-dispatch and turn-finished observers. *)

(** {2 Keeper turns}

    A Keeper turn calls the patchbay twice: {!on_keeper_turn_started} while it
    builds its first request, and {!on_keeper_turn_finished} as it ends. What
    a turn carried, when that is consumed, and what a read error does are
    decided here. *)

type started_turn
(** One Keeper turn as the patchbay saw it start: the turn's ref and the
    [Wake_carry] receipts its first request names, none when nothing was
    pending. Only that turn holds it, so a restart drops it and the receipts
    stay pending (stages RFC §7.7). *)

val with_turn_causality : keeper_name:string -> (unit -> 'a) -> 'a
(** Bind the concrete invocation across prompt construction and tool dispatch. *)

val with_selected_turn_causality :
  keeper_name:string -> Keeper_event_queue_state.pending_selection list -> (unit -> 'a) -> 'a
(** Preserve actual dispatch intake even if the turn fails before its first prompt. *)

val note_turn_profile_group : keeper_name:string -> string option -> unit
(** Retain the group declared in this invocation's admitted profile. A close
    whose current declaration is unreadable can recheck this group on recovery. *)

type tool_source_route =
  | Admit_tool_source of Patchbay_signal.trigger_envelope
  | Admit_code_tool_source of { turn_ref : string; event : Patchbay_signal.trigger_envelope }
  | Tool_source_awaiting_evidence
type tool_source_observer = observed_at:float -> Patchbay_signal.trigger_envelope -> tool_source_route
val set_tool_source_observer : started_turn -> tool_source_observer -> unit
(** Called by the originating active turn on a subscribed tool outcome before
    routing. An awaiting outcome has its own durable evidence obligation. *)

val observe_measurement_work : Goal_measurement.work_notice -> unit
(** The primary Goal writer feeds its exact prepared and committed witnesses here. *)
val required_measurement_work : started_turn -> Patchbay_causes.Measurement.t list
val required_board_work : started_turn -> Board_work_ref.t list
val required_task_revision : started_turn -> int option
val started_by_active_cable : started_turn -> bool
val turn_has_committed_progress : started_turn -> bool
val record_turn_progress : started_turn -> event_id:string -> revision_digest:string -> unit

val record_committed_progress :
  keeper_name:string -> event_id:string -> revision_digest:string -> unit
(** Record an attributable committed output in the invocation that produced it. *)

type fusion_selection = Ordinary_selection | Result_ready | Result_unavailable | Result_consumed | Recipient_changed
val fusion_selection : config:Workspace.config -> keeper_name:string -> Keeper_event_queue_state.pending_selection -> fusion_selection
(** Inspect the grant for this exact active Fusion schedule. A substantive turn
    that saw the result leaves a durable consumption record. Other stimuli do
    not read the private store. *)

val on_keeper_turn_started_with_sources :
  config:Workspace.config -> keeper_name:string -> turn:Ids.Turn_ref.t ->
  Keeper_event_queue_state.pending_selection list -> started_turn * string option
(** Use the exact queue selections the provider dispatch admitted. *)

val on_keeper_turn_started :
  config:Workspace.config ->
  keeper_name:string ->
  turn:Ids.Turn_ref.t ->
  started_turn * string option
(** Called once per turn, while it builds its first request. [turn] is the
    turn's ref, the join key its turn record carries. Returns the carry block
    for that request: a heading, then the Keeper's pending receipts in
    recorded order, one sentence each, the one the event's wake would send.
    A sentence names the Task or Goal, what happened to it and who did it;
    the cable, module, event id and digests stay in the receipt. A receipt
    that does not read back is left out and logged. [None] when nothing is
    pending: the Keeper has no carry file, or the file cannot be read, or
    reading it raised, which is logged. [Eio.Cancel.Cancelled] propagates.
    Carry never reserves a wake. *)

type closed_turn = { observed_at : float; event : Patchbay_signal.trigger_envelope; profile_group : Patchbay_first_class.slug option; required_task : int option; required_board : Board_work_ref.t list; required_measurements : Patchbay_causes.Measurement.t list }
type close_route = Closure_admitted of closed_turn | Closure_awaiting_source

val prepare_turn_closure :
  now:float -> keeper_name:string -> started:started_turn option -> closed_turn
val admit_turn_closure : config:Workspace.config -> ?code_turn_ref:string -> closed_turn -> (unit, emit_error) result
val on_keeper_turn_finished_with :
  config:Workspace.config ->
  keeper_name:string ->
  started:started_turn option ->
  outcome:Keeper_transition_audit.completed_turn_outcome option ->
  publish:(closed_turn -> close_route) -> unit
(** A parked closure defers its all-idle pulse. The group may still dispatch
    independent pending work to its idle member. *)

val on_keeper_turn_finished :
  config:Workspace.config ->
  keeper_name:string ->
  started:started_turn option ->
  outcome:Keeper_transition_audit.completed_turn_outcome option ->
  unit
(** Called by the finishing turn after {!Keeper_registry.mark_turn_finished},
    with its config, what {!on_keeper_turn_started} returned for it ([None]
    when it ended before building its first request) and its outcome.

    With an installed workspace and a live root switch, the caller first
    persists [Turn_closed] with the causal revision observed at close. Source
    routing, delivery and group-idle inspection run on the root switch. The
    turn ref identifies a started turn. A turn ending before prompt
    construction receives an independent event identity.

    Then, on the calling fiber, marks the receipts [started] names consumed
    when [outcome] is [Some Turn_substantive]. Any other outcome, or none,
    leaves them pending for the next turn, as do receipts recorded after the
    turn's first request was built. The Keeper's next turn reads the carry
    file after this returns. A settle that fails is logged and leaves the
    receipts pending. [Eio.Cancel.Cancelled] propagates. *)

type code_source_resolution =
  | Code_proven_empty
  | Code_produced of Patchbay_signal.causal_root list
  | Code_waiting of Patchbay_code_obligation.unresolved list
  | Code_unattestable of Patchbay_code_obligation.unresolved list
val park_code_source :
  config:Workspace.config -> closed_turn -> Patchbay_code_obligation.t ->
  (unit, emit_error) result
val pending_code_sources :
  config:Workspace.config -> (Patchbay_engine.pending_code_source list, emit_error) result
val resolve_code_source :
  config:Workspace.config -> expected:Patchbay_engine.pending_code_source ->
  code_source_resolution -> (unit, emit_error) result
(** Compare the pending row, then discharge and enqueue a proven closure
    in one engine-state write. Only a nonempty proof may cross the settlement
    of Board witnesses while the external observation was in flight. Any
    other change invalidates the observation. *)
val install_code_source_recovery : (config:Workspace.config -> unit) -> unit
(** The hook schedules recovery outside the engine lock; ordinary FIFO intake
    and receiver handoff continue independently. *)
