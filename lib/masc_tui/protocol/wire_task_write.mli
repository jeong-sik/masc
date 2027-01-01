val create :
  creation_request_id:string -> title:string -> priority:int ->
  description:string option -> goal_id:string option ->
  workspace:Wire_common.expected_workspace ->
  Yojson.Safe.t -> (string Wire_mcp_write.outcome, string) result
(** Returns the task ID assigned to this request. *)

type transition = Changed | Unchanged

val transition :
  task_id:string -> action:Wire_tasks.task_transition_action ->
  workspace:Wire_common.expected_workspace ->
  Yojson.Safe.t -> (transition Wire_mcp_write.outcome, string) result
