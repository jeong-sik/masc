(** Fiber-local RBAC caller context and pure authorization helpers shared by
    {!Server_auth}, {!Server_auth_gate_wrappers},
    {!Server_account_dashboard_bridge}, and HTTP route handlers.

    This module intentionally sits below {!Server_auth} and {!Server_route} so
    every layer shares one source of truth for principal identity, Admin
    session checks (PATs never satisfy {!is_admin_session}), Board
    {!Masc_board_handlers.Board_access.Workspace_member} readership, and
    [#55931] / D4 Keeper ownership rules without circular module dependencies. *)

type caller_context =
  { caller : Auth_gate.authenticated
  ; state : Authz_state.t
  }

(** The caller verified by {!Auth_gate.decide} for the current request fiber,
    or [None] outside a multi-account authenticated request. *)
val current : unit -> caller_context option

(** Run [f] with [caller] and [state] bound on the current Eio fiber. *)
val with_caller
  :  caller:Auth_gate.authenticated
  -> state:Authz_state.t
  -> (unit -> 'a)
  -> 'a

(** [true] ONLY for an active [Admin] principal authenticating with a
    non-PAT binding (browser session). Admin PATs always return [false]. *)
val is_admin_session : Auth_gate.authenticated -> bool

(** [true] ONLY for an active [Admin] browser session belonging to the
    host-local [Authz_external_identity.local_operator] principal with no
    pending principal revocation. Remote OAuth Admins and PATs always return
    [false]. *)
val is_local_operator_session : state:Authz_state.t -> Auth_gate.authenticated -> bool

(** Canonical actor identifier for audit logs and downstream handlers:
    the verified [User_id] or [Service_id], never a request header hint. *)
val actor_of_principal : Authz_types.Principal.t -> string

(** Effective role passed to downstream workspace tools/MCP dispatch:
    downgrades Admin PATs to [Worker] so downstream role checks can never grant
    [CanAdmin] to a PAT. *)
val effective_tool_role : Auth_gate.authenticated -> Masc_domain.agent_role

(** Human-owned Person Keeper engine names plus, for an Admin session,
    registered Operator Keeper engine names. Never includes another person's
    Keepers. *)
val visible_keeper_names : state:Authz_state.t -> Auth_gate.authenticated -> string list

(** Privacy-preserving {!Masc_board_handlers.Board_access.reader}: always
    [Workspace_member] scoped to the caller's principal id and
    {!visible_keeper_names}, never [Operator]. *)
val board_reader_of
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> Masc_board_handlers.Board_access.reader

(** Whether [caller] may change a Keeper with its credential: a browser
    session always may, a PAT only when its scope holds [Manage_own_keeper]
    ([Effect_scope.mem]). The HTTP Keeper subpaths ask it for unsafe methods,
    and {!check_keeper_access} asks it on an Operator Keeper for every scope
    but [Private_read]. *)
val pat_allows_keeper_mutation : Auth_gate.authenticated -> bool

(** D4 / #55931 access scopes for Keeper-scoped HTTP endpoints. On an
    Operator Keeper, "Admin session" below also covers a PAT whose scope
    names [Manage_operator_keeper] ([Effect_scope.names]; [All] does not
    count) and whose owner is an Admin in the snapshot that authenticated
    the request (RFC keeper-events-reach-their-readers D7). For every scope
    but [Private_read] that PAT also needs {!pat_allows_keeper_mutation}.
    Person Keeper rules do not change. *)
type keeper_access_scope =
  | Private_read
      (** Operator Keeper -> Admin session, and every credential that holds
          [CanReadState] ({!Auth_gate.holds}) when runtime.toml says
          [operator_keepers = "everyone"] under [\[keeper_readers\]] (RFC
          keeper-events-reach-their-readers D6). Person Keeper -> Owner, and
          every credential that holds [CanReadState] while the owner put the
          Keeper in the shared pool ([Authz_keeper_event.Shared_pool]) and the
          owner is active and not held by a revocation the store gave up;
          otherwise Admin DENIED. Unregistered -> denied. *)
  | Private_mutate
      (** Operator Keeper -> Admin session only; Person Keeper -> Owner-only
          (Admin DENIED); unregistered -> denied. *)
  | Sandbox_or_stop
      (** Operator Keeper -> Admin session only; Person Keeper -> Admin session
          OR Owner; unregistered -> denied. *)
  | Operator_admin
      (** Operator Keeper -> Admin session only; Person Keeper -> denied;
          unregistered -> denied. *)

val check_keeper_access
  :  state:Authz_state.t
  -> caller:Auth_gate.authenticated
  -> scope:keeper_access_scope
  -> keeper:string
  -> bool

val can_read_keeper_private
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> keeper:string
  -> bool

val can_read_keeper_sandbox
  :  state:Authz_state.t
  -> Auth_gate.authenticated
  -> keeper:string
  -> bool

(** {!can_read_keeper_private} of the caller {!current} binds, as a function of
    the Keeper's engine name. Without a bound caller it reads no Keeper. *)
val current_private_reader : unit -> string -> bool

(** Strips single-user auth headers and spoofable actor/token query parameters
    before passing an already {!Auth_gate}-authorized request to shared
    projections. *)
val strip_single_user_auth_headers : Httpun.Request.t -> Httpun.Request.t

(** Whether the request carries [token] or [access_token] in its query string. *)
val request_carries_any_query_token : Httpun.Request.t -> bool

(** Write a {!Login_routes.answer} directly onto [reqd]. *)
val respond : Http_reqd.t -> Login_routes.answer -> unit

(** Build a [no-store] JSON refusal response. *)
val refused : Login_routes.status -> string -> Login_routes.answer

(** Map an {!Auth_gate.reason} to a 401 or 403 JSON {!Login_routes.answer}. *)
val gate_error_answer : Auth_gate.reason -> Login_routes.answer

(** Re-validate a multi-account caller binding against one fresh trusted
    authorization-zone snapshot for [permission]. Checks live active state for
    [Session], [Pat], [Service_credential], and [Player_credential], principal
    active status, live role permission (downgrading Admin PATs to [Worker]),
    PAT [Use_tool] scope, and pending revocations on both credential and
    principal. Fails closed ([false]) when no multi-account zone is published
    or the zone is uncertain. *)
val multi_account_binding_active
  :  permission:Masc_domain.permission
  -> Auth_gate.binding
  -> bool

(** Compute the expiry instant (seconds since epoch) of [binding] from [state]:
    [Some] for [Player_credential], [Session] ([issued_at_ms + lifetime_ms]),
    and bounded [Pat]; [None] for non-expiring [Pat] and [Service_credential]. *)
val multi_account_binding_expires_at
  :  state:Authz_state.t
  -> Auth_gate.binding
  -> float option
