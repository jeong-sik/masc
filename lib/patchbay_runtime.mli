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
    - Announces {!Workspace_dataset_event.Patchbay} after durable state
      changes.

    A routing pass and an idle drain tell the engine where each wake it sent
    stands ({!Patchbay_wake_fate.fate}) from the schedule ledger, the batch of
    the Keeper's running turn and the Keeper's queue, read under the state
    lock. A wake carries the envelope to its Keeper as the schedule
    {!Patchbay_wake_fate.schedule_id} names, one per Keeper and envelope.
    When the ledger or a queue cannot be read the wake counts as waiting, and
    a warning is logged.

    No numeric hop or turn caps are imposed. *)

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
  | State_lock_failed  (** Its directory or its lock could not be had. *)
  | State_unreadable  (** It could not be read. *)
  | State_malformed  (** It is not JSON, or not engine state. *)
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
    event when state changed or effects were dispatched.

    Returns [Ok []] immediately without locking or reading
    [<config_root>/patchbay-state.json] when no active enabled patches exist.
    Otherwise returns [Error] if [<config_root>/patchbay-state.json] is
    corrupt / unreadable or cannot be persisted atomically, without overwriting
    the file. *)

val on_keeper_idle :
  config:Workspace.config -> ?now:float -> keeper_name:string -> unit -> unit
(** [keeper_name] takes its turn at its resolved group's inbox via
    {!Patchbay_engine.drain_group_on_member_idle}: at most one item handed
    as a wake, and every item whose envelope it already holds taken into the
    wake it holds it through. The updated state is persisted before the wake
    is dispatched. When no item is handed, the group's durable inbox is
    empty, and all live members of the group are [Member_idle], emits
    [Group_all_idle] on [group:<id>.out.all_idle]. Non-fatal on error (logs
    a warning). *)

val chain_task_transition :
  (Workspace.config -> Workspace_hooks.task_observation -> unit) ->
  Workspace.config ->
  Workspace_hooks.task_observation ->
  unit
(** [chain_task_transition prev] is the Task observer {!install} puts in
    place of [prev]: it runs [prev], then routes the move. A cable into a
    group's [route_owner] jack goes to the performer the move's [to_status]
    names, not to the one the backlog names when the move is observed. *)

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
    place of [prev]: it runs [prev], then routes the creation. *)

val on_their_way_wake_ids : config_root:string -> string list
(** The schedule ids of the wakes a saved pass is writing now, sorted. A wake
    leaves the list once its schedule is written or refused; until then a
    pass counts it as waiting. *)

val forget_deleted_task : config:Workspace.config -> task_id:string -> unit
(** A deleted Task's progress rows and the compared values and sent wakes of
    every cable for it leave the state (RFC §7.5). A failed write is shown
    in [Query.patchbay] progressFailures under the Task. *)

val forget_deleted_keeper :
  config:Workspace.config -> keeper_name:string -> unit
(** A deleted Keeper's progress, and the compared values and sent wakes of
    every cable for envelopes it sent or that are about it, leave the state,
    so a Keeper made again under that name starts with none of them. *)

val observe_board_signal :
  config:Workspace.config -> Board_dispatch.addressed_board_signal -> unit
(** Count a created Board post as its author's progress
    ({!Patchbay_progress.Board_post}, RFC §7.5). Other Board signals are not
    progress, and with no enabled patch nothing is counted. Synchronous, so
    the post is counted before the turn that wrote it closes. A failure keeps
    the post and shows in {!progress_failures}. *)

(** What progress bookkeeping could not do after a committed call. The
    commit stays. *)
type progress_failure =
  | Not_counted of string
      (** The Keeper a Task move or Board post did not count as progress.
          One entry per Keeper, until its next progress is counted. *)
  | Not_forgotten of string
      (** The ended Task whose kept content was not dropped. One entry per
          Task; no later call drops it. *)

val progress_failures :
  config_root:string -> (progress_failure * string) list
(** Each failure in [config_root] with what went wrong: Keepers first, then
    Tasks, each by name. [Query.patchbay.progressFailures] shows them. Kept
    in this process's memory only. *)

val install : unit -> unit
(** Idempotently chain workspace lifecycle hooks
    ({!Workspace_hooks.observe_task_fn} with
    {!chain_task_transition}, {!Workspace_hooks.observe_task_created_fn} with
    {!chain_task_created},
    {!Workspace_hooks.verification_notify_verdict_fn}) preserving any previously
    installed hooks first, register the {!Tool_dispatch} dispatch observer, and
    install the Lane add-on runtime's action-settled and observation-committed
    observers.

    A Task move counts progress before its event is routed: a submission or
    a finish counts for the Keeper that made it, with the move's event id as
    content, and a finished or cancelled Task's kept content goes
    (RFC §7.5). *)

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

val on_keeper_turn_finished :
  config:Workspace.config ->
  keeper_name:string ->
  started:started_turn option ->
  outcome:Keeper_transition_audit.completed_turn_outcome option ->
  unit
(** Called by the finishing turn after {!Keeper_registry.mark_turn_finished},
    with its config, what {!on_keeper_turn_started} returned for it ([None]
    when it ended before building its first request) and its outcome.

    When {!install} has run and an Eio root switch is live, first forks a
    fiber that yields, emits [Turn_closed] and calls {!on_keeper_idle} with
    the registered config of [config]'s workspace. The [Turn_closed] event's
    id is the turn's ref when [started] is [Some], and a minted one
    otherwise. That part is skipped when
    uninstalled, shutting down, or the workspace is not the registered one.

    Then, on the calling fiber, marks the receipts [started] names consumed
    when [outcome] is [Some Turn_substantive]. Any other outcome, or none,
    leaves them pending for the next turn, as do receipts recorded after the
    turn's first request was built. The Keeper's next turn reads the carry
    file after this returns. A settle that fails is logged and leaves the
    receipts pending. [Eio.Cancel.Cancelled] propagates. *)
