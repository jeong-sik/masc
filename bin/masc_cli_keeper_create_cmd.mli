(** [masc keeper-create]: sends one declaration to the running server, from
    flags or from an editor, and prints what came of it. What a declaration is
    and how its answer reads is {!Masc_cli_keeper_create}; this module has the
    options, the editor, the sign-in and the request.

    It is the one path that creates a Keeper without an MCP client, and it
    refuses to send a declaration that leaves [network_mode] unsaid: the
    server's default gives the guest no network. *)
val cmd : int Cmdliner.Cmd.t
