open Keeper_chat_sqlite.Transaction
module Operation = Keeper_chat_operation
module Schema = Keeper_chat_operation_schema
open Result.Syntax
module Semantic = Keeper_semantic_execution

module Request_owners = Map.Make (String)

type receipt_owners = Keeper_execution_scope_id.t Request_owners.t

let receipt_owners_of_executions executions =
  List.fold_left
    (fun owners (execution : Semantic.t) ->
      List.fold_left
        (fun owners (obligation : Semantic.receipt_obligation) ->
          let* owners = owners in
          match Request_owners.find_opt obligation.request_id owners with
          | None -> Ok (Request_owners.add obligation.request_id execution.id owners)
          | Some _ ->
            Error
              (Keeper_chat_operation_store.Integrity_error
                 ("receipt request is owned by two executions: " ^ obligation.request_id)))
        owners
        execution.receipt_obligations)
    (Ok Request_owners.empty)
    executions
;;

let inspect_receipt_owners ~path =
  Keeper_chat_operation_inspection.inspect_file ~path (fun db ->
    let* () = exec db ~operation:"begin read-only inspection" "BEGIN" in
    let* () = Schema.validate_schema db in
    let* executions = Keeper_chat_operation_store.semantic_rows db ~active_only:true in
    let* () = exec db ~operation:"end read-only inspection" "COMMIT" in
    let* owners = receipt_owners_of_executions executions in
    Ok (Some owners))
  |> Result.map (function
    | None -> Request_owners.empty
    | Some owners -> owners)
;;

let receipt_owner owners ~request_id = Request_owners.find_opt request_id owners

let pending_receipt_requests executions =
  List.concat_map
    (fun (execution : Semantic.t) ->
      List.filter_map
        (fun (obligation : Semantic.receipt_obligation) ->
          match obligation.state with
          | Semantic.Pending -> Some obligation.request_id
          | Semantic.Arrived (Semantic.Receipt_in_outbox | Semantic.Source_lost) -> None)
        execution.receipt_obligations)
    executions
;;

let inspect_pending_receipt_requests ~path =
  Keeper_chat_operation_inspection.inspect_file ~path (fun db ->
    let* () = exec db ~operation:"begin read-only inspection" "BEGIN" in
    let* () = Schema.validate_schema db in
    let* executions = Keeper_chat_operation_store.semantic_rows db ~active_only:true in
    let* () = exec db ~operation:"end read-only inspection" "COMMIT" in
    let* _ = receipt_owners_of_executions executions in
    Ok (Some (pending_receipt_requests executions)))
  |> Result.map (function
    | None -> []
    | Some requests -> requests)
;;

type receipt_resolution_outcome =
  | Receipt_resolved
  | Receipt_already_arrived
  | Receipt_without_owner

let resolve_receipt store ~now ~request_id ~resolution =
  let* () = Keeper_chat_operation_store.ensure_open store in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
    let* owners = receipt_owners_of_executions executions in
    match Request_owners.find_opt request_id owners with
    | None -> Ok Receipt_without_owner
    | Some owner ->
      (match List.find_opt (fun (execution : Semantic.t) ->
         Keeper_execution_scope_id.equal execution.id owner) executions with
       | None -> Error (Keeper_chat_operation_store.Integrity_error "receipt owner is not an active execution")
       | Some expected ->
         let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Resolve_receipt { request_id; resolution }) expected in
         if Int64.equal next.revision expected.revision then Ok Receipt_already_arrived
         else
           let* () = Keeper_chat_execution_record.update_semantic store ~expected next in
           let* () = match Keeper_execution_scope_id.direct_operation_id expected.id with
             | None -> Ok ()
             | Some operation_id ->
               let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
               (match operation.state with
                | Operation.Queued ->
                  Keeper_chat_execution_record.reorder_released_execution_with_db store ~now operation ~expected next
                  |> Result.map (fun _operation -> ())
                | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Ok ()) in
           Ok Receipt_resolved))
;;

type receipt_entry =
  | Receipt_entry_pending
  | Receipt_entry_arrived
  | Receipt_entry_absent

let receipt_entry store ~request_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
  let* owners = receipt_owners_of_executions executions in
  match Request_owners.find_opt request_id owners with
  | None -> Ok Receipt_entry_absent
  | Some owner ->
    (match List.find_opt (fun (execution : Semantic.t) ->
       Keeper_execution_scope_id.equal execution.id owner) executions with
     | None -> Error (Keeper_chat_operation_store.Integrity_error "receipt owner is not an active execution")
     | Some execution ->
       (match List.find_opt (fun (entry : Semantic.receipt_obligation) ->
          String.equal entry.request_id request_id) execution.receipt_obligations with
        | None -> Error (Keeper_chat_operation_store.Integrity_error "receipt owner holds no entry for its request")
        | Some { state = Semantic.Pending; _ } -> Ok Receipt_entry_pending
        | Some { state = Semantic.Arrived (Semantic.Receipt_in_outbox | Semantic.Source_lost); _ } ->
          Ok Receipt_entry_arrived))
