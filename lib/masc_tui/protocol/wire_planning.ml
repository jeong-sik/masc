open Result.Syntax
open Json_decode_fields

let planning_path = Planning_graphql_query.get_path

type planning_snapshot = {
  goals : Wire_goals.goal list;
  tasks : Wire_tasks.task list;
  linked_counts : Wire_tasks.linked_counts;
}

type task_backlog_counts = {
  todo : int;
  claimed : int;
  in_progress : int;
  awaiting_verification : int;
  done_total : int;
  cancelled : int;
}

let map_graphql_backlog_counts (tb : Planning_graphql_t.task_backlog_counts) :
    (task_backlog_counts, string) result =
  let check_nonneg name n =
    if n >= 0 then Ok n
    else Error (Printf.sprintf "taskBacklog.%s must be >= 0, got %d" name n)
  in
  let* todo = check_nonneg "todo" tb.Planning_graphql_t.todo in
  let* claimed = check_nonneg "claimed" tb.Planning_graphql_t.claimed in
  let* in_progress =
    check_nonneg "inProgress" tb.Planning_graphql_t.in_progress
  in
  let* awaiting_verification =
    check_nonneg "awaitingVerification"
      tb.Planning_graphql_t.awaiting_verification
  in
  let* done_total = check_nonneg "done" tb.Planning_graphql_t.done_count in
  let* cancelled = check_nonneg "cancelled" tb.Planning_graphql_t.cancelled in
  Ok { todo; claimed; in_progress; awaiting_verification; done_total; cancelled }

let decode_planning_graphql json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Planning_graphql_t.query_root) =
    try
      Ok
        (Planning_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("planning GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("planning GraphQL JSON error: " ^ msg)
  in
  match root.Planning_graphql_t.planning with
  | Planning_graphql_t.GoalStoreUnavailable u ->
      let reason_s =
        Wire_goals.string_of_unavailable_reason u.Planning_graphql_t.reason
      in
      let field_s =
        match Wire_common.nonblank_opt_str u.Planning_graphql_t.field with
        | Some f -> Printf.sprintf ", field=%s" f
        | None -> ""
      in
      let mirror = u.Planning_graphql_t.mirror in
      let mirror_base = Wire_goals.string_of_mirror_status mirror.Planning_graphql_t.status in
      let mirror_s =
        match mirror.Planning_graphql_t.goal_count with
        | Some n -> Printf.sprintf "%s(%d)" mirror_base n
        | None -> mirror_base
      in
      let reset_s = Wire_goals.string_of_reset_step u.Planning_graphql_t.reset_step in
      Error
        (Printf.sprintf "goal store unavailable (%s%s) at %s [mirror=%s, reset=%s]"
           reason_s field_s u.Planning_graphql_t.file mirror_s reset_s)
  | Planning_graphql_t.PlanningSnapshot snap ->
      let* goals =
        decode_list "planning.goals" Wire_goals.map_graphql_goal
          snap.Planning_graphql_t.goals
      in
      let* counts =
        map_graphql_backlog_counts snap.Planning_graphql_t.task_backlog
      in
      Ok (goals, counts)
