(* Turns the code of a Slack link callback into the Slack
   account of a person. It sends the client secret, and the keys it keeps
   decide which signatures are believed. *)

(** The exchange with Slack of a link (user decision 2026-12-14): the
    authorization request, the token exchange, and the keys that check the ID
    token.

    The ID token comes only from the answer of the token endpoint, which the
    server reads itself. A token from the browser is never read. The access
    token of that answer is not read, kept or logged: the link needs only the
    account the ID token names.

    The transport is a pair of functions ({!Login_transport}), so this module
    does no I/O of its own and the tests answer for Slack. *)

(** The JWKS that was read, kept as long as its [Cache-Control] allows
    ({!Oidc_google_exchange.cache_lifetime_ms}). Reads and writes take a
    lock; the fetch runs outside it. *)
type cache

val cache : unit -> cache

(** [openid profile]. [openid] is the scope every Sign in with Slack asks
    for. [profile] is asked for as well because Slack's documentation shows
    the team and user claims only in a token of [openid], [profile] and
    [email], and does not say that [openid] alone carries them. [email] is
    not asked for: the link does not read it. *)
val scope : string

(** Where the start of a link sends the browser: {!Oidc_slack.authorization_endpoint}
    with [response_type=code], {!scope}, the client ID, the redirect URI, the
    state and the nonce of the transaction. [team_id] selects the verified
    Keeper workspace for sign-in. The callback must independently verify the
    workspace of the returned identity. No PKCE challenge:
    Slack does not document one for this flow, so the state, the nonce, and
    the sealed transaction cookie hold the flow together. *)
val authorization_url
  :  ?team_id:Authz_types.Slack_team_id.t
  -> Login_client.t
  -> state:string
  -> nonce:string
  -> string

type error =
  | Token_unavailable of string  (** The transport failed. *)
  | Token_refused of
      { status : int
      ; error : string option  (** The [error] member of the answer. *)
      }
      (** A status that is not 200, or a 200 with [ok: false]: Slack answers
          a refused code that way, with its reason in [error]. *)
  | Token_answer_malformed
      (** Status 200, and not an object with [ok: true] and an [id_token]
          string of at most {!Login_transport.max_answer_bytes}. *)
  | Keys_unavailable of string  (** The transport failed, or the status was not 200. *)
  | Identity_refused of Oidc_slack.error

val error_to_string : error -> string

(** The ID token of an answer of {!Oidc_slack.token_endpoint}. *)
val id_token_of_answer : Login_transport.response -> (string, error) result

(** The Slack account of the person who came back with [code]: the token
    exchange, then {!Oidc_slack.verify} at [now] with [nonce]. The JWKS comes
    from the cache while it is fresh at [now_ms]. If the cached JWKS has no
    key with the token's key ID, it is read once more, because Slack may
    rotate its keys; a JWKS read in this call is not read again. A JWKS that
    is not well formed is not kept. *)
val identity
  :  get:Login_transport.get
  -> post:Login_transport.post
  -> cache
  -> now:Ptime.t
  -> now_ms:int
  -> Login_client.t
  -> code:string
  -> nonce:string
  -> (Oidc_slack.verified_identity, error) result
