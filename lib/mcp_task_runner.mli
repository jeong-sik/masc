(** Task-augmented [tools/call]: run the call in the background and answer
    with a [taskId] at once.

    A [tools/call] whose params carry a [task] object is not answered with
    the tool's result. {!start} first persists a [Working] record through
    {!Mcp_task_store.create}; only after that write returns does it fork the
    call and answer [{ task }] (the MCP [CreateTaskResult]). When the call
    finishes, its JSON-RPC response becomes the task's terminal status:
    a [result] is [Completed] (a tool-level [isError] result included, as
    the MCP schema says), an [error] is [Failed] with that code.

    The server's switch owns the fork, and each invocation receives its own
    switch for resources and child fibers. An exception from the call is
    recorded as [Failed]; only [Eio.Cancel.Cancelled] propagates, which
    leaves the record [Working] when the server itself stops. *)

type task_request =
  | Not_requested
  | Requested
  | Invalid of string
(** What [params.task] asks for. Absent is [Not_requested]; an object is
    [Requested] (its [ttl] is ignored: tasks never expire here); any other
    value is [Invalid]. *)

val task_request_of_params : Yojson.Safe.t option -> task_request

val status_of_response : Yojson.Safe.t -> Mcp_task_store.status
(** The terminal status a finished call's JSON-RPC response stands for. *)

val start :
  ?on_settled:(unit -> unit) ->
  sw:Eio.Switch.t ->
  base_path:string ->
  owner:Mcp_task_store.owner ->
  tool_name:string ->
  now:(unit -> string) ->
  id:Yojson.Safe.t ->
  (Eio.Switch.t -> Yojson.Safe.t) ->
  Yojson.Safe.t
(** Persist, fork [run] in a new switch owned by [sw], and return the response for the
    request: [{ task }] on success, an [Internal_error] when the record
    could not be written (then [run] is never called). [on_settled] runs
    in the background fiber after the outcome was written (or refused
    because the task was cancelled); it is not called on cancellation. *)
