(** A chat operation whose turn stalled before it saved any tool result has no
    point to resume from, so it runs again from its admitted input.

    This is the other half of {!Keeper_direct_runtime_continuation}: that one
    resumes from a saved checkpoint, this one keeps no progress. A turn takes
    exactly one of the two, by whether tool results were saved.

    The restart is a durable state of the operation: it returns to the queue
    holding the run count and the earliest start, and the Owner offers it again
    at that time, also after the server restarted. The count therefore survives
    a restart of the process, and a run that finishes ends the count with the
    operation. *)

val begin_ :
  base_path:string ->
  keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  (int, string) result
(** For an operation a claim just took: how many restarts it has used, [0]
    when it carries none. The execution is [Running] again when it carried one. *)

val admits : restarts_so_far:int -> bool
(** Whether another restart is allowed: [restarts_so_far] is below the limit
    [turn.stall_retry_max]. *)

val defer :
  base_path:string ->
  keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  restarts_so_far:int ->
  now:float ->
  (unit, string) result
(** Return the running operation to the queue to run again from its input
    [turn.stall_retry_interval_sec] after [now]. Refused while the operation
    holds a Gate obligation, an input branch or an unsettled native call. *)
