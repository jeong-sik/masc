(** What an attempt sends for a history: the carried range, with the results
    that waited for this run placed in it, and what to send instead if it is
    refused for its size. *)

val model_input :
  Keeper_attempt_context.try_provider_ctx ->
  state:Keeper_attempt_state.attempt_state ->
  witness:Keeper_attempt_witness.t ->
  agent_cell:Agent_core.Agent.t option ref ->
  carrier:Keeper_client_tool_outbox.carrier option ->
  Runtime_agent.config ->
  Agent_core.Agent.model_input_projection
(** [carrier] holds the retained results; a sessionless input has none. The
    configuration says which provider's encoding the history is measured in. *)
