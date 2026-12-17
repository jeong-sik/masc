(* Answers the routes through which a signed-in person links
   a Slack account to themselves and unlinks it. A link these routes write
   lets that Slack account act as the person through a Slack app. *)

(** The Slack links of a person, from the browser (user decision
    2026-12-14):
    - [GET /auth/slack/link] ({!page_path}): the page. Its script reads the
      session; with none it sends the browser to the sign-in at [/] with a
      return path back here. With one it lists the person's live links, each
      with a button that unlinks it, and a button that starts a link when
      the server has a Slack client. A [team] query parameter is passed on
      to the start as the workspace Slack shows first.
    - [GET /api/v1/auth/slack-links] ({!links_path}): the live links of the
      person of the session ({!list}).
    - [POST /auth/slack/link/start] ({!start_path}): {!start}.
    - [GET /auth/slack/link/callback] ({!callback_path}): {!callback}.
    - [POST /auth/slack/link/unlink] ({!unlink_path}): {!unlink}.
    - [POST /auth/slack/link/code] ({!code_path}): {!code}.
    - [POST /auth/slack/link/redeem] ({!redeem_path}): {!redeem}.

    The start, the list and the unlink act through a browser session
    ({!Login_routes.acting}); the start and the unlink change something, so
    they come from this origin with the CSRF token of the session, as every
    route of a session does. The start answers JSON and the page navigates
    to Slack itself: a script request carries the CSRF header, and it
    cannot follow a redirect to another origin.

    Like {!Login_routes}, this module holds no HTTP type. No answer carries
    a token, a secret, a code or a Slack error. *)

(** The Slack client of the installation, made once at boot. *)
type slack =
  { client : Login_client.t
  ; cache : Oidc_slack_exchange.cache
  }

(** What the routes share. [slack] is [None] when [config.json] names no
    Slack client: the page and the list still answer, so a person can see
    and remove their links, and the start and the callback answer 404. *)
type t =
  { login : Login_routes.t
  ; slack : slack option
  ; codes : Slack_account.Link_codes.store
        (** The one-time codes that the Slack apps of the Keepers issue to
            the accounts they turn away, the same store in the whole server
            process. A code links whether or not [slack] is set. *)
  }

(** ["/auth/slack/link"]. *)
val page_path : string

(** ["/auth/slack/link/start"]. *)
val start_path : string

(** ["/auth/slack/link/callback"], the path of the [redirect_uri] of the
    Slack client. *)
val callback_path : string

(** ["/auth/slack/link/unlink"]. *)
val unlink_path : string

(** ["/api/v1/auth/slack-links"]. *)
val links_path : string

(** ["/auth/slack/link/code"]. *)
val code_path : string

(** ["/auth/slack/link/redeem"]. *)
val redeem_path : string

(** The page at {!page_path}. It holds no request data: its script reads the
    query and the session. [nonce] is the nonce of its script and sheet. *)
val page : nonce:Csp_nonce.t -> Login_routes.answer

(** [{"slack_links": [...], "connect": ...}]: each live link of the person
    of the session as [{"link_id", "team_id", "slack_user_id"}] in the order
    of their ids, and whether the server can start a link. The links come
    from the trusted snapshot that judged the session
    ({!Login_routes.acting_reading}). *)
val list : t -> Authz_browser_request.request -> Login_routes.answer

(** [body] is an object with an optional ["team": "<Slack team id>"] and an
    optional ["return": "dashboard"]. The return names the screen the browser
    goes back to after the callback: the Slack tab of the dashboard
    ([/dashboard#/account/slack]) for ["dashboard"], and {!page_path} when it
    is absent. It is sealed as a closed choice
    ({!Oidc_login_transaction.Slack_link.return_to}) that {!Slack_link_page}
    maps to its constant paths, so no request names a place to go. The answer is a 200 [{"authorization_url": ...}] with the
    transaction cookie, which the caller then opens. A body that does not
    parse, another member, or another return is a 400, a server without a
    Slack client a 404. *)
val start : t -> Authz_browser_request.request -> body:string -> Login_routes.answer

(** The transaction cookie and the query are what it reads: [state] once,
    and [code] or [error] once. [session_cookie] is read only to refuse a
    browser that came back signed in as another person
    ({!Slack_link_flow.Browser_of_another}), or with several session cookies,
    which name no one person: each is a 403. A linked account gets a 200 page that moves
    the browser to the screen the transaction returns to, so the next request
    is a same-site one that carries the session cookie. A refusal is a page
    with one sentence for its reason ({!Slack_link_failure}): a 409 for a
    Slack account that has a live link already, the person's own included.
    It links back to the screen of the transaction once the transaction
    opened, and to {!page_path} before. Every answer clears the transaction
    cookie. *)
val callback
  :  t
  -> transaction_cookie:string option
  -> session_cookie:Authz_browser_request.session_cookies
  -> query:(string * string) list
  -> Login_routes.answer

(** [body] is [{"link_id": ...}]. The answer is a 204, a 404 for an id that
    names no live link of this person (another person's link gets the same
    404), or a JSON [{"error": ...}]. *)
val unlink : t -> Authz_browser_request.request -> body:string -> Login_routes.answer

(** [body] is [{"code": ...}], a one-time code from the page's query. The
    answer is a 200 [{"keeper", "team_id", "slack_user_id"}]
    for a live code, which stays live ({!Slack_account.Link_codes.peek}), and
    a 404 [{"error": ...}] ({!Slack_link_failure.Code_not_live}) for any
    other text. The page shows these before the person confirms. *)
val code : t -> Authz_browser_request.request -> body:string -> Login_routes.answer

(** [body] is [{"code": ...}]. The code ends here
    ({!Slack_account.Link_codes.redeem}), and its account is linked to the
    person of the session. The answer is a 204, a 404 for a code that is not
    live, or the JSON failure of the link: a 409 for an account with a live
    link. A refused link spends the code. *)
val redeem : t -> Authz_browser_request.request -> body:string -> Login_routes.answer
