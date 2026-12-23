(** Fusion deliberation OTel metrics.

    Observation records produced by the orchestrator are mirrored as counters
    so operators can distinguish "no fusion traffic" from "fusion traffic that
    is not wired to telemetry". *)

open Fusion_types

let metric_fusion_judge_executions_total =
  Otel_metric_store_core.declare_counter "masc_fusion_judge_executions_total"

let judge_role_of_outcome = function
  | Synthesized node -> node.role
  | Judge_failed node -> node.failed_role

let judge_outcome_label = function
  | Synthesized _ -> "synthesized"
  | Judge_failed _ -> "failed"

let record_judge_execution node =
  Otel_metric_store_core.inc_counter
    metric_fusion_judge_executions_total
    ~labels:
      [ "role", judge_role_kind_label (judge_role_kind (judge_role_of_outcome node))
      ; "outcome", judge_outcome_label node
      ]
    ()
