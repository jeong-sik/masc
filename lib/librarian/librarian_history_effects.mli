(** Keep evidence that the ordinary formation row does not carry. *)
type t

val inspect : Librarian_log.commit -> t
(** Check the direct command and its recorded effects before projection. *)

val movement : t -> string Memory_balance_laws.Stock.movement

val advance : Librarian_history_inventory.t -> t -> Librarian_history_inventory.t option
val undo : ?image:Keeper_memory_os_current_types.t -> Librarian_history_inventory.t -> t -> Librarian_history_inventory.t option
(** Keep the immutable fact fields consistent across touches and check
    every affected derivation, including retained dependents. *)

type entry

val entry : Librarian_log.line -> entry

val project
  :  current:Keeper_memory_os_current_types.t
  -> entry list
  -> Librarian_formation_row.t list option
(** Validate live entries, newest first, before returning ordinary rows
    in commit order. [None] withholds evidence for a contradictory write.
    Adoption separates inventories. Earlier rows can locate the cut, but
    they cannot justify counts in the new inventory. A known empty
    opening permits an independent forward check of that older segment.
    For an unknown older opening, check whether an inventory could
    satisfy the observed edits, derivations and missing IDs together.
    No personal IDs from support checks are published with the rows. *)
