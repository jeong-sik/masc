(** JSON-RPC handlers for the MCP task methods, over {!Mcp_task_store}.

    [tasks/get], [tasks/result], [tasks/cancel] and [tasks/list] answer from
    the durable store only, so a client that reconnected, or polls a
    restarted server, gets the same answer for the same [taskId].

    The wire shapes follow the MCP 2025-11-25 tasks schema: [tasks/get] and
    [tasks/cancel] return the [Task] object's fields as [result];
    [tasks/result] returns the finished request's own result with
    [_meta."io.modelcontextprotocol/related-task"] naming the task;
    [tasks/list] returns [{ tasks }].

    [tasks/result] on an unfinished task waits: it re-reads the record every
    [pollInterval] through the injected [wait] and answers once the status
    is terminal. There is no deadline (no wall-clock death); a client that
    stops waiting closes its request and the fiber is cancelled with it. *)

type method_ =
  | Get
  | Result
  | Cancel
  | List

val method_of_string : string -> method_ option
(** Exact names [tasks/get], [tasks/result], [tasks/cancel], [tasks/list];
    any other string is [None]. *)

val handle :
  base_path:string ->
  owner:Mcp_task_store.owner ->
  now:(unit -> string) ->
  wait:(ms:int -> unit) ->
  id:Yojson.Safe.t ->
  method_ ->
  Yojson.Safe.t option ->
  Yojson.Safe.t
(** The complete JSON-RPC response for one request. *)
