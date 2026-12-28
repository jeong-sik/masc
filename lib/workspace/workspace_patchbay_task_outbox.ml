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
module Task_ids = Set.Make (String)

let drain ?(prepare = fun _ -> Ok ()) config ~accept =
  let lock_path = Workspace_backlog.backlog_lock_path config in
  let with_backlog f =
    Workspace_utils_ops.with_file_lock_r config lock_path f
    |> Result.map_error Masc_domain.masc_error_to_string |> Result.join
  in
  let acknowledge row =
    with_backlog (fun () ->
      let* backlog = Workspace_backlog.read_backlog_r config in
      let patchbay_task_inputs = Patchbay_task_input.acknowledge row backlog.patchbay_task_inputs in
      (* Another pass already took the row off. *)
      if patchbay_task_inputs == backlog.patchbay_task_inputs then Ok ()
      else
        let+ _ = Workspace_backlog.write_backlog_result config {backlog with patchbay_task_inputs} in ())
  in
  let rec drain_batch () =
    (* A normal history append runs under the backlog lock after the primary
       write. Wait for that attempt before repairing any row it staged. *)
    let* snapshot = with_backlog (fun () -> Workspace_backlog.read_backlog_r config) in
    match Patchbay_task_input.pending snapshot.patchbay_task_inputs with
    | [] -> Ok ()
    | rows -> visit Task_ids.empty None rows
  and visit blocked first_error = function
    | [] ->
      (match first_error with None -> drain_batch () | Some detail -> Error detail)
    | (row : Patchbay_task_input.committed) :: rest ->
      let task_id = row.input.task_id in
      if Task_ids.mem task_id blocked then visit blocked first_error rest
      else
        match prepare row with
        | Error detail ->
          let first_error = Some (Option.value ~default:detail first_error) in
          visit (Task_ids.add task_id blocked) first_error rest
        | Ok () ->
          let* () = accept row in
          let* () = acknowledge row in
          visit blocked first_error rest
  in
  drain_batch ()
