(** [masc runtime-verify RUNTIME_ID]: asks one configured runtime for an answer
    and a harmless tool call, in a private folder of its own, and prints the
    report as JSON ({!Runtime_verification}). *)
val cmd : int Cmdliner.Cmd.t
