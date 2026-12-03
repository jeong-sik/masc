(** Record the session that observed the current Task and, for direct work,
    its admitted execution owner. Batched requests share one execution owner.
    A session observation alone leaves a previously linked operation in place.
    The link identifies an execution, not exclusive ownership of its usage. *)
val run :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:Keeper_id.Trace_id.t ->
  task_id:Keeper_id.Task_id.t option ->
  execution_scope:Keeper_execution_scope_id.t option ->
  unit
