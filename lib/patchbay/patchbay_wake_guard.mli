(** What a cable compares before it wakes its target, and what it remembers
    afterwards ([RFC-a-patch-cable-connects-named-jacks-across-modules] §6.2).

    {!Patchbay_wake_laws.decide} makes every decision. This module computes
    the value a cable compares, reads the hold and the pending wake the
    decision needs, and stores what the decision says through
    {!Patchbay_wake_laws.hold_update_of} and
    {!Patchbay_wake_laws.pending_after}. It decides nothing itself. *)

(** One Sample & Hold entry: a cable, the subject it carried and the sender,
    the envelope's [actor] (the Keeper whose act made it; [None] when no
    Keeper did). A pending wake has the same key, so a cable carrying several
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

(** Who a delivered wake waits on. *)
type awaiting =
  | Awaiting_turn of {
      keeper : string;
      others : string list;
    }
      (** The first turn to start among [keeper] and [others] clears it. A
          cable that woke several Keepers (broadcast, quorum) waits on none
          of them longer than that: the Keeper whose turn started first
          already reads what arrives after. *)
  | Awaiting_inbox of {
      group_id : Patchbay_first_class.slug;
      item_id : string;
    }
      (** The wake waits in the group inbox. When a member drains the item it
          waits on that member's turn. *)

type t

val empty : t

(** {1 Compared values} *)

val origin :
  Patchbay_progress.t ->
  group_members:(Patchbay_first_class.slug -> string list) ->
  Patchbay_signal.trigger_envelope ->
  string
(** The origin digest of an envelope as it enters routing:
    - an envelope with refs: its {!Patchbay_signal.envelope_revision_digest};
    - a group's [all_idle]: that group's progress;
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

val judge :
  t ->
  key ->
  wake:Patchbay_first_class.wake_mode ->
  target:Patchbay_wake_laws.target_kind ->
  value:string ->
  Patchbay_wake_laws.decision
(** {!Patchbay_wake_laws.decide} on the cable's wake mode, the target kind,
    whether the cable has a pending wake, and how [value] stands against the
    value held for [key]. *)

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
  wake:Patchbay_first_class.wake_mode ->
  value:string ->
  delivered ->
  t
(** Store what {!Patchbay_wake_laws.Deliver} says about the hold of [key] and
    its pending wake, both in the one returned value. The target kind is the
    one [delivered] names, and a pending wake the laws turn on waits on what
    [Woke] names. *)

val settle_withheld :
  t ->
  key ->
  wake:Patchbay_first_class.wake_mode ->
  target:Patchbay_wake_laws.target_kind ->
  value:string ->
  withheld ->
  t
(** Store what a decision other than [Deliver] says about [key]. *)

val release_keeper : t -> keeper_name:string -> t
(** Clear every pending wake that waits on a turn of [keeper_name]. *)

val inbox_drained : t -> key -> item_id:string -> keeper_name:string -> t
(** The group inbox item [item_id] went to [keeper_name]: the pending wake of
    [key], if it waited on that item, now waits on that Keeper's turn. *)

val inbox_discarded : t -> group_id:Patchbay_first_class.slug -> t
(** The inbox of [group_id] was thrown away: every pending wake that waited
    on one of its items clears. *)

val release_all : t -> t
(** Clear every pending wake and keep every hold. *)

val inbox_waits : t -> (key * Patchbay_first_class.slug * string) list
(** Every pending wake that waits in a group inbox: its key, the group and
    the item id. *)

val held_value : t -> key -> string option
(** The value last delivered on [key]. *)

(** {1 State file fields} *)

val to_fields : t -> (string * Yojson.Safe.t) list
(** [sample_hold_digests] and [pending_wakes]. *)

val field_names : string list

val of_fields : (string * Yojson.Safe.t) list -> (t, string) result
(** Reads the {!field_names} fields of the state object. Refuses unknown row
    fields, duplicate keys, a pending wake that waits on nobody and a pending
    wake with no held value. *)
