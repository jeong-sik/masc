(* A Slack account that Slack vouched for. A link of one lets
   it act as a masc person through a Slack app, so it never comes from a
   team id and a user id that a request wrote. *)

(** A Slack account, a team id and a Slack user id together, that Slack
    vouched for in one of two ways (RFC a-keeper-app-links-its-owners-slack-account,
    D1 and D5):

    - an ID token of Sign in with Slack ({!of_id_token});
    - a message that a Keeper app received over its Socket Mode connection,
      whose sender got a one-time code that a signed-in person redeemed
      ({!Link_codes.redeem}).

    {!Authz_slack_link.link} links only a value of this type. The type is
    abstract and these two are its only makers, so a link route cannot build
    one from the parameters of a request. *)

type t

val team_id : t -> Authz_types.Slack_team_id.t
val slack_user_id : t -> Authz_types.Slack_user_id.t

(** The account an ID token named. *)
val of_id_token : Oidc_slack.verified_identity -> t

(** One-time codes for Slack accounts that wrote to a Keeper app.

    The server keeps them in memory only: a restart forgets every code, and
    the person writes to the Keeper app again for a new one. A code is 64
    lowercase hex characters ({!Random_id.hex} of 32 bytes). It lives for
    {!lifetime} from its issue, is used once, and is the only live code of
    its account: a new issue for the same account ends the one before. *)
module Link_codes : sig
  type store

  val create : unit -> store

  (** Ten minutes. *)
  val lifetime : Ptime.Span.t

  (** What a live code was issued for: the Keeper whose Slack app received
      the message, the account that wrote it, and the account's display
      name, when Slack gave one. The link page shows these before the
      person confirms (D4). *)
  type pending =
    { keeper : string
    ; account : t
    ; display_name : string option
    }

  (** [issue store ~now ~keeper ~display_name ~team_id ~slack_user_id] gives
      a new code for the account.

      The account must be the sender of a message that the Slack app of
      [keeper] received over its Socket Mode connection, the same value
      {!Slack_sender_access.decide} judges. A team id or a user id that an
      HTTP request carried must never reach here. *)
  val issue
    :  store
    -> now:Ptime.t
    -> keeper:string
    -> display_name:string option
    -> team_id:Authz_types.Slack_team_id.t
    -> slack_user_id:Authz_types.Slack_user_id.t
    -> string

  (** The live code [code], left live. [None] when no code by that text was
      issued, or it was used, replaced, or is past {!lifetime}. A code
      issued after [now], which a clock that went back shows, is not live
      at that [now], and stays for a later [now] within its lifetime. *)
  val peek : store -> now:Ptime.t -> string -> pending option

  (** The account of the live code [code], which ends with this call. [None]
      as for {!peek}. A link that then fails does not bring the code back. *)
  val redeem : store -> now:Ptime.t -> string -> t option
end
