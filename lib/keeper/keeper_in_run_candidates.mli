(** The narrower requests a run sends instead of one refused for its size,
    once the attempt itself can no longer be sent again. *)

val of_request :
  Keeper_attempt_context.try_provider_ctx ->
  state:Keeper_attempt_state.attempt_state ->
  rungs:Keeper_size_refusal_ladder.history_rungs ->
  compose:
    (Agent_core.Types.message list ->
     (Llm_provider.Types.message list, Agent_core.Error.t) result) ->
  Agent_core.Types.message list ->
  Llm_provider.Types.message list ->
  Agent_core.Agent.model_input_candidates
(** [of_request ctx ~state ~rungs ~compose messages request] names what to send
    after [request], which [compose] made from [messages]. Before the run's
    checkpoint stage there is no next candidate: the ladder answers a refusal
    by sending the attempt again. *)
