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

val attach : Librarian_formation_row.commit -> edit -> edit option
(** Supply the touches that a compacted detail omits, after comparing
    dates, ordered additions and withdrawn IDs with the formation row. *)

val advance : t -> edit -> t option
val undo : ?image:Keeper_memory_os_current_types.t -> t -> edit -> t option
(** Check each side of the edit, including the complete loss report
    and the dependents of facts whose support may have changed.
    A matching [image] witnesses the precise preceding version of
    every changed ordinary fact, even when a journal date is unusable. *)

val possible : starts_empty:bool -> edit list -> bool
(** Check a segment in chronological order when a later adoption hides
    its final snapshot. A candidate opening is private to this check. *)
