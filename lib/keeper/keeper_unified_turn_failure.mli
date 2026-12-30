(** Failure-path post-processing shared by the autonomous and chat lanes. *)

(** The failed turn's route, with the error's MASC or agent-core boundary. *)
val failure_route : Agent_core.Error.t -> Keeper_runtime_failure_route.route

type turn_failure_rest =
  | Not_a_rest
  | Quota_rest of Keeper_walk_rest.provider_rest
      (** A dated quota refusal whose next dispatch waits. *)
  | Seat_contention_rest of Keeper_walk_rest.provider_rest
      (** The shared account seat stayed busy after bounded admission. *)

(** Whether a failed turn is a rest instead of a failure. A rest leaves the
    turn failure streak, the failure cause and Health as they were. The rest
    reads the walk [keeper_name]'s next turn takes, so an operator Keeper's
    reads the spare candidates too. *)
val rest_of_turn_failure
  :  ?stated_paths:Runtime_candidate_standing.stated_path list
  -> ?failure_release_at:float
  -> keeper_name:string
  -> now:float
  -> assignment_id:string
  -> route:Keeper_runtime_failure_route.route
  -> err:Agent_core.Error.t
  -> Keeper_walk_order.deferred_runtime_lane option
  -> turn_failure_rest

val record_failure_observation
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> terminal_reason:Keeper_turn_terminal.t
  -> err:Agent_core.Error.t
  -> error_text:string
  -> walk_causes:string
  -> terminal_error_origin:Keeper_unified_turn_types.keeper_cycle_failed_terminal_origin
  -> unit
(** Record one turn failure: advance the durable crash-accounting streak and
    health, then replace the live reason with this failure's typed cause (or
    its consecutive count when no cause is projected). [walk_causes] is
    {!Keeper_unified_turn_types.walk_causes_prefix} of the turn and stands
    before the error in each text recorded here. Every failure class
    counts — there is no exemption and no per-class budget. This does not
    rewrite Keeper lifecycle: the phase machine derives visibility from the
    streak, and the next successful turn (or an operator clear) resets it. *)

(** Record the direct run's terminal error in its decision row and pulse.
    A provider rest leaves the failure streak and health unchanged. Other
    errors advance the streak once through {!record_failure_observation}. *)
val record_chat_turn_failure
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> keeper_turn_id:int
  -> turn_ctx_cell:Keeper_tool_call_log.turn_ctx_cell
  -> observation:Keeper_world_observation.world_observation
  -> latency_ms:int
  -> degraded_retry_applied:Keeper_error_classify.degraded_retry option
  -> degraded_retry_deferred:Keeper_error_classify.degraded_retry option
  -> deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane option
  -> lane_terminal_error:Keeper_lane_walk.lane_terminal_error option
  -> runtime_attempt_errors:Keeper_unified_turn_types.runtime_attempt_error list
  -> Agent_core.Error.t
  -> unit
