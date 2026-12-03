(** Mid-turn checkpoint writes for one Keeper dispatch. *)
type t

val create :
  keeper_name:string -> session_dir:string -> trace_id:Keeper_id.Trace_id.t ->
  turn_id:int -> turn_log:Keeper_turn_log_turn.t -> t

val progress : t -> Keeper_checkpoint_progress.t
(** The driver observes stages and the writer records confirmed saves in this
    same dispatch's progress. *)

val last_persisted : t -> Agent_core.Checkpoint.t option
(** The checkpoint returned by the latest successful write in this dispatch.
    A stale or failed write leaves the previous value in place. *)

val observe_assistant_stop_reason : t -> Llm_provider.Types.stop_reason -> unit

val save_stage :
  t -> stage:Agent_core.Agent.checkpoint_stage -> Agent_core.Checkpoint.t ->
  (unit, string) result

val with_dispatch : t -> (unit -> ('a, 'e) result) -> ('a, 'e) result
(** Flush a deferred write on failure or cancellation. A successful dispatch
    hands the closing write to turn finalization. *)
