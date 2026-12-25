(** [masc keeper-github]: the GitHub CLI login of one Keeper, on the machine its
    sandbox runs on: [login], [set-token], [status] and [logout]. *)
val cmd : int Cmdliner.Cmd.t
