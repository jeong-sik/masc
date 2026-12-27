(** [masc auth]: writes the first records of a multi-account installation,
    prints the one link that lets the first Admin in, and serves the localhost
    preview: [bootstrap], [invite], [preview], [service-credential],
    [preflight-operator-keepers] and [register-operator-keepers]. [status],
    [recover] and [forget] are in {!Masc_cli_auth_recovery}, [rotate-local-key]
    is {!Masc_cli_local_key.cmd}, and [pat] is {!Masc_cli_pat.cmd}. *)

val cmd : int Cmdliner.Cmd.t
