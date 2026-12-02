(** Unified {!Auth_gate.decide} HTTP route wrappers for {!Server_route}.

    When the process has published {!Runtime_account_access.Multi_account}
    access, every wrapped route judges the request once against a trusted
    snapshot of {!Authz_zone.t} via {!Auth_gate.decide}, enforces readiness
    after authentication, strips single-user credential headers, and binds the
    verified principal on the request fiber via {!Server_auth_context}.

    While single-user compatibility remains during test migration, unpublished
    or [Single_user] processes delegate to the legacy {!Server_auth} wrappers. *)

val gate_request
  :  ?forbid_query_token:bool
  -> request_authority:Server_request_authority.authority
  -> Httpun.Request.t
  -> Auth_gate.request

(** Judge a request directly against the published multi-account
    {!Authz_zone.t} using {!Auth_gate.decide}. Answers 500 if no authority is
    bound, 503 if the zone is uncertain, or 401/403 if {!Auth_gate.decide}
    refuses. *)
val authorize_on_zone
  :  ?forbid_query_token:bool
  -> zone:Authz_zone.t
  -> now_ms:int
  -> Route_access.t
  -> Httpun.Request.t
  -> Http_reqd.t
  -> (Auth_gate.allowed -> Authz_state.t -> unit)
  -> unit

(** Respond with 503 [{"error":"engine_starting"}] and [Retry-After: 1]. *)
val respond_engine_starting : Http_reqd.t -> unit

(** Respond with 403 [{"error": message}] and [cache-control: no-store]. *)
val respond_forbidden : Http_reqd.t -> string -> unit

(** Guard a route that requires a human member (refuses [Service] and [Player]
    principals with 403 in multi-account mode). Runs [legacy ()] when no
    multi-account caller context is bound. *)
val with_human_member
  :  Http_reqd.t
  -> on_member:(Auth_gate.authenticated -> Authz_state.t -> unit)
  -> legacy:(unit -> unit)
  -> unit

(** Guard a Keeper-scoped handler in multi-account mode using
    {!Server_auth_context.check_keeper_access}. Runs [allowed ()] when
    authorized (or when running outside multi-account mode), and answers 403
    otherwise. *)
val with_keeper_access
  :  Http_reqd.t
  -> scope:Server_auth_context.keeper_access_scope
  -> keeper:string
  -> (unit -> unit)
  -> unit

(** Multi-account Keeper subpath wrapper: authenticates via {!Auth_gate.decide}
    with {!Route_access.Read_auth} (enforcing CSRF on unsafe methods and
    refusing [Player] with 403), checks
    {!Server_auth_context.check_keeper_access} for [keeper] (and when
    [require_admin_session] is [true] requires an active Admin session), checks
    engine readiness and rate limit, binds {!Server_auth_context}, and runs the
    handler with the canonical verified actor id. Outside multi-account mode,
    delegates to [legacy]. *)
val with_keeper_subpath_auth
  :  scope:Server_auth_context.keeper_access_scope
  -> keeper:string
  -> legacy:((Mcp_server.server_state -> string -> Httpun.Request.t -> Http_reqd.t -> unit) -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> (Mcp_server.server_state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

(** Multi-account wrapper for Keeper POST routes whose target Keeper name lives
    in the JSON request body (e.g. [tool-approval], [ask-answer],
    [tool-approval-mode], [turn/interrupt]): authenticates via
    {!Auth_gate.decide} with {!Route_access.Read_auth} (enforcing CSRF on
    sessions, refusing [Player], and requiring [Manage_own_keeper] on PATs)
    before reading the body; the handler then checks {!with_keeper_access} once
    the Keeper name is parsed. Outside multi-account mode, delegates to
    {!Server_auth.with_tool_actor_auth}. *)
val with_keeper_body_mutation_auth
  :  legacy_tool_name:string
  -> (Mcp_server.server_state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

(** Route-wrapper implementations supplied to {!Server_route.Wrappers}. *)

val with_public_read
  :  (Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_public_read_open_when_strict
  :  (Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_read_auth
  :  (Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_permission_auth
  :  permission:Masc_domain.permission
  -> (Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_token_permission_auth
  :  permission:Masc_domain.permission
  -> (Mcp_server.server_state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_private_token_permission_auth
  :  permission:Masc_domain.permission
  -> (Mcp_server.server_state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_tool_auth
  :  tool_name:string
  -> (Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_tool_observation_auth
  :  tool_name:string
  -> (Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_tool_actor_auth
  :  tool_name:string
  -> (Mcp_server.server_state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit
