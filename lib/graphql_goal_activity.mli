(** When a Goal last moved: its Tasks, its approvals, the Keepers that hold its
    Tasks, and the Goal's own record. *)

type goal_activity_source =
  | Gas_task
  | Gas_approval
  | Gas_runtime
  | Gas_goal_metadata
  | Gas_multiple

val all_of_goal_activity_source : goal_activity_source list
val goal_activity_source_name : goal_activity_source -> string

type goal_activity_observed_view = {
  source : goal_activity_source;
  last_activity_at : string;
  stagnation_seconds : int;
}

type goal_activity_view =
  | Activity_observed of goal_activity_observed_view
  | Activity_unavailable of string

type keeper_event

val keeper_event :
  receipt:Yojson.Safe.t option ->
  decision:float option ->
  keeper_event option
(** The later of a Keeper's newest receipt end and its newest decision-record
    time. A time that cannot be read is no activity. *)

val project_activity :
  now_ts:float ->
  updated_at:string ->
  tasks:string list ->
  approvals:Yojson.Safe.t list ->
  runtime:keeper_event list ->
  goal_activity_view
(** Compare the original times before formatting. A tie across sources is
    [Gas_multiple]. *)
