(** Composes the requests one attempt sends, each from the whole history it is
    given: which part goes, in what form, and what the ledger will read of it
    ({!Keeper_request_range}, {!Keeper_request_anchor},
    {!Keeper_request_record}). *)

(** One request in its two forms. The lists are parallel: the message at one
    position of [wire] is the message at that position of [history], with its
    media resolved for the provider. *)
type composed =
  { history : Agent_core.Types.message list
  ; wire : Llm_provider.Types.message list
  }

val composer :
  Keeper_attempt_context.try_provider_ctx ->
  state:Keeper_attempt_state.attempt_state ->
  agent_cell:Agent_core.Agent.t option ref ->
  media_store:Agent_core.History.media_store ->
  provider_config:Llm_provider.Provider_config.t ->
  Agent_core.Types.message list ->
  (composed, Agent_core.Error.t) result
(** Prepares what the attempt's requests share once the first five arguments
    are there; the function it returns composes one request. *)
