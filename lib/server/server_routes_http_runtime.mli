(** Server_routes_http_runtime — runtime route handlers for the
    HTTP/1.1 listener (health / liveness / readiness / OPTIONS) +
    shared helpers used by sister route modules.

    Open'd by {!Server_routes_http_routes_frontend} and
    {!Server_routes_http_routes_activity} so all top-level
    bindings are part of the public surface.  The Http module
    alias stays private. *)

val is_dashboard_spa_deep_link : string -> bool
(** [is_dashboard_spa_deep_link path] returns [true] iff [path]
    is a dashboard SPA deep link that should be served by the
    SPA shell rather than rejected as 404.

    Two rules pinned at the contract seam:
    - starts with [/dashboard/]
    - NOT a [/dashboard/assets/] path (those have their own
      asset handler)

    A future "let's add /dashboard/api/..." route reopens this
    classification — pinning so the SPA fallback does not
    accidentally swallow API routes. *)

(** {1 JSON-RPC error envelope} *)

val json_rpc_error : Mcp_error_code.t -> string -> string
(** [json_rpc_error code message] returns the canonical
    JSON-RPC 2.0 error envelope as a string:
    [{"jsonrpc":"2.0","error":{"code":<code>,"message":"<msg>"},"id":null}].
    Delegates to {!Mcp_error_code.jsonrpc_error_body}.
    Message is `String.escaped`-quoted; callers must not pre-
    escape. *)

(** {1 Server uptime} *)

val server_start_time : float
(** Captured at module init via {!Unix.gettimeofday}.  The
    [/health] endpoint computes uptime as
    [now - server_start_time].  Pinned as a float because the
    health renderer formats with second precision (no micro). *)

val advertised_host_port :
  request_authority:Server_request_authority.authority -> string * int
(** [advertised_host_port ~request_authority] returns the
    [(canonical_host, port)] pair the server should advertise
    in JSON projections.  The authority was validated at request entry;
    this function never reads wire headers. *)

val advertised_base_url :
  request_authority:Server_request_authority.authority ->
  Httpun.Request.t ->
  string
(** [advertised_base_url ~request_authority request] returns the
    browser-visible HTTP(S) base URL.  Both scheme and authority come from the
    typed trusted request-entry value; untrusted forwarded headers are not
    scheme inputs. *)

(** {1 Discovery / status JSON} *)

val transport_json :
  request_authority:Server_request_authority.authority ->
  Httpun.Request.t ->
  Yojson.Safe.t
(** [transport_json ~request_authority request] returns the full transport status
    JSON (HTTP + protocol set).  Sub-projection used by
    {!make_health_json}'s [transport] field. *)

val agent_card_json :
  request_authority:Server_request_authority.authority ->
  Httpun.Request.t ->
  Yojson.Safe.t
(** [agent_card_json ~request_authority request] returns the public well-known MASC server
    card served from [/.well-known/agent.json].  This route is public
    discovery metadata; mutable operations still require normal tool auth. *)

(** {1 Health endpoints} *)

val health_path_diagnostics :
  unit -> Server_base_path_diagnostics.t
(** [health_path_diagnostics ()] resolves the base-path
    diagnostics for the [/health] response.  When the runtime
    state is initialised, reads the immutable snapshot returned by
    [Mcp_server.workspace_config]; otherwise falls back to the
    default base path computed from env. *)

val listener_of_protocol : Transport_metrics.http_protocol -> string
(** The [protocol.listener] label of a health body: the ALPN identifier of the
    protocol a request came on, ["http/1.1"] for {!Transport_metrics.H1} and
    ["h2"] for {!Transport_metrics.H2}. *)

val make_health_json :
  ?listener:string ->
  request_authority:Server_request_authority.authority ->
  Httpun.Request.t ->
  Yojson.Safe.t
(** [make_health_json ?listener ~request_authority request] measures the full health
    diagnostics and builds their JSON body.  [listener] defaults to ["http/1.1"];
    {!health_handler} passes {!listener_of_protocol} of the request's protocol, so
    a request that came over HTTP/2 reports ["h2"].  It reads every Keeper's files
    on the calling domain; {!make_health_response_json} runs it on a pool worker.

    {2 Top-level keys (operator-visible contract)}

    [status] / [server] / [version] / [release_version] /
    [build] / [protocol] (default + listener + supported list) /
    [transport] / [paths] / [uptime] /
    [sse_clients] / [startup] / [subsystems] / [gc] /
    [overall_status] / [operator_action_required] /
    [operator_action_reasons] /
    [keeper_fibers] / [fd_observation] / [fd_accountant] / [disk_observation] /
    [keeper_fleet_safety] / [publication_recovery_activation] /
    [keeper_reaction_ledger] / [keeper_terminal_effect_policy] /
    [keeper_observability_artifacts] / [paused_keepers] /
    [keeper_config_error_count] / [keeper_config_errors] /
    [keeper_config_unknown_key_count] / [keeper_config_unknown_keys] /
    [keeper_config_schema_status] / [keeper_config_schema_blocking] /
    [keeper_config_schema_terminal_reason] /
    [keeper_config_operator_action_required] / [auxiliary_startup] /
    [rocq_source_observation] / [section_timings].

    [section_timings] lists how many milliseconds each measured section of this
    response took. A section that raised carries [status = "error"] and its
    [error]; the others still answer.

    The Rocq section reports native watch coverage without watched paths.
    Read the verification query for source results.
    Health probes never open a checkout or run a verifier.

    [auxiliary_startup] records synchronous startup attempts. Its [returned]
    phase is not transport readiness or worker liveness. Private exceptions
    and backtraces never enter this projection. Full health also rolls up
    observed startup failures.

    [status] is the HTTP OK envelope/readiness status.  Full-health
    operator diagnostics are summarized by [overall_status],
    [operator_action_required], and [operator_action_reasons], so a live
    server can remain probe-OK while still surfacing degraded keeper fleet
    state at the top level.

    {2 paused_keepers contract}

    [paused_keepers.count] and [paused_keepers.names] are the union of
    registry-visible paused keepers and durable [.masc/keepers/*.json]
    metas with [paused = true].  The nested [registry_paused_*] and
    [durable_*] fields keep the two sources inspectable so a paused keeper
    removed from the live keepalive set does not disappear from [/health].
    [autoboot_enabled_*] and [details] expose durable pause state without
    changing it. [missing_pause_root_cause] is true when neither a typed latch
    nor a runtime blocker explains the pause. [read_error_count]
    surfaces corrupt durable meta instead of silently reporting a clean zero.

    {2 fd_observation and keeper_fleet_safety contract}

    [fd_observation] exposes the effective process [nofile] soft limit,
    currently open FD count when available, the host kernel file-table snapshot
    when available, and typed [EMFILE]/[ENFILE] observations. It never contains
    a projected fleet cost or admission decision.

    [fd_accountant] exposes observation scopes around spawn/HTTP/log activity:
    process FD open/limit readings, per-kind active operations, and typed OS
    resource-error counters. It never serializes or pre-admits those operations.

    [disk_observation] exposes the raw filesystem-space probe and typed [ENOSPC]
    count. It contains no free-space floor, cooldown, or admission decision.

    [keeper_fleet_safety] compares configured, unpaused autoboot-enabled
    keepers with the canonical executable keeper fiber count while separately
    reporting durable paused keepers via [paused_autoboot_enabled_*] and
    bootable keepers via [bootable_keeper_*].
    The canonical reaction capacity and its shortfall use only the shared owner
    execution snapshot's live [executable_keeper_fiber_count]. It reports
    [blocked] when autoboot-enabled keepers exist but no executable fiber
    remains, and [degraded] when live executable capacity is below
    [target_reaction_capacity_count]. Phase counts do not determine executable
    capacity. This builder supplies the registry phase snapshot. A current typed
    [Turn_configuration_error] cause on a non-paused Running entry with a
    failure observation also requires operator action, including manual
    Keepers outside the autoboot set. Existing blocked-health and blocker
    precedence rules still apply. [configuration_blocked_*] and
    [all_target_keepers_configuration_blocked] describe autoboot targets.
    [paused_autoboot_enabled_keeper_count] keeps operator-paused autoboot
    keepers visible without counting them as reaction-capacity targets.

    [keeper_reaction_ledger] summarizes recent durable stimulus -> reaction
    rows per keeper.  It reports [degraded] when a persisted stimulus has no
    later reaction/cursor/receipt row in the scanned window, making a stopped
    reaction chain visible without scraping keeper-local JSONL files. *)

val make_health_response_json :
  ?timing:Server_timing.t ->
  ?listener:string ->
  request_authority:Server_request_authority.authority ->
  Httpun.Request.t ->
  Yojson.Safe.t
(** [make_health_response_json ?listener ~request_authority request] renders
    the [/health] body of a requester the server gives a read of its state;
    {!health_handler} decides who that is.  By default it is the probe: what the
    process holds in memory, with no Keeper scan and no operator rollup.  When
    the request query contains [full=1] / [full=true], it measures
    {!make_health_json} for this request on a pool worker, so the answer takes as
    long as the Keeper files take to read.  Nothing is kept between requests.
    Optional [timing] records this request's work. *)

val make_health_response_body :
  ?listener:string ->
  request_authority:Server_request_authority.authority ->
  Httpun.Request.t ->
  string * (string * string) list
(** Shared H1/H2 health JSON body of a reader and request-local Server-Timing
    headers.
    Builds through {!make_health_response_json}, then serializes before emitting
    the header. [health_response] is the total JSON-builder duration;
    [json_serialize] follows it. A probe also names the parts of its
    [health_response]: [health_build_identity], [health_paths] and
    [health_dashboard_surface]. Full health names its parts in the body, in
    [section_timings]. These monotonic wall durations include suspension/rescheduling, and exclude work before the helper,
    compression, validators, and response writing. *)

val keeper_fleet_runtime_resolution_fields : unit -> (string * Yojson.Safe.t) list
(** [keeper_fleet_runtime_resolution_fields ()] returns the health/fleet
    safety subset projected into [/api/v1/dashboard/shell]'s
    [runtime_resolution].  It intentionally flattens
    [paused_keepers] to a count for the dashboard shell health chip while
    [/health] keeps the richer paused keeper object.  The
    [keeper_reaction_ledger] field keeps the same summary object as
    [/health] so the dashboard can render pending durable stimuli without a
    second endpoint.  [keeper_owner] mirrors the [/health] single-owner
    scheduling and durable operation component without polling a second
    endpoint.  [keeper_board_event_collection] mirrors the [/health] board
    scanner failure component so the shell can show a reactive-board ingestion
    fault without scraping logs or metrics.  [fd_accountant] is also projected here so the dashboard shell
    can show the same backpressure source as [/health] without scraping
    Otel_metric_store. *)

val keeper_fleet_runtime_resolution_tools_fields : unit -> (string * Yojson.Safe.t) list
(** The same full fleet observation as {!keeper_fleet_runtime_resolution_fields},
    including full paused details and the boot path's bootable set, except
    [keeper_reaction_ledger] is omitted for [/api/v1/dashboard/tools], whose
    consumers do not use it. No ledger read is performed. Full shell and full
    health retain that summary and its strict error/quarantine authority. *)

val keeper_fleet_runtime_resolution_light_fields :
  ?profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  unit -> (string * Yojson.Safe.t) list
(** Like {!keeper_fleet_runtime_resolution_fields}, but omits the
    reaction-ledger JSONL scan for the [/api/v1/dashboard/shell?light=true]
    header hot path.  It keeps [keeper_owner] because the projection is
    in-memory and cheap to read, and keeps
    [keeper_board_event_collection] because the failure snapshot is in-memory
    and cheap to read. *)

val full_health_requested : Httpun.Request.t -> bool

val multi_account_health_handler :
  base_path:string ->
  login:Login_routes.t ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit

val health_handler : Httpun.Request.t -> Http_reqd.t -> unit
(** Without a multi-account zone, serve the public probe. With a zone,
    the public response still omits source observations. Once the workspace
    is available the authenticated probe requires [Read_auth]. The full
    body requires [CanAdmin]. The listener comes from the protocol of
    [reqd]. Rejected credentials do not grant access to either private
    projection. *)

val liveness_handler : Httpun.Request.t -> Http_reqd.t -> unit
(** [liveness_handler request reqd] always responds [200] as
    soon as the HTTP accept loop is running.  Does NOT depend
    on server_state initialisation — Kubernetes / Railway
    liveness probe target.  Body: {!Server_health_public.liveness_json}, the
    same to every requester; no credential is read. *)

val readiness_handler : Httpun.Request.t -> Http_reqd.t -> unit
(** [readiness_handler request reqd] responds [200] only when a workspace is
    published and [Server_startup_state.state_ready] is [true], and [503]
    otherwise. The body is {!Server_health_public.readiness_json} on both,
    the same to every requester; no credential is read. The [503] body also
    names the boot step ({!Startup_progress.step}). Orchestrators
    (k8s, Railway) key off the [200] vs [503] distinction. *)

(** {1 Board} *)

val board_comment_request_of_query :
  offset:string option ->
  limit:string option ->
  (Board.Comment_page.request, Yojson.Safe.t) result
(** Parse [comment_offset] and [comment_limit] from an HTTP query. An absent
    offset reads the newest comments; explicit offset zero reads the oldest.
    Invalid or out-of-bounds values return a JSON 400 body. *)

val board_post_detail_json :
  reader:Masc_board_handlers.Board_access.reader ->
  ?comment_request:Board.Comment_page.request ->
  ?focused_comment:string ->
  config:Workspace.config option ->
  voter:string option ->
  reaction_actor:string option ->
  response_format:Server_board_post_response_format.t ->
  post_id:string ->
  unit ->
  [> `OK | `Not_found | `Bad_request | `Service_unavailable ] * string
(** [board_post_detail_json ~voter ~reaction_actor ~response_format ~post_id] returns
    [(status, json_string)] for [GET /api/v1/board/<post_id>].
    When [voter] is supplied, post/comment rows include vote state for
    that voter. [reaction_actor] independently selects the actor-aware
    reaction state and must come from authenticated credential identity,
    never a query parameter. When [config] is supplied, post rows include
    contributor-quality projection fields.

    [response_format] is decoded once at the HTTP boundary by
    {!Server_board_post_response_format.of_query}; unsupported wire values are
    rejected rather than silently projected as [nested].

    | Format | Shape |
    |---|---|
    | {!Server_board_post_response_format.Flat} | post fields + [comments] and [comment_page] siblings |
    | {!Server_board_post_response_format.Nested} | [{"post": ..., "comments": [...], "comment_page": {...}}] |

    [comment_page] carries offset, returned, total and next_offset. By default
    the page ends at the newest comment and contains at most 20; an explicit
    [comment_offset] begins at that oldest-first position. [comment_context]
    contains the same page plus its ancestors and the optional focused comment
    with its ancestors, resolved from this one read. [comment_revision] identifies
    the complete thread snapshot so clients can refuse mixed page generations.

    {2 Status / body}

    | Outcome | Status | Body |
    |---|---|---|
    | Post missing | [404 Not Found] | [{"error":"Post not found: <id>"}] |
    | Required source unavailable | [503 Service Unavailable] | error |
    | Offset past total | [400 Bad Request] | error and code |
    | Found | [200 OK] | per response_format |

    The post and its comments are read together under the Board store lock. *)

val board_sub_board_detail_prefix : string
(** Path prefix of [GET /api/v1/board/sub-boards/<id_or_slug>]. Both the
    HTTP/1 router and the HTTP/2 gateway match this prefix before the
    [GET /api/v1/board/<post_id>] arm, so a sub-board path never reaches the
    post handler. *)

val board_sub_board_detail_json :
  reader:Masc_board_handlers.Board_access.reader ->
  path:string -> [> `OK | `Bad_request | `Not_found | `Service_unavailable ] * Yojson.Safe.t
(** [board_sub_board_detail_json ~path] answers
    [GET /api/v1/board/sub-boards/<id_or_slug>] for both transports.

    | Outcome | Status | Body |
    |---|---|---|
    | Empty id after the prefix | [400 Bad Request] | [{"error":"sub_board_id is required"}] |
    | Unknown id or slug | [404 Not Found] | [{"error": <board error>}] |
    | Source unavailable | [503 Service Unavailable] | [{"error": <board error>}] |
    | Found | [200 OK] | {!Board.sub_board_to_yojson} |
    *)

val board_sub_board_error_status :
  fallback:([> `Service_unavailable ] as 'a) ->
  Masc_board_handlers.Board.board_error -> 'a
(** Preserve existing input-error statuses and return 503 for policy IO failure. *)

(** {1 OPTIONS} *)

val options_handler : Httpun.Request.t -> Http_reqd.t -> unit
(** [options_handler request reqd] handles [OPTIONS *] and
    [OPTIONS <path>] CORS preflights.  It responds [204 No Content], reflecting
    only origins admitted against the typed request authority, and always sets
    [content-length: 0]. *)
