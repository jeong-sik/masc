(** Checkpoint evidence shared by the candidates of one Keeper dispatch. *)
type t

val create : unit -> t

val reach_stage : t -> unit
(** Ends same-run retry before the checkpoint owner is called. *)

val observe_sink :
  t -> Agent_core.Agent.checkpoint_sink option -> Agent_core.Agent.checkpoint_sink
(** Marks the stage and delegates. Only the owner knows whether the write
    reached the canonical checkpoint or was skipped as stale. *)

val record_saved : t -> Agent_core.Agent.checkpoint_stage -> unit
(** The checkpoint owner calls this for a confirmed write. Tool results and
    context injection allow resuming after tools. Assistant saves are counted
    independently. Input waits and rejected-response cleanup add no witness. *)

val same_run_retry_allowed : t -> bool
val can_resume_after_tools : t -> bool

val tool_result_saves : t -> int
(** Counts writes after tool results were appended. A context-only save can
    allow resuming after tools while leaving this count at zero. *)

val assistant_saves : t -> int
(** Counts writes after an assistant response was collected. *)
