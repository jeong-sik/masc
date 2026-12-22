(** Fusion deliberation OTel metrics.

    Observation records produced by the orchestrator are mirrored as counters
    so operators can distinguish "no fusion traffic" from "fusion traffic that
    is not wired to telemetry". *)

open Fusion_types

let metric_fusion_judge_executions_total =
  Otel_metric_store_core.declare_counter "masc_fusion_judge_executions_total"

let topology_label = fusion_topology_to_string

let judge_role_of_outcome = function
  | Synthesized node -> node.role
  | Judge_failed node -> node.failed_role

(* Otel metric label. [Fusion_types.judge_role_kind_label], the name a saved
   seat graph uses, spells this same constructor "refine". *)
let judge_role_label = function
  | Single -> "single"
  | Refine_pass -> "refine_pass"
  | First _ -> "first"
  | Meta -> "meta"
  | Stage_meta _ -> "stage_meta"
  | Final_meta -> "final_meta"

let judge_outcome_label = function
  | Synthesized _ -> "synthesized"
  | Judge_failed _ -> "failed"

let record_judge_execution ~topology node =
  Otel_metric_store_core.inc_counter
    metric_fusion_judge_executions_total
    ~labels:
      [ "topology", topology_label topology
      ; "role", judge_role_label (judge_role_of_outcome node)
      ; "outcome", judge_outcome_label node
      ]
    ()
