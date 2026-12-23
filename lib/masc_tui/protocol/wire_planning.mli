(** The planning screen's wire codecs: Goals with the Tasks linked to them. *)

open Masc_tui_core

val planning_path : string

type planning_snapshot = {
  goals : Wire_goals.goal list;
  tasks : Wire_tasks.task list;
}

type task_backlog_counts = {
  todo : int;
  claimed : int;
  in_progress : int;
  awaiting_verification : int;
  done_total : int;
  cancelled : int;
}

val decode_planning_graphql :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (planning_snapshot * task_backlog_counts, string) result
(** Decode a [GET /graphql?query=...] response for {!Planning_graphql_query.query}
    via {!Planning_graphql_normalize} and the [atdgen] reader generated from
    [planning_graphql.atd]. Returns the snapshot (with [tasks = []] and
    [linked_task_count = Observed.Unreported], enriched from execution tasks)
    alongside aggregate [taskBacklog] counts, or an explicit error on GraphQL
    errors or [GoalStoreUnavailable]. *)

val enrich_planning_with_tasks :
  observed_at:Clock.Mono.t ->
  planning_snapshot ->
  Wire_tasks.task list ->
  planning_snapshot
(** Attach decoded tasks onto a planning snapshot and populate missing
    [linked_task_count] fields on goals from matching [Linked goal_id] tasks. *)
