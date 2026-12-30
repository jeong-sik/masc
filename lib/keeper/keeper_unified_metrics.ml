(** Keeper_unified_metrics — Observation helpers, decision records, and
    metrics update for the unified keeper cycle.

    Extracted from keeper_unified_turn.ml to reduce godfile size.
    All functions here are pure or write-only (JSONL/SSE); no keeper
    lifecycle state is owned by this module.

    @since 0.120.0 *)

include Keeper_unified_metrics_support
include Keeper_unified_metrics_json_support

let append_decision_record
      ~config ~meta ~keeper_turn_id ~turn_ctx_cell ~observation ~latency_ms
      ~turn_end ~lane ~degraded_retry_applied ~degraded_retry_deferred
      ?turn_mode ?result ?usage_resolution ?error ?terminal_reason ?executed_runtime_id
      ()
  =
  let at = Time_compat.now () in
  let append () =
    Keeper_unified_metrics_decision.append_decision_record
      ~config ~meta ~keeper_turn_id ~turn_ctx_cell ~observation ~latency_ms
      ~turn_end ~lane ~degraded_retry_applied ~degraded_retry_deferred
      ?turn_mode ?result ?usage_resolution ?error ?terminal_reason ?executed_runtime_id
      ~at ()
  in
  match lane with
  | Keeper_execution_outcome.Autonomous _ -> append ()
  | Keeper_execution_outcome.Direct ->
    (* A direct turn counts once, even if projecting its row fails.
       The seed reads the same timestamp and outcome from a written row. *)
    Cancel_safe.observe
      ~on_exn:(fun exn ->
        Keeper_turn_helpers.report_keeper_cycle_side_effect_issue
          ~config ~keeper_name:meta.name ~side_effect:"decision_record" (Printexc.to_string exn))
      append;
    Keeper_turn_pulse.record ~base_path:config.base_path ~keeper_name:meta.name
      ~at ~cause:Keeper_turn_pulse.Chat
      (Keeper_turn_pulse.outcome_of_decision
         (Keeper_unified_metrics_decision.outcome_of_turn_end turn_end))
;;

let update_metrics_from_result = Keeper_unified_metrics_result.update_metrics_from_result
let append_metrics_snapshot = Keeper_unified_metrics_snapshot.append_metrics_snapshot
type unanswered_end = Keeper_unified_metrics_failure.unanswered_end =
  | Failed_cycle
  | Rested_cycle

let update_metrics_from_failure = Keeper_unified_metrics_failure.update_metrics_from_failure
let with_attempt_spend = Keeper_unified_metrics_failure.with_attempt_spend
