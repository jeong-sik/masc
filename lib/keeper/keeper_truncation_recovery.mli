(** What a response cut at the output limit owes the checkpoint: a second call without thinking, or the cut alone. *)

val checkpoint_before_incomplete_response : Agent_core.Checkpoint.t -> Agent_core.Checkpoint.t option

val max_tokens_truncation_error : Agent_core.Error.t -> bool

type truncation_recovery =
  | Recovery_not_applicable
  | Retry_without_thinking of Agent_core.Checkpoint.t
  | Drop_rejected_response of Agent_core.Checkpoint.t

val truncation_recovery : enable_thinking:bool option -> thinking_can_be_disabled:bool -> result:('a, Agent_core.Error.t) result -> checkpoint:Agent_core.Checkpoint.t option -> truncation_recovery

val persist_dropped_response : checkpoint_sink:Agent_core.Agent.checkpoint_sink option -> now:float -> Agent_core.Checkpoint.t -> (unit, string) result

val candidate_without_reasoning_effort : Llm_provider.Provider_config.t -> Llm_provider.Provider_config.t

val retry_without_thinking_admitted : Llm_provider.Provider_config.t -> bool
