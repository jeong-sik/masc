module D = Masc_domain
module Lifecycle = Workspace_task_lifecycle_laws
module Source = Lifecycle.VerdictDelivery
module Confirm = Lifecycle.VerdictConfirmation
module Rejection = Lifecycle.Rejection
open Result.Syntax

type standing = Current | Obsolete

let pending config =
  Workspace_backlog.read_backlog_r config
  |> Result.map (fun (backlog : Masc_domain.backlog) ->
    backlog.pending_completion_rejections)

let for_task task_id (row : D.pending_completion_rejection) =
  String.equal (String.trim row.task_id) task_id

let submission (item : D.pending_completion_rejection) (row : D.pending_completion_rejection) =
  String.equal item.verification_id row.verification_id && item.authority = row.authority

let competing (backlog : D.backlog) task_id =
  let deleted = List.exists
    (fun (receipt : D.task_deletion_receipt) ->
       String.equal (D.task_deletion_task_id_to_string receipt.deleted_task_id) task_id)
    backlog.task_deletion_receipts in
  let approved = List.exists
    (fun (row : D.pending_completion_approval) -> String.equal (String.trim row.task_id) task_id)
    backlog.pending_completion_approvals in
  deleted, approved

let undecided_to_string = function
  | Rejection.Several_relations -> "multiple current completion rejection relations"
  | Rejection.Relation_of_an_alias -> "completion rejection aliases the requested Task"
  | Rejection.Payload_differs -> "completion rejection payload conflicts with the current relation"
  | Rejection.Not_its_owner ->
    "current completion rejection conflicts with its Task owner, state or verdict"
  | Rejection.Task_unread detail -> detail

let relation (backlog : D.backlog) task_id =
  Lifecycle.locate (for_task task_id)
    (backlog.pending_completion_rejections @ backlog.delivered_completion_rejections)

let standing_of_relation (backlog : Masc_domain.backlog) selected
      ~task_id ~verification_id ~producer ~reason ~authority =
  if not (String.equal task_id (String.trim task_id))
  then Error "completion rejection has a noncanonical Task id"
  else
    let owned = match Workspace_task_lifecycle.find_for_update ~task_id backlog.tasks with
      | Error error -> Lifecycle.Err_out (Masc_domain.masc_error_to_string error)
      | Ok target ->
        let running = match target with
          | Some {task_status = D.InProgress {assignee; _};
                  released_rejection_verification_id = None; _} -> Some assignee
          | Some {task_status = D.InProgress _; released_rejection_verification_id = Some _; _}
          | Some {task_status = (D.Todo | D.Claimed _ | D.AwaitingVerification _
                                | D.Done _ | D.Cancelled _); _} | None -> None in
        let deleted, approved = competing backlog task_id in
        Lifecycle.Ok_out (Rejection.active String.equal producer deleted approved running) in
    let exact (item : D.pending_completion_rejection) = String.equal item.task_id task_id in
    let same_submission (item : D.pending_completion_rejection) =
      String.equal item.verification_id verification_id && item.authority = authority in
    let same_payload (item : D.pending_completion_rejection) =
      String.equal item.producer producer && String.equal item.reason reason in
    match Rejection.recheck exact same_submission same_payload selected owned with
    | Rejection.Current -> Ok Current
    | Rejection.Obsolete -> Ok Obsolete
    | Rejection.Undecided why -> Error (undecided_to_string why)

let standing_in_backlog backlog ~task_id ~verification_id ~producer ~reason ~authority =
  standing_of_relation backlog (relation backlog task_id)
    ~task_id ~verification_id ~producer ~reason ~authority

let current_rejection backlog ~task_id =
  let invalid why = D.Task (D.Task_error.InvalidState why) in
  match relation backlog task_id with
  | Lifecycle.Missing -> Ok None
  | Lifecycle.Ambiguous -> Error (invalid (undecided_to_string Rejection.Several_relations))
  | Lifecycle.Unique item as selected ->
    let* state = standing_of_relation backlog selected ~task_id
        ~verification_id:item.verification_id ~producer:item.producer
        ~reason:item.reason ~authority:item.authority
      |> Result.map_error invalid in
    match state with
    | Current -> Ok (Some item)
    | Obsolete -> Error (invalid "the selected Task rejection is no longer current")

let submission_predecessor backlog (task : D.task) =
  let* item = current_rejection backlog ~task_id:task.id in
  match item with
  | Some rejection -> Ok (Some rejection.verification_id)
  | None -> Ok task.released_rejection_verification_id

let retire (backlog : D.backlog) ~task_id =
  let keep (item : D.pending_completion_rejection) = not (String.equal item.task_id task_id) in
  { backlog with
    pending_completion_rejections = List.filter keep backlog.pending_completion_rejections;
    delivered_completion_rejections = List.filter keep backlog.delivered_completion_rejections }

let standing config ~task_id ~verification_id ~producer ~reason ~authority =
  Result.bind (Workspace_backlog.read_backlog_r config)
    (fun backlog -> standing_in_backlog backlog
      ~task_id ~verification_id ~producer ~reason ~authority)

(* Compare the entire observation, including its commit time. Authority is
   part of the submission key so a competing judge's attempt is obsolete.
   A payload edit under that key is an unresolved conflict. *)
let inspect (backlog : D.backlog) (item : D.pending_completion_rejection) =
  let key = String.trim item.task_id in
  match Source.inspect (for_task key) (submission item) ( = ) item
          backlog.pending_completion_rejections with
  | Source.Retired -> Ok Obsolete
  | Source.Conflict -> Error "conflicting pending completion rejection"
  | Source.Current -> Ok Current

let is_retired config ~item =
  match Workspace_backlog.read_backlog_r config with
  | Ok backlog -> inspect backlog item = Ok Obsolete
  | Error _ -> false

let pending_in_backlog backlog ~(item : D.pending_completion_rejection) =
  let* current = inspect backlog item in
  match current with
  | Obsolete -> Ok Obsolete
  | Current ->
    standing_in_backlog backlog ~task_id:item.task_id ~verification_id:item.verification_id
      ~producer:item.producer ~reason:item.reason ~authority:item.authority

type 'a publication = Published of 'a | Superseded

let deliver_if_pending config ~item ~deliver =
  Workspace_verdict_source.publish config
    ~inspect:(fun () ->
      let* backlog = Workspace_backlog.read_backlog_r config in
      pending_in_backlog backlog ~item)
    ~commit:(function
      | Obsolete -> Ok Superseded
      | Current -> Result.map (fun receipt -> Published receipt) (deliver ()))

type acknowledgement = Acknowledged | Already_retired
type delivery =
  | Queued
  | Release_refused of { still_unroutable : unit -> (bool, string) result }

(* Group aliases for conflict detection only. Never use a normalized id
   to deliver an event, release work, or select a row to remove on its own.
   An invalid row can end separately only if no Task could own it. *)
let unused_identity config (backlog : D.backlog) (item : D.pending_completion_rejection) =
  let key = String.trim item.task_id in
  let deleted, approved = competing backlog key in
  if deleted || approved ||
     List.exists (for_task key) backlog.delivered_completion_rejections ||
     (Result.is_ok (Workspace_utils_ops.validate_task_id_r item.task_id)
      && D.completion_authority_has_identity item.authority)
  then Ok false
  else
    (* [find_for_update] validates an id before looking for aliases.
       Here even an invalid spelling must be checked for a live owner. *)
    if List.exists (fun (task : D.task) -> String.equal (String.trim task.id) key)
         backlog.tasks
    then Ok false
    else
      Workspace_task_id.read_archived_task_status_r config ~task_id:key
      |> Result.map Option.is_none

let acknowledge config ~(item : D.pending_completion_rejection) ~delivery =
  Workspace_verdict_source.under_lock config (fun () ->
    let* backlog = Workspace_backlog.read_backlog_r config in
    let* current = inspect backlog item in
    match current with
    | Obsolete -> Ok Already_retired
    | Current ->
      let* eligible, proof =
        match delivery with
        | Queued ->
          let* standing = standing_in_backlog backlog ~task_id:item.task_id
            ~verification_id:item.verification_id ~producer:item.producer
            ~reason:item.reason ~authority:item.authority in
          Ok (standing = Current, Confirm.Queue_committed)
        | Release_refused {still_unroutable} ->
          let* eligible = unused_identity config backlog item in
          let* absent = if eligible then still_unroutable () else Ok false in
          Ok (eligible, if absent then Confirm.No_keeper else Confirm.Retry)
      in
      match Rejection.finish (for_task (String.trim item.task_id)) (submission item) ( = ) item
              eligible proof backlog.pending_completion_rejections backlog.delivered_completion_rejections with
      | None -> Error "completion rejection cannot be confirmed against current evidence"
      | Some (pending_completion_rejections, delivered_completion_rejections) ->
        Workspace_backlog.write_backlog_result config
          {backlog with pending_completion_rejections; delivered_completion_rejections}
        |> Result.map (fun _ -> Acknowledged))
