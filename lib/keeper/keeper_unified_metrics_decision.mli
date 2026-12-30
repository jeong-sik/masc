(** Decision-record append for unified keeper cycle metrics. *)

(** Which execution path produced a decision-record row.

    The two paths write the same record and, before #37376, disagreed about the
    same turn. Splitting them was only possible by accident: direct always
    passed [~fallback_reason:None], so a row with an applied lane and no reason
    was direct. That field is gone now, and nothing else told them apart —
    [channel] folds [Direct] into [Reactive], which serialises to the same
    ["turn"] the autonomous cycle writes, and no other column has disjoint
    values between the two.

    Closed and payload-free on purpose. It answers one question, and a string
    here would become somewhere to write something else. *)
type execution_path =
  | Direct_turn
  | Autonomous_cycle

val execution_path_to_string : execution_path -> string

val execution_path_of_string : string -> execution_path option
(** The inverse of {!execution_path_to_string}; [None] for any other label. *)

(** How a turn ended, as its decision row records it. A failed or rested turn
    carries the cause chosen where it ended, so a row whose [outcome] is
    ["error"] or ["rested"] always has [failure_cause], and no other row has
    one. *)
type turn_end =
  | Ended_success
  | Ended_checkpoint
  | Ended_input_required
  | Ended_failed of Keeper_turn_failure_cause.t
  | Ended_rested of Keeper_turn_failure_cause.t

val outcome_of_turn_end : turn_end -> Keeper_decision_outcome.t

val append_decision_record :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  keeper_turn_id:int ->
  turn_ctx_cell:Keeper_tool_call_log.turn_ctx_cell ->
  observation:Keeper_world_observation.world_observation ->
  latency_ms:int ->
  turn_end:turn_end ->
  lane:Keeper_execution_outcome.lane ->
  degraded_retry_applied:Keeper_error_classify.degraded_retry option ->
  degraded_retry_deferred:Keeper_error_classify.degraded_retry option ->
  ?turn_mode:Keeper_unified_metrics_support.turn_mode ->
  ?result:Keeper_agent_run.run_result option ->
  ?usage_resolution:Keeper_usage_resolution.t option ->
  ?error:string ->
  ?terminal_reason:Keeper_turn_terminal.t ->
  ?executed_runtime_id:string ->
  ?at:float ->
  unit ->
  unit
(** [at] is the time the turn ended, shared with the live pulse. *)
