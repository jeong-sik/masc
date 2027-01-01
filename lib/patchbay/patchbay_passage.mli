(** One line of the passage record, and what is counted from its lines.

    A line says what the patchbay did with one event on one cable: whom the
    event was for and what became of the delivery. The record is evidence for
    a reader. Routing never reads it. *)

type receiver =
  | Keeper of { name : string; wake : Patchbay_first_class.wake_mode }
      (** A row for the Keeper's event queue, and when the row wakes it. *)
  | Addon_refresh of { run_id : string; installation_id : string }
  | Addon_act of {
      run_id : string;
      installation_id : string;
      action_id : string;
    }
  | Panel of { preset : Patchbay_first_class.slug }
      (** A deliberation of the panel preset. *)
  | Walk of { walk_id : Patchbay_first_class.slug }
      (** A run of the walk the line's patch declares. *)
  | Connector_turn of { keeper : string }
      (** The Keeper's turn for a connector user's message. The host followed the
          cable when the turn opened. The message is a row of the Keeper's chat
          queue, not of its event queue, so it is no row that waits here. *)
  | Connector_reply of { keeper : string }
      (** The originating conversation the Keeper's answer was for. The host
          followed the cable when the answer was about to leave, and wrote the
          line once it was settled whether it may. *)
  | Tool_run of { keeper : string }
      (** The run of the tool call the Keeper made. The host followed the cable
          when the call reached the Gate, and wrote the line once it was settled
          whether the call may run. *)
  | Cable_end of Patchbay_first_class.in_jack
      (** The jack the cable ends at. The patchbay stopped before it chose
          who receives there, or the jack is a Gate's or a Switch's, which
          takes nothing itself. *)

(** Why nothing was sent to the receiver. *)
type not_delivered =
  | Keeper_absent  (** No Keeper is declared under the name. *)
  | Operator_patch_required
      (** The Keeper takes rows only from a patch that declares
          [operator_authority = true], and this cable's patch does not. *)
  | Owner_mismatch
      (** The cable's patch belongs to one person and the Keeper to
          another. *)
  | Patch_owner_inactive
      (** The person the cable's patch belongs to is disabled, held or no
          longer known, so the patch reaches no Keeper. *)
  | Addon_not_live  (** The add-on has no live instance. *)
  | Addon_ambiguous  (** The add-on has more than one live instance. *)
  | Goal_links_unread
      (** The cable needs a Task or group Goal link that was not read. *)
  | No_group_member  (** The cable goes into a group that has no member it reaches. *)
  | Self_running_loop
      (** The event followed a turn with nobody choosing it, and this
          delivery starts work whose end leads back to that turn
          ({!Patchbay_loop}). *)
  | No_pointer
      (** The cable ends at a deliberation, and the event points at no
          record for it to read. *)
  | Group_members_unread
      (** The cable goes into a group nobody was found in, and a group file
          or a Keeper's declaration could not be read: the group is not
          known to have no member. *)
  | Keeper_owner_unread
      (** Whose Keeper the receiver is, or whether the person the cable's
          patch belongs to is active, could not be read. Until it can, a
          Keeper takes rows only from a patch that declares
          [operator_authority = true], and this cable's patch does not. *)
  | Quorum_short
      (** The cable goes into a group's [quorum:<n>] jack, and fewer than
          [n] members could take the event. None was given it. *)
  | Gate_unread
      (** A record the cable's condition asks about could not be read, or
          one the Gate the cable leads into asks about: the condition is
          not known to be open. *)
  | Gate_shut
      (** The cable's condition was shut as things stood when the event
          came, or the Gate the cable leads into was. The event is not held
          for when the condition opens. *)

  | Writer_filtered  (** This channel writer needs a path and falls outside its selection. *)

val not_delivered_to_string : not_delivered -> string
(** The reason as a line of the record writes it, e.g. [keeper_absent]. *)

type outcome =
  | Delivered of { row_id : string option }
      (** The receiver took it. [row_id] is the Keeper queue row, the
          add-on act request or the panel run, and for a connector turn or a
          connector reply the operation of the chat queue. A reply of a woken
          turn or of a channel fork names that turn or fork instead. Whether
          Slack or Discord then took the reply is theirs to say. A tool call
          that was let run is named by its call id. What the tool then did is in
          the turn's own record. A refresh makes none, and neither does an event
          that went on through a Gate or a Switch. *)
  | Already_held of { row_id : string }
      (** The Keeper's queue already held this event, or a turn had taken
          it; or the event had already started this act or this
          deliberation. Nothing was added. *)
  | Refused of { detail : string }
      (** The receiver's store refused the delivery, the call to the receiver
          failed, or the Keeper could not be given the webhook body the event
          points at. A connector reply is refused when the review its cable names
          did not pass the answer, or the guest may no longer hear the
          Keeper. *)
  | Not_delivered of not_delivered

type routing = {
  at : float;
  envelope : Patchbay_signal.trigger_envelope;
  receiver : receiver;
  origin_turn_ref : Shared_types.Turn_ref.t option;
}

val routing_of_yojson : Yojson.Safe.t -> (routing, string) result
(** Strictly read the fields identifying the event and its recipient, even
    when the cable or outcome is damaged. This can scope an error to a
    reader, but cannot establish that a delivery occurred. *)

type t = {
  at : float;  (** Unix time of the delivery. *)
  patch_id : string;
  patch_revision : Agent_core_sha256.t option;
      (** Editable configuration used to select this cable. [None] when
          the record did not include a version. Never inferred on read. *)
  cable_id : string;
  ends : Patchbay_signal.cable_ends;
      (** The two jacks the cable joined when the line was written. *)
  envelope : Patchbay_signal.trigger_envelope;
  receiver : receiver;
  outcome : outcome;
  origin_turn_ref : Shared_types.Turn_ref.t option;
      (** Outbound sender turn reference when a Keeper turn emitted the routed
          signal. [None] for non-turn signals or legacy passage lines predating
          this field. Omitted from JSON when [None]. *)
}

val to_yojson : t -> Yojson.Safe.t

val of_yojson : Yojson.Safe.t -> (t, string) result
(** {!to_yojson} read back, strictly ({!Patchbay_json}). *)

(** {1 Counting lines} *)

(** Why a line delivered nothing. *)
type undelivered =
  | Receiver_refused
  | Withheld of not_delivered

val all_of_undelivered : undelivered list
val equal_undelivered : undelivered -> undelivered -> bool

val undelivered_of_outcome : outcome -> undelivered option
(** [None] for [Delivered] and [Already_held]. *)

type undelivered_count = {
  reason : undelivered;
  lines : int;
  newest_at : float;
}

type tally = {
  total : int;  (** Every line, whatever its outcome. *)
  last_delivered : (float * string) option;
      (** The time and the subject of the newest [Delivered] line. *)
  undelivered : undelivered_count list;
      (** One entry for each reason that has a line, in
          {!all_of_undelivered} order. *)
  row_keepers : string list;
      (** The Keepers a [Delivered] line of the cable added a row for, each
          once, sorted. *)
}

type tallies
(** The lines counted under each cable id of each patch. A cable id is unique
    within its patch only, and it names whichever cable holds it: an end of a
    cable can be moved, and a removed cable's id can be given to a new one.
    So the lines under one id are counted apart by the ends each line
    carries. *)

val no_tallies : tallies
val tally_line : tallies -> t -> tallies

val merge_tallies : tallies -> tallies -> tallies
(** The lines of both. The order of the two does not matter. *)

val tally_at :
  tallies ->
  patch_id:string ->
  cable_id:string ->
  ends:Patchbay_signal.cable_ends ->
  tally option
(** What is counted for the lines under [cable_id] that were written with
    [ends] ({!Patchbay_signal.equal_cable_ends}). [None] when there is no such
    line. *)

val tally_of :
  tallies -> patch_id:string -> Patchbay_signal.cable -> tally option
(** What is counted for the cable as it is: {!tally_at} with the two ends the
    cable has now. [None] when there is no such line. A line a group's cable
    wrote for a member stays the cable's when the member leaves the group: the
    line carries the group's jack. *)

val tally_under : tallies -> patch_id:string -> cable_id:string -> tally option
(** Every line under the id, whatever the cable was when each was written.
    [None] when there is none. *)

val row_keepers : tallies -> string list
(** Every Keeper a [Delivered] line added a row for, each once, sorted. *)

(** {1 Deliveries by half hour} *)

type slot_counts
(** How many [Delivered] lines each cable has in each half hour
    ({!Half_hour_slots}), apart by the ends each line carries, as {!tallies}
    are. *)

val no_slot_counts : slot_counts

val count_slot : slot_counts -> t -> slot_counts
(** Adds a [Delivered] line. Every other line leaves the counts as they
    were. *)

val merge_slot_counts : slot_counts -> slot_counts -> slot_counts

val slots_of_day : slot_counts -> now:float -> slot_counts
(** Only the 48 half hours that end with the one [now] is in. *)

type delivery_slot = {
  slot_starts_at : int;  (** Unix seconds. *)
  slot_delivered : int;
}

val delivery_slots :
  slot_counts -> patch_id:string -> Patchbay_signal.cable -> delivery_slot list
(** The half hours in which the cable delivered, oldest first, for the lines
    {!tally_of} counts: those written with the two ends it has now. *)

(** {1 Rows still waiting} *)

(** Keyed by Keeper name and event id: the one row a Keeper's queue holds
    for an event. *)
module Row_map : Map.S with type key = string * string

val delivered_row : t -> Row_map.key option
(** The Keeper and event of the queue row this line added. A duplicate,
    refusal or delivery to any other kind of receiver added no Keeper row. *)

type delivered_rows
(** For each row a [Delivered] line added, the cables that added it (patch
    id, cable id and ends) with the time of each line. One event that several
    cables carried to one Keeper in one routing step is one row with several
    cables. *)

val no_delivered_rows : delivered_rows

val index_delivered_row : delivered_rows -> t -> delivered_rows
(** Adds a [Delivered] line to a Keeper. Every other line leaves the index as
    it was. *)

val merge_delivered_rows : delivered_rows -> delivered_rows -> delivered_rows

type delivered_events = Set.Make(String).t Map.Make(String).t
(** The event ids of the rows [Delivered] lines added, by the Keeper each was
    added to, whatever cables added them. *)

val no_delivered_events : delivered_events

val add_delivered_event : delivered_events -> t -> delivered_events
(** Adds the row of a [Delivered] line to a Keeper. Every other line leaves
    the events as they were. *)

type queued_row = {
  keeper : string;  (** The Keeper whose queue holds the row. *)
  event_id : string;
  arrived_at : float;
  turn_started_at : float option;
      (** When the Keeper's running turn began, if that turn took the row. A
          row leaves the queue only when the turn that took it ends. [None]:
          no running turn took it. *)
}
(** A row a Keeper's queue holds that a cable can have added. *)

type turn = {
  worker : string;  (** The Keeper whose turn it is. *)
  started_at : float;
}
(** A running turn that took a row a cable added. *)

type waiting = {
  rows : int;
      (** Rows the cable added that a queue still holds, the ones a running
          turn took too. Above zero. *)
  oldest_at : float;  (** When the oldest of them was added. *)
  turns : turn list;
      (** The running turns that took one of the rows, one for each Keeper,
          by name. *)
}

type waitings
(** The rows still waiting under each cable id of each patch, apart by the
    ends of the cable that added each. *)

val no_waiting : waitings

val waiting_by_cable :
  delivered_rows -> pending:queued_row list -> waitings
(** [pending] names the rows the Keepers' queues still hold. *)

val waiting_at :
  waitings ->
  patch_id:string ->
  cable_id:string ->
  ends:Patchbay_signal.cable_ends ->
  waiting option
(** The rows still waiting that were added under [cable_id] with [ends], as
    {!tally_at} counts its lines. [None] when none waits. *)

val waiting_of :
  waitings -> patch_id:string -> Patchbay_signal.cable -> waiting option
(** The rows still waiting that the cable added with the two ends it has
    now, as {!tally_of} counts its lines. [None] when none waits. *)
