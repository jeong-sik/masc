(* This module decides whether a request in multi-account
   mode reaches a route, and as whom. A request it allows acts as the principal
   it names, with the permissions of its role. *)

(** The gate of a multi-account request (design 5.3, plan C4-8).

    [decide] reads the credential the request presents
    ({!Authz_credential_presentation}), authenticates it against one snapshot
    of the authorization state that the zone could be trusted for
    ({!Authz_zone.read}), and judges it against the kind of the route
    ({!Route_access.t}). A zone whose files stopped or disagree gives no such
    snapshot, so its caller answers before the gate. It answers [Ok] or [Error]; there is no third answer
    that logs and lets through (design 5.3). Single-user requests do not come
    here: their own functions judge them (user decision 2026-11-07).

    {b Roles} (user decision 2026-11-08, D2). A Human with an Admin assignment
    in force has the permissions of [Admin]; a Human admitted as an external
    guest [Player] and a [Player_credential] token have ONLY the permissions of
    [Player] ([CanPlayMachine], strictly denied [CanReadState], [CanAdmin],
    and all workspace state); another active Human and a service have those of
    [Worker].

    {b PATs} (design 4.4, user decision 2026-11-08). A request that comes with
    a PAT never gets [CanInit], [CanReset] or [CanAdmin]. Its other
    permissions need an effect in the scope of the PAT: [CanReadState] needs
    [Read_state], and the task permissions need [Use_tool].

    {b Own provider accounts} (plan D1-3). A [Manage_own_provider] route is
    open to every active Human, an Admin and a Member alike, as the account
    they link is theirs. A PAT needs [Manage_own_provider] in its scope, and a
    service is refused. A [Manage_own_keeper] route is open the same way, as
    the Keeper a person makes is theirs (plan D1-5), with
    [Manage_own_keeper] in the scope of a PAT.

    {b Route handling.} The HTTP router passes [Always_public] and
    [Self_authenticated] requests directly to their handlers. Browser login
    and external OAuth callbacks check their own protocol state. The person
    MCP and multi-account dashboard handlers call {!decide} for the access
    tier or tool named by the request.

    When {!decide} judges an optional-credential route ([Always_public] or
    [Ready_read Anyone]), it admits an anonymous request and
    authenticates any credential supplied. For a handler-owned decision it
    returns [Judged_by_route]. *)

(** What authenticated the request. *)
type binding = Authz_credential_use.credential =
  | Session of Authz_types.Session_id.t
  | Pat of Authz_types.Pat_id.t
  | Service_credential of Authz_types.Service_credential_id.t
  | Player_credential of Authz_types.Player_credential_id.t

type authenticated =
  { principal : Authz_types.Principal.t
  ; binding : binding
  ; pat_binding : Authz_types.Pat_binding.t
        (** [Not_pat] but for a PAT: {!Authz_decision} reads it (design 5.3). *)
  ; role : Masc_domain.agent_role  (** [Admin], [Worker], or [Player]. *)
  ; narrowing : Auth.permission_narrowing
        (** Permission-set narrowing computed from the same snapshot
            (RFC a-person-is-narrowed-inside-their-role 2.3). *)
  }

type allowed =
  | Anonymous  (** The route needs no credential, and the request presents none. *)
  | Authenticated of authenticated
  | Judged_by_route
      (** A route of a browser login, which checks the cookie, the origin and
          the CSRF token itself ({!Authz_browser_request.check}). *)

type reason =
  | Credential_required
  | Several_credentials
  | Query_credential
  | Unreadable of Authz_credential_presentation.unreadable
  | Legacy_credential_forbidden
  | Mcp_oauth_token_not_bound  (** Until the layer that binds it to a session (plan C5). *)
  | Session_refused of Authz_browser_request.refusal
  | Pat_refused of Authz_pat.refusal
  | Service_credential_refused of Authz_service_credential.refusal
  | Player_credential_refused of Authz_player_credential.refusal
  | Permission_denied of Masc_domain.permission  (** The role does not hold it. *)
  | Permission_set_lacks of
      { permission : Masc_domain.permission
      ; permission_set_name : string
      }
      (** The role holds [permission], but the attached permission set omits it. *)
  | Pat_admin_permission of Masc_domain.permission
  | Pat_scope_lacks of
      { permission : Masc_domain.permission
      ; effect_ : Authz_types.Effect.t
      }
  | Unregistered_tool of string
  | Service_owns_no_provider of Authz_types.Service_id.t
      (** A [Manage_own_provider] route, and a service calls it: a person
          links their own subscription (plan D1-3). *)
  | Player_owns_no_provider
      (** A [Manage_own_provider] route, and a Player guest calls it (D2). *)
  | Pat_scope_lacks_own_provider
      (** A [Manage_own_provider] route, and the scope of the PAT does not
          hold that effect (design 4.4). *)
  | Service_owns_no_keeper of Authz_types.Service_id.t
      (** A [Manage_own_keeper] route, and a service calls it: a person makes
          their own Keeper (plan D1-5). *)
  | Player_owns_no_keeper
      (** A [Manage_own_keeper] route, and a Player guest calls it (D2). *)
  | Pat_scope_lacks_own_keeper
      (** A [Manage_own_keeper] route, and the scope of the PAT does not hold
          that effect (design 4.4). *)

(** [true] for the reasons that a request without a working credential gets
    (401); [false] for those of an authenticated request that may not do this
    (403). *)
val is_unauthenticated : reason -> bool

val reason_to_string : reason -> string

(** The 401 or 403 that answers a refused request, with {!reason_to_string} as
    its [error]. [Credential_required] is {!Login_routes.unsigned}: whoever
    opens the server without a credential gets it, so the log says nothing of
    it. *)
val answer : reason -> Login_routes.answer

(** [who] holds [permission]: the role's table grants it, and for a PAT the
    scope also allows the permission's effect. It does not authenticate: [who]
    is a caller {!decide} already admitted. {!decide} asks it of a request; a
    check that has an admitted caller and no request asks it directly (RFC
    keeper-events-reach-their-readers D6). *)
val holds : authenticated -> Masc_domain.permission -> (allowed, reason) result

(** {!holds} for a role, a narrowing and a PAT binding read without an
    [authenticated] record: a person a Slack link names asks with the role
    and narrowing their session would carry and no PAT. *)
val permits
  :  role:Masc_domain.agent_role
  -> narrowing:Auth.permission_narrowing
  -> pat_binding:Authz_types.Pat_binding.t
  -> Masc_domain.permission
  -> (unit, reason) result

(** The permission the tool catalog registers for [tool_name], which a
    route of [Tool] or [Tool_actor] needs, or [Unregistered_tool]. *)
val tool_permission : string -> (Masc_domain.permission, reason) result

(** [who] manages the provider accounts they link: a [Human] principal whose
    role is [Admin] or [Worker], and for a PAT the scope also allows
    [Manage_own_provider]. A [Player] and every [Service] own none. It does not
    authenticate, like {!holds}. {!decide} asks it of a request for a route of
    [Route_access.Manage_own_provider]; a check that has an admitted caller and
    no request asks it directly. *)
val owns_provider : authenticated -> (allowed, reason) result

(** [who] manages the Keepers they make: a [Human] principal whose role is
    [Admin] or [Worker], and for a PAT the scope also allows
    [Manage_own_keeper]. A [Player] and every [Service] own none. It does not
    authenticate, like {!holds}. {!decide} asks it of a request for a route of
    [Route_access.Manage_own_keeper]; a check that has an admitted caller and
    no request asks it directly. *)
val owns_keeper : authenticated -> (allowed, reason) result

(** [who] is a person who acts in the workspace: a [Human] principal whose role
    is [Admin] or [Worker]. A [Player] and every [Service] are not. A route that
    reads what only a member may read asks it of the admitted caller. *)
val is_human_member : authenticated -> bool

(** The role of [principal] in [state]: [Admin] for an active principal
    with an Admin assignment in force, [Player] for an active Player, and
    [Worker] for everyone else, an inactive or unknown human and every
    service included. A [Worker] holds [CanReadState], so a caller checks
    that the person acts before it trusts the role. The gate reads it in the
    snapshot that authenticated a request, and a Person Keeper's turn reads
    its owner's role with it (RFC keeper-events-reach-their-readers D7). *)
val role_of : Authz_state.t -> Authz_types.Principal.t -> Masc_domain.agent_role

(** The name [principal] acts under: the user's id for a person, the
    service's id for a service. Every door names its caller with it, so one
    credential has one name over HTTP and over stdio (RFC
    keeper-events-reach-their-readers D7). *)
val actor_of_principal : Authz_types.Principal.t -> string

(** The role the caller's tools are judged by: an Admin's PAT is a [Worker],
    so no role check downstream can grant [CanAdmin] to a PAT. *)
val tool_role : authenticated -> Masc_domain.agent_role

(** What the server took from the request. [method_], [origin] and [csrf] are
    read for a browser session (design 5.3). *)
type request =
  { credentials : Authz_credential_presentation.request
  ; method_ : Authz_browser_request.method_
  ; origin : Authz_browser_request.origin
  ; csrf : string option
  }

(** The credential of the request, when it works, whatever route the request is
    for: [None] when it presents none, when {!decide} would refuse it, and for a
    session whose unsafe request lacks the origin or the CSRF token it needs. It
    allows nothing. {!Server_credential_use} records it. *)
val credential : Authz_zone.trusted -> now_ms:int -> request -> binding option

val decide
  :  Authz_zone.trusted
  -> now_ms:int
  -> Route_access.t
  -> request
  -> (allowed, reason) result
