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

(** [login ~base_path ~port ~as_json] ensures a Multi-Account local-operator
    credential is ready for [base_path] and prints clean text or JSON without
    leaking any secret bytes. Returns process exit code [0] on success, [1] on
    refusal. *)
val login : base_path:string -> port:int -> as_json:bool -> int

(** [mcp_config ~base_path ~host ~port ~client_env ~expiring ~expiry_hours ~client]
    issues a Multi-Account scoped PAT for the local operator, saves it to
    [<base_path>/.masc/auth/local-operator.pat], and prints the requested client
    configuration block ([env], [codex], or [claude-desktop]). Returns [0] on
    success, [2] for an unknown [client], and [1] on refusal. *)
val mcp_config
  :  base_path:string
  -> host:string
  -> port:int
  -> client_env:string
  -> expiring:bool
  -> expiry_hours:int option
  -> client:string
  -> int
