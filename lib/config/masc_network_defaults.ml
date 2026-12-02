(** Network default constants — SSOT for ports and URLs.

    All hardcoded network defaults live here. Other modules reference
    these constants instead of inlining magic strings/numbers.

    @since 2.241.0 *)

(** Default port for Ollama (OpenAI-compatible at /v1). *)
let ollama_default_port = 11434

(** OpenAI-compatible API path suffixes.  Shared by every local-runtime
    client/verifier/benchmark that concatenates [base_url] with a
    well-known endpoint — anchoring the path in one place avoids drift
    if the provider ever versions the API (e.g. [/v2/...]). *)
let openai_chat_completions_path = "/v1/chat/completions"

(** Version-free chat completions path for [Provider_config.t] construction.

    When [base_url] already carries a version segment (e.g. [/v1], [/v4]),
    the request path should not repeat it — the concatenation [base_url ^
    request_path] must produce exactly one version prefix.  This constant
    matches what the Agent Core's own [api_openai.ml] uses internally. *)
let chat_completions_path = "/chat/completions"

(** Default URL for Ollama. *)
let ollama_default_url =
  Printf.sprintf "http://127.0.0.1:%d" ollama_default_port

(** Ollama native API path for the running-models ("process status")
    endpoint.  Used by {!Tool_local_runtime_probe} (tool-level KV
    assessment). *)
let ollama_api_ps_path = "/api/ps"

(** Ollama native API path for text generation.  Used by the
    tool-level probe path that exercises a model end-to-end. *)
let ollama_api_generate_path = "/api/generate"

(** Ollama path for structured decisions (/v1/systemone: choice, noul and
    score questions answered with probabilities). Ollama Cloud serves the
    same path under https://ollama.com. *)
let ollama_systemone_path = "/v1/systemone"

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

(* The prefix of the route that serves a synthesized voice clip.

   Named because two of the places that spell it have to agree, and they live
   in different files: [Server_routes_http_routes_voice] registers the route
   under this prefix, and [Server_auth] lists the same prefix as publicly
   readable. A browser's <audio> element cannot put a bearer token in its
   request headers, so the unguessable filename token is the capability. If
   the two spellings drift, one direction breaks playback under strict auth
   and the other opens a path nobody meant to expose. Five more places build
   a URL from it. *)
let voice_audio_path_prefix = "/api/v1/voice/audio/"

(* The server-relative path a client fetches for the clip named by [token]. *)
let voice_audio_path token = voice_audio_path_prefix ^ token

let media_path_prefix = "/api/v1/media/"

let media_path token = media_path_prefix ^ token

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
