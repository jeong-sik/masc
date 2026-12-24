(** JSON-RPC handlers for the MCP task methods, over {!Mcp_task_store}.

    [tasks/get], [tasks/update] and [tasks/cancel] answer from the durable
    store only, so a client that reconnected, or polls a restarted server,
    gets the same answer for the same [taskId].

    The wire shapes follow the [io.modelcontextprotocol/tasks] extension of
    MCP 2026-07-28. [tasks/get] returns the task's own fields, with [result]
    or [error] inlined once it finished. [tasks/update] and [tasks/cancel]
    acknowledge with an empty result. Every answer carries
    [resultType = "complete"].

    A request that does not declare the extension in its own
    [_meta."io.modelcontextprotocol/clientCapabilities"] is refused with
    [Missing_required_client_capability] before anything is read.

    [tasks/cancel] does not stop the work. The task keeps [working] with a
    [statusMessage] saying so, and ends with the result the work really had.
    Cancelling a finished task is acknowledged and changes nothing. *)

type method_ =
  | Get
  | Update
  | Cancel

val method_of_string : string -> method_ option
(** Exact names [tasks/get], [tasks/update], [tasks/cancel]; any other
    string is [None]. *)

val extension_id : string
(** ["io.modelcontextprotocol/tasks"]. *)

val handle :
  base_path:string ->
  owner:Mcp_task_store.owner ->
  now:(unit -> string) ->
  id:Yojson.Safe.t ->
  method_ ->
  Yojson.Safe.t option ->
  Yojson.Safe.t
(** The complete JSON-RPC response for one request. *)
