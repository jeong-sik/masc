(** MCP (Model Context Protocol) client.

    Spawns an MCP subprocess and communicates via JSON-RPC 2.0 NDJSON
    over stdin/stdout. Handles tool invocation, resource listing,
    and prompt fetching.

    @stability Internal
    @since 0.93.1 *)

module Sdk_types = Mcp_protocol.Mcp_types

(** {1 Client handle} *)

type t

(** Optional host-owned model access. The subprocess sends standard MCP
    sampling requests; the host chooses credentials and model policy.
    Ordinary callback exceptions become protocol errors so the connection can
    serve subsequent requests. Eio cancellation propagates to the caller.

    A reply frame larger than the connection's byte limit is replaced by the
    transport with a short JSON-RPC error. *)
type sampling_handler = Mcp_protocol.Sampling.create_message_params ->
  (Mcp_protocol.Sampling.create_message_result, string) result

(** Where a connection parses and prints its messages. The host passes a runner
    that leaves the calling domain, so a large message does not hold the
    domain's other fibers. The work is CPU-only, and an exception it raises
    reaches the caller. Without one the calling fiber does it. *)
type offload = Offload.t = { offload : 'a. (unit -> 'a) -> 'a }

(** MCP over a caller-owned duplex byte stream. The caller owns process or
    remote-session lifetime, cancellation, and closing both flows. This module
    neither spawns nor signals a process and does not invent a process ID.
    Calls on one channel must be serialized. *)
module Channel : sig
  type t

  val create :
    input:Eio.Flow.source_ty Eio.Resource.t ->
    output:Eio.Flow.sink_ty Eio.Resource.t ->
    ?max_response_bytes:int ->
    ?sampling_handler:sampling_handler ->
    ?offload:offload ->
    unit -> (t, string) result
  (** [input] carries server stdout; [output] carries server stdin.
      A nonpositive byte limit is rejected before using either flow.
      Response bounds and sampling behavior match [connect]. *)

  val initialize : ?client_name:string -> t -> client_version:string -> (unit, Error.t) result
  val list_tools_full : t -> (Sdk_types.tool list, Error.t) result
  val call_tool_full :
    t -> name:string -> arguments:Yojson.Safe.t ->
    (Sdk_types.tool_result, Error.t) result
  (** Preserve the full SDK result and [is_error]. An error does not establish
      that the request was unsent; callers must not infer replay permission. *)

  val close : t -> unit
  (** Stop protocol use without closing, signalling, or otherwise releasing
      the caller's flows. The transport owner must cancel an in-flight call
      and release its session; this operation does not interrupt a read. *)
end

(** {1 Connection lifecycle} *)

val connect
  :  sw:Eio.Switch.t
  -> mgr:_ Eio.Process.mgr
  -> command:string
  -> args:string list
  -> ?env:string array
  -> ?cwd:Eio.Fs.dir_ty Eio.Path.t
  -> ?max_response_bytes:int
  -> ?stderr:Eio.Flow.sink_ty Eio.Resource.t
  -> ?sampling_handler:sampling_handler
  -> ?offload:offload
  -> unit
  -> (t, Error.t) result

val initialize : ?client_name:string -> t -> client_version:string -> (unit, Error.t) result
(** Send [initialize]. [client_name] (defaulting to ["agent-core-mcp-client"])
    and [client_version] are sent in [clientInfo]. *)

val request_stop : t -> unit
(** Best-effort TERM through this connection's owned process handle. Does not
    wait for transport shutdown or prove child/group exit. *)
val close : t -> unit
val process_id : t -> int
(** The exact child started by [connect]. The number is for observation and
    retained identity, never authority to signal a later process with that PID. *)
val await_exit : t -> Eio.Process.exit_status
(** Await the owned process handle; does not close the connection or impose a
    timeout. The process manager defines descendant cleanup. *)

(** {1 Tool operations} *)

(** Unabridged SDK values, including outputSchema and structuredContent.
    [list_tools_full] reads one page; it does not accumulate unbounded pages
    from an optional server.
    [call_tool_full] preserves [is_error]; callers must inspect it.
    A connection's optional [max_response_bytes] is enforced by the NDJSON
    reader before allocating/parsing a complete server message. The same limit
    applies to complete outgoing Response/Error envelopes, including sampling
    reply IDs. Outgoing requests and notifications are not response-limited.
    Oversized responses use a neutral bounded error; if its ID alone prevents
    that error from fitting, the transport closes without writing it. *)
val list_tools_full : t -> (Sdk_types.tool list, Error.t) result
val call_tool_full :
  t -> name:string -> arguments:Yojson.Safe.t ->
  (Sdk_types.tool_result, Error.t) result

(** {1 Tool results} *)
val text_of_tool_result : Sdk_types.tool_result -> string
