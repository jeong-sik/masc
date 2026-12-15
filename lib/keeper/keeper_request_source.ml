type sessionless =
  | Completion_review
  | Fork_snapshot
  | Slack_guest

type t =
  | Keeper_history of { trace_id : string }
  | Sessionless of sessionless

let trace_id = function
  | Keeper_history { trace_id } -> Some trace_id
  | Sessionless _ -> None
