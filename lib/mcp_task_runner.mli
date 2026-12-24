(** A [tools/call] answered with a [taskId] while the call runs on.

    {!start} first persists a [Working] record through
    {!Mcp_task_store.create}; only after that write returns does it fork the
    call and answer with the extension's [CreateTaskResult], whose
    [resultType] is ["task"]. When the call finishes, its JSON-RPC response
    becomes the task's terminal status: a [result] is [Completed] (a
    tool-level [isError] result included, as the extension says), an [error]
    is [Failed] with that code.

    The server's switch owns the fork, and each invocation receives its own
    switch for resources and child fibers. A call that raised, or that the
    server's shutdown interrupted, is recorded as [Failed]: no client
    cancelled it, and it may have run.

    Which calls get a task is the dispatcher's decision, and today it hands
    out none: the server does not advertise the extension yet. *)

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
    request: the [CreateTaskResult] on success, an [Internal_error] when the
    record could not be written (then [run] is never called). [on_settled]
    runs in the background fiber after the outcome was written (or refused);
    it is not called when the server's shutdown interrupted the call. *)
