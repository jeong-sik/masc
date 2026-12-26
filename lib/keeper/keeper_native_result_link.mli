(** A reference to exactly one native Keeper request journal, kept only in
    the on-disk copy of a checkpoint waiting for that round's tool results.
    Reading a reference never authorizes a tool call or an execution resume. *)
type t = private { call_id : string; turn : int }

val wrap :
  trace_id:string -> call_id:string -> Agent_core.Agent.checkpoint_sink ->
  Agent_core.Agent.checkpoint_sink

val read : Agent_core.Checkpoint.t -> (t option, string) result

(** Return a checkpoint without the storage-only reference. Never mutate
    the caller's context or change the identity of its message list. *)
val clear : Agent_core.Checkpoint.t -> Agent_core.Checkpoint.t
