(** The authorization-code exchange, for one Keeper and one declared
    provider.

    Discovery supplies endpoint URLs. The login selects the registered
    client's scopes or the filed app's scopes. The provider declaration can
    also supply [authorize_params]. Every exchange uses PKCE S256. A client
    secret, when issued, travels in the token form body and stays out of the
    browser redirect.

    What it does not do: decide where tokens are stored, open a browser, or
    hold state between the two halves of the exchange. Those belong to the
    caller, which is the part that knows about Keepers. *)

type tokens = {
  access_token : string;
  refresh_token : string option;
      (** What the answer carried, not what the caller may assume. The two
          callers read absence differently: on a first exchange it means
          there is no way to renew, on a renewal it means the provider kept
          the one already on disk. Deciding which belongs to them. *)
  expires_at : float option;
      (** unix seconds, computed from the response's [expires_in]. Absent
          when the answer stated no expiry: RFC 6749 5.1 makes [expires_in]
          optional, and a token that never expires is a shape some providers
          issue rather than a malformed answer. Slack's is one, for apps
          without token rotation. *)
}

type pending = private {
  provider_id : string;
  keeper : string;
  account : Keeper_oauth_account.t;
      (** Which of the Keeper's accounts at this provider the login is for.
          Carried to the callback so the tokens land in that account's
          places, whichever account the browser signs in as. *)
  verifier : string;
      (** The PKCE verifier. Held only until the code comes back; it is what
          proves the code is being redeemed by whoever asked for it. *)
  state : string;
      (** Echoed by the provider on the callback. A callback carrying any
          other value is not the one this pending exchange asked for. *)
  redirect_uri : string;
      (** Where the authorize call said to come back to. Kept rather than
          taken again at redemption: the token endpoint compares the two,
          byte for byte, and a server whose advertised address changed
          between the halves would otherwise send a different one and be
          refused with a message about a redirect URI nobody typed. *)
  authorize_url : string;  (** where the operator has to go *)
}

val begin_authorization :
  provider:Keeper_oauth_provider.t ->
  discovered:Keeper_oauth_discovery.t ->
  client_id:string ->
  scopes:string list ->
      (** The selected client's scopes. Empty asks for the scopes the
          resource publishes. *)
  redirect_uri:string ->
  keeper:string ->
  account:Keeper_oauth_account.t ->
  pending
(** Start an exchange. Generates a PKCE verifier and a state value from the
    process crypto source and builds the URL the operator opens.

    Nothing is stored: the caller holds the returned [pending] until the
    callback arrives, and a caller that loses it has to start again -- which
    is the correct outcome, because a code that arrives with no verifier to
    match it cannot be proven to belong to this request. *)

(** Structured RFC 6749 §5.2 token endpoint error code. *)
type oauth_token_error =
  | Invalid_request
  | Invalid_client
  | Invalid_grant
  | Unauthorized_client
  | Unsupported_grant_type
  | Invalid_scope
  | Other_token_error of string

val oauth_token_error_to_string : oauth_token_error -> string

type token_error_detail = {
  oauth_error : oauth_token_error option;
  description : string option;
  raw_summary : string;
}

val parse_token_error_body : string -> token_error_detail
(** Parse an RFC 6749 §5.2 JSON error object when present and return a bounded,
    HTML-stripped, control-character-stripped UTF-8 summary of the body. *)

type exchange_error =
  | Transport of string  (** the request did not complete *)
  | Provider_rejected of { status : int; body : string }
      (** the provider answered, and said no. The body is kept because
          providers put the reason there and an operator needs to read it.

          Recognised by the RFC 6749 5.2 ["error"] member rather than by the
          status alone: Slack's token endpoint refuses a code with 200 and
          an error member, and reading the status would file that under
          [Malformed_response] -- a parsing bug to go looking for instead of
          a reason the server already gave. *)
  | Malformed_response of string
      (** the provider answered with something this cannot read *)
  | State_mismatch
      (** the callback echoed a state that is not this exchange's *)
  | Issuer_mismatch of { expected : string; actual : string }
      (** RFC 9207: the callback carried an [iss] parameter that does not
          match the discovered authorization server. *)
  | Missing_issuer of string
      (** RFC 9207: the authorization server advertised
          [authorization_response_iss_parameter_supported = true] and the
          callback omitted [iss]. *)

val is_invalid_client : exchange_error -> bool
(** [true] when [error] is a provider rejection whose RFC 6749 §5.2 error code
    is [invalid_client]. *)

val is_invalid_grant : exchange_error -> bool
(** [true] when the provider refused with [invalid_grant] (RFC 6749 §5.2). From
    a renewal it says that the refresh token is expired, revoked or spent, so
    only a new login helps. From a login it is about that login's code. *)

val exchange_error_to_string : exchange_error -> string

val select_token_auth_method :
  ?preferred:Keeper_oauth_provider.token_endpoint_auth_method ->
  discovered:Keeper_oauth_discovery.t ->
  client_secret:string option ->
  unit ->
  Keeper_oauth_provider.token_endpoint_auth_method
(** Choose the token endpoint authentication method for a request.
    With no secret, returns [Public_client]. With a secret, honors an explicit
    [Client_secret_basic] or [Client_secret_post] preference; otherwise selects
    [Client_secret_basic] when the server advertises it without
    [client_secret_post], else [Client_secret_post] (preserving form-body
    compatibility when discovery omits [token_endpoint_auth_methods_supported]). *)

val verify_callback_iss :
  discovered:Keeper_oauth_discovery.t ->
  allow_missing_iss:bool ->
  string option ->
  (unit, exchange_error) result
(** RFC 9207 §2.4 callback [iss] check. A present [iss] (including an empty or
    blank value) must match [discovered.issuer]; an absent [iss] is rejected
    only when [discovered.iss_parameter_supported && not allow_missing_iss]. *)

(** How the exchange reaches the provider. Injected so the token-endpoint
    contract can be exercised against recorded answers rather than a live
    provider: a test that needs network is a test that does not run. *)
type post =
  url:string -> headers:(string * string) list -> body:string ->
  (int * string, string) result

val http_post :
  ?user_agent:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  timeout_sec:float ->
  unit ->
  post
(** The production transport: one request to the token endpoint, bounded by
    [timeout_sec] on [clock]. When [user_agent] is supplied and non-blank, it
    sets [User-Agent] unless the caller already supplied one; otherwise
    {!Masc_http_client}'s default [User-Agent] applies. The only way to reach a
    provider outside a test; it cannot be built without a clock. *)

val complete :
  post:post ->
  ?client_secret:string ->
      (** Sent via [client_secret_post] or HTTP Basic ([client_secret_basic])
          according to [auth_method] and discovered metadata. Absent rather
          than empty when registration issued no secret. *)
  ?auth_method:Keeper_oauth_provider.token_endpoint_auth_method ->
  ?iss:string ->
      (** Optional RFC 9207 [iss] parameter from the callback query string. *)
  ?allow_missing_iss:bool ->
      (** When [true], permits an absent [iss] even if the server advertised
          [authorization_response_iss_parameter_supported = true]. A present
          mismatched [iss] is still rejected. Defaults to [false]. *)
  discovered:Keeper_oauth_discovery.t ->
  client_id:string ->
  pending:pending ->
  code:string ->
  state:string ->
  now:float ->
  unit ->
  (tokens, exchange_error) result
(** Redeem the code the callback carried. [state] and optional RFC 9207 [iss]
    are checked against the pending exchange before anything is sent. *)

val refresh :
  post:post ->
  ?client_secret:string ->
  ?auth_method:Keeper_oauth_provider.token_endpoint_auth_method ->
  discovered:Keeper_oauth_discovery.t ->
  client_id:string ->
  refresh_token:string ->
  now:float ->
  unit ->
  (tokens, exchange_error) result
(** Exchange a refresh token for a new access token.

    A provider that rotates refresh tokens returns a new one, and the caller
    has to store it: the one just used may already be spent. *)

val needs_renewal : provider:Keeper_oauth_provider.t -> expires_at:float -> now:float -> bool
(** Whether an access token is inside its declared renewal window. A turn
    that starts here should exchange first rather than begin a call that
    expires partway. *)

type revoke_error =
  | Revoke_transport of string  (** the request did not complete *)
  | Revoke_rejected of { status : int; body : string }
      (** the endpoint answered and said no, or answered something that is not
          a success *)

val revoke_error_to_string : revoke_error -> string

val revoke :
  post:post ->
  ?client_secret:string ->
  ?auth_method:Keeper_oauth_provider.token_endpoint_auth_method ->
  url:string ->
      (** the server's revocation endpoint, from
          {!Keeper_oauth_discovery.revocation_endpoint}. Taken as an argument
          rather than read from the discovery record so a caller that has no
          endpoint to offer says so itself instead of turning absence into a
          failed call. *)
  client_id:string ->
  token:string ->
  token_type_hint:string ->
      (** RFC 7009 token_type_hint, refresh_token or access_token. A hint
          only: a server that does not recognise it ignores it, so the wrong
          one is a slowdown, not an error. *)
  unit ->
  (unit, revoke_error) result
(** Ask the authorization server to forget one token (RFC 7009).

    Best effort by construction: a provider that publishes no revocation
    endpoint, or refuses the request, cannot be made to forget by this
    process, and the caller reports that outcome rather than pretending the
    local deletion was the whole act. *)
