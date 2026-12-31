(** The planning screen's wire codecs: Goals with the Tasks linked to them. *)

val planning_path : string

type planning_snapshot = {
  goals : Wire_goals.goal list;
  tasks : Wire_tasks.task list;
  linked_counts : Wire_tasks.linked_counts;
}
(** The Goals of one read and the Tasks of the read that followed it. *)

type task_backlog_counts = {
  todo : int;
  claimed : int;
  in_progress : int;
  awaiting_verification : int;
  done_total : int;
  cancelled : int;
}

val decode_planning_graphql :
  Yojson.Safe.t ->
  (Wire_goals.goal list * task_backlog_counts, string) result
(** Decode a [GET /graphql?query=...] response for {!Planning_graphql_query.query}
    via {!Planning_graphql_normalize} and the [atdgen] reader generated from
    [planning_graphql.atd]. Returns the Goals alongside aggregate [taskBacklog]
    counts, or an explicit error on GraphQL errors or [GoalStoreUnavailable]. *)
