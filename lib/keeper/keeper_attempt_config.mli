(** The Agent Core configuration of one provider attempt. *)

val build :
  Keeper_attempt_context.try_provider_ctx ->
  state:Keeper_attempt_state.attempt_state ->
  witness:Keeper_attempt_witness.t ->
  permit_wait:Llm_provider.Provider_admission.permit_wait Atomic.t ->
  Llm_provider.Provider_config.t ->
  Runtime_agent.config
(** [permit_wait] is the attempt's bounded wait for the binding's admission
    permit, as Agent Core writes it: on while the wait is on, then the instant
    it settled. The stall watchdog reads the same cell.

    The configuration has no [model_input_projection]: the projection measures
    the history as this configuration's serializer carries it, so it is made
    from the finished configuration ({!Keeper_attempt_projection}). *)
