(** What a cable compares before it wakes its target, and what it remembers
    afterwards ([RFC-a-patch-cable-connects-named-jacks-across-modules] §6.2).

    {!Patchbay_wake_laws.decide} makes every decision. This module computes
    the value a cable compares, reads the hold and whether the last wake still
    waits, and stores what the decision says through
    {!Patchbay_wake_laws.hold_update_of} and
    {!Patchbay_wake_laws.pending_after}. It decides nothing itself.

    A wake still waits while no turn has taken it and one still may. That is
    not stored: the state keeps where each wake went, and {!pending} asks the
    caller each time. *)

(** One Sample & Hold entry: a cable, the subject it carried and the sender,
    the envelope's [actor] (the Keeper whose act made it; [None] when no
    Keeper did). A sent wake has the same key, so a cable carrying several
    subjects (Tasks into [dispatch_one]) or envelopes from several senders
    still wakes for each of them. Without progress a cable therefore
    delivers once per sender and then stops (cable RFC §6.2-1, user decision
    2026-12-09). *)
type key = {
  patch_id : string;
  cable_id : string;
  subject_key : string;
  actor : string option;
}

val key_of :
  patch_id:string -> cable_id:string -> Patchbay_signal.trigger_envelope -> key
(** The entry an envelope on [cable_id] of [patch_id] is compared in. *)

val equal_key : key -> key -> bool

val describe_key : key -> string
(** [(patch, cable, subject, actor)] for error messages. *)

(** One wake to one Keeper, as the engine names it. *)
type wake = {
  keeper : string;
  wake_id : string;
      (** The envelope's event id for a wake a cable sent, or the id of the
          group inbox item for a wake handed from that inbox
          ({!Patchbay_engine.inbox_item_id}). A Keeper holds an envelope
          through at most one of these at a time. *)
}

(** Where a delivered wake went. *)
type awaiting =
  | Awaiting_turn of {
      first : wake;
      others : wake list;
    }
      (** The wake went to [first] and [others], one each per Keeper. The
          first of them whose turn takes it ends the wait. A cable that woke
          several Keepers (broadcast, quorum) waits on none of them longer
          than that: the Keeper whose turn took it first already reads what
          arrives after. A cable whose Keeper already held the envelope waits
          on the wake that Keeper holds it through. *)
  | Awaiting_inbox of {
      group_id : Patchbay_first_class.slug;
      event_id : string;  (** The envelope the item holds. *)
    }
      (** The wake waits in the group inbox while the group's item for the
          envelope is there. A group holds one item per envelope, so the two
          name it. When a member drains the item the wake waits on that
          member's turn. *)

(** What became of a wake to one Keeper, as the caller reads it. *)
type wake_fate =
  | Wake_waits
      (** No turn of the Keeper has taken it, and one still may: it is being
          scheduled, it is due later, or it sits in the Keeper's queue. *)
  | Wake_taken  (** A turn of the Keeper took it. *)
  | Wake_never_sent
      (** No wake has the id, and none is on its way to being written. *)
  | Wake_ended_without_turn
      (** It was written, then failed, was cancelled or expired before a turn
          took it. Like a wake never sent, it gives the Keeper nothing: the
          Keeper does not hold its envelope through it. *)

type wake_fates = keeper_name:string -> wake_id:string -> wake_fate
(** What the engine reads about its wakes: the fate of the wake [wake_id] to
    the Keeper. The engine knows neither Keepers nor schedules; the runtime
    reads them. *)

val wake_holds : wake_fate -> bool
(** [true] for {!Wake_waits} and {!Wake_taken}: through such a wake the
    Keeper holds its envelope. *)

type t

val empty : t

val forget_keys : t -> drop:(key -> bool) -> t
(** Drop the compared value and the sent wake of every key [drop] names. *)

val forget_cables : t -> keep:(patch_id:string -> cable_id:string -> bool) -> t
(** Drop the compared values and sent wakes of every cable [keep] refuses. *)

(** {1 Compared values} *)

val origin :
  Patchbay_progress.t ->
  group_members:(Patchbay_first_class.slug -> string list) ->
  Patchbay_signal.trigger_envelope ->
  string
(** The origin digest of an envelope as it enters routing:
    - a group's [all_idle]: that group's progress, whatever refs it carries;
    - any other envelope with refs: its
      {!Patchbay_signal.envelope_revision_digest};
    - any other envelope without refs (tool [called]·[succeeded]·[failed],
      Keeper [turn_closed]): the progress of its actor, never its event id. An
      envelope without an actor, or whose actor never counted progress, has
      the empty progress.

    Progress is read when the envelope is routed. A Gate and a Switch pass the
    origin of what they received on unchanged. *)

val join_origin : (string * string) list -> string
(** The origin of a Join release: each slot's arrival origin, in slot name
    order. *)

val turn_bearing_value : origin:string -> target_progress:string -> string
(** What a cable into a Keeper or a Group compares:
    [sha256 (origin, target progress)]. *)

val turnless_value : Patchbay_signal.trigger_envelope -> string
(** What a cable into an Add-on or a Fusion compares: the envelope's
    {!Patchbay_signal.envelope_revision_digest}. *)

(** {1 Deciding and remembering} *)

val wake_mode : Patchbay_first_class.wake_mode -> Patchbay_wake_laws.wake_mode

val pending :
  t ->
  key ->
  wake_fates ->
  item_queued:(group_id:Patchbay_first_class.slug -> event_id:string -> bool) ->
  bool
(** Whether the last wake [key] delivered still waits:
    - into turns, no Keeper it went to has taken it, and at least one of them
      still may ({!Wake_waits});
    - into a group inbox, the item is still queued ([item_queued]).

    [false] when [key] has sent nothing. *)

val judge :
  t ->
  key ->
  pending:bool ->
  wake:Patchbay_first_class.wake_mode ->
  target:Patchbay_wake_laws.target_kind ->
  value:string ->
  Patchbay_wake_laws.decision
(** {!Patchbay_wake_laws.decide} on the cable's wake mode, the target kind,
    [pending] as {!pending} read it, and how [value] stands against the value
    held for [key]. *)

(** Where an envelope the laws let through went. *)
type delivered =
  | Woke of awaiting
      (** A Keeper or a Group: [awaiting] names whose turn takes the wake. *)
  | Reached_turnless
      (** An Add-on or a Fusion: no turn takes it, so nothing waits. *)

(** What the laws decided instead of delivering. *)
type withheld =
  | Coalesced  (** {!Patchbay_wake_laws.Coalesce} *)
  | Blocked_with_notice  (** {!Patchbay_wake_laws.Block_announce} *)
  | Blocked_quietly  (** {!Patchbay_wake_laws.Block_quiet} *)

val settle_delivered :
  t ->
  key ->
  pending:bool ->
  wake:Patchbay_first_class.wake_mode ->
  value:string ->
  delivered ->
  t
(** Store what {!Patchbay_wake_laws.Deliver} says about the hold of [key] and
    its sent wake, both in the one returned value. [pending] is the value the
    decision was made on. The target kind is the one [delivered] names, and a
    wake the laws turn on is written as what [Woke] names. A wake that no
    longer waits is dropped from the state. *)

val settle_withheld :
  t ->
  key ->
  pending:bool ->
  wake:Patchbay_first_class.wake_mode ->
  target:Patchbay_wake_laws.target_kind ->
  value:string ->
  withheld ->
  t
(** Store what a decision other than [Deliver] says about [key]. *)

val inbox_drained :
  t ->
  key ->
  group_id:Patchbay_first_class.slug ->
  event_id:string ->
  woke:wake ->
  t
(** [group_id]'s item for the envelope [event_id] left the inbox for the
    Keeper of [woke]: handed to it as [woke], or taken in by the wake [woke]
    through which it already held the envelope. The wake of [key], if it
    waited on that item, now waits on [woke]. *)

val inbox_dropped :
  t -> group_id:Patchbay_first_class.slug -> event_id:string -> t
(** [group_id]'s item for the envelope [event_id] left the inbox with no one
    to take it. Every key whose sent wake waited on that item forgets its
    wake and its value: the value reached no one, so the next one is a first
    delivery, not a repeat. *)

val sent_with_envelope :
  t -> key -> event_id:string -> carries:(string -> bool) -> bool
(** [key]'s sent wake came from the envelope [event_id]: it waits on that
    envelope's inbox item, or one of its wakes has an id [carries] says is a
    wake of that envelope. *)

val inbox_waits : t -> (key * Patchbay_first_class.slug * string) list
(** Every sent wake that waits in a group inbox: its key, the group and the
    envelope's event id. *)

val held_value : t -> key -> string option
(** The value last delivered on [key]. *)

(** {1 State file fields} *)

val to_fields : t -> (string * Yojson.Safe.t) list
(** [sample_hold_digests] and [sent_wakes]. *)

val field_names : string list

val of_fields : (string * Yojson.Safe.t) list -> (t, string) result
(** Reads the {!field_names} fields of the state object. Refuses unknown row
    fields, duplicate keys, a wake sent to nobody or twice to one Keeper, and
    a sent wake with no held value. *)
