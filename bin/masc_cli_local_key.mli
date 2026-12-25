(** [masc auth rotate-local-key]: replaces the key that signs the host-local
    operator in, or writes one when its file is gone. *)

val cmd : int Cmdliner.Cmd.t
