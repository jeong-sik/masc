type sessionless =
  | Completion_review
  | Fork_snapshot
  | Patch_walk
  | Slack_guest

type t =
  | Keeper_history of { trace_id : string }
  | Sessionless of sessionless

let trace_id = function
  | Keeper_history { trace_id } -> Some trace_id
  | Sessionless _ -> None

let before_fork_write source check =
  match source with
  | Sessionless Fork_snapshot ->
    Some (fun () -> Result.map_error (fun _ -> "fork model admission denied") (check ()))
  | Keeper_history _ | Sessionless (Completion_review | Patch_walk | Slack_guest) -> None
;;
