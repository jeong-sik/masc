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
  let next blocked =
    (* A normal history append runs under the backlog lock after the primary
       write. Wait for that attempt before repairing any row it staged. *)
    with_backlog (fun () ->
      let+ snapshot = Workspace_backlog.read_backlog_r config in
      Patchbay_task_input.pending snapshot.patchbay_task_inputs
      |> List.find_opt (fun (row : Patchbay_task_input.committed) ->
           not (Task_ids.mem row.input.task_id blocked)))
  in
  let rec visit blocked first_error =
    let* selected = next blocked in
    match selected with
    | None -> (match first_error with None -> Ok () | Some detail -> Error detail)
    | Some row ->
      let task_id = row.input.task_id in
      (match prepare row with
       | Error detail ->
         let first_error = Some (Option.value ~default:detail first_error) in
         visit (Task_ids.add task_id blocked) first_error
       | Ok () ->
         (* While a repair ran, a Goal edit may have frozen this row's links.
            Use that committed row before crossing the delivery boundary. *)
         let* current =
           match row.input.goal_ids with
           | Patchbay_task_input.Known _ -> Ok (Some row)
           | Patchbay_task_input.Awaiting_index -> next blocked
         in
         match current with
         | Some current when current.sequence = row.sequence ->
           let* () = accept current in
           let* () = acknowledge current in
           visit blocked first_error
         | Some _ | None -> visit blocked first_error)
  in
  visit Task_ids.empty None
