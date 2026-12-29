(* Answers the routes that sign a browser in and out. A
   callback that this module answers with a session cookie lets that browser
   act as a principal. *)

(** What the login routes answer (design 5.2 and 5.2.1, plan C3-8): the start
    and the callback of the Google and the GitHub login, the sign-out, and the
    session of a browser.

    Each function takes what the server read from the request and gives the
    answer as a value. This module holds no HTTP type: the server reads the
    request, writes the answer, and registers the routes (S1), and the tests
    call it with a zone on real files and providers that the tests play.

    No answer carries a token, a secret, a code or a provider error: a refused
    login gets a page with a fixed text for its refusal. That page and the
    page of a completed login are written in the frame of {!Account_page},
    under a policy that lets a browser apply the one sheet of that frame. *)

type status =
  | Ok_200
  | No_content_204
  | See_other_303
  | Bad_request_400
  | Unauthorized_401
  | Forbidden_403
  | Not_found_404
  | Conflict_409
  | Too_many_requests_429
  | Internal_error_500
  | Bad_gateway_502
  | Service_unavailable_503
  | Gateway_timeout_504

val status_code : status -> int

type answer =
  { status : status
  ; headers : (string * string) list
        (** Lowercase names. Every answer has [cache-control: no-store].
            [set-cookie] may come more than once. *)
  ; body : string
  ; refusal : string option
        (** Why a 401 or a 403 refuses the request, for the line that
            [Server_auth_context.respond] leaves in the server log. [None] for
            every other status, for {!unsigned}, and for a page. {!callback}
            logs by itself why a sign-in did not finish, once the request
            brought the cookie of its start. *)
  }

type provider =
  | Google
  | Github

type google_login =
  { client : Login_client.t
  ; cache : Oidc_google_exchange.cache
  }

(** What the routes share, made once at boot (S1). A provider whose login is
    [None] is not configured, and its routes answer 404. *)
type t =
  { zone : Authz_zone.t
  ; transactions : Oidc_login_transaction.t
  ; google : google_login option
  ; github : Login_client.t option
  ; get : Login_transport.get
  ; post : Login_transport.post
  ; now : unit -> Ptime.t  (** The wall clock. *)
  ; draw : unit -> string
        (** 32 random bytes as lowercase hex ({!Random_id.hex} in the server):
            user ids, namespaces and session ids. A page draws its nonce with
            {!Csp_nonce.draw}. *)
  }

(** [POST /auth/oidc/start] and [POST /auth/github/start].

    [fields] is the form of the request: [invite], the token of an invitation
    link, and [return_to], a local path ([/] when absent). Each is optional
    and comes at most once; another field, or one that does not parse, is a
    400. The request comes from this origin, or the answer is a 403, so a page
    elsewhere cannot start a login with an invitation of its choosing in a
    visitor's browser.

    A [session_cookie] that acts names the session that the sign-in ends
    ({!Oidc_login_transaction.taken}); one that does not act is not read
    further. Several session cookies are a 401: they name no one session
    to end. The answer is a 303 to the provider with the transaction
    cookie. A return path too long for that cookie
    ({!Oidc_login_transaction.max_sealed_length}) is a 400. *)
val start
  :  t
  -> provider
  -> origin:Authz_browser_request.origin
  -> session_cookie:Authz_browser_request.session_cookies
  -> fields:(string * string) list
  -> answer

(** [GET /auth/oidc/callback] and [GET /auth/github/callback].

    The transaction cookie is the only credential it reads (design 5.2).
    [query] is the query of the request: [state] once, and [code] or [error]
    once; other parameters are not read. A signed-in person gets a session,
    which ends the session that the start named if that one still acts. The
    answer is a 200 page that moves the browser to [return_to], so the next
    request is a same-site one that carries the [SameSite=Strict] session
    cookie. Every answer clears the transaction cookie.

    A refusal of the login is a 409 when another writer came first
    ({!Authz_login.is_conflict}), a 401 when the transaction, the provider or
    the code does not sign the person in, a 403 when the person may not sign
    in, a 502 when the provider does not answer, and a 503 when the log cannot
    be written. An admission written before the session fails to be issued
    stays: the person signs in again.

    Two refusals share their status with another one and say more than it. A
    person who has an account here and comes with an invitation
    ({!Authz_login.Already_joined}) gets a 409 that says so and that this
    sign-in did not use the invitation, which may be the one they joined by:
    the way in is to sign in without the link. When the provider refuses the
    client ID or the client secret of this server, the answer is a 500 that
    says that the server has this login method set up wrongly: a visitor who
    tries again meets the same refusal. *)
val callback
  :  t
  -> provider
  -> transaction_cookie:string option
  -> query:(string * string) list
  -> answer

(** [POST /auth/logout]. The request passes {!Authz_browser_request.check},
    so it carries the CSRF token. The answer is a 204 that clears the session
    cookie, or a JSON [{"error": ...}]. A cookie that does not act is cleared
    with its 401; a refusal for the origin or the token clears nothing, and
    neither does the 503 of a zone that cannot be trusted
    ({!zone_uncertain}). *)
val logout : t -> Authz_browser_request.request -> answer

(** [GET /auth/session]. The JSON
    [{"user_id": ..., "expires_at_ms": ..., "csrf_token": ...}] of the
    session, or a JSON [{"error": ...}] with a 401 or a 403, or the 503 of
    {!zone_uncertain}. A page reads the CSRF token here, as the cookie is
    HttpOnly. *)
val session : t -> Authz_browser_request.request -> answer

(** ["/api/v1/auth/local-login"]. *)
val local_login_path : string

(** ["/api/v1/auth/local-login-links"]. *)
val local_login_links_path : string

(** ["/auth/local"], the page a code of {!local_login_link} opens as
    {!Dashboard_page.link_path}, [/auth/local?page=<page>#<code>]. *)
val local_link_page_path : string

(** Whether loopback local-operator login is currently enabled for [base_path]:
    [local-operator.key] is present and the [Local_operator] principal is an
    active Admin with no pending revocation in the current zone snapshot. *)
val local_operator_available : t -> base_path:string -> bool

(** [POST /api/v1/auth/local-login]. Loopback-only sign-in of the
    [Local_operator] principal.

    Requires [is_loopback_peer = true], [origin <> Other_origin],
    [Content-Type: application/json], and a body that is one of
    - [{"key": "<64 lowercase hex>"}]: the owner-checked [0600]
      [<base_path>/.masc/auth/local-operator.key], verified in constant time
      ({!Authz_local_operator.verify_key});
    - [{"link": "<code>"}]: a code of {!local_login_link}, taken out of
      [links] ({!Local_login_link.redeem}). An unknown, used or expired code
      is a 401, and so is one asked with a key that was replaced since; without
      [local-operator.key] the answer is the 404 of a key that is absent.

    Either way the [Local_operator] principal must be an active Admin with no
    pending revocation in {!Authz_zone.read}, and the request carries at most
    one session cookie. A code is taken out of [links] only after those two
    checks pass, so a request they refuse leaves its code for the next one;
    a session that fails to be written after that has spent it.

    Emits the raw session cookie ONLY in the [HttpOnly] [Set-Cookie] header,
    NEVER in the JSON body ([{"user_id", "expires_at_ms", "csrf_token"}]). *)
val local_login
  :  t
  -> links:Local_login_link.t
  -> base_path:string
  -> is_loopback_peer:bool
  -> origin:Authz_browser_request.origin
  -> content_type:string option
  -> session_cookie:Authz_browser_request.session_cookies
  -> body:string
  -> answer

(** [POST /api/v1/auth/local-login-links]. The terminal of the local operator
    turns [local-operator.key] into a one-time code that a browser opens as
    {!Dashboard_page.link_path} (RFC sign-in-after-rbac 3.1).

    Takes the requests and the [{"key": ...}] body that {!local_login} takes,
    with the same refusals. The answer is a 200
    [{"code": ..., "expires_at_ms": ...}]: a code drawn with [t.draw], kept in
    [links] for {!Local_login_link.lifetime_ms}. The code acts only through
    {!local_login}, once, so it gives no right that the key does not. *)
val local_login_link
  :  t
  -> links:Local_login_link.t
  -> base_path:string
  -> is_loopback_peer:bool
  -> origin:Authz_browser_request.origin
  -> content_type:string option
  -> body:string
  -> answer

(** For the other routes a browser session calls (the allowlist of plan
    C3-9): the session that [request] acts through, and its cookie, or the
    JSON refusal that {!session} would give, a 401, a 403 or a 503. *)
val acting
  :  t
  -> Authz_browser_request.request
  -> (Authz_browser_session.Cookie.t * Authz_browser_session.signed_in, answer) result

(** For a route that reads the state for the person of a session and makes no
    commit (the PAT list of plan C4-10): the session that [request] acts
    through, and the state of the trusted snapshot ({!Authz_zone.read}) that
    judged it. A read that allows something without a commit reads a trusted
    snapshot, so the route answers from this state and reads the zone no
    second time: the session and what the route answers then agree. The error
    is the refusal of {!acting}. *)
val acting_reading
  :  t
  -> Authz_browser_request.request
  -> (Authz_browser_session.signed_in * Authz_state.t, answer) result

(** For a route that reads the state of an installation for an Admin (the
    allowlist of plan L2d): the state of {!acting_reading}, once the principal
    of that session is an Admin in the same snapshot. The session, the role
    and what the route answers then agree. The error is the refusal of
    {!acting}, or a 403 JSON [{"error": ...}] for a principal that is not an
    Admin. *)
val admin_reading : t -> Authz_browser_request.request -> (Authz_state.t, answer) result

(** {!admin_reading} with the whole snapshot that judged the session, for a
    route that answers from more than the state: the head and the access
    changes of the same snapshot. The error is the same. *)
val admin_reading_snapshot
  :  t
  -> Authz_browser_request.request
  -> (Authz_zone.snapshot, answer) result

(** A JSON object answer with [cache-control: no-store]. The [error] of a 401
    or a 403 is its [refusal]. *)
val json : status -> (string * Yojson.Safe.t) list -> answer

(** Shared response for the browser session routes and the main gate.
    Only a missing or mismatched CSRF token carries a token refresh code.
    The original [error] and [refusal] remain the same for every reason. *)
val session_refused : Authz_browser_request.refusal -> answer

(** The 401 of a request that came with no credential, with [text] as its
    [error]. It is no [refusal]: a visitor who is not signed in is no news. *)
val unsigned : string -> answer

(** A 204 with [cache-control: no-store]. *)
val no_content : answer

(** The answer, which also takes the session cookie from the browser: for a
    request that ended the session it came with. *)
val clearing_the_session : answer -> answer

(** [text] with the ampersand, the angle brackets and both quote marks
    written as character references, for an HTML text node or a quoted
    attribute value. *)
val escape : string -> string

(** The page of one decision, as the sign-in page is: [parts], one HTML
    fragment each, in a card of the narrow column of {!Account_page}. *)
val card : string list -> string

type expected_user

(** An absent expectation leaves the authenticated read unchanged. A supplied
    expectation must be one valid user ID. *)
val expected_user_of_values : string list -> expected_user

(** Compare against the user of the same trusted snapshot that serves the
    read. A mismatched or invalid expectation refuses the read with 403. *)
val require_expected_user : expected_user -> Authz_types.User_id.t -> (unit, answer) result

(** Milliseconds since the epoch: the clock of [t.now] as the records keep
    time. *)
val ms_of : Ptime.t -> int

(** What a person is told when a route decides on the authorization state
    and the zone cannot be trusted ({!Authz_zone.read}): one fixed sentence.
    The reason names a path of the server, so this writes it to the log and
    does not give it. *)
val zone_uncertain_message : Authz_zone.uncertain -> string

(** The answer of such a route: a 503 JSON [{"error": ...}] with the sentence
    of {!zone_uncertain_message} and code [authorization_zone_uncertain]. *)
val zone_uncertain : Authz_zone.uncertain -> answer
