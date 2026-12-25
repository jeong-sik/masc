type approval_lifecycle_phase =
  | Approval_requested
  | Approval_resolved_approved
  | Approval_resolved_rejected
  | Approval_replay_applied
  | Approval_replay_applied_with_warning
  | Approval_replay_failed
  | Approval_replay_indeterminate
  | Approval_continuation_recorded
  | Approval_continuation_failed

let approval_lifecycle_phase_to_label = function
  | Approval_requested -> "requested"
  | Approval_resolved_approved -> "resolved_approved"
  | Approval_resolved_rejected -> "resolved_rejected"
  | Approval_replay_applied -> "replay_applied"
  | Approval_replay_applied_with_warning -> "replay_applied_with_warning"
  | Approval_replay_failed -> "replay_failed"
  | Approval_replay_indeterminate -> "replay_indeterminate"
  | Approval_continuation_recorded -> "continuation_recorded"
  | Approval_continuation_failed -> "continuation_failed"
;;

let approval_lifecycle_phase_of_label = function
  | "requested" -> Some Approval_requested
  | "resolved_approved" -> Some Approval_resolved_approved
  | "resolved_rejected" -> Some Approval_resolved_rejected
  | "replay_applied" -> Some Approval_replay_applied
  | "replay_applied_with_warning" -> Some Approval_replay_applied_with_warning
  | "replay_failed" -> Some Approval_replay_failed
  | "replay_indeterminate" -> Some Approval_replay_indeterminate
  | "continuation_recorded" -> Some Approval_continuation_recorded
  | "continuation_failed" -> Some Approval_continuation_failed
  | _ -> None
;;

type decision_source =
  | Always_allowed
  | Auto_judge
  | Human_operator

let decision_source_to_string = function
  | Always_allowed -> "always_allowed"
  | Auto_judge -> "auto_judge"
  | Human_operator -> "human_operator"
;;

let decision_source_of_string = function
  | "always_allowed" -> Some Always_allowed
  | "auto_judge" -> Some Auto_judge
  | "human_operator" -> Some Human_operator
  | _ -> None
;;
