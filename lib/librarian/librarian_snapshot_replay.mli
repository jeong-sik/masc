(** Check the bytes of a pending rewrite, without publishing it.
    Call only after [Librarian_recovery_laws.recover] accepted the exact
    previous image as [Replay]. The image must include personal facts. *)
module Current := Keeper_memory_os_current_types

val verified
  :  previous:Current.t
  -> Librarian_log.commit
  -> (Current.t * string) option
(** [None] for an unchanged or invalid rewrite, a different revision,
    or a digest that does not match the produced bytes. *)
