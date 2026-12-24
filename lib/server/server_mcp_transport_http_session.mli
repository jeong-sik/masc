(** Server_mcp_transport_http_session — MCP HTTP session state +
    header / cookie / query-param helpers.

    Per-session protocol-version and tool-profile state
    plus a small library of header / cookie / query parsing
    helpers used by the MCP HTTP transport.

    The public helper surface is re-exported by sibling modules
    such as [server_mcp_transport_http_protocol].

    {1 Protocol versioning} *)

val mcp_protocol_versions : string list
(** Alias over {!Mcp_transport_protocol.supported_protocol_versions}.
    Pinned at the contract seam — runbooks reference the list
    by name when documenting client compatibility. *)

val mcp_protocol_version_default : string
(** Alias over {!Mcp_transport_protocol.default_protocol_version}. *)

val is_valid_protocol_version : string -> bool

(** {1 Per-session state}

    One atomic immutable registry contains the protocol/profile/activity/start/
    transport maps. Each supported update commits its related fields together;
    accessors read a committed registry. Separate API calls remain separate
    transitions, and profile-only entries are not initialized-session authority. *)

val remember_protocol_version :
  ?otel_transport_context:Otel_dispatch_hook.transport_context ->
  ?owner:string ->
  string -> string -> unit
(** [remember_protocol_version ?owner session_id version] records the
    version when [is_valid_protocol_version version] is [true];
    silently no-ops on unknown versions (the upstream caller is
    expected to have validated first). Valid registration publishes version,
    owner (preserving any existing recorded owner), initial activity/start
    and any transport context in one CAS transition and syncs
    {!Session.McpSessionStore}. *)

val remember_protocol_version_if_initialize_succeeded :
  ?otel_transport_context:Otel_dispatch_hook.transport_context ->
  ?owner:string ->
  string ->
  request_body:Mcp_request_body.t ->
  response_json:Yojson.Safe.t ->
  unit
(** [remember_protocol_version_if_initialize_succeeded ?owner session_id
    ~request_body ~response_json] records initialize protocol/session
    activity only when [response_json] is a successful JSON-RPC response.
    Rejected initialize requests must not start session-duration state. *)

val session_owner : string -> string option
(** The authenticated owner recorded for [session_id], if any. *)

val presence_session_id : string -> string
(** Backing {!Session.McpSessionStore} key for the [/events/presence] stream
    associated with a raw transport [session_id] (["presence:" ^ session_id]). *)

val is_known_session : string -> bool
(** [true] iff the server has previously
    recorded a protocol version for [session_id] (i.e., an
    [initialize] request has succeeded). The complementary
    profile map is not consulted because it is populated on every POST
    regardless of [initialize] completion. *)

val ensure_sse_backing_session_for_known_transport_session :
  transport_session_id:string -> sse_session_id:string -> unit
(** Ensures the legacy SSE session store contains [sse_session_id] only
    when [transport_session_id] is already known to the streamable HTTP
    transport. Unknown client-supplied ids must continue to fail SSE
    registration instead of being minted implicitly. *)

val remember_mcp_profile :
  ?otel_transport_context:Otel_dispatch_hook.transport_context ->
  string -> Server_mcp_transport_http_types.tool_profile -> unit
(** [remember_mcp_profile session_id profile] records the transport
    profile.  For sessions that have completed initialize, it also
    refreshes activity/transport telemetry; uninitialized profile-only
    ids do not start session-duration state. Profile and any known-session
    activity refresh commit together; the clock is sampled before the pure CAS. *)

val admit_mcp_profile :
  ?otel_transport_context:Otel_dispatch_hook.transport_context ->
  string -> Server_mcp_transport_http_types.tool_profile ->
  (session_is_known:bool -> ('a, 'e) result) -> ('a, 'e) result
(** Evaluate the pure session admission gate and record activity on success
    under the same lifecycle lock that orders session removal. *)

module For_testing : sig
  val profile_count : unit -> int
  (** Count profile entries, including entries without an initialized session. *)

  val load_sessions_from_file_with_hook :
    after_begin_restore:(unit -> unit) -> base_path:string -> unit -> unit
  (** Run {!load_sessions_from_file}, invoking [after_begin_restore] right after
      [begin_restore] marks the path pending and before host I/O starts. *)

  val set_profile_seen_at : string -> float -> unit
  (** Override the recorded observation timestamp for an existing profile entry
      so grace-window pruning can be tested deterministically. *)
end

val forget_mcp_session : string -> unit
(** Removes all local fields for [session_id] in one transition after the
    existing duration/unregister lifecycle effects. *)

(** {1 Grace period}

    Sessions whose SSE connection drops are kept for a configurable
    grace period before reaping.  This prevents "Unknown Mcp-Session-Id"
    errors when clients briefly disconnect and reconnect. *)

(** {1 File persistence}

    Session state (protocol version, profile, last-active timestamp)
    is persisted to [\<base_path\>/.masc/mcp_transport_sessions.json].
    On restart, [load_sessions_from_file] restores the state so the
    grace period applies to recently-active sessions. *)

val sessions_file_path : base_path:string -> unit -> string
(** Derive the persistence path from the actual owner's base path; no cwd or
    process-default inference. *)

type restore_failure =
  | Read_failed of string
  | Json_failed of string
  | Shape_rejected
  | Non_regular_file of Unix.file_kind

type save_skip_reason =
  | Restore_unobserved
  | Restore_unsettled
  | Restore_failed of restore_failure

type write_failure =
  | System_error of string
  | Unix_error of { code : Unix.error; operation : string; path : string }

type save_result = Saved | Skipped of save_skip_reason | Save_failed of write_failure

val save_sessions_to_file : base_path:string -> unit -> save_result
(** Serialize current session state and replace the file after flush/close.
    Called automatically by [reap_stale_sessions] after each cleanup.
    The common I/O executor owns the host work. Writers serialize before
    capturing one immutable registry for all saved fields. The shared staged
    rename-only writer uses canonical private temporary names, closes before
    publication and cleans its own output on failure. Preexisting temporary
    names are not opened or removed. A current nonregular destination is refused
    before output creation. Cancellation does not undo completed replacement;
    expected host failures retain typed outcomes and unexpected errors propagate.
    Live request updates stay independent of the worker mutex; each capture
    contains one committed state, including complete supported registration.
    Non-Eio callers perform the same work directly. A file present before its
    restore, a pending/cancelled restore, or a failed restore is preserved.
    A restore failure disables replacement of that path for this process;
    repair the original and restart to restore persistence. Other paths and
    the live in-memory registry remain usable. A first save to a genuinely
    missing path may create it without a preceding restore.
    [Saved] means physical replacement completed; [Skipped] retains the reason
    without opening output. [Restore_unsettled] includes pending or cancelled
    restores without successful settlement and does not assert worker activity.
    [Restore_failed] retains the first failure that refused the path for this
    process. [Save_failed] retains an expected host-write error; it does not
    latch a restore refusal or imply rollback. Cancellation and unexpected
    exceptions still propagate. Failed-restore owners keep new sessions live
    in memory, without persisting them until the original is repaired and the
    process restarts. *)

val load_sessions_from_file : base_path:string -> unit -> unit
(** Read/decode and prepare immutable per-field maps in the common I/O executor,
    then merge the patch into the current live registry in one caller CAS after
    checking cancellation. An empty patch does not publish a new state.
    Duplicate rows retain their original last-valid
    mandatory/last-present optional values; unrelated current keys survive.
    No individual decoded-row list is introduced; all restored fields publish
    together, preserving unrelated current keys on each CAS retry.
    Call once in owner activation before publishing the state/readiness
    capability to HTTP/stdio.
    Startup health remains independent. Missing files restore nothing; unreadable,
    corrupt or invalid-root files restore nothing and retain a diagnostic.
    Snapshot leaves must be regular files; FIFO, symlink and other nonregular
    leaves are refused without reading or replacing them. A nonblocking open
    followed by descriptor-kind/identity checks protects the regular-file read
    boundary against a leaf changed between lookup and open. This does not make
    host storage I/O instantaneous or lock out external directory mutation.
    Cancellation is checked before restore admission and after physical I/O.
    Original per-entry protocol/profile/timestamp handling remains unchanged.
    Return joins read/decode and application, not background work. *)

val profile_label : Server_mcp_transport_http_types.tool_profile -> string
(** Stable label for the MCP HTTP surface a session belongs to.
    Used in profile-mismatch errors and termination logs. *)

val reap_stale_sessions :
  base_path:string ->
  is_active_session:(string -> bool) -> int
(** [reap_stale_sessions ~base_path ~is_active_session] removes session
    entries whose [session_id] returns [false] from [is_active_session] and
    whose grace period has expired at the registry CAS. Returns the number
    of entries actually removed. Activity recorded before that CAS keeps the
    session and its client and resource subscriptions. Stateful admission
    for the same ID waits until termination clears those registrations.
    Active refresh checks protocol presence so a forgotten session does not
    regain activity.

    Called periodically by the cleanup loop with
    {!Server_mcp_transport_http_conn.is_active_sse_session} as
    the predicate — this keeps the session-state registry
    bounded against connection churn. *)

(** {1 Profile validation} *)

val validate_mcp_session_profile :
  profile:Server_mcp_transport_http_types.tool_profile ->
  string -> (unit, string) result
(** [validate_mcp_session_profile ~profile session_id] returns
    [Ok ()] when the session is unregistered OR its registered
    profile matches.  [Error] message format:
    [["Session <id> belongs to <existing_label>, not <requested_label>."]]
    Profile labels are pinned via {!profile_label} (private):
    [/mcp] / [/mcp/managed] / [/mcp/operator]. *)

val validate_mcp_session_delete_profile :
  profile:Server_mcp_transport_http_types.tool_profile ->
  string -> (unit, string) result
(** Stricter sibling of {!validate_mcp_session_profile} for
    [DELETE] requests.

    For [Operator_remote] profile: the session MUST be
    registered with [Operator_remote] — unregistered sessions
    return [Error "Session <id> is not registered on /mcp/operator."].
    This is intentional: operator-remote DELETE on an unknown
    session is a permission error, not a no-op.

    For [Full] / [Managed_agent] profiles: same lenient
    semantics as {!validate_mcp_session_profile}. *)

(** {1 Body / header / query parsing} *)

val protocol_version_from_body : Mcp_request_body.t -> string option
(** Alias over {!Mcp_transport_protocol.protocol_version_from_body}.
    Extracts the [params.protocolVersion] from a JSON-RPC
    initialise request body. *)

val get_session_id_query : string -> string option
(** [get_session_id_query target] extracts the [session_id=...]
    query parameter from the URL target.  Returns [None] when
    not found. *)

val get_header_any_case :
  Httpun.Headers.t -> string -> string option
(** [get_header_any_case headers name] tries three cases in
    order: original [name], {!title_case_header_name name}
    (e.g. [["Mcp-Session-Id"]]), and uppercase.  Useful when
    the upstream proxy normalises headers inconsistently. *)

val get_cookie_value :
  Httpun.Request.t -> string -> string option
(** [get_cookie_value request cookie_name] parses the [Cookie:]
    header and returns the value for [cookie_name]
    (RFC case-sensitive cookie name match, value trimmed).
    [None] when absent or blank. *)

val get_session_id_any : Httpun.Request.t -> string option
(** Three-tier session-id resolution: query param →
    [Mcp-Session-Id] header → [mcp-session-id] cookie.  The
    fallback order is the operator contract — clients that
    drop one channel still authenticate via the next. *)

(** {1 Protocol version resolution} *)

val get_protocol_version : Httpun.Request.t -> string
(** Returns the [Mcp-Protocol-Version] header or
    {!mcp_protocol_version_default} when absent. *)

type protocol_version_rejection =
  | Unsupported_version of { requested : string }
        (** The server does not implement the requested version. MCP
            2026-07-28 fixes the answer: [-32022] carrying the supported
            list. *)
  | Session_version_mismatch of
      { session_id : string
      ; expected : string
      ; got : string
      }
        (** The request contradicts the version this session already settled
            on. A legacy-session concern with no wire shape in the modern
            revision; answered as [Invalid_request]. *)

val protocol_version_rejection_message : protocol_version_rejection -> string
(** Operator-visible text. Strings pinned:
    - [["Unsupported MCP-Protocol-Version: <v>"]]
    - [["MCP-Protocol-Version mismatch for session <id>: expected <e>, got <g>."]] *)

val protocol_version_rejection_code :
  protocol_version_rejection -> Mcp_error_code.t
(** Wire code per rejection. Callers deriving an HTTP status should pass this
    through {!Mcp_error_code.to_http_status} rather than hardcoding one. *)

val protocol_version_rejection_body : protocol_version_rejection -> string
(** Complete JSON-RPC error body for the rejection. [Unsupported_version]
    gets the mandated [data.supported]/[data.requested] payload built from
    {!Mcp_transport_protocol.supported_protocol_versions}; every transport
    answering a rejection MUST use this rather than assembling its own body,
    or a client reading the 4xx will classify this server as legacy. *)

val correlate_error_body_to_request :
  request_body:Mcp_request_body.t -> string -> string
(** Attach the ID of a valid JSON-RPC request to an already-constructed error.
    Omit [id] for a valid notification; use null for an unreadable or invalid
    request ID. This is for POSTs whose body has actually been read. *)

val protocol_version_rejection_body_for_request :
  request_body:Mcp_request_body.t -> protocol_version_rejection -> string
(** As {!protocol_version_rejection_body}, correlated to the POST body. *)

val validate_protocol_version_continuity :
  session_id:string ->
  Httpun.Request.t ->
  (unit, protocol_version_rejection) result
(** [validate_protocol_version_continuity ~session_id request]
    enforces:
    - When the session has a remembered version: the request
      header (if present) must match.
    - When the session is unknown: the request header (if
      present) must be valid per {!is_valid_protocol_version}.
    - Missing header is always [Ok ()]. *)

val get_protocol_version_for_session :
  ?session_id:string -> Httpun.Request.t -> string
(** [get_protocol_version_for_session ?session_id request]
    returns the per-session remembered version when
    [session_id] is provided AND the session has a
    remembered entry; otherwise falls back to the
    request header (or default).  Convenience wrapper for the
    common "I know the session id, give me its version" path. *)

(** {1 Misc helpers} *)

val default_base_path : unit -> string
(** Resolves the launcher-guard-aware default base path.
    The server default starts from the deleted-cwd-safe current working
    directory and routes through
    {!Workspace_utils_backend_setup.resolve_server_default_base_path}.

    This intentionally avoids deriving the base path from [HOME]: a direct
    binary launch from a checkout should keep artifacts under the visible
    launch root unless the operator passes [--base-path].
*)

val query_param :
  Httpun.Request.t -> string -> string option
(** [query_param request key] extracts a query parameter from
    the request URL via [Uri.get_query_param].  Pure — no side
    effects. *)

val sessions_filename : string
(** The session file below [<base>/.masc]. *)
