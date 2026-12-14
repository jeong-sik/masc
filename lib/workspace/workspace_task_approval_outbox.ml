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

let inspect (backlog : D.backlog) (item : D.pending_completion_approval) =
  let same_submission (row : D.pending_completion_approval) =
    String.equal row.verification_id item.verification_id in
  if not (String.equal item.task_id (String.trim item.task_id)) then Source.Conflict
  else Source.inspect (for_task item.task_id) same_submission ( = ) item
         backlog.pending_completion_approvals

let is_retired config ~item =
  match Workspace_backlog.read_backlog_r config with
  | Ok backlog -> inspect backlog item = Source.Retired
  | Error _ -> false

let read_pending config item =
  let open Result.Syntax in
  let* backlog = Workspace_backlog.read_backlog_r config in
  match inspect backlog item with
  | Source.Retired -> Ok None
  | Source.Conflict -> Error "conflicting pending completion approval"
  | Source.Current ->
    let* () = check_completion config backlog item in
    Ok (Some backlog)

let commit_pending commit = function
  | None -> Ok Superseded
  | Some backlog -> Result.map (fun receipt -> Published receipt) (commit backlog)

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
        Result.bind (read_pending config item) (commit_pending (fun _ -> deliver ())))
    |> function
    | Ok result -> result
    | Error refusal -> Error (Workspace_utils_ops.lease_commit_refusal_to_string refusal))

type delivery =
  | Queued
  | Unroutable of { still_unroutable : unit -> (bool, string) result }

type acknowledgement = Acknowledged | Already_retired

let acknowledge config ~item ~delivery =
  let module Confirm = Workspace_task_lifecycle_laws.VerdictConfirmation in
  let open Result.Syntax in
  let* result = under_lock config (fun () ->
    let* source = read_pending config item in
    commit_pending (fun (backlog : D.backlog) ->
      let* evidence =
        match delivery with
        | Queued -> Ok Confirm.Queue_committed
        | Unroutable { still_unroutable } ->
          let* absent = still_unroutable () in
          Ok (if absent then Confirm.No_keeper else Confirm.Retry)
      in
      match Confirm.settle (for_task item.task_id) evidence backlog.pending_completion_approvals with
      | None -> Error "a producer Keeper appeared before approval acknowledgement"
      | Some pending_completion_approvals ->
        Workspace_backlog.write_backlog_result config {backlog with pending_completion_approvals}
        |> Result.map (fun _ -> ())) source)
  in
  match result with
  | Published () -> Ok Acknowledged
  | Superseded -> Ok Already_retired
