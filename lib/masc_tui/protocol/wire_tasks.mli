(** Task wire codecs: the backlog, one Task, and its transitions. *)

val execution_tasks_path : string
val task_link_goal_path : task_id:string -> string

(** {1 Tasks & Goal Link Checks} *)

type task_status =
  | Todo
  | Claimed of { assignee : string; claimed_at : string }
  | InProgress of { assignee : string; started_at : string }
  | AwaitingVerification of {
      assignee : string;
      started_at : string;
      submitted_at : string;
      verification_id : string;
    }
  | Done of {
      assignee : string;
      completed_at : string;
      notes : string option;
    }
  | Cancelled of {
      cancelled_by : string;
      cancelled_at : string;
      reason : string option;
    }

val assignee : task_status -> string option
(** Who has the Task, had it last, or cancelled it. *)

val started_at : task_status -> string option
(** Of the work under way or awaiting its verification. *)

val is_active : task_status -> bool
(** Somebody has it. *)

val is_done : task_status -> bool

type task_goal_link =
  | Unlinked
  | Linked of string

type rejection_delivery =
  | Awaiting_delivery  (** Committed, not yet written to the producer's queue. *)
  | Delivered
      (** Written to that queue. It says the queue holds the rejection, not
          that the producer read it. *)

type unanswered_rejection = {
  committed_at : string;
  delivery : rejection_delivery;
}
(** A rejection nobody has answered. The server's backlog holds one from the
    verdict until the Task is submitted again, completed, cancelled, deleted
    or put back to Todo, and writes it on the Task's row. *)

type task_contract = Tasks_graphql_t.task_contract = {
  completion_contract : string list;
  required_evidence : string list;
}
(** What was requested when the task was created. Evidence submitted
    by the assignee belongs to the verification request. *)

val task_contract_json : task_contract -> Yojson.Safe.t

type task = {
  id : string;
  title : string;
  description : string option;
  priority : int;
  status : task_status;
  goal_link : task_goal_link;
  contract : task_contract option;
  created_at : string option;
  updated_at : string option;
  unanswered_rejection : unanswered_rejection option;
      (** [None] for a Task whose latest verdict is not such a rejection. *)
}

val check_goal_link_assignable : task -> (unit, string) result
(** Per constitution [goal_link]: goalless tasks may be linked once; tasks
    already carrying a [goal_id] are refused with [Already_assigned]. *)

val encode_task_cancel :
  task_id:string ->
  reason:string option ->
  expected_workspace:Wire_common.expected_workspace ->
  Yojson.Safe.t
(** Body for [POST /api/v1/dashboard/tasks/cancel]: [task_id], the trimmed
    [reason] when it is not blank, and the required [expected_workspace]. *)

type cancellation = Cancellation_committed | Previously_cancelled

val decode_task_cancel :
  task_id:string -> Yojson.Safe.t -> (cancellation, string) result

type task_transition_action =
  | Task_claim
  | Task_start
  | Task_release
  | Task_submit_for_verification

val task_transition_action_to_string : task_transition_action -> string
val task_transition_action_of_string : string -> task_transition_action option

val encode_task_create :
  creation_request_id:string ->
  title:string ->
  priority:int ->
  ?description:string ->
  ?goal_id:string ->
  ?completion_contract:string list ->
  ?required_evidence:string list ->
  expected_workspace:Wire_common.expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Arguments for MCP [masc_add_task]. Omit empty lists and the entire
    [contract] when neither criteria nor evidence were supplied. *)

val encode_task_transition :
  task_id:string ->
  action:task_transition_action ->
  ?notes:string ->
  expected_workspace:Wire_common.expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Arguments object for MCP [masc_transition]. *)

val encode_task_link_goal :
  goal_id:string -> expected_workspace:Wire_common.expected_workspace -> Yojson.Safe.t
(** Strict 2-field allowlist body for [POST /api/v1/tasks/:task_id/link-goal]. *)

val decode_task_link_goal :
  task_id:string -> goal_id:string -> Yojson.Safe.t -> (unit, string) result

module String_map : Map.S with type key = string

type linked_task_counts = {
  total : int;
  done_count : int;
}
(** The Tasks linked to one Goal, as the server counts them: also those that
    [tasks.currentTasks] leaves out because they ended more than a day ago or
    are archived. *)

type linked_counts = ((linked_task_counts, string) result String_map.t, string) result
(** By Goal id. An inner [Error] says why the server could not count that Goal,
    an outer one why it could count none. *)

val goal_counts :
  goal_id:string -> linked_counts -> (linked_task_counts, string) result option
(** [None] for a Goal the answer does not name. *)

type tasks_read = {
  tasks : task list;
  linked_counts : linked_counts;
}

val decode_tasks_graphql : Yojson.Safe.t -> (tasks_read, string) result
(** Decode a [GET /graphql?query=...] response for {!Tasks_graphql_query.query}
    via {!Planning_graphql_normalize} and the [atdgen] reader generated from
    [tasks_graphql.atd], returning an explicit error on GraphQL errors or
    [TasksBacklogUnavailable]. *)
