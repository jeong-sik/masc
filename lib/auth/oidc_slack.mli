(* Decides which Slack account an ID token of Sign in with
   Slack names, and whether Slack issued it for this link. A wrong answer
   links a Slack account to a person who does not hold it, and that account
   then acts as the person through a Slack app. *)

(** Sign in with Slack, the OpenID Connect flow of Slack (user decision
    2026-12-14): the fixed addresses of Slack, and the check that turns an ID
    token into the Slack account it proves.

    The addresses are those of Slack's discovery document,
    [https://slack.com/.well-known/openid-configuration], read 2026-12-14.
    They are fixed here and the document is not read at run time: Slack
    names one issuer and these three addresses, and a link reads nothing
    from the network before the token exchange.

    {!verify} checks, in this order:
    - the signature and the expiry ({!Oidc_id_token_signature}, RS256 only,
      the algorithm the document lists);
    - [iss] is [https://slack.com];
    - [aud] is one string, the client ID of this installation. A list is
      refused: this installation asks for tokens with its own client ID only;
    - [nonce] is the nonce of the link transaction;
    - [https://slack.com/team_id] and [https://slack.com/user_id] are the ids
      of a Slack workspace and of a Slack user.

    [sub] is not read: Slack's examples do not give it the same value as
    [https://slack.com/user_id] in every case. [iat], [email] and the
    profile claims are not read either.

    No network. *)

(** [https://slack.com]. *)
val issuer : string

(** [https://slack.com/openid/connect/authorize]. *)
val authorization_endpoint : string

(** [https://slack.com/api/openid.connect.token]. *)
val token_endpoint : string

(** [https://slack.com/openid/connect/keys]. *)
val jwks_uri : string

(** A Slack account that an ID token proved: Slack signed the token with a
    key of its JWKS, for this client, for this nonce, and it had not
    expired. {!verify} is the only function that makes one. A link lets a
    Slack account act as a masc person ({!Authz_slack_link.link} takes it
    as {!Slack_account.of_id_token}), so a team id and a user id read from a
    request, a query, or a form can never name the account that is linked. *)
type verified_identity

val team_id : verified_identity -> Authz_types.Slack_team_id.t
val slack_user_id : verified_identity -> Authz_types.Slack_user_id.t

(** The constructors are listed in the order the checks run. *)
type error =
  | Signature_refused of Oidc_id_token_signature.error
  | Payload_not_an_object
  | Issuer_not_slack  (** [iss] is missing, not a string, or another value. *)
  | Audience_is_a_list
  | Audience_not_this_client  (** [aud] is missing, not a string, or another client ID. *)
  | Nonce_differs  (** [nonce] is missing, not a string, or another value. *)
  | Team_id_missing  (** [https://slack.com/team_id] is missing or not a string. *)
  | Team_id_invalid of Authz_id.error
  | User_id_missing  (** [https://slack.com/user_id] is missing or not a string. *)
  | User_id_invalid of Authz_id.error

val error_to_string : error -> string

(** [verify ~jwks ~now ~client_id ~nonce token] is the Slack account that
    [token] proves, checked against the JWKS document [jwks] at [now]. The
    first failed check is the result. The caller reads [token] from the
    answer of {!token_endpoint} and [jwks] from {!jwks_uri}, and bounds the
    size of both. *)
val verify
  :  jwks:string
  -> now:Ptime.t
  -> client_id:string
  -> nonce:string
  -> string
  -> (verified_identity, error) result
