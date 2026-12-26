module Operation = Keeper_chat_operation
module Store = Keeper_chat_operation_store
module Record = Keeper_chat_execution_record
module Semantic = Keeper_semantic_execution
open Result.Syntax

let state store ~operation_id =
  let* () = Store.ensure_open store in
  let* operation = Store.operation_or_unknown store.Store.db operation_id in
  let+ execution = Record.direct_execution_with_db store.Store.db operation in
  match execution with
  | None -> Keeper_answer_send.not_begun
  | Some (execution : Semantic.t) -> execution.answer_send
;;

let record store ~now ~operation_id change =
  let* () = Store.ensure_open store in
  Store.with_transaction store (fun () ->
    let* operation = Store.operation_or_unknown store.Store.db operation_id in
    match operation.state with
    | Operation.Queued | Operation.Cancelled _ -> Ok ()
    | Operation.Succeeded _ | Operation.Failed _ ->
      Error (Store.Not_running operation_id)
    | Operation.Running _ ->
      let* current = Record.direct_execution_with_db store.Store.db operation in
      let* { Record.recorded; begun } = Record.begin_execution ~now current in
      let* next =
        Semantic.record_answer_send ~now change begun
        |> Result.map_error (function
          | Semantic.Invalid_transition detail -> Store.Invalid_input detail
          | (Semantic.Invalid_record _ | Semantic.Native_call_unsettled | Semantic.Revision_exhausted) as error ->
            Store.Integrity_error (Semantic.error_to_string error))
      in
      Record.update_semantic store ~expected:recorded next)
;;
