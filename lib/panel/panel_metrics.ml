(** Metrics for the optional structured comparisons.

    Observation records produced by the orchestrator are mirrored as counters
    so operators can distinguish "no panel traffic" from "panel traffic that
    is not wired to telemetry". *)

open Panel_types

let metric_panel_judge_executions_total =
  Otel_metric_store_core.declare_counter "masc_panel_judge_executions_total"

let judge_outcome_label = function
  | Synthesized _ -> "synthesized"
  | Judge_failed _ -> "failed"

let record_judge_execution node =
  Otel_metric_store_core.inc_counter
    metric_panel_judge_executions_total
    ~labels:[ "outcome", judge_outcome_label node ]
    ()
