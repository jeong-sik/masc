(* Runs a link of a Slack account from its start to the
   record that links it. A link it writes lets that Slack account act as the
   person through a Slack app. *)

(** A Slack account that a signed-in person links to themselves with Sign in
    with Slack (user decision 2026-12-14), from the start to the record.

    {!Slack_link_routes} calls {!start} for [POST /auth/slack/link/start]
    and {!callback} for [GET /auth/slack/link/callback]. The routes carry the
    sealed transaction in a cookie; this module never sees the cookie. The
    Slack gateway calls {!register_by_code} for an owner code.

    The transport, the clock and the draws are arguments. This module does no
    I/O of its own; the zone writes the link. *)

(** [shared] serves personal links only. Owner registration requires a
    client in [apps] keyed by the Keeper's verified Slack app ID. *)
type clients =
  { shared : Login_client.t option
  ; apps : (string * Login_client.t) list
  }

type start_error = Client_unavailable | Cookie_error of Oidc_login_transaction.start_error

(** What a start gives the route: the sealed transaction for the cookie, and
    where to send the browser. *)
type started =
  { sealed : Oidc_login_transaction.Sealed.t
  ; authorization_url : string
  }

(** Seals a Slack link of [person] started by their browser [session]. The
    account that is linked is the one the ID token names. *)
val start
  :  Oidc_login_transaction.t
  -> clients
  -> now:(unit -> Ptime.t)
  -> person:Authz_types.User_id.t
  -> session:Authz_types.Session_id.t
  -> return_to:Oidc_login_transaction.Slack_link.return_to
  -> (started, start_error) result

(** Why the browser that came back does not act for the person who started
    the link. *)
type unbound =
  | Session_inactive of Authz_session_state.inactive
      (** The session that started the link was signed out, replaced, or
          expired since. *)
  | Session_of_another
      (** The sealed session is not a session of the sealed person. Only a
          bug or a forged seal gets here. *)
  | Session_revocation_pending
  | Person_inactive  (** The person was disabled or deleted since the start. *)
  | Person_revocation_pending
  | Browser_of_another of Authz_types.User_id.t
      (** The callback carried the session cookie of another person. *)


(** What Slack sent the browser back with. *)
type answer =
  | Code of string
  | Refused
      (** An [error] parameter instead of a code: the person declined, or
          Slack refused the request. *)

type callback_error =
  | Refused_at_slack
  | Installation_changed
  | Workspace_differs
  | Zone_uncertain of Authz_zone.uncertain
  | Not_bound of unbound
  | Exchange_failed of Oidc_slack_exchange.error
  | Link_refused of Authz_slack_link.error

val callback_error_to_string : callback_error -> string

(** A callback whose transaction opened: whether the account was linked, and
    the screen the link started from, where the browser goes back either
    way. A transaction that does not open names no screen. *)
type opened =
  { return_to : Oidc_login_transaction.Slack_link.return_to
  ; linked : (unit, callback_error) result
  }

(** Registers the account that sent an owner code as the owner of
    [engine_name] ({!Authz_slack_link.register_owner}). The session that took
    the code must still act for its manager when the record is written, with
    the checks {!callback} makes of the session that started a sign-in: a
    code outlives neither a sign-out nor a revocation. An app that changed is
    {!Installation_changed}. The code is spent whatever this answers.
    [installation_matches] is a nonblocking local read, as [installation] of
    {!callback} is. *)
val register_by_code
  :  Authz_zone.t
  -> engine_name:Authz_types.Engine_name.t
  -> installation_matches:(unit -> bool)
  -> draw:(unit -> string)
  -> Slack_account.Owner_codes.redeemed
  -> (Authz_types.Slack_link_id.t, callback_error) result

(** The Keeper registration is valid only if the same verified app
    still serves the Keeper and the Slack identity belongs to its workspace.
    Opens the transaction with [state] first. For a code, it then checks on
    a trusted snapshot of the zone that the sealed session still acts for
    the sealed person, with the checks a browser session passes
    ({!Authz_browser_session.authenticate}) except the secret, which the
    callback cannot read. It checks the original installation, client
    selection, client ID and redirect URI before exchanging a code. The
    callback exchanges the code for the Slack account
    ({!Oidc_slack_exchange.identity}), checks the session again on a new
    snapshot, and links the account to the sealed person only if the
    session is still active at the record time.

    The first check avoids spending a code after logout. A second check
    catches changes during the exchange. The final guard runs with the
    writer locks held so that a session that ended while waiting for the
    writer cannot create a link or reserve a Keeper. An ordinary link
    refuses a duplicate. A Keeper registration may reuse this person's
    own live link after the dedicated sign-in. The zone checks the manager
    and first-owner constraints again while committing the record.
    [installation] must be a local read without blocking, yielding or
    taking locks because it too runs in the final guard.

    [browser] is the person whose session cookie came with the callback, if
    one came and acts; another person is {!Browser_of_another}. Slack sends
    the browser back with a cross-site navigation, which carries no
    [SameSite=Strict] cookie, so this is [None] in every browser that keeps
    that rule. *)
val callback
  :  installation:(Authz_types.Engine_name.t -> Oidc_login_transaction.Slack_link.installation option)
  -> get:Login_transport.get
  -> post:Login_transport.post
  -> Oidc_slack_exchange.cache
  -> Oidc_login_transaction.t
  -> Authz_zone.t
  -> clients
  -> now:(unit -> Ptime.t)
  -> draw:(unit -> string)
  -> browser:Authz_types.User_id.t option
  -> Oidc_login_transaction.Sealed.t
  -> state:string
  -> answer
  -> (opened, Oidc_login_transaction.open_error) result
