type t =
  | Running
  | Succeeded
  | Cancelled
  | Failed
  | Completion_persistence_failed
  | Completion_durability_unknown
  | Approved
  | Rejected
  | Infrastructure_unavailable
  | Not_reviewed
  | Commit_failed
  | Execution_pending
  | Execution_repair_required
  | Raised
  | Review_cancelled
  | Superseded_by
  | Reviewed
  | Committed
  | Superseded
  | Deferred
[@@deriving enumerate]

let label = function
  | Running -> "running"
  | Succeeded -> "succeeded"
  | Cancelled -> "cancelled"
  | Failed -> "failed"
  | Completion_persistence_failed -> "completion_persistence_failed"
  | Completion_durability_unknown -> "completion_durability_unknown"
  | Approved -> "approved"
  | Rejected -> "rejected"
  | Infrastructure_unavailable -> "infrastructure_unavailable"
  | Not_reviewed -> "not_reviewed"
  | Commit_failed -> "commit_failed"
  | Execution_pending -> "execution_pending"
  | Execution_repair_required -> "execution_repair_required"
  | Raised -> "raised"
  | Review_cancelled -> "review_cancelled"
  | Superseded_by -> "superseded_by"
  | Reviewed -> "reviewed"
  | Committed -> "committed"
  | Superseded -> "superseded"
  | Deferred -> "deferred"
;;

type failure =
  { code : string
  ; detail : string
  }

let of_exact : Exact_lane_run_registry.run_status -> t * failure option = function
  | Exact_lane_run_registry.Running -> Running, None
  | Exact_lane_run_registry.Completed { outcome; _ } ->
    (match outcome with
     | Exact_lane_run_registry.Succeeded -> Succeeded, None
     | Exact_lane_run_registry.Cancelled -> Cancelled, None
     | Exact_lane_run_registry.Failed { code; detail } ->
       Failed, Some { code; detail })
  | Exact_lane_run_registry.Completion_persistence_failed { failure; _ } ->
    (match failure.Exact_lane_run_registry.state with
     | Exact_lane_run_registry.Not_persisted -> Completion_persistence_failed, None
     | Exact_lane_run_registry.Durability_unknown ->
       Completion_durability_unknown, None)
;;

let of_task : Verification_run_registry.run_status -> t = function
  | Verification_run_registry.Running -> Running
  | Verification_run_registry.Completed { outcome; _ } ->
    (match outcome with
     | Verification_run_registry.Approved _ -> Approved
     | Verification_run_registry.Rejected _ -> Rejected
     | Verification_run_registry.Infrastructure_unavailable _ ->
       Infrastructure_unavailable
     | Verification_run_registry.Not_reviewed _ -> Not_reviewed
     | Verification_run_registry.Commit_failed _ -> Commit_failed
     | Verification_run_registry.Execution_pending _ -> Execution_pending
     | Verification_run_registry.Execution_repair_required _ ->
       Execution_repair_required
     | Verification_run_registry.Raised _ -> Raised
     | Verification_run_registry.Review_cancelled _ -> Review_cancelled
     | Verification_run_registry.Superseded_by _ -> Superseded_by)
;;

let of_goal : Goal_verification_run_registry.run_status -> t = function
  | Goal_verification_run_registry.Running -> Running
  | Goal_verification_run_registry.Completed { outcome; _ } ->
    (match outcome with
     | Goal_verification_run_registry.Reviewed -> Reviewed
     | Goal_verification_run_registry.Committed -> Committed
     | Goal_verification_run_registry.Superseded _ -> Superseded
     | Goal_verification_run_registry.Deferred _ -> Deferred
     | Goal_verification_run_registry.Raised _ -> Raised
     | Goal_verification_run_registry.Review_cancelled _ -> Review_cancelled)
;;
