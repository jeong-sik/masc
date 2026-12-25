(** The personal access tokens (PATs) of the host-local operator:
    [masc mcp-config], [masc auth pat list] and [masc auth pat revoke].

    While a server runs on the workspace these commands ask it over loopback,
    with the session that {!Masc_cli_owner_upgrade.working_local_operator_session}
    finds. With none they open the authorization zone under the BasePath lease.
    Every one of them acts as the operator, who is an Admin. *)

val mcp_config_cmd : int Cmdliner.Cmd.t
(** [masc mcp-config]. *)

val cmd : int Cmdliner.Cmd.t
(** [masc auth pat]. *)
