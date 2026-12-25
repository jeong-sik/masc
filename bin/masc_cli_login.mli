(** Multi-Account RBAC local-operator sign-in ([masc login]) and MCP client
    configuration ([masc mcp-config]).

    Both commands authenticate through the Multi-Account authorization zone:
    - [masc login] verifies or exchanges the host-local operator session
      ([<base_path>/.masc/auth/local-operator.session]) against a confirmed
      loopback listener, or auto-bootstraps / checks the workspace offline
      under the BasePath lease. No legacy bearer tokens or query-string
      credentials are ever minted or emitted.
    - [masc mcp-config] issues a least-privilege non-admin scoped PAT
      ({!Authz_local_operator.mcp_pat_scope}) via loopback
      [POST /api/v1/auth/pats] while the server runs or via {!Authz_pat.issue}
      under the BasePath lease while stopped, persists it at mode [0600] in
      [<base_path>/.masc/auth/local-operator.pat], and renders a ready client
      configuration block. *)

val login_cmd : int Cmdliner.Cmd.t
val mcp_config_cmd : int Cmdliner.Cmd.t
