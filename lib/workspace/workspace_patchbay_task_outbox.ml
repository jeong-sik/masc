open Result.Syntax

let drain config ~accept =
  let lock_path = Workspace_backlog.backlog_lock_path config in
  let rec drain_one () =
    let* committed = Workspace_utils_ops.with_file_lock_r config lock_path (fun () ->
      let* backlog = Workspace_backlog.read_backlog_r config in
      match Patchbay_task_input.head backlog.patchbay_task_inputs with
      | None -> Ok false
      | Some row ->
          let* () = accept row in
          let patchbay_task_inputs = Patchbay_task_input.acknowledge row backlog.patchbay_task_inputs in
          let+ _ = Workspace_backlog.write_backlog_result config {backlog with patchbay_task_inputs} in true)
        |> Result.map_error Masc_domain.masc_error_to_string |> Result.join in
    if committed then drain_one () else Ok () in
  let* snapshot = Workspace_backlog.read_backlog_r config in
  match Patchbay_task_input.head snapshot.patchbay_task_inputs with
  | None -> Ok ()
  | Some _ -> drain_one ()
