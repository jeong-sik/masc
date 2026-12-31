open Masc_tui_protocol

let snapshot ~goals ~tasks : Wire_planning.planning_snapshot =
  let counts_of (goal : Wire_goals.goal) : Wire_tasks.linked_task_counts =
    let linked =
      List.filter
        (fun (task : Wire_tasks.task) ->
          match task.goal_link with
          | Wire_tasks.Linked goal_id -> String.equal goal_id goal.id
          | Wire_tasks.Unlinked -> false)
        tasks
    in
    {
      total = List.length linked;
      done_count =
        List.length
          (List.filter
             (fun (task : Wire_tasks.task) -> Wire_tasks.is_done task.status)
             linked);
    }
  in
  {
    goals;
    tasks;
    linked_counts =
      Ok
        (Wire_tasks.String_map.of_list
           (List.map (fun (goal : Wire_goals.goal) -> goal.id, Ok (counts_of goal)) goals));
  }
