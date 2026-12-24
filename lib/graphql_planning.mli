(** The planning, Goals and Tasks snapshots, and the cached planning read. *)

(** {1 Planning value cache} *)

val invalidate_planning_cache : ?base_path:string -> unit -> unit
(** Drop the cached domain planning snapshot for [base_path], or for every
    workspace when omitted. Called on Goal and Task mutations. *)

val planning_cache_ttl_s : float

type task_backlog_counts = {
  todo : int;
  claimed : int;
  in_progress : int;
  awaiting_verification : int;
  done_count : int;
  cancelled : int;
}

type planning_snapshot = {
  generated_at : string;
  goals : Goal_store.goal list;
  rollup : Goal_store.rollup;
  task_backlog : task_backlog_counts;
}

type cached_entry = {
  cached_at : float;
  pc_entry_id : int;
  snapshot : planning_snapshot;
}

type goals_snapshot = {
  generated_at : string;
  goals : Goal_store.goal list;
  pending_approvals_total : int;
  rollup : Goal_store.rollup;
}

type planning_cache_state = {
  pc_gen : int;
  pc_entries : cached_entry Map.Make(String).t;
}

val planning_cache : planning_cache_state Atomic.t

val compute_task_backlog_counts : Masc_domain.task list -> task_backlog_counts

val load_planning_cached :
  Workspace_utils.config ->
  (planning_snapshot * Graphql_request_context.backing_cache_stamp option, Goal_store.unavailable) result

type tasks_snapshot = {
  ts_generated_at : string;
  ts_tasks : Masc_domain.task list;
  ts_backlog : task_backlog_counts;
}

val goal_store_unavailable_typ :
  (Graphql_request_context.ctx, Goal_store.unavailable option) Gql_field_error.Schema.typ

val planning_result_typ :
  (Graphql_request_context.ctx, [ `PlanningResult ]) Gql_field_error.Schema.abstract_typ

val planning_as_snapshot :
  planning_snapshot ->
  (Graphql_request_context.ctx, [ `PlanningResult ]) Gql_field_error.Schema.abstract_value

val planning_as_unavailable :
  Goal_store.unavailable ->
  (Graphql_request_context.ctx, [ `PlanningResult ]) Gql_field_error.Schema.abstract_value

val goals_result_typ :
  (Graphql_request_context.ctx, [ `GoalsResult ]) Gql_field_error.Schema.abstract_typ

val goals_as_approval_queue_unavailable :
  Keeper_approval_queue_result.storage_error ->
  (Graphql_request_context.ctx, [ `GoalsResult ]) Gql_field_error.Schema.abstract_value

val goals_as_store_unavailable :
  Goal_store.unavailable ->
  (Graphql_request_context.ctx, [ `GoalsResult ]) Gql_field_error.Schema.abstract_value

val goals_as_task_links_unavailable :
  Graphql_goal_ledgers.goal_task_links_unavailable_view ->
  (Graphql_request_context.ctx, [ `GoalsResult ]) Gql_field_error.Schema.abstract_value

val goals_as_snapshot :
  goals_snapshot ->
  (Graphql_request_context.ctx, [ `GoalsResult ]) Gql_field_error.Schema.abstract_value

val tasks_result_typ :
  (Graphql_request_context.ctx, [ `TasksResult ]) Gql_field_error.Schema.abstract_typ

val tasks_as_snapshot :
  tasks_snapshot ->
  (Graphql_request_context.ctx, [ `TasksResult ]) Gql_field_error.Schema.abstract_value

val tasks_as_backlog_unavailable :
  string ->
  (Graphql_request_context.ctx, [ `TasksResult ]) Gql_field_error.Schema.abstract_value
