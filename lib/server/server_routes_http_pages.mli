(** Server_routes_http_pages — static HTML / asset
    handlers + GraphQL playground.

    Reached three different ways depending on the
    consumer:
    - [include Server_routes_http_pages] in
      {!Server_routes_http} — facade re-export consumed
      indirectly by everyone who [open Server_routes_http]
      (server_h2_gateway / _routes_extra,
      server_runtime_bootstrap, bin/main_eio).
    - [open Server_routes_http_pages] in
      {!Server_routes_http_routes_frontend} — reaches
      the 5 handlers below unqualified.
    - [module Pages = Server_routes_http_pages] aliases
      in 4 sister routing modules + the test —
      production sister aliases are unused leftovers
      (cycle 223 unused-alias pattern).

    External surface:
    - {b Legacy dashboard handlers}
      ({!serve_dashboard_index},
      {!serve_dashboard_asset},
      {!serve_dashboard_static},
      {!serve_dashboard_root_file}).
    - {b GraphQL handlers + assets}
      ({!handle_graphql},
      {!handle_post_graphql},
      {!serve_playground_asset},
      {!graphql_playground_html},
      {!graphql_csp_header}).
    - {b Asset / file utilities}
      ({!asset_content_type},
      {!dashboard_etag_of_body},
      {!dashboard_index_cache_control},
      {!favicon_svg}).
    - {b Server-state helpers}
      ({!get_server_state_result}).
    - {b Misc} ({!serve_favicon}).

    Internal helpers stay private at this boundary
    ([handle_get_graphql], [graphql_headers] and the other unexported
    lets). *)

(** {1 GraphQL Playground assets} *)

(* The nonce decides which inline script a browser runs
   on this origin. Only {!Csp_nonce.draw} makes one. *)

val graphql_playground_html : nonce:Csp_nonce.t -> string
(** Renders the GraphQL Playground HTML with [nonce] on its boot script. *)

val graphql_csp_header : Csp_nonce.t -> string
(** Builds the [Content-Security-Policy] header value
    pinned to the GraphQL Playground asset set, threading
    the per-request nonce. *)

val serve_playground_asset :
  string -> Httpun.Request.t -> Http_reqd.t -> unit
(** Serves a GraphQL Playground static asset by name from the copy built
    into the binary, so it needs no assets directory. A name the binary does
    not carry answers 404. *)

val handle_graphql :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
(** Dispatches [GET /graphql] (read query execution with weak ETag / 304 when
    [?query=...] is present, JSON 400 when [?query=] is absent and [Accept]
    selects JSON without HTML/wildcard, or Playground HTML otherwise) and
    [POST /graphql] (query execution with [cache-control: no-store]),
    negotiating [application/graphql-response+json; charset=utf-8] vs.
    [application/json; charset=utf-8] per GraphQL-over-HTTP under
    {!Server_route.Ready_read_signed_in}. A query runs only for the caller
    that route's gate bound on the request fiber. With no bound caller the
    answer is 401 and no query runs.

    To a request that prefers [application/json], 400 means it did not run:
    one that ran answers 200, with its errors if it failed. The Dashboard
    relies on it when it sends a request answered 400 once more
    (dashboard/src/core/graphql-document.ts). *)

val handle_post_graphql :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
(** Handles [POST /graphql] body — captures the authenticated caller before
    reading the body asynchronously and invokes
    {!Graphql_api.handle_request_http}.
    With no bound caller it answers 401 without reading the body. *)

(** {1 Asset / file utilities} *)

val asset_content_type : string -> string
(** Returns the [Content-Type] for [name] based on its
    extension (.css / .js / .html / .svg / .png / etc.).
    Defaults to [application/octet-stream] for unknown
    extensions. *)

val dashboard_etag_hex_chars : int
(** Number of hex digest characters included in the
    dashboard index ETag. *)

val dashboard_etag_of_body : string -> string
(** Content-derived ETag digest for dashboard [index.html]
    response bytes, truncated to [dashboard_etag_hex_chars]. *)

val dashboard_index_cache_control : string
(** Cache-control header value for the dashboard index
    response: ["no-store, max-age=0, must-revalidate"]. *)

val favicon_svg : string
(** Inline SVG bytes for the [/favicon.svg] response. *)

(** {1 Legacy dashboard handlers} *)

val serve_dashboard_index :
  Httpun.Request.t -> Http_reqd.t -> unit
(** Serves the legacy dashboard's [index.html]. *)

val serve_dashboard_asset :
  headers:(string * string) list ->
  unavailable:(Http_reqd.t -> unit) -> string -> Httpun.Request.t -> Http_reqd.t -> unit
(** Serves one file of the dashboard bundle by its name in the bundle, with
    [headers] after those of caching and encoding. A file the bundle does not
    hold is a 404. [unavailable] answers when the bundle
    cannot give the file for another reason
    ({!Web_dashboard.asset_error_http_status}). Negotiated compression may
    suspend on the CPU pool; the response is written on the calling fiber. *)

val serve_dashboard_static :
  string -> Httpun.Request.t -> Http_reqd.t -> unit
(** {!serve_dashboard_asset} as the operator dashboard answers it: a bundle
    that cannot give the file is a 503 that points at the dashboard surface
    of [/health]. *)

(** A file the dashboard bundle keeps at its root under a fixed name, served
    at its own exact path below [/dashboard/]. *)
type dashboard_root_file =
  | Service_worker  (** [sw.js], the worker whose scope is [/dashboard/] *)
  | Web_app_manifest  (** [manifest.webmanifest] *)

val dashboard_root_file_path : dashboard_root_file -> string
(** [/dashboard/sw.js] or [/dashboard/manifest.webmanifest]. *)

val serve_dashboard_root_file :
  dashboard_root_file -> Httpun.Request.t -> Http_reqd.t -> unit
(** {!serve_dashboard_static} with the file's own content type and
    {!dashboard_index_cache_control}: the name stays when the content
    changes, so no copy may be kept. *)

(** {1 Server-state helpers} *)

val get_server_state_result :
  unit -> (Mcp_server.server_state, string) result
(** Returns [Ok state] when {!Server_auth.current_server_state}
    has been wired, [Error "server state not initialized"]
    otherwise.  Used by every handler that needs the
    runtime state to satisfy the request. *)

(** {1 Misc} *)

val serve_favicon : Httpun.Request.t -> Http_reqd.t -> unit
(** Serves [/favicon.svg] (inline SVG bytes from
    {!favicon_svg}). *)

module Graphql_transport_for_testing : sig
  val inline_encode_max_bytes : int
  (** Payload byte budget below which GraphQL HTTP encoding stays inline on the
      request fiber instead of hopping to the CPU domain pool. *)

  val is_small_graphql_json : ?budget:int -> Yojson.Basic.t -> bool
  (** O([budget]) upper-bound estimator deciding whether a JSON response can be
      serialized inline without blocking on large payloads. *)

  type compressed_cache

  val create_compressed_cache :
    max_entries:int ->
    max_total_bytes:int ->
    max_entry_bytes:int ->
    min_body_bytes:int ->
    unit ->
    compressed_cache

  val compress_with_cache :
    cache:compressed_cache ->
    accept_encoding:string option ->
    compress:
      (Http_response_payload.negotiated_encoding ->
       string ->
       string * (string * string) list) ->
    digest:Digest.t ->
    string ->
    string * (string * string) list

  val compressed_cache_stats : compressed_cache -> int * int
  (** [(entry_count, total_cached_bytes)] currently held by [cache]. *)
end
