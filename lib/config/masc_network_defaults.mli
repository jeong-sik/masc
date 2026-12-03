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

(** {1 OpenTelemetry} *)

val otel_default_enabled : bool
(** Whether OpenTelemetry span collection is on when nothing says otherwise.
    Named here rather than at the reader because the operator snapshot states
    this default too, and the two disagreed. *)

val otel_default_port : int

val otel_default_url : string
