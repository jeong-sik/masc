(** Where an MCP server's authorization actually lives, asked rather than
    declared.

    An MCP server publishes its protected-resource metadata, which names the
    authorization server, which publishes its own. Two hops, both public, both
    unauthenticated (RFC 9728 and RFC 8414).

    Discovery supplies the endpoints and advertised resource scopes. The
    declaration can request a specific registration scope and token endpoint
    authentication method. A filed app has its own client and scopes. *)

type error =
  | Bad_mcp_url
      (** the [mcp_url] that was asked for is no {!Https_address.t}. It is a
          setting, so the text names the field and the rule and leaves the value
          out: an address can hold a password *)
  | Bad_authorization_server of string
      (** the address the MCP server names for its authorization server is no
          {!Https_address.t}, or has a query or a fragment *)
  | Transport of { url : string; detail : string }
  | Not_published of { url : string; status : int }
      (** the endpoint answered 404: the metadata document is genuinely absent,
          so the RFC 9728 §3 root fallback is worth trying *)
  | Rejected of { url : string; status : int }
      (** the endpoint answered a non-404 error (400/401/403/429/5xx…): it is
          reachable and answered, but refused this request. The document is not
          known to be absent, so "publishes no such metadata" would misread it *)
  | Malformed of { url : string; detail : string }
  | Issuer_mismatch of { url : string; expected : string; actual : string }
      (** RFC 8414 §3.3: the authorization-server metadata document named an
          [issuer] that does not match the advertised authorization server. *)
  | No_authorization_server of string
      (** the resource published metadata but named no authorization server *)

val error_to_string : error -> string

val issuers_equal : expected:string -> actual:string -> bool
(** Exact authorization-server issuer equality after trimming and removing a
    single trailing slash. Does not expand Entra [{tenantid}] templates; use
    this for persisted client/refresh/revocation issuer binding so a multi-tenant
    binding cannot be redirected to an arbitrary single tenant. *)

val callback_issuer_matches : expected:string -> actual:string -> bool
(** Whether RFC 9207 callback [actual] names the same authorization server as
    [expected]: {!issuers_equal}, or a concrete Microsoft Entra tenant issuer
    matching Entra's [{tenantid}] multi-tenant template issuer. *)

(** An endpoint the metadata may leave out. *)
type optional_endpoint =
  | Not_offered
  | Offered of Https_address.t
  | Unusable of string
      (** What the metadata says there, as it can be shown: it is no
          {!Https_address.t}, so nothing is sent to it. *)

type t = {
  resource : string;  (** the MCP endpoint this authorizes *)
  issuer : string;
  authorize_url : Https_address.t;
  token_url : Https_address.t;
  supports_public_cimd : bool;
      (** The authorization server advertises Client ID Metadata Documents
          and does not exclude a public client (token auth [none]). *)
  registration_url : optional_endpoint;
      (** RFC 7591 dynamic client registration. *)
  revocation_endpoint : optional_endpoint;
      (** RFC 7009 token revocation. Where it is not {!Offered}, a disconnect
          deletes the local copy and says why the provider was not asked. *)
  scopes_supported : string list;
  token_endpoint_auth_methods_supported : string list;
      (** RFC 8414 [token_endpoint_auth_methods_supported], empty when omitted. *)
  iss_parameter_supported : bool;
      (** RFC 9207 [authorization_response_iss_parameter_supported]. *)
  supports_pkce_s256 : bool;
      (** Absent S256 is disqualifying rather than a weaker default: without
          it the authorization code is bearer material in a redirect. *)
}

val takes_registrations : t -> bool
(** Whether a client can be registered: {!t.registration_url} is {!Offered}. *)

(** How discovery reads. Injected so the two hops can be exercised against
    recorded answers; the shapes here change when a provider changes them,
    and a test that needs the network cannot say when that happened. *)
type get = url:string -> (int * string, string) result

val http_get :
  ?user_agent:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  timeout_sec:float ->
  unit ->
  get
(** The production [get]: one request bounded by [timeout_sec] on [clock].
    When [user_agent] is supplied and non-blank, it overrides the default
    [User-Agent] header from {!Masc_http_client}. The only way to read a
    metadata document outside a test. *)

(** Outcome of asking the MCP endpoint for its [WWW-Authenticate] header.

    Connection-level failures ([Origin_unreachable]) are kept distinct from
    exchange-level non-answers ([Unanswered]): when the origin could not be
    reached at all (DNS/TCP/TLS/connect timeout or active connect backoff),
    falling back immediately to the computed well-known URL on the same origin
    would collide with the pool's connect backoff and mask the real failure. *)
type ask_outcome =
  | Answered of (string * string) list
  | Unanswered
  | Origin_unreachable of string

(** How the MCP endpoint is asked where its metadata is. Injected for the same
    reason [get] is -- the shape here is a provider's to change, and a test
    that needs the network cannot say when it did. *)
type ask = url:string -> ask_outcome

val ask_outcome_of_failure : Masc_http_client.failure -> ask_outcome
(** Classify a typed HTTP client failure from the unauthenticated [ask] probe
    into [Origin_unreachable] (short-circuit discovery) or [Unanswered]
    (fall back to the computed well-known URL). *)

val http_ask :
  ?user_agent:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  timeout_sec:float ->
  unit ->
  ask
(** The production [ask]: one unauthenticated request bounded by
    [timeout_sec] on [clock]. When [user_agent] is supplied and non-blank, it
    overrides the default [User-Agent] header from {!Masc_http_client}. *)

val discover :
  get:get -> ask:ask -> mcp_url:string -> unit -> (t, error) result
(** [discover ~mcp_url] finds where [mcp_url]'s protected-resource metadata
    is, reads it, then asks the authorization server it names for its own.

    Where the first document is comes from the server when it says: RFC 9728
    5.1 has an unauthenticated request answered with a WWW-Authenticate
    header naming it. Only when no header says so is the URL computed, with
    the well-known segment between the origin and the resource path as RFC
    9728 3 defines it.

    Both routes are needed rather than either alone. Measured across 41 live
    MCP servers on 2026-08-27: eleven name a location the computed URL does
    not reach, because they publish at the origin and serve MCP below it,
    and nine send no such header at all. *)
