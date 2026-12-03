(** Network default constants — SSOT for ports and URLs.

    All hardcoded network defaults live here. Other modules reference
    these constants instead of inlining magic strings/numbers.

    @since 2.241.0 *)

(** {1 Ollama defaults} *)

(** ["http://127.0.0.1:<ollama_default_port>"]. *)
val ollama_default_url : string

(** Ollama native API path for the running-models ("process status")
    endpoint. Used by {!Tool_local_runtime_probe}. *)
val ollama_api_ps_path : string

(** Ollama native API path for text generation. Used by the tool-level
    probe path that exercises a model end-to-end. *)
val ollama_api_generate_path : string

(** Ollama path for structured decisions (/v1/systemone). Used by
    {!Tool_local_runtime_systemone}; Ollama Cloud serves the same path. *)
val ollama_systemone_path : string


(** {1 OpenAI-compatible API paths} *)

(** [/v1/chat/completions]. *)
val openai_chat_completions_path : string

(** [/chat/completions] — version-free path for [Provider_config.t] where
    [base_url] already includes the version segment.  Matches the AGENT_CORE
    Agent Core's internal default in [api_openai.ml]. *)
val chat_completions_path : string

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

val voice_audio_path_prefix : string
(** ["/api/v1/voice/audio/"] — the prefix of the route serving a synthesized
    voice clip.

    Two callers have to agree on it from different files:
    {!Server_routes_http_routes_voice} registers the route under this prefix,
    and {!Server_auth} lists the same prefix as publicly readable. A browser's
    [<audio>] element cannot send a bearer token, so the unguessable filename
    token is the capability. Drift in one direction breaks playback under
    strict auth; drift in the other exposes a path nobody meant to serve. *)

val voice_audio_path : string -> string
(** [voice_audio_path token] is the server-relative path for one clip:
    {!voice_audio_path_prefix} followed by [token]. Callers that hand out an
    absolute URL prepend their own base. *)

val media_path_prefix : string
(** ["/api/v1/media/"] — the prefix of the authenticated route serving
    model-generated retained media by SHA-256 content token. *)

val media_path : string -> string
(** [media_path token] is {!media_path_prefix} followed by [token]. *)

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
