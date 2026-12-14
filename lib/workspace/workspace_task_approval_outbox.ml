let pending config =
  Workspace_backlog.read_backlog_r config
  |> Result.map (fun (backlog : Masc_domain.backlog) ->
    backlog.pending_completion_approvals)

type 'a publication = Published of 'a | Superseded

module Source = Workspace_task_lifecycle_laws.VerdictDelivery
module D = Masc_domain

let finished = function
  | Some (D.Done { assignee; completed_at; _ }) -> Some (assignee, completed_at)
  | Some (D.Todo | D.Claimed _ | D.InProgress _ | D.AwaitingVerification _
         | D.Cancelled _) | None -> None

let check_completion config (backlog : D.backlog) (item : D.pending_completion_approval) =
  let open Result.Syntax in
  let task_id = item.task_id in
  let* live = Workspace_task_lifecycle.find_for_update ~task_id backlog.tasks
    |> Result.map_error D.masc_error_to_string in
  let* status =
    match live with
    | Some task -> Ok (Some task.task_status)
    | None -> Workspace_task_id.read_archived_task_status_r config ~task_id
  in
  let deleted = List.exists
      (fun (receipt : D.task_deletion_receipt) ->
        String.equal (D.task_deletion_task_id_to_string receipt.deleted_task_id) task_id)
      backlog.task_deletion_receipts in
  let rejects (row : D.pending_completion_rejection) =
    String.equal (String.trim row.task_id) task_id in
  let rejected = List.exists rejects backlog.pending_completion_rejections
                 || List.exists rejects backlog.delivered_completion_rejections in
  if Source.matches_done String.equal String.equal item.producer item.committed_at
       deleted rejected (finished status)
  then Ok ()
  else Error "completion approval conflicts with the Task, deletion or rejection"

let for_task task_id (row : D.pending_completion_approval) =
  String.equal (String.trim row.task_id) task_id

let with_pending config (item : D.pending_completion_approval) commit =
  let open Result.Syntax in
  let* backlog = Workspace_backlog.read_backlog_r config in
  let same_submission (row : D.pending_completion_approval) =
    String.equal row.verification_id item.verification_id in
  if not (String.equal item.task_id (String.trim item.task_id))
  then Error "completion approval has a noncanonical Task id"
  else
    match Source.inspect (for_task item.task_id) same_submission ( = ) item
            backlog.pending_completion_approvals with
    | Source.Retired -> Ok Superseded
    | Source.Conflict -> Error "conflicting pending completion approval"
    | Source.Current ->
      let* () = check_completion config backlog item in
      Result.map (fun receipt -> Published receipt) (commit backlog)

let under_lock config f =
  Workspace_utils_ops.with_file_lock_r config
    (Workspace_backlog.backlog_lock_path config) f
  |> function
  | Ok result -> result
  | Error error -> Error (D.masc_error_to_string error)

let deliver_if_pending config ~item ~deliver =
  under_lock config (fun () ->
    Workspace_utils_ops.commit_under_held_lease config
      (Workspace_backlog.backlog_lock_path config) (fun () ->
        with_pending config item (fun _ -> deliver ()))
    |> function
    | Ok result -> result
    | Error refusal -> Error (Workspace_utils_ops.lease_commit_refusal_to_string refusal))

let acknowledge config ~task_id ~verification_id =
  Workspace_utils_ops.with_file_lock_r
    config
    (Workspace_backlog.backlog_lock_path config)
    (fun () ->
      match Workspace_backlog.read_backlog_r config with
      | Error _ as error -> error
      | Ok backlog ->
        let remaining =
          List.filter
            (fun (pending : Masc_domain.pending_completion_approval) ->
              not (String.equal pending.task_id task_id
                   && String.equal pending.verification_id verification_id))
            backlog.pending_completion_approvals
        in
        if List.length remaining = List.length backlog.pending_completion_approvals
        then Ok ()
        else
          Workspace_backlog.write_backlog_result config
            { backlog with pending_completion_approvals = remaining }
          |> Result.map (fun _ -> ()))
  |> function
  | Ok result -> result
  | Error error -> Error (Masc_domain.masc_error_to_string error)
