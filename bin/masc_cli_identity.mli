(** [masc identity]: the outside services a workspace declares, read from
    this host ([probe]) and attached to a Keeper by the running server
    ([attach]). *)

val cmd : int Cmdliner.Cmd.t
