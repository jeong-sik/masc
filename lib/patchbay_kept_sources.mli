(** Events whose source keeps the row until it is routed: Task moves, webhook deliveries, schedule ticks, and what a host still owes. *)

val emit_kept :
  config:Workspace.config ->
  ?now:float ->
  happened_at:float ->
  Patchbay_signal.trigger_envelope ->
  ( Patchbay_engine.dispatched_effect list,
    [ `Server_stopping
    | `Patches_unread of string
    | `Receiver_refused of string ] )
  result
(** {!emit_trigger} for a producer that keeps its place in its own source
    until the event is routed, and moves on only after [Ok]. [happened_at]
    is when the event happened: an earlier delivery of it is looked for from
    that day on, however late the event is routed again.

    [Error (`Patches_unread detail)] when the patch folder or a patch file
    could not be read: nothing is routed, and the producer leaves its place
    where it is for its next pass.

    [Error `Server_stopping] while the server shuts down: when the call
    arrives then, nothing is routed; when the shutdown began during the pass
    and a receiver refused the event, the receivers the pass reached hold it.
    The producer leaves its place where it is, and the next start routes the
    event again. A Keeper queue takes an event id once and an add-on act,
    a deliberation or a walk its request once; an add-on refresh the pass reached reads
    again.

    [Error (`Receiver_refused detail)] when a Keeper delivery failed with a
    retryable error (queue storage or ledger read failure, unreadable identity
    check, uncertain group, filter or gate, or webhook body grant error).
    The receivers the pass
    reached hold the event, and the producer leaves its place where it is for
    its next pass.

    A settled refusal at any other time is the passage record's line, as for
    {!emit_trigger}. A pass that raises raises here. *)

(** What becomes of a due occurrence of a schedule. *)
type schedule_tick =
  | Scheduler_wakes of {
      wake_at : float;
      settle : Patchbay_passage.outcome -> unit;
    }
      (** A cable with [wake = now], [steer] or [at_tick] joins the schedule
          to the inbox of an operator's Keeper. The scheduler queues the
          occurrence itself, as it does for a schedule no patch routes: that
          row keeps the schedule's reply destination, and the next occurrence
          waits while the Keeper still holds this one. No row is added here.
          [wake_at] is when the cable lets the turn open: the time the
          occurrence was due, and for [at_tick] the Keeper's first tick
          boundary after it. [settle] writes what the scheduler's queueing
          came to as the line of each cable that carried the tick, and the
          lines of the cables that withheld it. *)
  | Tick_only of { deliver : unit -> (bool, string) result }
      (** No cable wakes the Keeper for the tick, or a person owns the
          Keeper. [deliver] routes the tick as any other event: the cable adds
          a row that wakes as the cable says and carries the verdict on its
          patch, the only row a person's Keeper opens a turn for. A Keeper
          takes an event id once, looked for from the day the occurrence was
          due. [Ok true] when the Keeper has the row, from now or from an
          earlier hand-over, and [Ok false] when no cable brought one. The
          scheduler keeps at most one unread row of a schedule, this one or
          its own. [Error] when the routing raised, when the Keeper's queue
          refused the row, and while the server shuts down; the refusal is a
          line of the passage record each time. *)

(** Why an occurrence is not handed over. *)
type schedule_tick_refusal =
  | Tick_not_decided of string
      (** The patches or the record of who owns the Keeper could not be read,
          the pass raised, or the server shuts down. A later pass can
          answer. *)
  | Reply_needs_a_waking_cable
      (** The schedule names where its result goes, which only the
          scheduler's row keeps, and no cable wakes the Keeper. A change to
          the patches can answer it. *)
  | Reply_has_no_row
      (** The schedule names where its result goes and a person owns the
          Keeper. No change to the patches gives such a Keeper a row that
          keeps the place and opens a turn, so the occurrence ends here. *)

val schedule_tick_refusal_to_string : schedule_tick_refusal -> string

val schedule_tick :
  config:Workspace.config ->
  now:float ->
  due_at:float ->
  schedule_id:string ->
  occurrence_id:string ->
  keeper_name:string ->
  message:string ->
  needs_reply:bool ->
  (schedule_tick, schedule_tick_refusal) result
(** Decides how a due occurrence of a schedule reaches [keeper_name] from
    [schedule:<schedule_id>.out.tick], as the patches stand now. It only
    reads, so the scheduler asks before it claims an occurrence and again
    when it does; nothing of an earlier answer is kept.

    [needs_reply] says the schedule names where its result goes. Who queues
    the row is decided by {!Patchbay_loop_laws.Tick.writer_of}, from the wake
    of the cables, [needs_reply] and whose Keeper [keeper_name] is, read
    together with the patches' verdicts. *)

val offer_webhook_sources : config:Workspace.config -> unit
(** Routes the webhook deliveries the ingress store holds, oldest first, on a
    fiber of the server: the request that brought a delivery does not wait.
    A delivery leaves the store's pending rows when its routing pass is done.
    One whose pass raised, or that a stopped server left, is routed by the
    next call or by {!recover_sources}. A Keeper queue takes its event id
    once and an add-on act, a deliberation or a walk its request once; an add-on
    refresh the first pass reached reads again.

    Nothing is routed while the server shuts down, and a delivery a receiver
    refused during the shutdown stays in the store: the next start routes
    it. A retryable Keeper delivery refusal (queue storage or reaction-ledger
    read failure, an uncertain group, filter or gate, webhook body grant
    write failure, or unreadable Keeper identity) also keeps the delivery in the store for the next pass. A
    settled refusal at any other time (a Keeper whose shutdown holds its
    intake, an unregistered Keeper with no webhook recipient identity, or an
    Add-on refresh, Add-on act, panel deliberation or walk refusal) is a line of
    the passage record and the delivery leaves the store so other receivers'
    deliveries are not held behind it. *)

val publish_check_end :
  config:Workspace.config ->
  happened_at:float ->
  Patchbay_producer.check_finish ->
  (unit, string) result
(** Routes the end of a group check run, as
    [group:<group>.out.check_passed], [.check_failed], [.check_stopped] or
    [.check_invalid]. The run's record is the source: it keeps the run owing
    the signal until this answers [Ok], under the rule {!offer_webhook_sources}
    gives, and hands it over again at a maintenance tick or the next start.
    The event points at the Goals its Task is linked to when it is routed, as
    the primary link registry has them: while that does not read, a cable
    that asks for a Goal keeps the run owing the signal. A cable into a
    group's [route_owner] jack goes to the Task's performer at that time.

    A reason the end has ({!Keeper_check_ending.words}) is not in the event. A
    Keeper a cable tells of the end reads it in its row's [pe_outcome]. *)

val recover_sources : config:Workspace.config -> unit
(** Routes the Task facts and the webhook deliveries that are still in their
    stores: the ones a stopped server left, when the server starts, and the
    ones whose routing pass did not finish, on each maintenance tick. Both
    stores keep a row under the rule {!offer_webhook_sources} gives.

    The same tick publishes again each end of an add-on act, a deliberation
    or a walk that its host listed and has not published
    ({!Patchbay_addon_host.publish_owed},
    {!Patchbay_panel_host.publish_owed},
    {!Patchbay_walk_host.publish_owed}), each host on a fiber of its own.
    The Add-on host also retries the retained result check for a known
    request whose settlement failed. With none listed this reads no receipt.
    An end its host could not identify at startup waits for the next start.

    A Task's creation, each of its moves and each verdict on it is routed
    from the backlog's outbox. The commit that makes the fact true writes
    the row ({!install} sets
    [Workspace_hooks.prepare_patchbay_task_source_fn]), and the row is routed
    on a fiber of the server once the commit is done, one row at a time in
    backlog order. A cable into a group's [route_owner] jack goes to the
    performer the row names, not to the one the backlog names when the row is
    routed: the one a move's [to_status] names, the producer a verdict
    judged, and nobody for a creation.

    The event points at the Goals the Task was linked to when the fact
    committed. A row written while the link registry could not be read is
    read again when it is routed, from the primary registry alone
    ({!Workspace_goal_index.task_goals_authoritative_r}): when that still
    cannot be read, the event carries no Goal pointer, and each cable it
    rings whose filter asks for one delivers nothing and adds a not-delivered
    line to the passage record. *)

val goals_of_task : Workspace_utils_backend_setup.config -> task_id:string -> Patchbay_producer.task_goals

val prepare_patchbay_task_source : Workspace.config -> Workspace_hooks.patchbay_task_observation -> (Patchbay_task_input.intent * (Patchbay_task_input.committed -> unit)) option

val offer_task_sources : config:Workspace.config -> unit

val current_keeper_safe : unit -> string option
val current_turn_ref_safe : unit -> Ids.Turn_ref.t option
