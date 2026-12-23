(** Composes every request a candidate sends, from its working ledger, the seed and the turn boundary. *)

val bounded_model_input_projection : Keeper_attempt_context.try_provider_ctx -> state:Keeper_attempt_state.attempt_state -> agent_cell:Agent_core.Agent.t option ref -> media_store:Agent_core.History.media_store -> on_resolved:(Agent_core.Types.message list -> 'a) -> provider_config:Llm_provider.Provider_config.t -> Agent_core.Types.message list -> (Llm_provider.Types.message list, Agent_core.Error.t) result
