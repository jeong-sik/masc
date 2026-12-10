(** Server Auth — HTTP token / loopback / origin enforcement and the
    [with_*_auth] handler combinators used by [bin/main_eio.ml] routes.

    Centralises the policy that determines (a) whether a request is from
    a verified internal keeper subprocess, (b) which agent name applies
    for permission gating, (c) whether an origin is loopback-dev safe,
    and (d) which CORS headers go on each response.  Every public route
    handler should run through one of the [with_*_auth] wrappers
    rather than reimplementing token / origin checks. *)

(** {1 Trim / parse helpers} *)

type agent_quota = Exempt_observation | Metered_operation
val read_request_quota : Httpun.Method.t -> agent_quota
val check_agent_rate_limit :
  quota:agent_quota -> Httpun.Request.t -> Http_reqd.t -> (unit, unit) result
(** Consumes the caller's agent operation bucket when [quota] is
    [Metered_operation]; on refusal the 429 response is already written and
    [Error ()] is returned. *)
(** For an already classified read endpoint, GET/HEAD use the ingress IP
    limiter without consuming the agent operation bucket. Other methods stay
    metered. This does not grant read authorization. *)

val trim_opt : string option -> string option
(** Trim a [string option]; collapses [Some ""] to [None]. *)

(** {1 Bind host / loopback classification} *)

val is_loopback_host : string -> bool
val is_unspecified_host : string -> bool

(** {1 Token / agent extraction from requests} *)

val auth_token_from_request : Httpun.Request.t -> string option
(** Token from [Authorization: Bearer …] on the request. *)

val request_carries_auth_credential : Httpun.Request.t -> bool
(** Whether the request presents either supported credential header, including
    an empty or malformed value. This presence check lets optional-auth routes
    distinguish a genuinely anonymous request from a credential that must fail
    closed during parsing or validation. *)

val mcp_stream_kind : Httpun.Request.t -> ([ `Agent_stream | `Observer ], unit) result

val authorization_header_name : string
(** [authorization]: the header field of a bearer. *)

val internal_token_header_name : string
(** [x-masc-internal-token]: the header field of an internal token. *)

val request_carries_query_credential : Httpun.Request.t -> bool
(** Whether the request carries a credential in its query string where the
    server reads one: the [token] of an observer stream ([/mcp] with
    [sse_kind=observer], [/events/presence]) or of the IDE LSP upgrade. An
    empty token counts. Multi-account mode reads none of them
    ([Authz_browser_request.request.query_credential]). *)

val ide_lsp_upgrade_path : string
(** Route of the IDE language-server WebSocket. The upgrade carries its
    credential in a header; a [token] in its query is only detected
    ({!request_carries_query_credential}). *)

val mcp_path : string
(** The MCP transport route, shared with its registrations so a rename
    cannot silently stop admitting observer query tokens. *)

val presence_events_path : string
(** The presence-events route, shared with its registration for the same
    reason. *)

val play_page_path : string
(** [/play], the page an invite link opens. A public read path: the page
    carries no data and sends the link's bearer on every request it makes. *)

val agent_from_request : Httpun.Request.t -> string option
(** Caller-declared agent name from the request (header / query). *)

(** {1 Dashboard actor identification} *)

val request_actor_hint : Httpun.Request.t -> string option
(** Caller-supplied actor hint for dashboard audit attribution. *)

type dashboard_actor_resolution =
  | Authenticated_actor of string
      (** The actor of the caller the gate admitted. *)
  | Anonymous_actor_hint of string option
      (** Caller-supplied hint on a request that carries no credential.
          Public dashboard reads deliberately preserve this namespace. *)

val dashboard_actor_resolution_for_request :
  Httpun.Request.t -> dashboard_actor_resolution
(** The caller the gate admitted, or the hint of an anonymous request. A
    request that carries a credential reaches its handler only once the gate
    has admitted it. *)

val dashboard_actor_for_request : Httpun.Request.t -> string option
(** Project a dashboard actor from {!dashboard_actor_resolution_for_request}.
    This is actor attribution, not endpoint authorization. *)

val sanitized_dashboard_actor_for_request : Httpun.Request.t -> string option
(** [dashboard_actor_for_request] piped through
    [sanitize_dashboard_actor_name]. *)

(** {1 Origin / CORS} *)

type configure_error = Already_configured

val configure : Server_auth_config.t -> (unit, configure_error) result
(** Install the boot-resolved authorization policy before request handlers are
    constructed. Reinstalling the identical policy is an idempotent no-op so a
    transient socket-bind retry can repeat bootstrap; a different policy is
    rejected for the process lifetime. Request handlers cannot turn it into a
    runtime control channel. *)

val configure_error_to_string : configure_error -> string

type browser_origin_admission =
  | Same_origin
  | Allowed_dev_origin
  | Rejected

type request_origin_admission =
  | Missing_origin
  | Single_origin of
      { origin : string
      ; admission : browser_origin_admission
      }
  | Multiple_origins
  | Malformed_origin

val classify_request_origin :
  request_authority:Server_request_authority.authority ->
  Httpun.Request.t ->
  request_origin_admission
(** Classify the full case-insensitive [Origin] field set.  Exactly one field
    is parsed as one complete HTTP(S) serialized origin; repeated fields and
    partially consumed values are distinct fail-closed outcomes. *)

(** {1 Auth-error wire format} *)

val http_status_of_auth_error :
  Masc_domain.masc_error ->
  [> `Bad_request
  | `Conflict
  | `Forbidden
  | `Not_found
  | `Service_unavailable
  | `Unauthorized
  ]
(** HTTP status to return for a given [Masc_domain.masc_error]. The .ml
    matches every constructor (mirroring [Masc_error.code]). The signature
    stays row-polymorphic so callers can narrow to [Httpun.Status.t] or
    [H2.Status.t] at the use site — both protocols include these six
    tags. A system I/O failure, and a store too contended to answer
    ([LockContention]), answer [`Service_unavailable]: both are retryable
    server-side failures, not bad requests. *)

val current_server_state : unit -> Mcp_server.server_state option
(** Return the currently published process-wide server state snapshot. *)

val ready_server_state : unit -> Mcp_server.server_state option
(** Return the published state only after the startup readiness barrier. Both
    [/health/ready] and public HTTP admission use this same condition. *)

val publish_server_state : Mcp_server.server_state -> unit
(** Atomically publish the initialized process-wide server state. *)

val clear_server_state : unit -> unit
(** Atomically remove the process-wide server state during shutdown/reset. *)

val get_origin : Httpun.Request.t -> Httpun.Headers.value
(** Return the one syntactically valid serialized [Origin], or ["*"] when the
    field is absent.  Raises [Invalid_origin_header] for repeated or malformed
    fields; live request entry points reject those cases before routing. *)

exception Invalid_origin_header

val public_read_cors_origin_opt :
  request_authority:Server_request_authority.authority ->
  Httpun.Request.t ->
  Httpun.Headers.value option
(** Origin to echo back on public-read CORS responses after comparison with the
    admitted authority; [None] when the request is not eligible. *)

val cors_headers : string -> (string * string) list
(** Build a CORS header set for [origin]. *)

val admitted_cors_headers : Httpun.Request.t -> (string * string) list
(** CORS header set for an HTTP response after running [Origin] through
    authority admission; unadmitted or absent origins receive only
    [vary: Origin]. *)

val respond_json_with_cors :
  ?status:Httpun.Status.t ->
  Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Send a JSON body with CORS headers attached. *)

val respond_json_value_with_cors :
  ?status:Httpun.Status.t ->
  Httpun.Request.t -> Http_reqd.t -> Yojson.Safe.t -> unit
(** Send a structured JSON body with CORS headers attached. *)

val public_read_cors_headers :
  Httpun.Request.t -> (string * Httpun.Headers.value) list
(** Header set for public-read responses (looser than the protected
    route policy). *)

val respond_public_read_json_value :
  ?status:Httpun.Status.t ->
  Httpun.Request.t -> Http_reqd.t -> Yojson.Safe.t -> unit
(** Structured public-read JSON responder. *)

val respond_no_store_json_value :
  ?cors:(string * Httpun.Headers.value) list ->
  ?status:Httpun.Status.t ->
  Httpun.Request.t -> Http_reqd.t -> Yojson.Safe.t -> unit
(** {!respond_public_read_json_value} for bodies that must not be cached:
    adds [cache-control: private, no-store]. [cors] replaces the public-read
    headers computed from the request. *)

val auth_error_json : Masc_domain.masc_error -> string
(** Render a public auth error as the standard JSON envelope. Credential store
    outages have a fixed message and code. *)

val auth_error_headers :
  status:Httpun.Status.t -> cors:(string * string) list -> (string * string) list
(** Shared HTTP/1 and HTTP/2 headers for generic auth errors. Unauthorized
    responses receive a plain Bearer challenge; MCP resource metadata is added
    only by MCP transport responders. *)

val auth_error_cors_headers : Httpun.Request.t -> (string * string) list
(** The CORS headers an auth-error response carries, for either protocol.

    The origin goes through admission: an admitted one is reflected, and
    anything else — absent, rejected, multiple, malformed — gets [vary: Origin]
    and nothing more. H1 used to reflect [get_origin] instead, which answers
    ["*"] with no Origin present and raises on a malformed one, so the same 401
    left the server with different CORS headers depending on the protocol
    (#28166). *)

val auth_refusal_response :
  protocol:string ->
  path:string ->
  Masc_domain.masc_error ->
  [> `Bad_request
  | `Conflict
  | `Forbidden
  | `Internal_server_error
  | `Not_found
  | `Service_unavailable
  | `Too_many_requests
  | `Unauthorized ]
  * string
(** Log the refusal and any credential store diagnostic, and return the public
    status and body. Every responder that
    answers a refusal — the h1 responder, the h2 gateway, and the h2 route
    dispatcher — builds its response from here, so a refusal cannot be answered
    without a line. The status stays row-polymorphic so each protocol narrows
    it to [Httpun.Status.t] or [H2.Status.t] at the use site. *)

val respond_auth_error :
  Httpun.Request.t -> Http_reqd.t -> Masc_domain.masc_error -> unit
(** Compose [http_status_of_auth_error] + [auth_error_json] + generic Bearer
    challenge + CORS, and log the refused path and status once for both
    protocols. *)

val log_auth_refusal : protocol:string -> path:string -> status:int -> unit
(** Log a refused request's endpoint and status. The raw bearer is never
    logged. *)

val auth_refusal_details : protocol:string -> path:string -> status:int -> Yojson.Safe.t
(** The structured details [log_auth_refusal] emits: the protocol, the refused
    path and the status. *)

val auth_refusal_message : protocol:string -> path:string -> status:int -> string
(** The human-readable line [log_auth_refusal] emits. *)

val agent_rl_key_of_request : Httpun.Request.t -> string option
(** Extract a per-agent rate-limit key from the request.  Prefers the
    bearer token (SHA-256 prefix) over the declared agent-name header.
    Returns [None] for anonymous requests. *)

(** {1 Handler combinators}

    Each [with_*_auth] takes a handler that expects an authorised
    [server_state] and returns a [Httpun] handler.  Failure paths emit
    a structured auth error via [respond_auth_error].  All combinators
    apply per-agent rate limiting after successful auth. *)

(** Route error for a request the schedule and lane routes cannot use. Shared
    so the two mappings cannot drift apart. *)
type request_error = Bad_request_detail of string

(** Who the caller the gate admitted is. *)
type request_credential_standing =
  | Operator_credential  (** An admitted caller with the [Admin] role. *)
  | Agent_credential  (** An admitted caller with the [Worker] role. *)
  | Player_credential
      (** An admitted caller with the [Player] role: an invited outsider who
          may play the shared machine and nothing else. *)
  | No_credential
      (** No admitted caller: the request carried no credential, so any name
          on it is the caller's own claim. The gate refuses a request without
          a credential on every route that needs one, so only a route open to
          anyone sees this. *)

val request_credential_standing : unit -> request_credential_standing

val board_access_for_request :
  unit -> Masc_board_handlers.Board_access.reader * string option
(** Board readership and the reaction actor of the caller the gate admitted.
    A request without an admitted caller reads as [Anonymous] with no actor;
    request hints and query parameters grant no readership. *)

val with_board_access :
  (Masc_board_handlers.Board_access.reader -> string option -> unit) -> unit
(** Run the handler with {!board_access_for_request}. *)

val not_initialized_status : [ `Service_unavailable ]
(** HTTP 503 until the startup readiness barrier and state publication agree. *)

val not_initialized_headers : (string * string) list
(** A short HTTP retry hint for an otherwise healthy listener. *)

type read_workspace_precondition = Workspace_read_unbound | Workspace_read_matched

val validate_read_workspace_precondition :
  config:Workspace.config ->
  Httpun.Request.t ->
  (read_workspace_precondition, Workspace.expected_workspace_error) result
(** GET/HEAD readers may bind their response to the canonical workspace with
    exactly one [expected_base_path] and [expected_masc_root] query value.
    An absent pair leaves an ordinary read unchanged; partial, repeated or
    foreign values fail before the handler runs. Other methods retain their
    own operation preconditions. *)
val read_workspace_precondition_error_response :
  Workspace.expected_workspace_error -> Yojson.Safe.t * Httpun.Status.t
(** The shared HTTP refusal body and status for an invalid or changed read
    workspace, used by both HTTP/1 and HTTP/2 transports. *)
val with_read_workspace_precondition :
  Mcp_server.server_state ->
  (Mcp_server.server_state ->
   Httpun.Request.t -> Http_reqd.t -> unit) ->
  Httpun.Request.t -> Http_reqd.t -> unit

module For_testing : sig
  val snapshot_server_state : unit -> Mcp_server.server_state option
  val restore_server_state : Mcp_server.server_state option -> unit
  val restore_auth_config : Server_auth_config.t option -> unit
end
