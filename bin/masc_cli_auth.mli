(** [masc auth]: writes the first records of a multi-account installation,
    prints the one link that lets the first Admin in, and serves the localhost
    preview: [bootstrap], [invite], [preview], [service-credential],
    [preflight-operator-keepers] and [register-operator-keepers]. [pat] is
    {!Masc_cli_pat.cmd}. *)

val cmd : int Cmdliner.Cmd.t
