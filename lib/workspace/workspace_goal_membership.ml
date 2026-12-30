(* Goal and Task refer to the same physical lock keys. Workspace lies
   below Goal_store and must be able to check them at publication. *)
let goals_filename = Masc_entry.(name Goals)

let goals_path config =
  Filename.concat (Workspace_utils.masc_dir config) goals_filename

let goal_task_links_lock_path config =
  Filename.concat (Workspace_utils.tasks_dir config) ".goal-task-links"

let backlog_lock_path config =
  Filename.concat (Filename.dirname (Workspace_utils.backlog_path config)) ".backlog"

let commit config publish =
  let under path f =
    match Workspace_utils.commit_under_held_lease config path f with
    | Error refusal -> Error (Workspace_utils.lease_commit_refusal_to_string refusal)
    | Ok result -> result
  in
  under (goals_path config) (fun () ->
    under (backlog_lock_path config) (fun () ->
      under (goal_task_links_lock_path config) (fun () -> Ok (publish ()))))
