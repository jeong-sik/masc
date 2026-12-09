(** What a cable compares before it wakes its target, and what it remembers
    afterwards ([RFC-a-patch-cable-connects-named-jacks-across-modules] §6.2).

    {!Patchbay_wake_laws.decide} makes every decision. This module computes
    the value a cable compares, reads the hold and the pending wake the
    decision needs, and stores what the decision says through
    {!Patchbay_wake_laws.hold_update_of} and
    {!Patchbay_wake_laws.pending_after}. It decides nothing itself. *)

(** One Sample & Hold entry: a cable and the subject it carried. *)
type key = {
  patch_id : string;
  cable_id : string;
  subject_key : string;
}

(** Who a delivered wake waits on. The pending wake of a cable clears when it
    turns into a turn. *)
type awaiting =
  | Awaiting_turn of {
      keeper : string;
      others : string list;
    }
      (** A turn of [keeper] or of one of [others] clears it. *)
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

val settle :
  t ->
  key ->
  wake:Patchbay_first_class.wake_mode ->
  target:Patchbay_wake_laws.target_kind ->
  value:string ->
  Patchbay_wake_laws.decision ->
  delivered:awaiting option ->
  t
(** Store what [decision] says about the hold of [key] and the cable's
    pending wake. [delivered] names who a delivered wake waits on; a pending
    wake turned on with nothing to wait on is not kept. *)

val discharge_turn : t -> keeper_name:string -> t
(** A turn of [keeper_name] started: every pending wake waiting on that
    Keeper clears. *)

val inbox_drained :
  t ->
  patch_id:string ->
  cable_id:string ->
  item_id:string ->
  keeper_name:string ->
  t
(** The group inbox item [item_id] went to [keeper_name]: the cable's pending
    wake, if it waited on that item, now waits on that Keeper's turn. *)

val held_value : t -> key -> string option
(** The value last delivered on [key]. *)

(** {1 State file fields} *)

val to_fields : t -> (string * Yojson.Safe.t) list
(** [sample_hold_digests] and [pending_wakes]. *)

val field_names : string list

val of_fields : (string * Yojson.Safe.t) list -> (t, string) result
(** Reads the {!field_names} fields of the state object. Refuses unknown row
    fields, duplicate keys and a pending wake that waits on nobody. *)
