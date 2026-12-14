open Result.Syntax

let store_links config (backlog:Masc_domain.backlog) ~task_id ~goal_ids =
  let patchbay_task_inputs = Patchbay_task_input.resolve_links backlog.patchbay_task_inputs ~task_id ~goal_ids in
  let+ _ = Workspace_backlog.write_backlog_result config {backlog with patchbay_task_inputs} in ()

let freeze_links config (backlog:Masc_domain.backlog) ~task_id =
  if not (Patchbay_task_input.has_pending_links backlog.patchbay_task_inputs ~task_id) then Ok ()
  else
    let* goal_ids = Workspace_goal_index.task_goals_authoritative_r config ~task_id in
    store_links config backlog ~task_id ~goal_ids

(* [accept] runs with no lock held: it routes the fact, and a receiver it
   reaches may write a Task. The row leaves the outbox only after [accept]
   took it, so a pass that stops in between hands the same row over again.
   A row written without its Goal links is handed over as it is; the
   router reads the links then. *)
let drain config ~accept =
  let lock_path = Workspace_backlog.backlog_lock_path config in
  let acknowledge row =
    Workspace_utils_ops.with_file_lock_r config lock_path (fun () ->
      let* backlog = Workspace_backlog.read_backlog_r config in
      let patchbay_task_inputs = Patchbay_task_input.acknowledge row backlog.patchbay_task_inputs in
      (* Another pass already took the row off: the head is no longer it. *)
      if patchbay_task_inputs == backlog.patchbay_task_inputs then Ok ()
      else
        let+ _ = Workspace_backlog.write_backlog_result config {backlog with patchbay_task_inputs} in ())
    |> Result.map_error Masc_domain.masc_error_to_string |> Result.join in
  let rec drain_one () =
    let* snapshot = Workspace_backlog.read_backlog_r config in
    match Patchbay_task_input.head snapshot.patchbay_task_inputs with
    | None -> Ok ()
    | Some row ->
        let* () = accept row in
        let* () = acknowledge row in
        drain_one () in
  drain_one ()
