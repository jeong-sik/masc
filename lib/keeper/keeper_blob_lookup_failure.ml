type t =
  | Absent
  | Malformed_sha256
  | Unreadable

let failure_class = function
  | Absent -> Tool_result.Workflow_rejection
  | Malformed_sha256 -> Tool_result.Policy_rejection
  | Unreadable -> Tool_result.Runtime_failure
;;
