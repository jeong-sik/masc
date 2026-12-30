(* Reads the requests of the login routes and writes their
   answers. A callback answer carries the session cookie that lets a browser act
   as a principal. *)

(** The server side of the login routes (plan C3-8c): the transport of a login
    to its provider over {!Masc_http_client}, and the HTTP/1 handlers of
    {!Login_routes}, {!Login_allowlist_routes}, {!Login_invite_routes},
    {!Login_member_routes}, {!Login_permission_set_routes},
    {!Login_runtime_grant_routes}, {!Login_pat_routes}, {!Login_session_routes}
    and {!Login_credential_routes}.

    A handler reads the request into the values those modules take and writes
    their answer as it is: its status, its headers (each [set-cookie] among
    them) and its body. The account server calls {!add_routes} at boot with
    the zone it opened ({!Server_accounts}, plan S1a-3a). A handler reads and
    answers through {!Http_reqd}, so a request of either protocol passes the
    same code. *)

(** A [GET] and a [POST] to a provider, with the shared deadline
    ({!Masc_http_client.default_request_timeout_sec}) and the bound of
    {!Login_transport.max_answer_bytes}: a longer answer is an [Error], and
    its connection is closed. *)
val get : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> Login_transport.get

val post : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> Login_transport.post

(** 16 KiB. The form of a start and an identity to register are under a KiB.
    A route that takes a body answers 413 to a longer one, and no route
    reads it. A [GET] route reads no body. *)
val max_request_bytes : int

(** Registers, each as [Self_authenticated Browser_session]:
    - [POST /auth/oidc/start] and [GET /auth/oidc/callback] (Google)
    - [POST /auth/github/start] and [GET /auth/github/callback]
    - [POST /auth/logout] and [GET /auth/session] ({!Login_routes.session})
    - [POST] and [GET /api/v1/auth/allowlist], and
      [DELETE /api/v1/auth/allowlist/<id>]
    - [POST] and [GET /api/v1/auth/invites], and
      [DELETE /api/v1/auth/invites/<id>]
    - [GET /api/v1/auth/members], [POST /api/v1/auth/members/<id>/disable],
      [POST /api/v1/auth/members/<id>/enable],
      [POST /api/v1/auth/members/<id>/grant-admin],
      [POST /api/v1/auth/members/<id>/revoke-admin],
      [POST /api/v1/auth/members/<id>/permission-set],
      [DELETE /api/v1/auth/members/<id>/permission-set],
      [POST /api/v1/auth/members/<id>/end-credentials]
      ({!Login_credential_routes.end_all_of}), and
      [DELETE /api/v1/auth/members/<id>]
    - [GET /api/v1/auth/changes] ({!Login_change_routes.list})
    - [GET] and [POST /api/v1/auth/permission-sets],
      [PUT /api/v1/auth/permission-sets/<id>], and
      [DELETE /api/v1/auth/permission-sets/<id>]
    - [GET] and [POST /api/v1/auth/runtimes/<id>/grants], and
      [DELETE /api/v1/auth/runtimes/<id>/grants/<grant_id>]
    - [POST] and [GET /api/v1/auth/pats], and [DELETE /api/v1/auth/pats/<id>]
    - [GET /api/v1/auth/sessions], [POST /api/v1/auth/sessions/end-others], and
      [DELETE /api/v1/auth/sessions/<id>]
    - [GET /api/v1/auth/credentials] ({!Login_credential_routes.list})

    A form or a query is read as pairs in order, so a field that comes twice
    reaches the route twice and is refused there. A value with a bare comma
    comes as two pairs, as {!Uri} splits it; a browser percent-encodes the
    comma of a form. A request other than a callback needs the authority that
    the server admitted at its entry, to classify its [Origin]; one without it
    is a 500. *)
val add_routes :
  Login_routes.t ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t

(** Registers the routes of {!Slack_link_routes}: the page
    [GET /auth/slack/link] as [Always_public], since it holds no request
    data and its script reads the session; and, each as
    [Self_authenticated Browser_session], [GET /api/v1/auth/slack-links],
    [POST /auth/slack/link/start], [GET /auth/slack/link/callback] and
    [POST /auth/slack/link/unlink]. *)
val add_slack_link_routes
  :  Slack_link_routes.t
  -> Http_server_eio.Router.t
  -> Http_server_eio.Router.t

(** The routes of {!Slack_guest_routes} with the judgment of the server: the
    person of a browser session may change a Keeper when
    [Keeper_access.check] admits that session at [Private_mutate], with the
    role and the narrowing read in the same state and no PAT. Its guest codes
    are the {!Slack_guest_codes} of [base_path], which the Slack gateway
    redeems. {!Server_slack_guest_patch} opens the owner's guest path there. *)
val slack_guest_routes
  :  base_path:string
  -> Login_routes.t
  -> installation:(Authz_types.Engine_name.t -> Oidc_login_transaction.Slack_link.installation option)
  -> Slack_guest_routes.t

(** Registers [GET] of {!Slack_guest_routes.path} and
    {!Slack_guest_routes.profiles_path}, [DELETE]
    under {!Slack_guest_routes.entry_prefix} and [POST] of
    {!Slack_guest_routes.code_path}, each as
    [Self_authenticated Browser_session]. *)
val add_slack_guest_routes
  :  Slack_guest_routes.t
  -> Http_server_eio.Router.t
  -> Http_server_eio.Router.t

(** [/auth/oidc/callback]: the redirect of a Google login client is this
    path on the address of the server. *)
val google_callback_path : string

(** [/auth/github/callback]: the redirect of a GitHub login client is this
    path on the address of the server. *)
val github_callback_path : string

(** [/api/v1/auth/local-login]: loopback-only session exchange backed by
    [local-operator.key]. *)
val local_login_path : string

(** Cookie transport on the browser's admitted origin. *)
val cookie_transport_of_authority
  :  Server_request_authority.authority
  -> Authz_browser_request.cookie_transport_status

(** The position of the observer stream a request may open, which a signed-in
    who-am-I answer carries for the dashboard's first stream
    ({!Server_account_dashboard_bridge.observer_cursor}). [None] when the
    request may not open that stream, or there is none. *)
type observer_position =
  Authz_zone.trusted
  -> now_ms:int
  -> request_authority:Server_request_authority.authority
  -> Httpun.Request.t
  -> Sse_wire.observer_cursor option

(** The pages and the routes of a person (plan, preview scope P3, and
    S1a-3b), on top of {!add_routes}:
    - [GET /], [GET /accounts/invite] and [GET /auth/local], the pages of
      {!Auth_preview}, open ([Always_public]); each page gets a fresh nonce
      ({!Csp_nonce.draw}). [/] offers the local operator's sign-in only to a
      request whose peer and Host are this computer
    - [POST /api/v1/auth/local-login] and
      [POST /api/v1/auth/local-login-links], the loopback sign-in of the
      local operator ({!Login_routes.local_login},
      {!Login_routes.local_login_link}). The two share one table of one-time
      codes, made here, so a code lives as long as this server
    - [GET /api/v1/auth/whoami], judged by {!Auth_gate.decide} on one
      snapshot of the zone. It reads every [Authorization] and
      [x-masc-internal-token] field and every session cookie, so two of them
      are several credentials.
    - [GET /api/v1/auth/members/<id>/access] ({!Login_member_routes.access})
      and [GET /api/v1/auth/access] ({!Login_member_routes.own_access}), for a
      browser session as the routes of {!add_routes}. They are here because
      they name the patches of the person, and the patches are files under the
      workspace [base_path]. While a patch file is refused
      ({!Patchbay_toml.scan_dir}) nothing says whose it is, so [patches] is
      [null] and the server log names the file and the reason

    - [POST /api/v1/setup/accounts/login] and [GET] and [POST] under
      [/api/v1/setup/accounts/login/], the subscription connect route of the
      server ({!Server_setup_account_login}) for the person, with the account
      home under the workspace [base_path] (plan D1-4)
    - [POST /api/v1/setup/accounts/verify], one call of the person's own
      account ({!Server_setup_account_login.verify}, plan D1-6a)
    - [POST /api/v1/setup/accounts/key], the registration of an API key of
      the person as a key account ({!Server_key_account.register}, RFC
      a-persons-api-key-is-their-own-provider-account 3.3)
    - [DELETE] under [/api/v1/setup/accounts/key/], the removal of a key
      account of the person ({!Server_key_account.remove}, RFC
      a-persons-api-key-is-their-own-provider-account 3.6)
    - [GET] and [POST /api/v1/auth/keepers],
      [POST /api/v1/auth/keepers/assign] and
      [POST /api/v1/auth/keepers/readers], the Keepers of the person
      ({!Auth_preview_keeper}, plan D1-5; who reads them, RFC
      keeper-events-reach-their-readers D6)
    - [POST /api/v1/auth/keepers/turn], one turn of the person's Keeper on
      the Runtime they gave it ({!Server_preview_keeper_turn}, plan D2-8)
    - [POST] and [GET /api/v1/auth/keepers/conversation], a new
      conversation of the person's Keeper and the read of what was asked and
      answered ({!Server_preview_keeper_conversation}, plan S1b-3)
    - [POST /mcp], the MCP endpoint of the person ({!Server_person_mcp},
      plan S1b-1), registered as [Self_authenticated Person_mcp]. It is
      judged as [Read_auth] before its body is read, and each tool makes
      the judgment of the route it stands for

    Each of these routes is judged on one snapshot that the zone could be
    trusted for ({!Authz_zone.read}). A zone whose file stopped, or whose
    files disagree, gives none, and the request gets the 503 of
    {!Login_routes.zone_uncertain} before a credential is read.

    The subscription routes and the integrations are judged as
    [Manage_own_provider] by {!Auth_preview.person} on that snapshot, and a
    request that does not pass gets its 401 or 403 before its handler reads
    anything.
    The Keeper routes are judged the same way as [Manage_own_keeper] by
    {!Auth_preview.keeper_owner}, and the turn by
    {!Auth_preview.keeper_turn_caller}, which gives the namespace of the
    person and the token that authenticated the request as well: the turn
    runs only inside the scope of that token.

    The account server ({!Server_accounts}) and the preview command
    register them. [sw] is the root switch of the server, whose domain runs
    the handlers of these routes ({!Http_server_eio.Router.route_target}
    [Owner]): a [subscriptions/listen] stream the MCP endpoint opens while
    the engine starts runs on it. [env] is the environment of the process,
    from which a turn starts the client. A signed-in who-am-I answer carries the
    position [observer_cursor] gives for its request, in the headers of
    {!Sse_wire.observer_cursor_headers}. *)
val add_person_routes
  :  Login_routes.t
  -> sw:Eio.Switch.t
  -> env:Eio_unix.Stdenv.base
  -> base_path:string
  -> observer_cursor:observer_position
  -> Http_server_eio.Router.t
  -> Http_server_eio.Router.t

(** Shared HTTP adapters reused by {!Server_account_dashboard_bridge} so every
    multi-account route reads credentials, origin, CSRF, authority, and trusted
    zone snapshots identically. *)

val now_ms : Login_routes.t -> int

val gate_request
  :  request_authority:Server_request_authority.authority
  -> Httpun.Request.t
  -> Auth_gate.request

val respond : Http_reqd.t -> Login_routes.answer -> unit

val with_authority : Http_reqd.t -> (Server_request_authority.authority -> unit) -> unit

val with_body : ?max_bytes:int -> Http_reqd.t -> (string -> unit) -> unit

val on_trusted : Login_routes.t -> Http_reqd.t -> (Authz_zone.trusted -> unit) -> unit

