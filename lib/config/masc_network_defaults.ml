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

(** Default port for SearXNG local search. *)
let searxng_default_port = 8888

(* The default names what masc itself publishes ([searxng_published_host]):
   [localhost] may resolve to [::1] first, where a different program can
   answer on the same port (#43181 item 7). An instance that only listens on
   [::1] needs an explicit URL. *)
let searxng_default_url =
  Printf.sprintf "http://127.0.0.1:%d" searxng_default_port

(** The host address the SearXNG container is published on. An address and
    not [localhost], which can name [::1] first: a program listening on
    [::1:8888] answers [localhost:8888] while the container does not. *)
let searxng_published_host = "127.0.0.1"

let searxng_published_url =
  Printf.sprintf "http://%s:%d" searxng_published_host searxng_default_port
