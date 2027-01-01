(** Puts a routed event in a Keeper's queue, wakes the Keeper, and writes the passage line that says so. *)

val cable_event_id : Keeper_event_queue.stimulus_payload -> string option
(** The event id by which the passage record names a queue row with this
    payload. Owner mentions use the connector attention id, scheduled
    wakes the tick id, and other cables their patchbay event id. Only a
    matching delivery on the passage record establishes a cable. *)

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

val deliver_to_keeper :
  config:Workspace.config ->
  now:float ->
  ?happened_at:float ->
  ?outcome:Keeper_event_queue.work_outcome ->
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
    jack, patch or digest. [outcome] goes with three kinds of end. For a
    deliberation the host supplies its subject and ending from the event
    itself. The optional text is what the deliberation concluded, as
    {!Patchbay_panel_host} read it to publish the end: the answer and the
    decision, or why a final answer could not be confirmed
    ({!Panel_evidence_store.selected_text}). For a group check's it is
    the reason the check ended with ({!Keeper_check_ending.words}). For a
    walk's it is the answer, with whose text the walk had read. The row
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
    Keeper's next tick boundary on the tick length the [heartbeat.turn_tick_sec]
    setting names. [Wake_carry] does nothing: the row waits for a turn that
    opens for another reason, or for a due periodic boundary. A Keeper that
    could not be woken loses nothing, because the row is durable.

    A refusal (the queue's intake is held by a shutdown, its store failed, or
    the queue raised) is [Refused] with the cause, and is logged as a warning
    with [cable_id]. Nothing is retried and nothing is stored elsewhere.
    [Eio.Cancel.Cancelled] propagates. *)

val unread_webhooks :
  base_path:string -> unit -> (Lane_webhook_ingress_store.unread, string) result
(** The webhooks that a Keeper still has to read: those with a row in a
    Keeper's queue, and those of the radio panels that are not settled. The
    Keepers whose queue could not be read are named instead, each with a
    warning in the log. [Error] when the queues could not be listed or the
    panels not read.

    A call that waits for an approval is not among them: the stored request
    has its arguments as text to show, not the webhook as a value. *)

val keeper_receiver : string -> string Patchbay_loop_laws.Recipients.receiver
(** Whose Keeper the name is, for a patch that is being saved
    ({!Patchbay_toml.authorize_write}). Each call reads the accounts. *)

val keeper_receiver_in :
  Runtime_account_access.reading ->
  string ->
  string Patchbay_loop_laws.Recipients.receiver
(** {!keeper_receiver} over one reading of the accounts. *)

val keeper_event_stimulus : now:float -> wake:Patchbay_first_class.wake_mode -> operator_authority:bool -> outcome:Keeper_event_queue.work_outcome option -> Patchbay_signal.trigger_envelope -> Keeper_event_queue.stimulus

val receiver_of : Runtime_account_access.engine_keeper_admission -> string Patchbay_loop_laws.Recipients.receiver

val keeper_declaration : config:Workspace.config -> string -> string Patchbay_loop_laws.Declaration.decision

val keeper_absent : config:Workspace.config -> string -> bool

val withheld_because : Patchbay_loop_laws.Recipients.withhold -> Patchbay_passage.not_delivered * string

type refusal =
  | Await_members
  | Await_owner
  | Await_gate
  | Await_goal_links
  | Keeper_retryable of string
      (* A Keeper queue storage or reaction-ledger read failure, unreadable
         Keeper identity check, or webhook body grant write failure. *)
  | Settled of string

val refusal_detail : refusal -> string

type delivery_outcome =
  | Delivery_delivered of { row_id : string option }
  | Delivery_already_held of { row_id : string }
  | Delivery_not_delivered of Patchbay_passage.not_delivered
  | Delivery_refused of refusal

val passage_outcome_of : delivery_outcome -> Patchbay_passage.outcome

val settled_delivery_of_passage : Patchbay_passage.outcome -> delivery_outcome

val deliver_to_keeper_classified : config:Workspace.config -> now:float -> ?happened_at:float -> ?outcome:Keeper_event_queue.work_outcome -> keeper_name:string -> wake:Patchbay_first_class.wake_mode -> cable_id:string -> operator_authority:bool -> ?record:(Patchbay_passage.outcome -> unit) -> Patchbay_signal.trigger_envelope -> delivery_outcome

val uncancelled : (unit -> 'a) -> 'a

val record_passage :
  config:Workspace.config -> now:float -> patch_id:string ->
  patch_revision:Agent_core_sha256.t option -> cable_id:string ->
  ends:Patchbay_signal.cable_ends -> envelope:Patchbay_signal.trigger_envelope ->
  receiver:Patchbay_passage.receiver -> ?origin_turn_ref:Ids.Turn_ref.t ->
  Patchbay_passage.outcome -> unit

val record_wake :
  config:Workspace.config -> now:float -> keeper_name:string ->
  wake:Patchbay_first_class.wake_mode -> patch_id:string -> cable_id:string ->
  ends:Patchbay_signal.cable_ends -> also_via:Patchbay_engine.cable_ref list ->
  revision_for:(string -> Agent_core_sha256.t option) ->
  envelope:Patchbay_signal.trigger_envelope -> ?origin_turn_ref:Ids.Turn_ref.t ->
  Patchbay_passage.outcome -> unit
