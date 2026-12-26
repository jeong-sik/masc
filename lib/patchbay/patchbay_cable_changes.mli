(** The change in a patch's connections. Renaming or moving a cable in the
    document does not change where, when, or under what conditions it delivers.
    A changed route contributes its previous and proposed versions. *)
type t = {
  removed : Patchbay_signal.cable list;
  added : Patchbay_signal.cable list;
}

val between :
  before:Patchbay_signal.cable list -> after:Patchbay_signal.cable list -> t
(** One-to-one matching. Removed and added cables keep their respective
    document order. Reviewers and judges belong to a route even though the
    printed jack address omits them. *)

val is_empty : t -> bool
