(* Answers the routes through which a signed-in person links
   a Slack account to themselves and unlinks it. A link these routes write
   lets that Slack account act as the person through a Slack app. *)

(** The Slack links of a person, from the browser (user decision
    2026-12-14):
    - [GET /auth/slack/link] ({!page_path}): the page. Its script reads the
      session; with none it sends the browser to the sign-in at [/] with a
      return path back here. With one it lists the person's live links, each
      with a button that unlinks it, and a button that starts a link when
      the server has a Slack client.
    - [GET /api/v1/auth/slack-links] ({!links_path}): the live links of the
      person of the session ({!list}).
    - [POST /auth/slack/link/start] ({!start_path}): {!start}.
    - [GET /auth/slack/link/callback] ({!callback_path}): {!callback}.
    - [POST /auth/slack/link/unlink] ({!unlink_path}): {!unlink}.
    - [POST /auth/slack/link/code] ({!code_path}): {!code}.
    - [POST /auth/slack/link/owner-code] ({!owner_code_path}): {!owner_code}.

    The start, the list and the unlink act through a browser session
    ({!Login_routes.acting}); the start and the unlink change something, so
    they come from this origin with the CSRF token of the session, as every
    route of a session does. The start answers JSON and the page navigates
    to Slack itself: a script request carries the CSRF header, and it
    cannot follow a redirect to another origin.

    Like {!Login_routes}, this module holds no HTTP type. No answer carries
    a token, a secret, a code or a Slack error. *)

(** Immutable client choices made at boot, with a shared cache of
    Slack's public issuer keys. *)
type slack =
  { clients : Slack_link_flow.clients
  ; cache : Oidc_slack_exchange.cache
  }

(** What the routes share. [slack] is [None] when [config.json] names no
    Slack client: the page and the list still answer, so a person can see
    and remove their links. Personal sign-in and callback are unavailable. *)
type t =
  { login : Login_routes.t
  ; slack : slack option
  ; installation : Authz_types.Engine_name.t -> Oidc_login_transaction.Slack_link.installation option
        (** A nonblocking read of the Keeper's verified app and workspace.
            Also called under the writer locks. [None] if unavailable. *)
  ; codes : Slack_account.Link_codes.store
        (** The one-time link codes, the same store in the whole server
            process: this module issues them, and the Slack gateway redeems
            the one a Keeper app receives by direct message. A code links
            whether or not [slack] is set. *)
  ; owner_codes : Slack_account.Owner_codes.store
        (** The one-time owner codes, shared with the Slack gateway in the
            same way. They too work whether or not [slack] is set. *)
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

(** ["/auth/slack/link/owner-code"]. *)
val owner_code_path : string

(** The page at {!page_path}. It holds no request data: its script reads the
    query and the session. [nonce] is the nonce of its script and sheet. *)
val page : nonce:Csp_nonce.t -> Login_routes.answer

(** [{"slack_links": [...], "connect": ...}]: each live link of the person
    of the session as [{"link_id", "team_id", "slack_user_id"}] in the order
    of their ids, and whether the server can start a link. The links come
    from the trusted snapshot that judged the session
    ({!Login_routes.acting_reading}). *)
val list : t -> Authz_browser_request.request -> Login_routes.answer

(** A manager starts registration with [{"keeper":"<engine>"}]. This
    seals the Keeper name, app ID and workspace from the verified
    installation and returns to its connection settings. It answers
    503 with code [slack_keeper_app_unavailable] without a verified app
    or [slack_keeper_login_unavailable] without a usable login client.
    Owner registration never uses the personal login configuration.
    A personal link takes an object with an optional ["return": "dashboard"]. The return names the screen the browser
    goes back to after the callback: the Slack tab of the dashboard
    ([/dashboard#/account/slack]) for ["dashboard"], and {!page_path} when it
    is absent. It is sealed as a closed choice
    ({!Oidc_login_transaction.Slack_link.return_to}) that {!Slack_link_page}
    maps to its constant paths, so no request names a place to go. The answer is a 200 [{"authorization_url": ...}] with the
    transaction cookie, which the caller then opens. A body that does not
    parse, another member, or another return is a 400. Personal sign-in
    without a shared Slack client is a 404. *)
val start : t -> Authz_browser_request.request -> body:string -> Login_routes.answer

(** The transaction cookie and the query are what it reads: [state] once,
    and [code] or [error] once. [session_cookie] is read only to refuse a
    browser that came back signed in as another person
    ({!Slack_link_flow.Browser_of_another}), or with several session cookies,
    which name no one person: each is a 403. A linked account gets a 200 page that moves
    the browser to the screen the transaction returns to, so the next request
    is a same-site one that carries the session cookie. A refusal is a page
    with one sentence for its reason ({!Slack_link_failure}): a 409 for a
    duplicate personal link. A Keeper registration may reuse its
    manager's own link. A changed app returns 503 and a mismatched
    workspace returns 403, both without writing a link.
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

(** [body] is [{}]. Gives the person of the session a one-time code to send
    a Keeper app by direct message from the Slack account to link
    ({!Slack_account.Link_codes.issue}): a 200
    [{"code": ..., "expires_at_ms": ...}]. A code taken before for the same
    person ends. Another body is a 400. *)
val code : t -> Authz_browser_request.request -> body:string -> Login_routes.answer

(** [body] is [{"keeper": "<engine>"}]. Gives the person of the session, who
    manages the Keeper, a one-time code to send that Keeper's own app by
    direct message ({!Slack_account.Owner_codes.issue}): the account that
    sends it becomes the Keeper's Slack owner. Unlike {!start}, it needs no
    Slack client. Answers as {!code}, with the end of the session when that
    comes first. Another body is a 400, a person who does not manage the
    Keeper gets a 403, and a Keeper without a verified app the 503 of
    {!start}. *)
val owner_code : t -> Authz_browser_request.request -> body:string -> Login_routes.answer
