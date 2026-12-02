(** Network default constants — SSOT for ports and URLs.

    All hardcoded network defaults live here. Other modules reference
    these constants instead of inlining magic strings/numbers.

    @since 2.241.0 *)

(** {1 MASC HTTP server} *)

val masc_http_default_port : int

(** String form of {!masc_http_default_port} for env-config fallback. *)
val masc_http_default_port_s : string

val masc_http_default_host : string
(** Where the MASC HTTP server binds by default. *)

val masc_http_default_max_connections : int
(** Default concurrent-connection ceiling for the MASC HTTP server.

    Named here so the reader ({!Http_server_eio}) and the operator snapshot
    ({!Env_config_snapshot}) can share one number. They restated it
    independently until #14143 raised the reader to 512 and left the snapshot
    on 128. *)

(** String form of {!masc_http_default_max_connections} for the env snapshot. *)
val masc_http_default_max_connections_s : string

(** {1 Vite dev frontend} *)

(** Ordered [127.0.0.1 → localhost → [::1]] on {!vite_dev_default_port};
    matches the historical CORS allowlist. *)
val vite_dev_default_origins : string list

(** {1 SearXNG & OpenTelemetry} *)

val searxng_default_port : int
(** The port {!searxng_default_url} names, for a caller that publishes a
    container on it. *)

val searxng_default_url : string
(** The URL a client uses when nothing names one. It is the published
    address and not [localhost], which may resolve to [::1] where another
    program listens on the same port; it coincides with
    {!searxng_published_url} today. An instance that only listens on [::1]
    needs an explicit URL. *)

val searxng_published_host : string
(** The host address the SearXNG container is published on: [127.0.0.1], so
    nothing outside this computer reaches it. *)

val searxng_published_url : string
(** [searxng_published_host] and {!searxng_default_port} as a URL. It names
    the address and not [localhost], which may resolve to [::1] where another
    program listens on the same port. *)

val otel_default_enabled : bool
(** Whether OpenTelemetry span collection is on when nothing says otherwise.
    Named here rather than at the reader because the operator snapshot states
    this default too, and the two disagreed. *)

val otel_default_port : int

val otel_default_url : string
