val with_http :
  (Eio.Switch.t -> float Eio.Time.clock_ty Eio.Resource.t -> 'a) -> 'a
(** One Eio run with the HTTP client pool these commands use. *)

val is_loopback_origin : string -> bool
(** [true] iff [origin] is a bare [http://] loopback origin with no userinfo,
    path, query, or fragment. Local-operator keys and session cookies are never
    read or sent for non-loopback origins. *)

val confirmed_origin : base_path:string -> port:int -> (string, string) result
(** The loopback origin of the server that the kernel names, twice, as lease
    owner of [base_path] and announcer of [port]. A command sends the local
    operator's key or session only there, so a process that took the port
    while the server was down receives nothing. [Error] says who holds the
    workspace instead, or why the kernel could not be read. *)

val session_headers :
  origin:string -> Authz_browser_session.Cookie.t -> (string * string) list
(** Cookie, Origin, X-Masc-Csrf-Token, and Content-Type headers for a
    local-operator browser session against [origin]. *)

val refresh_local_operator_session :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  origin:string ->
  base_path:string ->
  (Authz_browser_session.Cookie.t, string) result
(** Exchanges [<base_path>/.masc/auth/local-operator.key] via loopback
    [POST /api/v1/auth/local-login] on [origin] and atomically persists the
    new session cookie. Refuses non-loopback [origin] before reading the key. *)

val ensure_local_operator_session :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  origin:string ->
  base_path:string ->
  (Authz_browser_session.Cookie.t, string) result
(** Reads [<base_path>/.masc/auth/local-operator.session], or exchanges
    [<base_path>/.masc/auth/local-operator.key] via loopback
    [POST /api/v1/auth/local-login] on [origin] and persists the resulting
    session cookie. Refuses non-loopback [origin] before reading any local
    operator file. Callers MUST confirm the kernel listener before passing
    [origin]. The stored session can have ended, so a caller whose request is
    answered 401 calls {!refresh_local_operator_session} once. *)

val working_local_operator_session :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  Server_upgrade_preparation.server_listener ->
  (Authz_browser_session.Cookie.t, string) result
(** The local operator's session that the server accepts now. The stored one is
    asked about first ([GET /api/v1/auth/whoami]) and kept on a 200; nothing is
    written then. On a 401, and when no session can be read from the file, the
    key is traded for a new one, which replaces it. Any other answer, or none,
    is an [Error] and makes no session: a server that is not ready says nothing
    about the stored one. The kernel is asked again before each send. *)

val ensure_local_operator_login :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  base_path:string ->
  port:int ->
  int
(** {!working_local_operator_session} on the server that the kernel names as
    lease owner of [base_path] and announcer of [port]. Returns [0] on success,
    [1] on failure (printing the reason to stderr). *)

val with_selected_owner :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  listener:Server_upgrade_preparation.server_listener ->
  expected_version:string ->
  login:(unit -> int) ->
  (Server_upgrade_preparation.t -> ('a, Server_upgrade_preparation.error) result) ->
  ('a, Server_upgrade_preparation.error) result
(** In order: asks the kernel again whether it names [listener] as lease
    owner and announcer of its port, reads the compact [/health] version
    there and requires [expected_version], and only then signs in
    ([Server_upgrade_preparation.authorize_initial]); then captures the lease
    owner's identity, asks the kernel again and proves Admin access with the
    local-operator session cookie ([Server_upgrade_preparation.prepare]); then
    hands the prepared owner to the caller and closes it afterwards. Nothing is
    signalled here; the caller decides whether to request termination. *)

val inspect : base_path:string -> port:int -> int
val stop : base_path:string -> port:int -> expected_version:string -> int
(** Requests graceful termination only after explicit selection. Never forces a
    process down; waits for the authenticated workspace owner's lease release. *)
