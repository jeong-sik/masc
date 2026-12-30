(** Panel deliberation OTel metrics. *)

val record_judge_execution : Panel_types.judge_outcome -> unit
(** Record a structured comparison as synthesized or failed. *)
