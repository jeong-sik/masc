(* A Slack account that Slack vouched for. A link of one lets
   it act as a masc person through a Slack app, so it never comes from a
   team id and a user id that a request wrote. *)

(** A Slack account, a team id and a Slack user id together, that Slack
    vouched for in one of two ways (RFC a-keeper-app-links-its-owners-slack-account,
    D1 and D5):

    - an ID token of Sign in with Slack ({!of_id_token});
    - the sender of a direct message that a Keeper app received over its
      Socket Mode connection, whose text was a live one-time code
      ({!Link_codes.redeem}, {!Owner_codes.redeem}).

    {!Authz_slack_link.link} and {!Authz_slack_link.register_owner} take only
    a value of this type. The type is abstract and these are its only makers,
    so a link route cannot build one from the parameters of a request. *)

type t

val team_id : t -> Authz_types.Slack_team_id.t
val slack_user_id : t -> Authz_types.Slack_user_id.t

(** The account an ID token named. *)
val of_id_token : Oidc_slack.verified_identity -> t

(** One-time codes that a signed-in person takes, to link the Slack account
    that sends one to a Keeper app (D2, D3).

    The person a code links to is fixed when the code is issued, from the
    signed-in session that asked: whoever sends the code by direct message
    only chooses the Slack account. A code handed to someone else links
    their Slack account to its taker, and gives them none of the taker's
    rights in masc (D4).

    The server keeps codes in memory only: a restart forgets every code, and
    the person takes a new one. A code has a reserved prefix and 32 lowercase hex characters
    ({!Random_id.hex} of 16 bytes). It lives for {!lifetime} from its issue,
    is used once, and is the only live code of its person: a new issue for
    the same person ends the one before. *)
module Link_codes : sig
  type store

  val create : unit -> store

  (** Ten minutes. *)
  val lifetime : Ptime.Span.t

  (** [issue store ~now ~person] gives a new code for [person], who must be
      the person of the signed-in session that asked for it. A person id
      that a request body carried must never reach here. *)
  val issue : store -> now:Ptime.t -> person:Authz_types.User_id.t -> string

  (** Detect a full link code anywhere in a message, even when expired,
      already used or sent by the wrong person. A prefix alone is ordinary
      text. Only a whole-message match may redeem a code. *)
  val is_link_code : string -> bool

  (** A used code: the person who took it, and the account that sent it. *)
  type redeemed =
    { person : Authz_types.User_id.t
    ; account : t
    }

  (** [redeem store ~now ~team_id ~slack_user_id text] ends the live code
      [text] and pairs its person with the account [(team_id,
      slack_user_id)]. [None] when no code by that text was issued, or it
      was used, replaced, or is past {!lifetime}. A code issued after [now],
      which a clock that went back shows, is not live at that [now], and
      stays for a later [now] within its lifetime. A link that then fails
      does not bring the code back.

      The account must be the sender of a direct message that a Keeper app
      received over its Socket Mode connection, the same value
      {!Slack_sender_access.decide} judges, and [text] that message's text.
      Only the Slack gateway calls this; no HTTP route reaches it. *)
  val redeem
    :  store
    -> now:Ptime.t
    -> team_id:Authz_types.Slack_team_id.t
    -> slack_user_id:Authz_types.Slack_user_id.t
    -> string
    -> redeemed option
end

(** One-time codes with which a person who manages a Keeper registers its
    Slack owner from that Keeper's own app (user decision 2026-12-22). A
    sign-in needs a login client of that app in the server's settings and a
    restart. A code needs neither.

    The Keeper, its app and the manager are fixed when the code is issued,
    from the signed-in session that asked, and whoever sends the code by
    direct message only chooses the Slack account. Unlike a link code, it is
    read by the one Keeper it was issued for, while its app stays the same.
    It has its own reserved prefix, lives for {!lifetime}, is used once, and
    is the only live code of its manager for that Keeper. A restart forgets
    every code.

    Whether the account becomes the owner is judged when the code is spent
    ({!Slack_link_flow.register_by_code}): a Keeper that has an owner keeps
    that owner, and a code whose session ended registers nobody. *)
module Owner_codes : sig
  type store

  val create : unit -> store

  (** Ten minutes. *)
  val lifetime : Ptime.Span.t

  (** [manager] must be the person of the signed-in [session] that asked, who
      may manage [engine_name], and [app] its verified app at that time. *)
  val issue
    :  store
    -> now:Ptime.t
    -> manager:Authz_types.User_id.t
    -> session:Authz_types.Session_id.t
    -> engine_name:Authz_types.Engine_name.t
    -> app:Oidc_login_transaction.Slack_link.installation
    -> string

  (** Detect a full owner code anywhere in a message, as
      {!Link_codes.is_link_code} does a link code. *)
  val is_owner_code : string -> bool

  (** A spent code: the manager it registers for, the session that took it,
      the app that received it, and the account that sent it. *)
  type redeemed =
    { manager : Authz_types.User_id.t
    ; session : Authz_types.Session_id.t
    ; app : Oidc_login_transaction.Slack_link.installation
    ; account : t
    }

  (** [redeem store ~now ~engine_name ~app ~slack_user_id text] ends the
      live code [text] of [engine_name] and pairs its manager with the
      account that sent it, [slack_user_id] of the app's workspace. [None] as
      {!Link_codes.redeem}, and for a code of another Keeper or of an app the
      Keeper no longer has. The account and [text] come from a direct message
      that [app] received. Only the Slack gateway calls this. *)
  val redeem
    :  store
    -> now:Ptime.t
    -> engine_name:Authz_types.Engine_name.t
    -> app:Oidc_login_transaction.Slack_link.installation
    -> slack_user_id:Authz_types.Slack_user_id.t
    -> string
    -> redeemed option

  (** Ends every live owner code in [text] without registering anyone, for a
      text that others could read. *)
  val withdraw : store -> now:Ptime.t -> string -> unit
end
