(** MCP Protocol Server Implementation - Eio Native

    Direct-style async MCP server using OCaml 5.x Effect Handlers.
    Provides same functionality as Mcp_server but Eio-native.

    Key differences from legacy version:
    - Direct-style async (no monads, no let-star)
    - Eio.Switch for structured concurrency
    - Eio.Buf_write for buffered I/O
    - Eio.Process for subprocess execution

    Implementation notes:
    - Core request handling is Eio-native
    - Tool implementations are direct-style Eio
*)


(** {1 Types} *)

type server_state = Mcp_server.server_state

(** Tool exposure profile for streamable HTTP endpoints. *)
type tool_profile = Mcp_server_eio_types.tool_profile =
  | Full
  | Managed_agent
  | Operator_remote
  | Seat

(** {1 Network Context} *)

(** Type alias for the Eio network capability used by agent core. *)
type eio_net = [`Generic | `Unix] Eio.Net.ty Eio.Resource.t

(** Set the Eio network reference for server-side network calls.
    Must be called from main_eio.ml during server initialization.
    Requires Generic and Unix capabilities for agent-core calls.
    @param net Eio network capability *)
val set_net : [> `Generic | `Unix] Eio.Net.ty Eio.Resource.t -> unit

(** Set the Eio clock reference for async sleep. *)
val set_clock : float Eio.Time.clock_ty Eio.Resource.t -> unit

(** Get the Eio clock reference optionally. *)
val get_clock_opt : unit -> float Eio.Time.clock_ty Eio.Resource.t option

(** Get the Eio clock reference. Returns Error if not set. *)
val get_clock : unit -> (float Eio.Time.clock_ty Eio.Resource.t, string) result

(** {1 State Management} *)

module For_testing : sig
  val create_state : base_path:string -> unit -> server_state
  (** Create non-runtime state and explicitly disable workspace authentication.
      This constructor is isolated from the production bootstrap surface. *)
end

(** Exact UTF-8 byte size of the visible schema components recorded at boot. *)
val tool_schema_component_bytes :
  name:string -> description:string -> input_schema:Yojson.Safe.t -> int

(** Create server state with Eio context.

    @param sw Eio.Switch for structured concurrency
    @param proc_mgr Eio process manager for agent spawning
    @param fs Eio filesystem for file operations
    @param clock Eio time clock for timestamps/sleep
    @param mono_clock Eio monotonic clock
    @param net Eio network capability for HTTP/TLS calls
    @param base_path Workspace/base path; MASC data lives under [<base_path>/.masc]. *)
val create_state_eio :
  sw:Eio.Switch.t ->
  proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t ->
  fs:Eio.Fs.dir_ty Eio.Path.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  mono_clock:Eio.Time.Mono.ty Eio.Resource.t ->
  net:[> `Generic | `Unix] Eio.Net.ty Eio.Resource.t ->
  base_path:string ->
  server_state

(** {1 Request Handling - Eio Native} *)

(** Handle incoming JSON-RPC request string (Eio direct-style)

    This is the main entry point for Eio-native request handling.
    Uses execute_tool_eio for tool calls.

    @param clock Eio time clock for [Mcp_server_eio_helpers.wait_for_message_eio] timeouts
    @param sw Eio.Switch for structured concurrency
    @param mcp_session_id Optional HTTP MCP session ID for identity continuity
    @param sender The caller [Auth_gate] admitted
    @param state Server state
    @param request_str Raw JSON-RPC request string
    @return JSON response *)
val handle_request :
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  sw:Eio.Switch.t ->
  ?profile:tool_profile ->
  ?mcp_session_id:string ->
  ?otel_mcp_protocol_version:string ->
  ?otel_transport_context:Otel_dispatch_hook.transport_context ->
  sender:Auth.request_principal ->
  ?auth_token:string ->
  server_state ->
  string ->
  Yojson.Safe.t

(** Execute a single tool by name (for REST API).
    Returns a structured {!Tool_result.result} carrying success flag,
    typed payload, tool name, timing, and failure classification. *)
val execute_tool_eio :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  workspace_scope:Mcp_server.workspace_scope ->
  ?profile:tool_profile ->
  ?mcp_session_id:string ->
  ?invocation_ref:Tool_invocation_ref.t ->
  bearer:Auth.request_principal ->
  ?on_caller_resolved:(Mcp_server_eio_caller_identity.t -> unit) ->
  server_state ->
  name:string ->
  arguments:Yojson.Safe.t ->
  Tool_result.result

(** Clear MCP resource subscriptions associated with a session.
    Called by streamable HTTP transport when a session is deleted. *)
val clear_resource_subscriptions_for_session : string -> unit

(** {1 Stdio Transport - Eio Native} *)

(** How {!run_stdio} admits one request: [auth_token], a scoped PAT that
    holds [Read_state] or a Service credential, authenticated against [zone]
    at [now_ms], is the caller, named [user:<id>] or [service:<id>]. With it
    comes the request with that name as the [_agent_name] of a [tools/call],
    replacing any the client sent (RFC keeper-events-reach-their-readers D7).
    The error is the code and message the request is refused with. *)
val stdio_admission :
  zone:Authz_zone.t ->
  auth_token:string option ->
  now_ms:int ->
  string ->
  (Auth.request_principal * string, Mcp_error_code.t * string) result

(** Run MCP server in stdio mode with Eio.

    Reads JSON-RPC requests from stdin, writes responses to stdout.
    Accepts newline-delimited messages and legacy length-prefixed framing.
    Call [Eio_guard.enable ()] before entry and keep it enabled through return;
    a disabled guard at entry raises [Invalid_argument].
    [auth_token] is the external caller's bearer (a scoped PAT or Service
    credential), verified per-request against [zone]; it is never an internal
    token and never grants [Admin] over stdio.

    @param zone Active multi-account authorization zone
    @param sw Eio.Switch for structured concurrency
    @param env Eio environment (for stdin/stdout)
    @param state Server state *)
val run_stdio :
  zone:Authz_zone.t ->
  ?auth_token:string -> sw:Eio.Switch.t -> env:Eio_unix.Stdenv.base -> server_state -> unit
