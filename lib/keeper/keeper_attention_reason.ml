type t =
  | Approval_queue_unavailable
  | Turn_read_failure
  | Invalid_turn_verdict
  | Approval_pending
  | Paused_on_blocker
  | Runtime_attempts_exhausted
  | Provider_runtime_error
  | Effect_review_required
  | Fiber_unresolved
  | Sandbox_lane_failed
  | Runtime_blocked
  | Paused
  | Keepalive_stopped

let to_wire = function
  | Approval_queue_unavailable -> "approval_queue_unavailable"
  | Turn_read_failure -> "turn_read_failure"
  | Invalid_turn_verdict -> "invalid_turn_verdict"
  | Approval_pending -> "approval_pending"
  | Paused_on_blocker | Paused -> "paused"
  | Runtime_attempts_exhausted ->
    Keeper_turn_disposition.to_wire Keeper_turn_disposition.Runtime_attempts_exhausted
  | Provider_runtime_error -> "provider_runtime_error"
  | Effect_review_required -> Keeper_turn_disposition.effect_review_kind
  | Fiber_unresolved -> "fiber_unresolved"
  | Sandbox_lane_failed -> "sandbox_lane_failed"
  | Runtime_blocked -> "runtime_blocked"
  | Keepalive_stopped -> "keepalive_stopped"
;;

let inspect_runtime_trust = "inspect_keeper_runtime_trust"

let next_human_action = function
  | Approval_queue_unavailable -> "reset_runtime_state"
  | Turn_read_failure | Invalid_turn_verdict -> inspect_runtime_trust
  | Approval_pending -> "resolve_approval"
  | Paused_on_blocker -> "inspect_blocker_before_resume"
  | Runtime_attempts_exhausted -> "inspect_runtime_attempts"
  | Provider_runtime_error -> "inspect_provider_runtime_cause"
  | Effect_review_required -> Keeper_turn_disposition.effect_review_action
  | Fiber_unresolved -> "inspect_turn_finalization"
  | Sandbox_lane_failed -> "restore_execution_lane"
  | Runtime_blocked -> "inspect_runtime_blocker"
  | Paused -> "resume_or_review"
  | Keepalive_stopped -> "inspect_latest_error"
;;
