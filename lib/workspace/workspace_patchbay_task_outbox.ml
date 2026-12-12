open Result.Syntax

let store_links config (backlog:Masc_domain.backlog) ~task_id ~goal_ids =
  let patchbay_task_inputs = Patchbay_task_input.resolve_links backlog.patchbay_task_inputs ~task_id ~goal_ids in
  let+ _ = Workspace_backlog.write_backlog_result config {backlog with patchbay_task_inputs} in ()

let freeze_links config (backlog:Masc_domain.backlog) ~task_id =
  if not (Patchbay_task_input.has_pending_links backlog.patchbay_task_inputs ~task_id) then Ok ()
  else
    let* goal_ids = Workspace_goal_index.task_goals_authoritative_r config ~task_id in
    store_links config backlog ~task_id ~goal_ids

let drain config ~accept =
  let lock_path = Workspace_backlog.backlog_lock_path config in
  let rec drain_one () =
    let* committed = Workspace_utils_ops.with_file_lock_r config lock_path (fun () ->
      let* backlog = Workspace_backlog.read_backlog_r config in
      let transfer row =
        let* () = accept row in
        let patchbay_task_inputs = Patchbay_task_input.acknowledge row backlog.patchbay_task_inputs in
        let+ _ = Workspace_backlog.write_backlog_result config {backlog with patchbay_task_inputs} in true in
      match Patchbay_task_input.head backlog.patchbay_task_inputs with
      | None -> Ok false
      | Some row when row.input.goal_ids = Awaiting_index ->
          (* Commit the binding before the first acceptance. A failed ACK
             must replay byte-for-byte even after later link mutations. *)
          let task_id = row.input.task_id in
          (match Workspace_goal_index.task_goals_authoritative_r config ~task_id with
           | Ok goal_ids ->
               let+ () = store_links config backlog ~task_id ~goal_ids in true
           | Error detail ->
               match Patchbay_task_input.independent_creation backlog.patchbay_task_inputs with
               | None -> Error detail
               | Some creation -> transfer creation)
      | Some row -> transfer row)
        |> Result.map_error Masc_domain.masc_error_to_string |> Result.join in
    if committed then drain_one () else Ok () in
  let* snapshot = Workspace_backlog.read_backlog_r config in
  match Patchbay_task_input.head snapshot.patchbay_task_inputs with
  | None -> Ok ()
  | Some _ -> drain_one ()
