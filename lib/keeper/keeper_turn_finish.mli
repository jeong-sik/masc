(** Manifest evidence local to one [Keeper_agent_run.run_turn] call.
    A runtime candidate is weaker evidence than a confirmed receipt. *)
type t

val with_run :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:string ->
  keeper_turn_id:int ->
  (t -> 'a) -> 'a
(** On interruption, attempt the missing Turn_finished row under
    cancellation protection, then propagate the original exception.
    The manifest store is best effort. *)

val enter_driver : t -> unit
val attempt : t -> runtime_id:string -> unit
val published : t -> runtime_id:string -> receipt_path:string -> unit
val finish : t -> (unit -> unit) -> unit
(** Normal and interrupted paths share a single right to append. *)
