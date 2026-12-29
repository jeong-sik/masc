(** The change in a patch's connections. Renaming or moving a cable in the
    document does not change where, when, or under what conditions it delivers.
    A changed route contributes its previous and proposed versions. *)
type t = {
  removed : Patchbay_signal.cable list;
  added : Patchbay_signal.cable list;
}

val empty : t

val between :
  before:Patchbay_signal.cable list -> after:Patchbay_signal.cable list -> t
(** Match unchanged (id, route) pairs first, then remaining routes
    one-to-one across renames. This identifies the removed copy when two
    identical routes have distinct ids. An id alone never matches a route.
    The order of conditions within each [all] is ignored, including under a
    negation. Returned cables preserve the document's order and conditions.
    Reviewers and judges belong to a route even though the printed jack
    address omits them. *)

val is_empty : t -> bool

val canonical_filter : Patchbay_signal.cable_filter -> Patchbay_signal.cable_filter
(** Compare the same sets for route changes and Slack registration.
    The storage generation is distinct from the selection it identifies. *)

val same_route : Patchbay_signal.cable -> Patchbay_signal.cable -> bool
(** Equality of the key used by [between], independent of provisional ids. *)
