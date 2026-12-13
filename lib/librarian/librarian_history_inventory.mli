(** Ordinary Keeper facts and their support during history reconstruction.
    The state contains IDs, derivations, comparison digests and observation
    bounds. It retains no claim text or personal facts. *)

type t
type edit

val empty : t
val snapshot : Keeper_memory_os_types.fact list -> t
(** Start from a decoded, supported snapshot with unique IDs. *)

val count : t -> int
val same_ids : t -> t -> bool
val edit : at:float -> revision:int -> Librarian_effects.t -> edit
val movement : edit -> string Memory_balance_laws.Stock.movement

val advance : t -> edit -> t option
val undo : ?observed_at:float -> t -> edit -> t option
(** Check each side of the edit, including the complete loss report
    and the dependents of facts whose support may have changed.
    A matching snapshot can supply an independent [observed_at] time
    to undo a reobservation even when its journal date is unusable. *)

val possible : starts_empty:bool -> edit list -> bool
(** Check a segment in chronological order when a later adoption hides
    its final snapshot. A candidate opening is private to this check. *)
