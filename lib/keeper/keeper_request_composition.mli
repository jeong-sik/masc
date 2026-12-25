(** Composes every request a candidate sends, from its working ledger, the seed and the turn boundary. *)

(** One request in its two forms. The lists are parallel: the message at one
    position of [wire] is the message at that position of [history], with its
    media resolved for the provider. *)
type composed =
  { history : Agent_core.Types.message list
  ; wire : Llm_provider.Types.message list
  }

val bounded_model_input_projection :
  Keeper_attempt_context.try_provider_ctx ->
  state:Keeper_attempt_state.attempt_state ->
  agent_cell:Agent_core.Agent.t option ref ->
  media_store:Agent_core.History.media_store ->
  provider_config:Llm_provider.Provider_config.t ->
  Agent_core.Types.message list ->
  (composed, Agent_core.Error.t) result
(** The first four arguments prepare what the attempt's requests share; the
    returned function composes one request from the history it is given. *)
