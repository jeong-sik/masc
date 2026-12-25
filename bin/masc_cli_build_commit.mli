(** [masc build-commit]: the Git commit this binary was built from
    ({!Masc.Build_identity.embedded_commit}). *)
val cmd : int Cmdliner.Cmd.t
