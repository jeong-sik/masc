(** Patchbay_runtime — Stage 2 live runtime executor for the unified MASC
    modular patchbay.

    Evaluates {!Patchbay_engine.step_trigger} against the live rosters and
    Task ownership and runs the effects it answers with. It keeps nothing
    between events: what waits is a row in a Keeper's queue, and what
    happened is a line of the passage record.
    - [Wake_keeper] -> one row in the receiving Keeper's event queue
      ({!deliver_to_keeper}). Every wake takes this path; the cable's wake
      decides only when the Keeper is woken for the row.
    - [Withheld_from_keeper] -> nothing is delivered. A person's Keeper takes
      rows only from a patch with authority over it
      ({!Patchbay_loop_laws.Recipients.admission};
      {!Runtime_account_access.engine_keeper_admission} names whose Keeper
      it is, {!Runtime_account_access.patch_owner_standing_of} whether the
      patch's owner is active, both from one reading of the records). The line says why, as the engine's [held]
      gives it. While whose Keeper or patch it is cannot be read, the patch
      waits, and the line says the owner was not read. A kept source retries
      unless the Keeper's file is known to be absent.
    - [Withheld_delivery_unread] -> the group cannot fill its open
      seats safely or the sending Keeper's membership is unknown.
      A kept source can retry. An incomplete roster records
      [Group_members_unread]. An uncertain prior delivery records a refusal.
    - [Withheld_goal_links_unread] -> nothing is delivered. The cable asks
      for a Goal pointer and the Goal links of the event's Task were not
      read. An undecided filter or gate holds a kept pass for another
      reading. A closed gate lets the source move on.
    - [Withheld_no_member] -> the group has no member to take this row.
    - [Withheld_loop] -> nothing is delivered. The event is a turn's end or a
      group falling idle, and the wake, the add-on action or the add-on's new
      reading would start work whose end leads back to that turn with nobody
      choosing a step.
    - [Trigger_addon_refresh] -> live [Observe] dispatch via
      {!Lane_addon_runtime} (non-fatal if no worker is running).
    - [Trigger_addon_act] -> one [Act] to the add-on's live worker through
      {!Patchbay_addon_host}, recorded in a receipt under
      [<masc_dir>/patchbay/addon-receipts]. Nothing is sent unless exactly one
      live instance belongs to the add-on. When the worker confirms the
      action, [addon:<run_id>/<installation_id>.out.action_completed:<action_id>]
      is published as a routing pass of its own.

    Each effect adds one line to the passage record
    ({!Patchbay_passage_store}) for each cable it came from: whom the event
    was for and what became of the delivery. A line that cannot be written is
    logged and the delivery stands.

    After {!install}, an observation a declared add-on commits is published as
    [addon:<run_id>/<installation_id>.out.<output_id>] for each output its
    package declares.
    - Announces {!Workspace_dataset_event.Patchbay} after the effects of a
      routing step ran, and also when one of them was cancelled: the lines
      already added stand, and the screens read them.

    No numeric hop or turn caps are imposed. *)

val boot_nonce : string
(** 16-character lowercase hex nonce sampled once at process boot ([RFC §7.6]). *)

val fresh_boot_nonce : unit -> string
(** Draw a fresh 16-character lowercase hex boot nonce (8 random bytes). *)

val goal_producer_file_path : config_root:string -> string
(** What the Goal ledger producer has read:
    [<config_root>/patchbay-goal-producer.json] ({!Patchbay_goal_producer}). *)

val keeper_status : base_path:string -> string -> Patchbay_engine.member_status
(** A Keeper's standing as a group member, read from the registry and its
    queue when asked. [Member_stopped]: not registered, held by its lifecycle
    (paused or latched), in a phase other than [Running], or with its queue
    closed for a shutdown, so a wake does not reach it. [Member_busy]:
    running, and in a turn, waiting for inference, or about to open a turn
    with no further event. A turn is about to open while the queue holds a
    row the heartbeat follows up at once or wakes for at its tick
    ({!Keeper_arrived_stimuli.follows_up_at_once},
    {!Keeper_arrived_stimuli.wakes_at_tick}); such a row gets its turn at the
    next periodic boundary at the latest. A turn is also about to open while
    a heartbeat cycle is due or under way and still before its turn (a wake
    is latched for the Keeper, or its cycle has started and its turn has
    not) and the queue holds a row other than a carried one
    ({!Keeper_keepalive_signal.carried}). A cycle whose request waits behind
    the Keeper's chat turn is under way for as long as it waits. A queue that
    cannot be read counts as holding such a row. A row queued without a wake
    waits for the periodic boundary and does not count; a [carry] cable's row
    is one. A row the heartbeat cannot use
    ({!Keeper_arrived_stimuli.usable_wake_input}) stays queued for inspection
    and does not count either. A fork with neither turn authority, or one
    proven missing or addressed to a different lifetime, does not count.
    Schedules, carry and active turns keep their own rules.
    [Member_idle]: running with none of these. *)

val cable_event_id : Keeper_event_queue.stimulus_payload -> string option
(** The event id by which the passage record names a queue row with this
    payload: a patchbay event's own id, and for a scheduled wake the id of the
    schedule's tick, because a cable that wakes on a tick leaves the row to
    the scheduler. [None] for a payload no cable adds. *)

type cable_turn = {
  turn_started_at : float;
  event_ids : string list;
      (** The {!cable_event_id} of each row the turn took. Never empty. *)
}

val cable_turn : Keeper_registry.registry_entry -> cable_turn option
(** The Keeper's running turn, when it took a row a cable can have added. Read
    from the registry's observation of the turn, which holds what the turn was
    admitted with: an event that joined the turn later is not in it. [None]
    outside a turn, and for a turn the Keeper's own cadence or a chat message
    started. *)

val cable_turns : base_path:string -> (string * cable_turn) list
(** {!cable_turn} of every registered Keeper that has one, by name. *)

val load_rosters :
  base_path:string -> config_root:string -> Patchbay_engine.group_roster list
(** Each group of {!load_group_members} with whether a wake reaches each of its
    members now ({!keeper_status}): the rosters routing reads. *)

val load_group_members :
  base_path:string ->
  config_root:string ->
  (Patchbay_first_class.slug * string list) list
(** Each group with the names of its Keepers, as the engine's rosters name
    them: the Keepers the engine admits whose declaration names the group.
    Read when asked. Saving a patch reads it to see which cables close a loop
    ({!Patchbay_toml.save_atomic}). A group file or a Keeper's declaration
    that did not load gives no member here, as a Keeper that joins a group
    after the save gives none: a loop such a member closes is kept back when
    the event is routed ([Patchbay_engine.Withheld_loop]) and shown on the
    rack. *)

(** A cable into a Keeper's inbox that delivers nothing as things stand. *)
type undelivered_cable = {
  cable_id : string;
  to_jack : Patchbay_first_class.in_jack;
  reason : Patchbay_passage.not_delivered;
      (** What the passage record says of an event on the cable. *)
}

val undelivered_cables :
  config:Workspace.config ->
  reading:Runtime_account_access.reading ->
  Patchbay_toml.patch_doc ->
  undelivered_cable list
(** The cables of the patch into a Keeper's inbox that would deliver nothing
    with the patch enabled, in its order. Each is asked what a routing pass
    asks: {!Patchbay_toml.admission} over [reading], then whether the
    Keeper has a definition. A definition that cannot be looked up is not
    known to be missing: a pass tries that row again, and the cable is not
    listed. A cable into any other jack, a group's included, is not asked. *)

val emit_trigger :
  config:Workspace.config ->
  ?now:float ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_engine.dispatched_effect list
(** Routes [envelope] across the active enabled patches, runs the effects,
    and announces a refresh when there were any. Nothing is read or written
    for the engine itself. Every pass reads the patch files, in a pool job
    when the calling fiber can wait for one. The groups and the Keepers are
    read only for an event that some enabled patch's cable leaves a port for;
    any other event answers [[]] after the patches.

    A patch folder or file that could not be read is not an empty rack,
    since any cable may be in it. This pass routes through the patches it
    read. A source that keeps its row routes nothing then and hands the row
    over again: {!emit_kept}, {!schedule_tick}, {!offer_webhook_sources},
    {!recover_sources}. The rack shows the file that was not read. A file
    that was read and refused, a folder or a link in a patch file's place
    among them, holds nothing back.

    A cable into a group's [dispatch_one] or [quorum] jack hands the event
    first to a member that already took it: one whose queue holds the row or
    one of whose turns took it. With the same eligible membership, a
    change of standing alone cannot redirect a held seat. During a partial
    roster read a new seat requires confirmed absence for every omitted
    candidate. A source can retry a shortage that a new reading could fill.

    A Keeper's queue that does not take the event leaves a [Refused] line in
    the passage record. For {!emit_trigger} (events with no kept source), the
    event is not sent again. For kept sources ({!emit_kept},
    {!offer_webhook_sources}, {!recover_sources}), a retryable Keeper delivery
    failure (queue storage or reaction-ledger read error, unreadable Keeper
    identity, uncertain group, filter or gate, or webhook body grant error)
    leaves the source row pending. A settled refusal (a Keeper whose shutdown
    holds its intake ({!Keeper_shutdown_intake_fence}), an unregistered
    webhook recipient, or an Add-on refresh, Add-on act, Fusion
    deliberation or walk refusal) leaves a line in the passage record and passes so
    one stalled or broken target does not block every other receiver behind it. *)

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

val deliver_to_keeper :
  config:Workspace.config ->
  now:float ->
  ?happened_at:float ->
  ?outcome:string ->
  keeper_name:string ->
  wake:Patchbay_first_class.wake_mode ->
  cable_id:string ->
  operator_authority:bool ->
  ?record:(Patchbay_passage.outcome -> unit) ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_passage.outcome
(** Puts the routed event in [keeper_name]'s event queue as one
    {!Keeper_event_queue.Patchbay_event} row and returns what became of it
    (stages RFC §7.7). {!emit_trigger} does this for each [Wake_keeper]
    effect and writes the answer to the passage record.

    [record] is told the answer, once. For a row that was added it is told
    before the Keeper is woken, so what it writes of the row is not lost to a
    cancellation that stops the wake.

    When no Keeper has the name, nothing is put in a queue and the answer is
    [Not_delivered Keeper_absent]. Only a missing declaration
    ([keepers/<name>.toml]) inside a directory known to exist says so.
    When the directory is missing or inaccessible and the file cannot
    be found, a kept source retries instead of dropping the event or
    creating an unclaimed queue. A Keeper that is declared takes the row
    whether it is running, stopped or was never started: the row waits in its
    queue.

    The row carries the event id and the one sentence the Keeper reads: which
    Task or Goal, what happened to it and who did it. It carries no cable,
    jack, patch or digest. [outcome] goes with two kinds of end. For a
    deliberation's it is what the deliberation concluded, as
    {!Patchbay_fusion_host} read it to publish the end: the answer and the
    decision, or the cause it ended without one
    ({!Fusion_evidence_store.read_delivery_text}). For a group check's it is
    the reason the check ended with ({!Keeper_check_ending.words}). The row
    keeps it apart from the sentence ({!Keeper_event_queue.patchbay_event}).
    A deliberation's stored evidence also holds the prompts and every panel
    answer; none of that is in the row, and no Keeper tool reads a cable's
    run by its id.
    [wake] is recorded as the row's urgency:
    [Wake_steer] and [Wake_now] are [Immediate], [Wake_at_tick] is [Normal],
    [Wake_carry] is [Low]. A [Wake_steer] row of a named add-on output also
    carries that output ({!Patchbay_engine.steering_output}); a turn of the
    Keeper that runs when the row arrives is shown it at its next tool
    boundary ({!Keeper_arrived_stimuli}). [now] is the routing time; it is
    the row's arrival time.
    [operator_authority] says whether the cable's patch vouched for this
    Keeper's turn ({!Patchbay_loop_laws.Recipients.admission}); the row
    records it, and a person's Keeper opens an autonomous turn for the row
    only when it is true.

    One event is one row per Keeper. [Already_held] means the queue holds
    the event or a turn already took it; the reaction ledger is read from the
    UTC day of [happened_at] on. [happened_at] is when the event happened,
    and [now] when it is not given: a row its source kept can be routed on a
    later day than the delivery it repeats. The row already there keeps the
    wake it came with. This is logged at debug level and the Keeper is not
    woken.

    A webhook delivery's body is given to the Keeper before its row is added
    ({!Lane_webhook_ingress_store.grant_keeper}), under who the Keeper was
    when it was chosen. A Keeper whose owner is disabled gets the grant and
    the row, and reads the body once the owner is active again. A Keeper
    that is not registered, one whose identity could not be read, and a
    grant that could not be written get no row: the answer is [Refused]
    with the cause.

    After the row is added ([Delivered], with the row's id) the Keeper is
    woken as [wake] says. [Wake_steer] and [Wake_now]
    signal the Keeper if it is running. [Wake_at_tick] sets a registered
    Keeper's next tick boundary on the tick length the [keeper.turn_tick_sec]
    setting names. [Wake_carry] does nothing: the row waits for a turn that
    opens for another reason, or for a due periodic boundary. A Keeper that
    could not be woken loses nothing, because the row is durable.

    A refusal (the queue's intake is held by a shutdown, its store failed, or
    the queue raised) is [Refused] with the cause, and is logged as a warning
    with [cable_id]. Nothing is retried and nothing is stored elsewhere.
    [Eio.Cancel.Cancelled] propagates. *)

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

val on_keeper_idle :
  config:Workspace.config -> ?now:float -> keeper_name:string -> unit -> unit
(** Emits [Group_all_idle] on [group:<id>.out.all_idle] when [keeper_name]'s
    group has nothing in progress: a member is [Member_idle] and none is
    [Member_busy] ({!keeper_status}). A member about to open a turn for a
    row in its queue is busy, so the event waits for the turn that takes the
    row.

    A Keeper whose declaration could not be read may be in any group. While
    one is in a turn no group's event is emitted. The end of any Keeper's turn
    asks again for an event held back so, until one finds the group at rest and
    emits it. Held events live in memory: a restart forgets them. A row that
    waits in the unread Keeper's queue does not count: no turn opens for it
    before the declaration reads.

    The end of a turn of a Keeper whose own declaration does not read, or
    that the engine does not start now, asks for the held events alone: its
    group is not known. If it was the last to work in its group and nothing was
    held, the group's event is not emitted before the next end of a known
    member's turn. While the authorization records cannot be read nothing is
    emitted, and what is held stays held.
    Non-fatal on error (logs a warning).

    The queue must already show what [keeper_name]'s last turn left of the
    rows it carried: {!on_keeper_rows_settled} and {!on_keeper_turn_finished}
    call this at that point. *)

(** Why no turn of the Keeper opens on a connector message. *)
type connector_path_shut =
  | Connector_path_not_wired
      (** No patch wires a connector jack of the Keeper. *)
  | Connector_path_unread
      (** The scan could not establish which cables apply. *)
  | Connector_path_off of { patch_id : string }
      (** Only patches that are off wire one, this one first. *)
  | Connector_path_not_vouched of {
      patch_id : string;
      reason : Patchbay_passage.not_delivered;
    }
      (** Ownership, writer selection or the cable's gate withheld this passage. *)

val connector_path_shut :
  keeper_name:string -> Patchbay_toml.patch_doc list -> connector_path_shut option
(** [None] when a connector message opens the Keeper's turn, by the
    [active_patches] of a scan and the accounts as they stand now. *)

val subscribe_connector_paths_changed : (unit -> unit) -> unit -> unit
(** [subscribe_connector_paths_changed changed] calls [changed] after each state of
    the accounts that can move which Keepers have connector users, or what
    {!connector_path_shut} answers for one: a guest let in or out, or a person
    disabled, enabled, deleted, held or no longer held. A change of the patches
    is announced by its save. It returns the removal of the subscription.

    [changed] runs on the writer, under the zone's lock, so it must not block
    or suspend ({!Authz_zone.subscribe}). *)

val follows_connector_message :
  config:Workspace.config -> keeper_name:string ->
  writer:Outside_text_laws.standing -> (bool, connector_path_shut) result
(** [Ok false] alone allows the ordinary route without a checkpoint. *)

val follow_connector_message :
  writer:Outside_text_laws.standing ->
  config:Workspace.config ->
  keeper_name:string ->
  arrived:string list ->
  (unit, connector_path_shut) result
(** Follows the cable out of [keeper:<keeper_name>.out.connector_message] in the
    patches as they stand now ({!Patchbay_connector_path.message_path}; RFC
    connector-requests-and-human-approval §3.3). The engine routes
    nothing here: the message is in the Keeper's chat queue already, and the
    caller opens the turn on it or does not.

    [arrived] is the operations whose messages open this turn. Each adds one
    line to the passage record of the cable, and the line says why when the
    patch does not vouch for the Keeper. A turn that goes on after a wait
    passes none, since its messages went through when it opened. With no cable
    of an enabled patch there is nothing to write a line on. *)

val owner_mention_cable :
  config:Workspace.config -> keeper_name:string -> channel_id:string ->
  (Patchbay_connector_path.owner_mention option, connector_path_shut) result
(** {!Patchbay_connector_path.read_owner_mention} in this workspace's patches.
    The only error is [Connector_path_unread]. *)

val owner_mention_withheld :
  config:Workspace.config -> Patchbay_connector_path.owner_mention ->
  Patchbay_passage.not_delivered option
(** Why the cable's gate stops the post now. [None] when it may pass. *)

val record_owner_mention :
  config:Workspace.config -> keeper_name:string -> channel_id:string ->
  event_id:string -> Patchbay_connector_path.owner_mention ->
  Patchbay_passage.outcome -> unit
(** One line in the cable's passage record. It names the recorded post, and
    neither its writer nor its text. *)

(** Why an answer did not pass its cable. *)
type connector_answer_refusal =
  | Review_blocked of Patch_walk_laws.block_reason
      (** The walk the cable names read the answer and blocked it. *)
  | Review_failed of Patch_walk_laws.failure
      (** That walk gave no verdict on it, or could not run. *)
  | Connector_review_changed
  | Connector_not_receiving
      (** Whoever wrote is no longer let in to the Keeper. *)
  | Connector_standing_unread
      (** Whether they are still let in could not be read. *)

(** Why a channel answer was withheld. *)
type connector_answer_held =
  | Connector_answer_path_shut of connector_path_shut
  | Connector_answer_refused of connector_answer_refusal

(** Whether whoever wrote may hear the Keeper, as one read of the accounts
    says for the moment it is made. *)
type connector_standing =
  | Connector_let_in
  | Connector_let_out
  | Connector_unread

val guards_connector_answer :
  config:Workspace.config -> keeper_name:string ->
  writer:Outside_text_laws.standing -> (bool, connector_path_shut) result
(** A selected answer with a gate or review holds previews from the start.
    [Error _] holds the answer and denies release. *)

val follow_connector_answer :
  writer:Outside_text_laws.standing ->
  ground:(unit -> (Patchbay_walk_host.ground, string) result) ->
  config:Workspace.config ->
  keeper_name:string ->
  operation_id:string ->
  event:string ->
  draft:string ->
  standing:(unit -> connector_standing) ->
  (unit, connector_answer_held) result
(** Follows the cable out of [keeper:<keeper_name>.out.connector_answer] for the
    answer of the turn that ran [operation_id], in the patches as they stand
    when the answer comes (§3.5). [Ok ()] is the only leave to send it, and
    nothing is sent here.

    When the cable names a walk, {!Patchbay_walk_host.connector_answer} asks it
    about [draft], the answer to [event], in the caller's fiber. [standing] is
    asked last, right before [Ok ()], because the writer's access can change
    meanwhile, and only [Connector_let_in] lets the answer go. The path, gate and
    reviewer are checked again after a review.

    The passage record of the cable gets one line once that is settled, with
    the reason and nothing of the answer. An absent or disabled path has no active cable to record. A review that is
    cancelled leaves no line: the turn was stopped, and its answer is no
    longer to go. *)

val keeper_receiver : string -> string Patchbay_loop_laws.Recipients.receiver
(** Whose Keeper the name is, for a patch that is being saved
    ({!Patchbay_toml.authorize_write}). Each call reads the accounts. *)

val keeper_receiver_in :
  Runtime_account_access.reading ->
  string ->
  string Patchbay_loop_laws.Recipients.receiver
(** {!keeper_receiver} over one reading of the accounts. *)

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
    Add-on refresh, Add-on act, Fusion deliberation or walk refusal) is a line of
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
    {!Patchbay_fusion_host.publish_owed},
    {!Patchbay_walk_host.publish_owed}), each host on a fiber of its own.
    With none listed this reads no receipt. An end its host never listed (a
    receipt the start could not read, an add-on settle that failed) waits
    for the next start.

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

val walk_exits : config:Workspace.config -> Patchbay_walk_host.exits
(** How a walk's result leaves ({!Patchbay_walk_host}): one reading of the
    enabled patches, and one routing step by that reading through the cables
    the result waits on. A cable whose receiver has to be asked again waits
    for the next maintenance tick; one whose filter, Gate or Switch let
    nothing through, or whose receiver refused for good, got nothing. *)

val recover_fusion_runs : config:Workspace.config -> unit
(** Publishes [out.degraded] for every deliberation a stopped server left
    running, and the signal a finished one still owed
    ({!Patchbay_fusion_host.recover}). No model is called. A signal it lists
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

val operator_note_sentence_ko : Patchbay_signal.trigger_envelope -> string
(** One natural Korean operator summary of [envelope] for waiting inventory
    display, kept apart from the English Keeper prompt sentence. Preserves
    tool names and signed webhook event IDs. *)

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
