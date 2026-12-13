(** Keep evidence that the ordinary formation row does not carry. *)
type t

val inspect : Librarian_log.commit -> t
(** Check the direct command and its recorded effects before projection.
    Store only the ordinary premise IDs needed to prove loss of support. *)

val valid : t -> before:Set_util.StringSet.t -> after:Set_util.StringSet.t -> bool
(** A lost fact needs a derivation before the change and none afterwards.
    The missing IDs must be exactly the ones absent from the new stock. *)

type entry

val entry : Librarian_log.line -> entry

val project
  :  current:Keeper_memory_os_types.fact list
  -> entry list
  -> Librarian_formation_row.t list option
(** Validate live entries, newest first, before returning ordinary rows
    in commit order. [None] withholds evidence for a contradictory write.
    Adoption separates inventories. Earlier rows can locate the cut, but
    they cannot justify counts in the new inventory. A known empty
    opening permits an independent forward check of that older segment.
    No personal IDs from support checks are published with the rows. *)
