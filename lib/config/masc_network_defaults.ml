(** Network default constants — SSOT for ports and URLs.

    All hardcoded network defaults live here. Other modules reference
    these constants instead of inlining magic strings/numbers.

    @since 2.241.0 *)

(** Default port for the MASC HTTP server. *)
let masc_http_default_port = 8935

(** Default port as string (for env config fallback). *)
let masc_http_default_port_s =
  string_of_int masc_http_default_port

(** Default host for the MASC HTTP server. *)
let masc_http_default_host = "127.0.0.1"

(* Lives here rather than at the reader so [Env_config_snapshot] can name it
   instead of restating the number. Restating is how the operator surface came
   to report 128 while the server accepted 512 (#14143 raised the reader and
   left the snapshot). [Masc_network_defaults] is in the config layer, which
   the snapshot can reference and [Http_server_eio] cannot be. *)

(** Default concurrent-connection ceiling for the MASC HTTP server. *)
let masc_http_default_max_connections = 512

(** String form of {!masc_http_default_max_connections} for the env snapshot. *)
let masc_http_default_max_connections_s = string_of_int masc_http_default_max_connections

(** Default port for the dashboard's Vite dev server.  The request-authority
    boundary uses the corresponding origins below for explicit local
    cross-port development. *)
let vite_dev_default_port = 5173

(** Loopback dev-server origins for the Vite frontend on
    {!vite_dev_default_port}.  Ordered [127.0.0.1 → localhost → ::1]
    to match the historical CORS allowlist. *)
let vite_dev_default_origins =
  [
    Printf.sprintf "http://127.0.0.1:%d" vite_dev_default_port;
    Printf.sprintf "http://localhost:%d" vite_dev_default_port;
    Printf.sprintf "http://[::1]:%d" vite_dev_default_port;
  ]

(** Default port for OpenTelemetry OTLP HTTP exporter. *)
let otel_default_port = 4318

(** Whether OpenTelemetry span collection is on when nothing says otherwise.

    Named here rather than at the reader because the operator snapshot states
    this default too, and the two disagreed: the snapshot said "true" while
    [Otel_config.enabled] read false, so the surface an operator consults
    described a deployment they did not have. Both sides read this now. *)
let otel_default_enabled = false

(** Default URL for OpenTelemetry OTLP HTTP endpoint. *)
let otel_default_url =
  Printf.sprintf "http://localhost:%d" otel_default_port
