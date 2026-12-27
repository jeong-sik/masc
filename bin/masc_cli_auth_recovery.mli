(** [masc auth status], [masc auth recover] and [masc auth forget] (RFC
    the-owner-starts-a-workspace-again-when-its-two-files-disagree), over
    {!Authz_recovery_files}. They say why a workspace does not start, and put a
    new external store in place when the owner of the host asks for it. None has
    a route: what they decide belongs to the owner of the host. *)

val status_cmd : int Cmdliner.Cmd.t
val recover_cmd : int Cmdliner.Cmd.t
val forget_cmd : int Cmdliner.Cmd.t
