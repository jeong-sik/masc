(** Turn-scoped loopback MCP transport for official subscription clients.

    The listener binds only to IPv4 loopback on an ephemeral port, requires an
    independently generated Bearer capability, and is owned by the caller's
    Eio switch. Closing the turn switch closes the listener and all accepted
    connections.

    Each successful [initialize] issues an [Mcp-Session-Id] response header
    bound to an isolated session state; a headerless [initialize] also updates
    the fallback headerless session while a request carrying [Mcp-Session-Id]
    leaves it untouched. [DELETE] with a live [Mcp-Session-Id] retires that
    session with [204 No Content] (resetting the fallback session if it pointed
    to it), after which requests naming that ID answer [404 Not Found]. *)

type t

type tool_response =
  { outcome : Runtime_official_client_mcp.tool_result
  ; delivery_observer : unit -> unit -> unit
  ; stop : Runtime_official_client_tool.host_stop option
  }
(** A completed tool outcome. [stop] closes new admission immediately after
    the handler returns; previously reserved handlers still drain.
    [delivery_observer ()] is asked for the observer once, after [stop] has
    closed admission and before the response is written, so asking may wait.
    The observer runs only after the full HTTP response write succeeds, and not
    for a call that its client withdrew by then, nor for one whose connection was
    seen closed when the answer was ready to write. A client that stops waiting
    without a word and keeps the connection open cannot be told from one that
    waits. *)

val server_name : t -> string
(** The server name the bridge was started with. *)

val tool_names : t -> string list
(** The [name] of each tool spec the bridge lists, in order, read from its
    [tool_specs] when called. A spec that is not an object with a string
    [name] is left out: a client could not call it. *)

val start :
  sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  secure_random:Eio.Flow.source_ty Eio.Resource.t ->
  server_name:string ->
  tool_specs:(unit -> Yojson.Safe.t list) ->
  tool_execution_mode:
    (name:string -> arguments:Yojson.Safe.t -> Agent_core.Tool_contract.execution_mode option) ->
  call_tool:
    (name:string ->
     call_id:string ->
     arguments:Yojson.Safe.t ->
     tool_response option) ->
  unit ->
  t
(** [tool_execution_mode] is the frozen producer contract for the exact tool
    and arguments and must return without yielding. [None] means no such admitted tool and prevents its handler
    from running. Concurrent calls may overlap; a Serial call waits for all
    preceding calls and fences later calls until actual handler settlement.
    Protocol validation and schedule reservation keep request admission order,
    while no dispatch mutex is held over a tool handler or predecessor wait.
    Cancelling a queued Serial call preserves its predecessors for followers;
    it never releases their effect boundary early.
    A client withdraws a call with [notifications/cancelled]. A call that is
    withdrawn while it is queued leaves the queue at once. [call_tool] then answers
    it, and must not start what has an effect ({!Runtime_tool_withdrawal.start}). A
    call that has started runs to its end, and {!Runtime_tool_withdrawal.wait} tells
    it.
    A closed connection withdraws nothing. The call runs and is answered, but once
    the client has ended its input the [delivery_observer] is not told that the
    answer was sent, since nobody may be there to read it. *)

type endpoint =
  { url : string
    (** The loopback URL. Its path carries a per-turn random id. *)
  ; headers : (string * string) list
    (** The [Authorization] header with the per-turn Bearer token. *)
  }
(** Where a client reaches this bridge and how it authenticates. Both fields
    carry the turn's capability: anyone holding them can call every tool the
    bridge serves until the owning switch closes. Never log or persist this
    value; pass it only to the client process the turn spawns. *)

val begin_turn : t -> unit
(** Reset turn-scoped admission and install a fresh stop-response boundary for
    a persistent multi-turn bridge after draining any prior reservations.
    Single-turn bridges do not need to call this. *)

val await_host_stop : t -> Runtime_official_client_tool.host_stop
(** Wait until a stop-request response reaches its complete-write or failed-write
    boundary, then drain every previously admitted handler reservation. Admission
    closes when the first handler returns a stop; queued admitted work still runs.
    New calls receive an explicit no-execution outcome. A later terminal failure
    outranks an earlier successful/deferred stop. Waiting holds no dispatch lock.
    A failed-write boundary never certifies response delivery or consumption. *)

val await_calls : t -> unit
(** Wait until each call admitted before now is over, whether it ran or only waited
    in line. *)

val client_phase : t -> Runtime_official_client_mcp.phase
(** How far any client session has come on this bridge (RFC-0520 D1). Reports
    the furthest lifecycle phase reached across sessions. [Ready] means at
    least one session finished [initialize] and [notifications/initialized];
    each session still enforces its own phase before answering [tools/list] or
    [tools/call]. A bridge that no client initialized leaves
    [Awaiting_initialize]. *)

val endpoint : t -> endpoint
(** The single source of the bridge's URL and header. {!mcp_config_json}
    writes it for agy, and any client that takes its MCP servers as typed
    values builds from it. *)

(** Remote-MCP configuration agy reads from its [mcp_config.json]: [url] and
    [headers] of the server named [server_name], as measured against 1.1.11.
    The returned JSON carries the endpoint, so it contains the ephemeral
    capability and must not be logged or persisted after the turn.

    No [tools.<name>.eager] map is emitted: agy 1.5.1+ keeps
    eager MCP tools smallest-first only up to ~62 KB and silently drops the
    rest without adding them to the lazy list, losing large core tools such
    as [Execute] and [Read]. Omitting [tools] puts every advertised tool on
    agy's lazy list, where the model reads its schema from the masc home's
    opened schema folder and invokes it through [call_mcp_tool]. *)
val mcp_config_json : server_name:string -> endpoint -> Yojson.Safe.t

module For_testing : sig
  type snapshot =
    { phase : Runtime_official_client_mcp.phase
    ; authenticated_requests : int
    ; rejected_requests : int
    ; tool_calls : int
    ; connection_failures : int
    ; last_connection_error : string option
    ; listener_failure : string option
    ; negotiated_protocol_version : string option
    ; retained_tool_reservations : int
        (** Exact unresolved admitted requests; no completed history is retained. *)
    }

  val snapshot : t -> snapshot
end
