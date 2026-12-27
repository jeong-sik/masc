(** What a unified keeper cycle records when its turn ended in an error: the
    turn phase moves to [Turn_finalizing], and the [agent_core_execution_errors]
    counter goes up under phase [Turn_failed].

    Side effects only. The line that ends the cycle logs the error with its
    lane and attempts. *)

val handle
  :  observation_token:Keeper_turn_observation_token.t
  -> config:Workspace.config
  -> keeper_name:string
  -> unit
