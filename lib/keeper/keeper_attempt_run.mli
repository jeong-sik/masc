(** The one place a Keeper turn hands its request to Agent Core. *)

(** What the run talks back to while it is on. *)
type host =
  { agent_cell : Agent_core.Agent.t option ref
  ; capture : Runtime_agent.execution_capture
      (** Owned by the attempt, not by the run: the stall watchdog cancels the
          run, and the requests it made must still reach the observation. *)
  ; on_yield : unit -> unit
  ; on_resume : unit -> unit
  ; cooperative_yield_probe : Runtime_agent.cooperative_yield_probe option
  }

type ended =
  { result : (Runtime_agent.run_result, Runtime_agent.run_failure) result
  ; at : float  (** When Agent Core returned, before any journal is read. *)
  ; evidence : Request_observation.evidence option
      (** The run's provider requests as its journal recorded them. [None] when
          no caller asked for them. *)
  }

val run :
  ?continuation_checkpoint:Agent_core.Checkpoint.t ->
  Keeper_attempt_context.try_provider_ctx ->
  state:Keeper_attempt_state.attempt_state ->
  witness:Keeper_attempt_witness.t ->
  host:host ->
  Runtime_agent.config ->
  ended
(** [continuation_checkpoint] continues from that checkpoint without a new
    user message; otherwise the turn's goal is sent. *)
