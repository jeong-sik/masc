(** Which image, if any, a committed command writes. *)
val changes_facts : Librarian_effects.t -> bool

val source
  :  Librarian_log.cause
  -> Librarian_effects.t
  -> Keeper_memory_os_current_types.source option
(** The precise source stored by the writer, including the original trace.
    A position-only step or an adoption does not write an image. *)
