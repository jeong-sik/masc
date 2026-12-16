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

val exchange_error_to_string : exchange_error -> string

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
      (** Sent in the form body when registration returned one. Absent rather
          than empty when it did not: a server that issued no secret refuses
          a redemption carrying an empty one. *)
  discovered:Keeper_oauth_discovery.t ->
  client_id:string ->
  pending:pending ->
  code:string ->
  state:string ->
  now:float ->
  unit ->
  (tokens, exchange_error) result
(** Redeem the code the callback carried. [state] is what the callback
    echoed, checked against the pending exchange's own before anything is
    sent. *)

val refresh :
  post:post ->
  ?client_secret:string ->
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
