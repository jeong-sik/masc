(** Fusion deliberation OTel metrics. *)

val metric_fusion_judge_executions_total : string

val judge_outcome_label : Fusion_types.judge_outcome -> string

val record_judge_execution : Fusion_types.judge_outcome -> unit
(** Emit a counter increment for one executed judge node.
    Labels: [role] ({!Fusion_types.judge_role_kind_label}),
    [outcome] \in {synthesized, failed}. *)
