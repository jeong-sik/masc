(** One Keeper's login, from the operator pressing a key to the tokens coming
    back.

    Two halves with a browser in the middle. {!start} asks the server where
    its authorization lives, selects or registers a client,
    builds the URL the operator opens, and holds what the second half will
    need. {!finish} is what the callback calls.

    It does not store anything. The tokens come back as a value and the
    caller writes them where a Keeper's credentials live, because that is a
    layer up from here: this library knows about an exchange, not about
    Keepers having secret directories. *)

type start_error =
  | Missing_app
  | Missing_app_secret
  | Discovery_failed of Keeper_oauth_discovery.error
  | Registration_failed of Keeper_oauth_registration.error
  | No_pkce_s256 of string
      (** The server publishes no S256 challenge method. Refused rather than
          downgraded: without PKCE the authorization code is bearer material
          sitting in a redirect, and a public client has no secret to fall
          back on. Carries the issuer, because that is what an operator
          would go look at. *)
  | No_registration of { issuer : string; unusable : string option }
      (** No usable client or registration endpoint. [unusable] describes the
          failed validation when the server provides an unusable endpoint. *)
  | Superseded_by_newer_start
      (** A later start for the same Keeper and provider was admitted while
          this one was still discovering or registering, and is already
          waiting for consent. This one is refused so it cannot retire the
          consent URL that later start returned. *)

val start_error_to_string : start_error -> string

val format_start_error :
  ?provider_label:string ->
  ?client_name:string ->
  ?redirect_uri:string ->
  start_error ->
  string
(** Format a {!start_error} with optional registration context ([provider_label],
    [client_name], [redirect_uri]) and status-specific next steps. *)

val validate_app :
  provider:Keeper_oauth_provider.t ->
  Keeper_oauth_client_store.App.t option ->
  (unit, start_error) result
(** Check the effective app after resolving saved fields. The settings
    form, listing and login use the same provider requirement. *)

type started = {
  authorize_url : string;  (** where the operator has to go *)
  state : string;
      (** Callback authority echoed by the provider; not a completion handle. *)
  attempt_id : string;
      (** Independently generated non-secret handle for authenticated status reads. *)
  client : Keeper_oauth_client_store.login_client;
      (** The client this login is using. When it is [Registered], it was
          registered by this call, for this login's redirect URI, and is not
          stored anywhere yet: the callback writes it beside the Keeper's
          tokens once the exchange completes. *)
}

val start :
  ?metadata_client_id:string ->
      (** The URL of the public MASC document listing this exact callback.
          Omit when it is unavailable or the operator requested a new
          registration. Used only if discovery supports public CIMD. *)
  discover:(mcp_url:string -> (Keeper_oauth_discovery.t, Keeper_oauth_discovery.error) result) ->
      (** How the provider's metadata is read. Production passes
          {!Keeper_oauth_discovery.discover} over its clock-bound transports;
          there is no default because the only one there could be is
          unbounded. *)
  register:
    (registration_url:Https_address.t ->
     client_name:string ->
     redirect_uri:string ->
     (Keeper_oauth_registration.registered, Keeper_oauth_registration.error) result) ->
  provider:Keeper_oauth_provider.t ->
  app:Keeper_oauth_client_store.filed_app option ->
      (** The app selected for this login, normally the result of
          {!Keeper_oauth_client_store.app_for_login}. Used as it
          is, and the login records which account's app it was. A required
          app or secret missing stops the login before discovery. When the
          app is optional and absent the login prefers CIMD, then fresh
          dynamic registration for [redirect_uri]. *)
  client_name:string ->
  redirect_uri:string ->
  keeper:string ->
  ?others:string list ->
      (** Other Keepers that are to use the login too. Only carried to
          {!finished}: whether they may is the caller's question, at both ends. *)
  account:Keeper_oauth_account.t ->
      (** Which of the Keeper's accounts at this provider the login is for. A
          newer start supersedes an older one only for the same account. *)
  pending:Keeper_oauth_pending.t ->
  now:(unit -> float) ->
      (** Read when the consent link is ready, after discovery and registration. *)
  ttl_sec:float ->
  unit ->
  (started, start_error) result

type finish_error =
  | Unknown_state
      (** No exchange is waiting on this state. A replayed callback, a
          callback that took longer than the window, or one meant for a
          server that has since restarted -- all of which are the same thing
          to whoever is looking at the browser, and none of which can be
          redeemed. *)
  | Exchange_failed of Keeper_oauth_flow.exchange_error
  | Cimd_rejected of
      { provider_id : string
      ; client_id : string
      ; error : Keeper_oauth_flow.exchange_error
      }
      (** The token endpoint rejected MASC's public Client ID Metadata Document
          URL with [invalid_client]. Callers can durably record this rejection
          so the next login automatically falls back to dynamic client
          registration. *)

val finish_error_to_string : finish_error -> string

(** What the provider said about how long this credential lasts, and whether
    it handed over the means to keep it.

    Three shapes rather than two optional fields: the combination is what an
    operator has to be told about, and a pair of options leaves every reader
    working out which of four pairings it is looking at. *)
type expiry =
  | Never
      (** No stated expiry and no refresh token. Nothing to renew and
          nothing that stops on its own -- it lasts until the provider
          revokes it. Slack issues this for an app without token rotation. *)
  | Renewable of { expires_at : float option; refresh_token : string }
      (** A refresh token came back, so the credential can be replaced
          before or after it lapses. [expires_at] is when to go early;
          absent means the provider named no moment, so renewal waits for a
          call to fail rather than a clock. *)
  | Expiring_without_renewal of float
      (** States an expiry and carries no way to renew. This one stops
          working at that moment and leaves nothing on disk to bring it
          back: the operator has to attach the provider again. The only
          shape here that ends in a Keeper losing a provider silently. *)

val expiry_warning : expiry -> string option
(** What to tell the operator about this shape, or [None] when there is
    nothing to say. Phrased for someone reading a page right after a login,
    who has to decide whether they are finished. *)

type finished = {
  keeper : string;
  provider_id : string;
  account : Keeper_oauth_account.t;
      (** The account the start named, not one read from the provider:
          masc does not learn which account the browser signed in as. *)
  issuer : string;
      (** Authorization server issuer discovered for this login (SEP-2352),
          stored beside the client binding so later renewals refuse a
          different issuer. *)
  access_token : string;
  expiry : expiry;
  client : Keeper_oauth_client_store.login_client;
      (** The client that redeemed the code. Its tokens are bound to it, so
          the caller records it beside them. *)
  others : string list;  (** As {!start} was given them. *)
}

val renewal_parts : expiry -> string option * float option
(** The refresh token and the moment the access token expires. *)

val finish :
  post:Keeper_oauth_post.t ->
      (** The token endpoint, clock-bound in production
          ({!Keeper_oauth_post.over_http}). *)
  ?iss:string ->
      (** Optional RFC 9207 [iss] parameter echoed by the provider callback. *)
  pending:Keeper_oauth_pending.t ->
  state:string ->
  code:string ->
  now:float ->
  unit ->
  (finished, finish_error) result
(** Redeem the code the callback carried, at the endpoint the first half was
    built from and naming the redirect URI it sent -- both read from the
    exchange being redeemed, so a callback cannot be finished against a
    different one than it started. *)
