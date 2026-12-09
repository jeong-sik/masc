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
    - Broadcasts an SSE [patchbay_updated] workspace notification after durable
      state changes.

    No numeric hop or turn caps are imposed. *)

val boot_nonce : string
(** 16-character lowercase hex nonce sampled once at process boot ([RFC §7.6]). *)

val fresh_boot_nonce : unit -> string
(** Draw a fresh 16-character lowercase hex boot nonce (8 random bytes). *)

val state_file_path : config_root:string -> string
(** Canonical durable engine state path: [<config_root>/patchbay-state.json]. *)

val carry_file_path :
  config_root:string -> keeper_name:string -> (string, string) result
(** Validated carry-receipt path: [<config_root>/patchbay-carry/<keeper>.json].
    Refuses invalid or traversal-bearing [keeper_name] values via
    {!Keeper_id.Keeper_name.of_string}. *)

val emit_trigger :
  config:Workspace.config ->
  ?now:float ->
  Patchbay_signal.trigger_envelope ->
  (Patchbay_engine.dispatched_effect list, string) result
(** Route [envelope] across all active enabled patches, atomically persist
    updated engine state to [<config_root>/patchbay-state.json], execute
    dispatched effects outside the durable state lock, and broadcast an SSE refresh
    event when state changed or effects were dispatched.

    Returns [Ok []] immediately without locking or reading
    [<config_root>/patchbay-state.json] when no active enabled patches exist.
    Otherwise returns [Error detail] if [<config_root>/patchbay-state.json] is
    corrupt / unreadable or cannot be persisted atomically, without overwriting
    the file. *)

val on_keeper_idle :
  config:Workspace.config -> ?now:float -> keeper_name:string -> unit -> unit
(** Drain at most one eligible pending work-stealing inbox item for
    [keeper_name]'s resolved group via
    {!Patchbay_engine.drain_group_on_member_idle}, persisting the updated state
    before dispatching any resulting [Wake_keeper] effect. When no item is
    drained, the group's durable inbox is empty, and all live members of the
    group are [Member_idle], emits [Group_all_idle] on [group:<id>.out.all_idle].
    Non-fatal on error (logs a warning). *)

val install : unit -> unit
(** Idempotently chain workspace lifecycle hooks
    ({!Workspace_hooks.observe_task_transition_fn},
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

type carry_presentation
(** The [Wake_carry] receipts one turn's context names, with the pointer block
    that names them. Only the turn that built it holds it: a restart drops it
    and the receipts stay pending (stages RFC §7.7). *)

val no_carry : carry_presentation
(** Names no receipt. *)

val present_carry :
  config:Workspace.config -> keeper_name:string -> carry_presentation
(** The Keeper's pending receipts in recorded order, one pointer line each:
    the cable id, the module and the event name, and the ref pointers. The
    referenced text is never included. A Keeper with no carry file has nothing
    pending. A carry file that cannot be read logs a warning and gives
    {!no_carry}. Carry never reserves a wake. *)

val carry_block : carry_presentation -> string option
(** The pointer block, or [None] when the presentation names no receipt. *)

val settle_carry :
  config:Workspace.config ->
  keeper_name:string ->
  outcome:Keeper_transition_audit.completed_turn_outcome option ->
  carry:carry_presentation ->
  now:float ->
  (unit, string) result
(** Marks the receipts [carry] names consumed at [now] when [outcome] is
    [Some Turn_substantive]. Any other outcome, or none, leaves them pending
    for the next turn. Receipts recorded after [carry] was built stay
    pending. [Error] when the carry file cannot be read or written, or [now]
    is not finite. *)

val on_keeper_turn_finished :
  config:Workspace.config ->
  keeper_name:string ->
  outcome:Keeper_transition_audit.completed_turn_outcome option ->
  carry:carry_presentation ->
  unit
(** Called by the finishing turn after {!Keeper_registry.mark_turn_finished},
    with its config, its outcome and the carry its prompt named ({!no_carry}
    when it built none). Settles [carry] with {!settle_carry} on the calling
    fiber, so the Keeper's next turn reads the carry file after the settle.
    A failed settle is logged and leaves the receipts pending.
    [Eio.Cancel.Cancelled] propagates. Then, when {!install} has run and an
    Eio root switch is live, forks a fiber that yields, emits [Turn_closed]
    and calls {!on_keeper_idle} with the registered config of [config]'s
    workspace. That part is skipped when uninstalled, shutting down, or the
    workspace is not the registered one. *)
