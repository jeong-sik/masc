(** Deliveries that follow one another with no Keeper choosing it, and the
    ones among them that close a loop.

    A delivery starts some work: a Keeper's turn, an add-on's action, an
    add-on's new reading, a panel's deliberation or a named walk. The end of that work
    makes an event nobody chose: the turn's end and the group falling idle,
    the action's completion and the output it committed, the output a new
    reading changed, the end of a deliberation or walk. A cable that hears the event
    makes the next delivery. When deliveries so follow one another back to
    where they began, the loop turns until somebody breaks it.

    A Gate or a Switch starts no work. It passes the event it is given on to
    the cables that leave it, so the cable that hears an event and the cable
    that makes the delivery can differ. A condition, on a Gate or on a
    cable, counts as open unless its constants shut it: a Goal's phase or a
    cleared approval is no Keeper choosing the step.

    Events a Keeper chooses to make are not followed: a Task, a verdict, a
    Goal move, a tool call. Neither is a [carry] row. It opens no turn when
    it arrives and waits for the receiver's next one, which is the next
    periodic turn when nothing else opens one sooner. A round of [carry]
    cables therefore moves one step per periodic check and is not refused.
    The check opens a turn for the row also when the Keeper's own periodic
    turns are off, so each step of such a round is a turn.

    A refresh makes an add-on read again, and the output that reading
    changed follows it. What it reads may be what the turn before it
    changed, or a value that is never twice the same, so a turn's end that
    refreshes an add-on whose output wakes the same Keeper is a loop. A
    refresh completes no action: only the add-on's outputs and its
    [out.all] follow it.

    What a cable hears of those events, what its delivery starts and which
    work one piece of work leads to are decided by {!Patchbay_loop_laws},
    extracted from [proofs/patchbay_loop]. This module reads cables and
    rosters into that form.

    @stability Evolving *)

(** The work a delivery starts. *)
type receiver =
  | Turn of string  (** A turn of the Keeper with this name. *)
  | Action of {
      run_id : string;
      installation_id : string;
      action_id : string;
    }
  | Refresh of { run_id : string; installation_id : string }
      (** A new reading of this add-on. *)
  | Deliberation of { patch_id : string; preset : Patchbay_first_class.slug }
      (** Only cables of the same patch can hear the panel's result. *)
  | Walk of { patch_id : string; walk_id : Patchbay_first_class.slug }
      (** The walk belongs to one patch, including when a Gate or Switch
          relays its output. Reading this graph grants no execution. *)

(** The event that follows a turn with nobody choosing it. *)
type turn_end =
  | Keeper_turn_closed of string  (** The Keeper whose turn ended. *)
  | Group_fell_idle of Patchbay_first_class.slug
      (** The group whose members all fell idle. Any member's turn may have
          been the last. *)

val turn_end : Patchbay_signal.trigger_envelope -> turn_end option
(** The turn end the envelope reports. [None] for every other event. *)

(** A patch as this module reads it. *)
type patch = {
  patch_id : string;
  utilities :
    (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list;
  cables : Patchbay_signal.cable list;
}

val walks_asked :
  patch ->
  asks:(Patchbay_first_class.module_addr -> output_id:string -> bool) ->
  Patchbay_first_class.slug list
(** The walks an add-on's exact request may arrive at when it leaves from a
    [out.exact:<output_id>] that [asks] holds for, one for each way: directly,
    or on through Gates and Switches. A condition counts as open unless its
    constants shut it, and the filters on the way are not read, so a request may
    still not arrive. Such a walk answers the add-on. The save check and the
    ring both read this. *)

type t
(** The deliveries of a set of patches under one roster. *)

val read :
  members:(Patchbay_first_class.slug -> string list) -> patch list -> t
(** [read ~members patches] takes the enabled patches, each id once.
    [members group] is the names of the Keepers in [group]. A cable into any
    jack of a group counts as a delivery to each of them. A delivery is named
    by the cable that makes it: the one into the receiver's jack, also when
    the event was heard by another cable and came through a Gate or a
    Switch. *)

val read_for_routing :
  members:(Patchbay_first_class.slug -> string list) ->
  (patch * (string -> bool)) list -> t
(** Each patch carries its own predicate for waking a Keeper in this
    routing step. Apply it to receivers before deciding quorum. Keep all
    senders, including the members whose turns can make a group fall idle.
    Saving and static inspection use [read] with all possible receivers. *)

val leads_back :
  t -> turn_end -> patch_id:string -> cable_id:string -> receiver -> bool
(** Whether the cable's delivery of this turn end to [receiver] starts work
    whose end leads back, with nobody choosing a step, to the turn that
    ended; for a group that fell idle, to a turn of any of its members.
    [false] when the cable makes no delivery that starts work as it
    arrives: a [carry] row, or a panel or walk that needs a record reference. *)

(** One delivery of a loop. *)
type step = {
  patch_id : string;
  cable_id : string;
  receiver : receiver;
}

val loop_through : t -> patch_id:string -> step list option
(** A loop that a cable of [patch_id] is on: its deliveries in order. Each
    follows the end of the work the one before started, the first follows
    the last, and the first is made by a cable of [patch_id]. [None] when no
    cable of the patch is on a loop. *)

val loop_to_string : step list -> string
(** The loop as a save error reads it. *)
