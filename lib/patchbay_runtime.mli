(** Connects the sources of events to the patchbay: Task moves, turn ends,
    group idleness, Goals, webhooks and add-ons.

    After {!install}, an observation a declared add-on commits is published as
    [addon:<run_id>/<installation_id>.out.<output_id>] for each output its
    package declares. *)

val goal_producer_file_path : config_root:string -> string
(** What the Goal ledger producer has read:
    [<config_root>/patchbay-goal-producer.json] ({!Patchbay_goal_producer}). *)

val on_keeper_idle :
  config:Workspace.config -> ?now:float -> keeper_name:string -> unit -> unit
(** Emits [Group_all_idle] on [group:<id>.out.all_idle] when [keeper_name]'s
    group has nothing in progress: a member is [Member_idle] and none is
    [Member_busy] ({!keeper_status}). A member about to open a turn for a
    row in its queue is busy. A Keeper whose declaration could not be read may
    be in any group, so while one is in a turn no group's event is emitted. A
    row that waits in that Keeper's queue does not count: no turn opens for it
    before the declaration reads.

    An event that was asked for and not emitted is held back. The end of any
    Keeper's turn asks for it again, and so does a cycle that opened no turn
    ({!on_keeper_cycle_without_turn}), until one finds the group at rest and
    emits it. The work it waits for can go without a turn: an operator takes a
    row out of the queue, or a turn is stopped. While every member is stopped
    it waits for one that is back and has nothing to do. Held events live in
    memory: a restart forgets them, and so does the removal of their group.

    Some ends of a turn cannot ask for their group: the authorization records
    or the group's files do not read, or the Keeper's own declaration does not
    read, or the engine does not start this Keeper now. They ask for the held
    events at most. If such a turn was the last work of its group and nothing
    was held, the event is not emitted before the next end of a known member's
    turn.
    Non-fatal on error: it logs a warning, and an event whose emission raised
    is not emitted again.

    The queue must already show what [keeper_name]'s last turn left of the
    rows it carried: {!on_keeper_rows_settled} and {!on_keeper_turn_finished}
    call this at that point. *)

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
    place of [prev]: it runs [prev], then routes the outbox, where the
    creation's commit left its row. *)

val install : unit -> unit
(** Idempotently set the Task move source
    ([Workspace_hooks.prepare_patchbay_task_source_fn]) and chain workspace
    lifecycle hooks ([Workspace_hooks.prepare_task_publication_fn],
    {!Workspace_hooks.observe_task_created_fn} with {!chain_task_created},
    and {!Workspace_hooks.verification_notify_verdict_fn}, each of which
    routes the outbox once its commit is done) preserving any previously
    installed hooks first, register the {!Tool_dispatch} dispatch observer,
    install the approval queue's moment observer
    ({!Keeper_approval_queue.install_approval_moment_observer}), and install
    the Lane add-on runtime's action-settled and observation-committed
    observers.

    The approval observer routes each moment of a request in the registered
    workspace as an event from the request's Keeper: a new request, then its
    approval or rejection. The event points at the request's Task and at that
    Task's Goals, read as a Task move's are. It routes nothing when no Keeper
    has the name. *)

val recover_fusion_runs : config:Workspace.config -> unit
(** Publishes [out.degraded] for every deliberation a stopped server left
    running, and the signal a finished one still owed. Each goes only to the
    patch named in its receipt ({!Patchbay_fusion_host.recover}).
    No model is called. A signal it lists
    and does not publish is published again by {!recover_sources}. A receipt
    that cannot be read waits for the next start; when the receipt folder
    cannot be read, the next deliberation tries again. Non-fatal on error
    (logs a warning). *)

val recover_walks : config:Workspace.config -> unit
(** Takes up the walk receipts the previous server left
    ({!Patchbay_walk_host.recover}), once at the start. *)

val recover_addon_acts : config:Workspace.config -> unit
(** Settles every add-on act receipt a stopped server left open: a confirmed
    action publishes its completed signal, and a request the worker never
    received or can no longer answer for is closed without being sent again.
    A signal it lists and does not publish is published again by
    {!recover_sources}. A receipt that cannot be read waits for the next
    start. Non-fatal on error (logs a warning). *)

val register_active_config : Workspace.config -> unit
(** Record the active server workspace configuration observed by process-wide
    tool-dispatch and turn-finished observers. *)

(** {2 Board} *)

val observe_board_signal :
  config:Workspace.config -> Board_dispatch.addressed_board_signal -> unit
(** Routes a Board write as an event from the post's sub-board: a new post
    rings [out.post_published], a new comment [out.comment_published], an
    upvote of a post [out.upvoted]. An edit, a reaction, a downvote and a
    vote on a comment route nothing.

    The event names the post and who wrote or voted, and carries none of the
    post's text: a Keeper that takes the row reads the post with its own
    access. A write on a [Direct] post routes nothing, so no cable tells a
    Keeper of a post it cannot open; the Board itself tells the Keepers such
    a post names. A write on an [Unlisted] post routes nothing either: the
    Board keeps it out of every Keeper's feed, and the runtime's verification
    receipts and the results of deliberations a Keeper asked for are such
    posts. The signal's audience is not read.

    The server's Board signal hook calls it before the Keeper wake. Nothing
    it raises leaves but a cancellation: a failure is logged as a warning, so
    the wake after it runs. *)

(** {2 Keeper turns} *)

val on_keeper_turn_finished :
  config:Workspace.config ->
  keeper_name:string ->
  turn:Ids.Turn_ref.t option ->
  unit
(** Called by a finishing chat turn after
    {!Keeper_registry.mark_turn_finished}, with its config and its turn ref:
    the join key its turn record carries, [None] when the turn ended before
    building its first request. A chat turn carries no row of the Keeper's
    queue, so the queue already shows what waits.

    When {!install} has run and an Eio root switch is live, forks a fiber
    that yields, emits [Turn_closed] and calls {!on_keeper_idle} with the
    registered config of [config]'s workspace. The [Turn_closed] event's id
    is the turn's ref when [turn] is [Some], and a minted one otherwise.
    Nothing happens when uninstalled, shutting down, or the workspace is not
    the registered one. *)

val on_keeper_turn_closed :
  config:Workspace.config ->
  keeper_name:string ->
  turn:Ids.Turn_ref.t option ->
  unit
(** Called by a finishing heartbeat turn in place of
    {!on_keeper_turn_finished}: emits [Turn_closed] the same way and does not
    look at the group. The rows the turn carried are still in the Keeper's
    queue when the turn ends, so the Keeper would read as busy; the heartbeat
    calls {!on_keeper_rows_settled} once it has settled them. *)

val on_keeper_rows_settled : config:Workspace.config -> keeper_name:string -> unit
(** Called by the heartbeat after a cycle that opened a turn, once the rows
    the turn carried are acknowledged or left for another turn. The turn may
    have completed, failed or been interrupted by the operator; a cycle whose
    turn the Owner stopped, or one cancelled from outside, does not call
    this. Forks a fiber as
    {!on_keeper_turn_finished} does and calls {!on_keeper_idle}.

    The fiber is not ordered against the one that routes the same turn's
    [Turn_closed]. A row that routing hands a member after the group was
    seen idle arrives as a row from any later event does. *)

val on_keeper_cycle_without_turn :
  config:Workspace.config -> keeper_name:string -> unit
(** Called by the heartbeat after a cycle that ended without opening a turn.
    Such a cycle can take the last row out of the Keeper's queue, so it asks
    for the events that {!on_keeper_idle} held back, and for no other. Forks a
    fiber as {!on_keeper_turn_finished} does. Does nothing when no event of the
    workspace is held back. *)
