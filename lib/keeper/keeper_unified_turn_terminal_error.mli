(** Terminal error side effects of a unified keeper cycle whose turn failed.

    Two paths based on [Keeper_error_classify.is_runtime_exhausted_error]:

    - [Runtime_exhausted] — calls [Keeper_registry.mark_turn_runtime_exhausted],
      increments the [kcl_to_ktc_exhaustion] FSM edge counter, and increments
      the [agent_core_execution_errors] counter with phase [Runtime_exhausted].

    - Otherwise — sets the turn phase to [Turn_finalizing] and increments
      the [agent_core_execution_errors] counter with phase
      [Terminal_non_exhaustion].

    Side effects only. The line that ends the cycle logs the error with its
    lane and attempts. *)

val handle
  :  observation_token:Keeper_turn_observation_token.t
  -> config:Workspace.config
  -> keeper_name:string
  -> Agent_core.Error.t
  -> unit
