(** A [tools/call] that is answered with its result, or with a [taskId] when it
    takes long.

    {!answer} starts the call at once. A call that ends within [within] seconds
    is answered with its own response and leaves no record. A call that takes
    longer goes on, and is answered with the extension's [CreateTaskResult],
    whose [resultType] is ["task"], once a [Working] record is on disk. [within]
    only chooses the shape of the answer: nothing here ends a call because time
    passed.

    When the call behind a task finishes, its JSON-RPC response becomes the
    task's terminal status: a [result] is [Completed] (a tool-level [isError]
    result included, as the extension says), an [error] is [Failed] with that
    code. A call that raised, or that the server's shutdown interrupted, is
    recorded as [Failed]: no client cancelled it, and it may have run.

    A fiber of its own holds the task's work lock until the outcome was written.
    When it could not be written, or the process died, the lock is free while
    the record says [Working], and {!Mcp_task_store.poll} ends the task.

    Which calls may become a task is the dispatcher's decision. *)

val status_of_response : Yojson.Safe.t -> Mcp_task_store.status
(** The terminal status a finished call's JSON-RPC response stands for. *)

val answer :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  within:float ->
  base_path:string ->
  owner:Mcp_task_store.owner ->
  tool_name:string ->
  now:(unit -> string) ->
  id:Yojson.Safe.t ->
  (unit -> Yojson.Safe.t) ->
  Yojson.Safe.t
(** The JSON-RPC response for the request [id]. The call runs in a daemon fiber
    of [sw], so [sw] must outlive the request; when [sw] ends, a call still
    running is cancelled and its task recorded as [Failed].

    - The call ends first: its response is returned, or its exception raised.
    - The record cannot be written: no id is handed out, and the response is
      returned when the call ends. The call has already started, and giving it up
      would leave nobody knowing whether it ran.
    - The caller is cancelled before the id is returned: the call is cancelled,
      and this returns after it stopped. *)
