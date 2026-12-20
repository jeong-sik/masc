(** A single provider attempt, including any in-run narrowing. *)

val provider_config_for_turn
  :  ?on_provider_failure:(Provider_failure_attribution.t option -> unit)
  -> turn_config:Types.agent_config
  -> Agent_types.t
  -> (Llm_provider.Provider_config.t, Error.t) result

val admit_provider_attempt
  :  (Binding_identity.t -> (unit, Error.t) result) option
  -> Binding_identity.t
  -> (unit, Error.t) result

(** Check replay for every candidate request before admission. Open the provider
    attempt once and return the actual request paired with its response. Exact
    fit retains the measurement and completion budgets across narrower bodies.
    Body-only calls keep their per-call timeouts. Stream frames remain attached
    to their request until that request is superseded or answers. *)
val dispatch
  :  sw:Eio.Switch.t
  -> ?clock:_ Eio.Time.clock
  -> strategy:Pipeline_common.api_strategy
  -> ?capture_id:string
  -> trace_context:(string * string) list
  -> ?on_provider_failure:(Provider_failure_attribution.t option -> unit)
  -> on_reasoning_replay_exclusion:
       (Llm_provider.Reasoning_history_projection.replay_exclusion -> unit)
  -> ?before_provider_attempt:(Binding_identity.t -> (unit, Error.t) result)
  -> provider_config:Llm_provider.Provider_config.t
  -> Agent_types.t
  -> Agent_turn.turn_preparation
  -> (Llm_provider.Types.api_response * Agent_turn.turn_request, Error.t) result
       Llm_provider.Completion_outcome.t
