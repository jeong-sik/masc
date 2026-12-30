(** Unified {!Auth_gate.decide} HTTP route wrappers for {!Server_route}.

    Every wrapped route judges the request once against a trusted snapshot of
    the published {!Authz_zone.t} via {!Auth_gate.decide}, enforces readiness
    after authentication, strips single-user credential headers, and binds the
    verified principal on the request fiber via {!Server_auth_context}. If no
    multi-account authorization zone is published, every wrapper fails closed
    with HTTP 503. *)

(** Classify an HTTP request method for multi-account CSRF enforcement:
    [GET] and [HEAD] are {!Authz_browser_request.Safe}; every other method is
    {!Authz_browser_request.Unsafe}. *)
val method_of : Httpun.Request.t -> Authz_browser_request.method_

(** Classify the request's [Origin] header for multi-account browser session
    enforcement. Only {!Server_auth.Same_origin} maps to
    {!Authz_browser_request.Same_origin}; a dev origin that single-user mode
    allows, a rejected origin, multiple [Origin] fields, and a malformed
    [Origin] field all map to {!Authz_browser_request.Other_origin}
    (design 5.3). *)
val origin_of
  :  request_authority:Server_request_authority.authority
  -> Httpun.Request.t
  -> Authz_browser_request.origin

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

val authorize_on_zone_admitted
  :  ?forbid_query_token:bool
  -> zone:Authz_zone.t
  -> now_ms:int
  -> Route_access.t
  -> Httpun.Request.t
  -> Http_reqd.t
  -> (Auth_gate.allowed -> Authz_state.t -> Server_keeper_event_readers.admission -> unit)
  -> unit
(** As {!authorize_on_zone}, and hands [f] the request it judged with the
    route access, from which a stream builds its reader function
    ({!Server_keeper_event_readers.may_read}). Both bind that admission to
    the fiber that runs [f] ({!Server_keeper_event_readers.current}), and a
    stream [f] opens ends once {!Server_keeper_event_readers.still_admitted}
    is false for it. *)

(** Respond with 503 [{"error": sentence, "code": "server_booting", "step": step}]
    and [Retry-After: 1]. [step] is the current {!Startup_progress.step} word. *)
val respond_engine_starting : Http_reqd.t -> unit

(** Respond with 403 [{"error": message}] and [cache-control: no-store]. *)
val respond_forbidden : Http_reqd.t -> string -> unit

(** Guard a route that requires a human member (refuses [Service], [Player],
    and unbound caller contexts with 403). *)
val with_human_member
  :  Http_reqd.t
  -> on_member:(Auth_gate.authenticated -> Authz_state.t -> unit)
  -> unit

(** Whether the caller of the current request may change this Keeper
    ({!Keeper_access.judge} for [Private_mutate]): what a read tells its caller
    about the buttons that would answer 403. *)
val caller_mutates_keeper : string -> bool

(** Guard a Keeper-scoped handler using {!Keeper_access.judge}.
    Runs [allowed ()] when authorized, and answers 403 otherwise. The admission
    bound for the handler then holds this judgement too, so a stream the handler
    opens also ends when the caller loses [keeper]. *)
val with_keeper_access
  :  Http_reqd.t
  -> scope:Server_auth_context.keeper_access_scope
  -> keeper:string
  -> (unit -> unit)
  -> unit

(** Verify the original request's current credentials and Keeper ownership.
    A handler finishing a slow external operation may check access again before
    committing its result, without charging the same request twice. *)
type keeper_access_refusal

val decide_keeper_subpath
  :  scope:Server_auth_context.keeper_access_scope
  -> keeper:string
  -> Httpun.Request.t
  -> (Auth_gate.authenticated * Authz_state.t, keeper_access_refusal) result
(** Decide against the current authorization zone without writing an HTTP
    response or charging another rate-limit unit. *)

val respond_keeper_access_refusal : Http_reqd.t -> keeper_access_refusal -> unit

val respond_request_authority_missing : Http_reqd.t -> unit
(** 500: a handler behind a zone gate found no admitted request bound to its
    fiber. Only a wiring fault reaches it, so the client is not told to retry. *)

val authorize_keeper_subpath
  :  scope:Server_auth_context.keeper_access_scope
  -> keeper:string
  -> Httpun.Request.t
  -> Http_reqd.t
  -> (Auth_gate.authenticated -> Authz_state.t -> unit)
  -> unit
(** Runs the handler with the caller {!decide_keeper_subpath} admits, or writes
    the refusal. It binds the admission, which holds the judgement on [keeper],
    as {!authorize_on_zone_admitted} and {!with_keeper_access} do. *)

(** Multi-account Keeper subpath wrapper: authenticates via {!Auth_gate.decide}
    with {!Route_access.Read_auth} (or [CanAdmin] for [Operator_admin]), checks
    {!Keeper_access.checked} for [keeper], enforces PAT
    [Manage_own_keeper] on unsafe methods, checks that server state is
    initialized and enforces rate limit, binds {!Server_auth_context}, and runs
    the handler with the canonical verified actor id. Fails closed with 503 if
    no zone is published. *)
val with_keeper_subpath_auth
  :  scope:Server_auth_context.keeper_access_scope
  -> keeper:string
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
    the Keeper name is parsed. Fails closed with 503 if no zone is published. *)
val with_keeper_body_mutation_auth
  :  (Mcp_server.server_state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

(** Route-wrapper implementations supplied to {!Server_route.Wrappers}. *)

val with_ready_read_signed_in
  :  (Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

val with_ready_read_anyone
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

val with_tool_actor_auth
  :  tool_name:string
  -> (Mcp_server.server_state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit

(** The check of {!with_tool_actor_auth}. The handler gets the principal the
    gate resolved, so a route can tell a person from a service, and the PAT
    the request came with, so a route that admits a person's Keeper turn
    keeps the token's scope. *)
val with_tool_principal_auth
  :  tool_name:string
  -> (Mcp_server.server_state
      -> Authz_types.Principal.t
      -> Authz_types.Pat_binding.t
      -> Httpun.Request.t
      -> Http_reqd.t
      -> unit)
  -> Httpun.Request.t
  -> Http_reqd.t
  -> unit
