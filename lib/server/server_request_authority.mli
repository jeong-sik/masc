(** Typed request-authority admission shared by HTTP/1.1 and HTTP/2.

    A request entry point classifies its authority exactly once against the
    configured listener/base-URL identities, rejects every non-[Single]
    result, and binds the admitted value for the lifetime of the request
    fiber.  The abstract [authority] is the admitted request context: it keeps
    the typed scheme and trust provenance alongside host/port so downstream
    origin/auth code cannot reconstruct either from raw headers. *)

type scheme =
  | Http
  | Https

type trust_class =
  | Configured_bind
  | Explicit_trusted_host
  | Webhook_tunnel_host
  | Office_editor_host
      (** [dashboard.office_editor_masc_url]: only the ONLYOFFICE server's
          signed requests come in by it. *)

val names_this_server : trust_class -> bool
(** Whether a link to this server may be built on the host. A host admitted for
    one purpose names no more than that purpose. *)

type authority
(** The admitted request context: typed scheme + admitted host/port + trust
    class, bound at classifiers and fiber binding sites. *)

type trust_policy

type trust_policy_error =
  | Malformed_bind_authority
  | Malformed_tls_authority

val make_trust_policy :
  bind_host:string ->
  bind_port:int ->
  https_port:int option ->
  explicit_base_url:Public_base_url.t option ->
  (trust_policy, trust_policy_error) result
(** Build the only live-request Host trust policy.  [bind_host]/[bind_port]
    are the actual listener identity, [https_port] is the TLS listener's port
    when one is open ([transport.https_port]), so [bind_host]:[https_port]
    over https is that listener's own identity, and [explicit_base_url] is
    the configured public identity (normally [transport.http_base_url]).  No
    request header is a trust-policy input. A wildcard bind host is
    represented by the configured loopback peer because wildcard addresses
    cannot be wire authorities. *)

val trust_policy_error_to_string : trust_policy_error -> string

val projection_context : trust_policy -> authority
(** Return the policy-owned context for background projections that have no
    wire request to classify.  The explicit public identity wins when present;
    otherwise the effective listener identity is used.  Consumers must not
    reconstruct this context from environment variables. *)

type classification =
  | Missing
  | Single of authority
  | Multiple
  | Malformed
  | Untrusted

type h2_classification =
  | H2_authority of classification
  | Unsupported_asterisk_form_options

exception Unbound_request_authority

val classify_http1_request :
  trust_policy:trust_policy -> Httpun.Request.t -> classification
(** Classify the case-insensitive HTTP/1.1 [Host] field set, then admit it only
    when it is the configured bind identity (HTTP), the TLS listener identity
    (HTTPS) or the explicit base-URL identity (whose HTTP(S) scheme is
    preserved). *)

val classify_h2_request :
  trust_policy:trust_policy -> H2.Request.t -> h2_classification
(** Classify HTTP/2 [:authority].  A same-authority [Host] field is accepted
    only as a cross-check; it is never used as the authority source.  Repeated
    [:authority], repeated [Host], an unsupported [:scheme], or a
    scheme-normalized mismatch is [Malformed].  A syntactically valid but
    unconfigured identity is [Untrusted].  Authority-free [OPTIONS *] is
    reported separately because MASC does not implement asterisk-form routing. *)

val of_host_port : host:string -> port:int -> (authority, [ `Malformed ]) result
(** Validate a trusted configured host/port through the same authority parser.
    This is for synthetic background requests, not wire admission. *)

val host : authority -> string
val port : authority -> int option
val port_or_default : authority -> int
(** Return the admitted explicit port or the typed scheme default (80/443).
    This is the only projection for consumers that require a concrete port;
    they must not re-read listener environment after admission. *)

val scheme : authority -> scheme
val scheme_to_string : scheme -> string
val listener_is_loopback : authority -> bool
(** Whether the actual configured listener is loopback-only. This provenance
    is captured before wildcard addresses are projected to local wire hosts. *)

val trust_class : authority -> trust_class
val rendered : authority -> string

(** Compare normalized host and effective port.  [http] and [https] apply
    their standard default ports; IPv4/IPv6 textual aliases are canonicalized
    during parsing. *)

type serialized_origin = Http_origin.t

val parse_serialized_origin :
  string -> (serialized_origin, [ `Malformed ]) result
(** Parse exactly one RFC 6454 HTTP(S) serialized origin.  The parser consumes
    the complete field value and rejects OWS, userinfo, path, query, fragment,
    trailing bytes, and non-HTTP(S) schemes. *)

val serialized_origin_host : serialized_origin -> string
val serialized_origin_to_string : serialized_origin -> string
(** Render a parsed serialized origin as ["http(s)://host[:port]"], omitting
    the scheme's standard default port. *)

val serialized_origin_equal :
  serialized_origin -> serialized_origin -> bool
(** Exact scheme/normalized-host/effective-port equality. *)

val is_public_dns_host : string -> bool
(** Whether a parsed host is a public DNS name suitable for a webhook URL. *)

val set_webhook_tunnel_origin :
  string -> (serialized_origin, [ `Malformed ]) result
(** Register the active scoped HTTPS tunnel origin for inbound webhooks.
    Accepts only a public [https://] multi-label DNS origin (rejecting
    [http://], loopback, unspecified, raw IP literals, userinfo, path, query,
    fragment, and surrounding whitespace). Requests admitted by this origin
    carry {!Webhook_tunnel_host} and are restricted at HTTP ingress to signed
    inbound webhook POSTs. *)

val current_webhook_tunnel_origin : unit -> serialized_origin option
val clear_webhook_tunnel_origin : unit -> unit

val serialized_origin_matches_authority :
  serialized_origin -> authority -> bool
(** Exact scheme/normalized-host/effective-port equality against the admitted
    request context.  Loopback aliases are deliberately not collapsed. *)

val is_loopback_sockaddr : Eio.Net.Sockaddr.stream -> bool
(** Whether a connected peer socket address is loopback ([127.0.0.0/8], [::1],
    IPv4-mapped loopback [::ffff:127.0.0.0/8], or a local Unix domain socket). *)

val with_current : ?peer_is_loopback:bool -> authority -> (unit -> 'a) -> 'a
(** Bind an admitted authority (and optional loopback-peer flag) to the current
    Eio request fiber. *)

val current : unit -> authority option
val current_exn : unit -> authority
(** Return the request-fiber authority or raise
    {!Unbound_request_authority}.  There is intentionally no raw-header or
    configured-host fallback. *)

val current_peer_is_loopback : unit -> bool
(** Whether the current request fiber was admitted from a loopback peer socket.
    Fails closed ([false]) when unbound. *)
