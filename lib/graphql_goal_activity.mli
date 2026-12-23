(** Goal activity and the most recent Keeper reference are independent
    observations. A newer task can supersede a Keeper for the first one. *)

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
  latest_keeper_ref : string option;
  latest_turn_ref : int option;
}

type goal_activity_view =
  | Activity_observed of goal_activity_observed_view
  | Activity_unavailable of string

type keeper_event

val keeper_event :
  keeper_name:string ->
  receipt:Yojson.Safe.t option ->
  decision:(float * int option) option ->
  keeper_event option
(** Keep the newest timed activity for each linked Keeper. Unreadable time cannot advance
    activity. A missing or ambiguous turn still leaves a timed event. *)

val project_activity :
  now_ts:float ->
  updated_at:string ->
  tasks:string list ->
  approvals:Yojson.Safe.t list ->
  runtime:keeper_event list ->
  goal_activity_view
(** Compare the original times before formatting. A tie across sources is
    [Gas_multiple]. Conflicting Keeper references leave both fields empty. *)
