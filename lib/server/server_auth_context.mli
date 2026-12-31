(** Fiber-local RBAC caller context and pure authorization helpers shared by
    {!Server_auth}, {!Server_auth_gate_wrappers},
    {!Server_account_dashboard_bridge}, and HTTP route handlers.

    This module intentionally sits below {!Server_auth} and {!Server_route} so
    every layer shares one source of truth for principal identity without
    circular module dependencies. The Keeper rules, the Admin-session check
    they use (PATs never satisfy {!is_admin_session}) and who reads the Board
    for a request live in {!Keeper_access}; this module asks them with the
    caller an HTTP gate authenticated. *)

type caller_context =
  { caller : Auth_gate.authenticated
  ; state : Authz_state.t
  }

(** The caller verified by {!Auth_gate.decide} for the current request fiber,
    or [None] outside a multi-account authenticated request. *)
val current : unit -> caller_context option

(** Canonical opaque cache isolation key covering caller identity, credential
    binding, role, PAT scope, permission-set narrowing, and optional
    authorization-zone ledger head so ETag / 304 validators never collide across
    callers or stale permission revisions. *)
val caller_cache_scope_key
  :  caller:Auth_gate.authenticated
  -> ?authz_head:Authz_record.head
  -> unit
  -> string

(** Run [f] with [caller], [state], and the derived
    {!Http_server_eio.Response.with_caller_cache_scope} bound on the current
    Eio fiber and its body-read callbacks. *)
val with_caller
  :  caller:Auth_gate.authenticated
  -> state:Authz_state.t
  -> ?authz_head:Authz_record.head
  -> (unit -> 'a)
  -> 'a

(** Who asks on the current request's fiber, as {!Keeper_access} judges it: the
    caller the gate admitted, and {!Keeper_access.Unresolved_turn} where the
    gate admitted none. *)
val keeper_caller : unit -> Keeper_access.caller

(** [true] ONLY for an active [Admin] principal authenticating with a
    non-PAT binding (browser session). Admin PATs always return [false]. *)
val is_admin_session : Auth_gate.authenticated -> bool

(** [true] ONLY for an active [Admin] browser session belonging to the
    host-local [Authz_external_identity.local_operator] principal with no
    pending principal revocation. Remote OAuth Admins and PATs always return
    [false]. *)
val is_local_operator_session : state:Authz_state.t -> Auth_gate.authenticated -> bool

(** Canonical actor identifier for audit logs and downstream handlers:
    the verified [User_id] or [Service_id], never a request header hint. The
    same function as {!Auth_gate.actor_of_principal}, which stdio names its
    caller with too. *)
val actor_of_principal : Authz_types.Principal.t -> string

(** The names a caller may hold a temporary attachment under: its own, which an
    upload carries, and the Keepers it sees
    ({!Keeper_access.visible_keeper_names}). *)
val attachment_readers : state:Authz_state.t -> Auth_gate.authenticated -> string list

(** Whether the caller may read a stored attachment. A durable one is open to
    every member. An ephemeral one is open to its uploader and to a caller who
    sees a Keeper that holds it ({!attachment_readers}). [Error _] when none of
    those pins is held and one of them could not be read. Reads the pins on a
    system thread. *)
val may_read_attachment
  :  state:Authz_state.t
  -> caller:Auth_gate.authenticated
  -> Attachment_store.t
  -> Attachment_store.meta
  -> (bool, Attachment_store.get_error) result

(** D4 / #55931 access scopes for Keeper-scoped HTTP endpoints. On an
    Operator Keeper, "Admin session" below also covers a PAT whose scope
    names [Manage_operator_keeper] ([Effect_scope.names]; [All] does not
    count) and whose owner is an Admin in the snapshot that authenticated
    the request (RFC keeper-events-reach-their-readers D7). For every scope
    but [Private_read] that PAT also needs
    {!Keeper_access.pat_allows_keeper_mutation}. Person Keeper rules do not
    change. The rule is {!Keeper_access.check}; an HTTP route asks it through
    {!check_keeper_access} with the caller its gate authenticated. *)
type keeper_access_scope = Keeper_access_scope.t =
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

(** [authorization]: the header field of a bearer. *)
val authorization_header_name : string

(** [x-masc-internal-token]: the header field of an internal token. *)
val internal_token_header_name : string

(** Strips single-user auth headers and spoofable actor/token query parameters
    before passing an already {!Auth_gate}-authorized request to shared
    projections. The path is not rewritten: a handler reads the same path
    bytes the router matched and judged. The query parameters that stay are not
    rewritten either. *)
val strip_single_user_auth_headers : Httpun.Request.t -> Httpun.Request.t

(** Whether the request carries [token] or [access_token] in its query string. *)
val request_carries_any_query_token : Httpun.Request.t -> bool

(** Every credential the request presents, as it came: what the gate reads.
    [query_credential] is whether the query string holds one, which the caller
    knows. *)
val presented
  :  query_credential:bool
  -> Httpun.Request.t
  -> Authz_credential_presentation.request

(** Every value of the session cookie, from every [Cookie] field. *)
val session_cookie_values : Httpun.Request.t -> string list

(** Emit fixed protocol, route and error labels and the response status. *)
val log_refusal : protocol:string -> path:string -> status:int -> unit

(** Write a {!Login_routes.answer} directly onto [reqd]. An answer with a
    [refusal] leaves a line ({!log_refusal}). A 401 goes out with
    [www-authenticate: Bearer], whatever its body is: a browser shows the page
    and starts no password prompt for that scheme. *)
val respond : Http_reqd.t -> Login_routes.answer -> unit

(** Build a [no-store] JSON refusal response. *)
val refused : Login_routes.status -> string -> Login_routes.answer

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

val active_binding_state
  :  permission:Masc_domain.permission
  -> Auth_gate.binding
  -> Authz_state.t option
(** The same check as {!multi_account_binding_active}, returning the snapshot
    used to admit the binding so subsequent reader decisions use that state.
    [None] for a refused binding or an unavailable authorization zone. *)

(** Compute the expiry instant (seconds since epoch) of [binding] from [state]:
    [Some] for [Player_credential], [Session] ([issued_at_ms + lifetime_ms]),
    and bounded [Pat]; [None] for non-expiring [Pat] and [Service_credential]. *)
val multi_account_binding_expires_at
  :  state:Authz_state.t
  -> Auth_gate.binding
  -> float option
