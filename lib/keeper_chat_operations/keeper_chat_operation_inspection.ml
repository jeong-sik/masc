open Keeper_chat_sqlite.Transaction
module Operation = Keeper_chat_operation
module Rows = Keeper_chat_operation_stored_row
module Schema = Keeper_chat_operation_schema
open Keeper_chat_operation_statement
open Result.Syntax
module Id = Operation.Operation_id
module Semantic = Keeper_semantic_execution

type outstanding_snapshot =
  | Missing_store
  | Stored_operations of { chat_operations : Operation.t list; semantic_executions : Semantic.t list; input_checkpoints : Keeper_checkpoint_ref.t list; input_history : Keeper_chat_operation_store.input_history }

type durable_snapshot =
  | Missing_durable_store
  | Stored_durable_records of
      { chat_operations : Operation.t list
      ; batch_member_inputs : Yojson.Safe.t list
      ; semantic_executions : Semantic.t list
      ; input_checkpoints : Keeper_checkpoint_ref.t list
      ; input_history : Keeper_chat_operation_store.input_history
      }

type native_history =
  { execution_operation_id : Operation.Operation_id.t
  ; calls : Keeper_native_call.history_ref list
  }

type inspection_scope =
  | Outstanding_integrity_audit
  | Pending_inputs
  | All_durable_records

let read_batch_member_inputs db =
  with_statement db ~operation:"inspect durable batch member inputs"
    "SELECT admitted_input_json, admitted_digest FROM operation_batch_members WHERE admitted_input_json IS NOT NULL ORDER BY execution_id, position"
    (fun stmt ->
      let rec read acc =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
        else if rc = Sqlite3.Rc.ROW then
          let* input = Rows.retained_batch_input stmt in
          read (input :: acc)
        else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure db "inspect durable batch member inputs" rc))
      in read [])
;;

(* Every inspection of the Owner's file opens through
   Sqlite_file.open_reader (#36195). *)
let inspect_file ~path inspect =
  let inspect_existing () =
    match Sqlite_file.open_reader (Sqlite_file.Owned Keeper_chat_operation_store.sqlite_journal) path with
    | Error detail -> Error (Keeper_chat_operation_store.Store_unavailable detail)
    | Ok db ->
      let result =
        try inspect db with
        | Sqlite3.Error detail -> Error (Keeper_chat_operation_store.Store_unavailable detail)
      in
      if Keeper_chat_operation_store.close_db db then result
      else Error (Keeper_chat_operation_store.Store_unavailable "failed to close read-only operation store")
  in
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG; _ } -> inspect_existing ()
  | { Unix.st_kind = (Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK); _ } ->
    Error (Keeper_chat_operation_store.Integrity_error "operation store path is not a regular file")
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    (* A journal without its database is damaged evidence, not an empty queue. *)
    let rec absent_companions = function
      | [] -> Ok None
      | suffix :: rest ->
        (match Unix.lstat (path ^ suffix) with
         | _ -> Error (Keeper_chat_operation_store.Integrity_error "operation journal exists without its database")
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> absent_companions rest
         | exception Unix.Unix_error (error, _, _) -> Error (Keeper_chat_operation_store.Store_unavailable (Unix.error_message error)))
    in absent_companions
      [ Common.sqlite_journal_suffix; Common.sqlite_wal_suffix; Common.sqlite_shm_suffix ]
  | exception Unix.Unix_error (error, _, _) -> Error (Keeper_chat_operation_store.Store_unavailable (Unix.error_message error))
;;

let inspect_store_with ~scope ~path =
  let inspect db =
    let* () = exec db ~operation:"begin read-only inspection" "BEGIN" in
    let* () = Schema.validate_schema db in
    let* () = match scope with
      | Pending_inputs -> Ok ()
      | Outstanding_integrity_audit | All_durable_records ->
        let* integrity = single_text db ~operation:"check operation store integrity" "PRAGMA quick_check" in
        if String.equal integrity "ok" then Ok () else Error (Keeper_chat_operation_store.Integrity_error integrity) in
    let* chat_operations =
      with_statement db ~operation:"inspect durable operations"
        ("SELECT " ^ Rows.operation_columns ^ " FROM operations"
         ^ (match scope with Pending_inputs -> " WHERE state IN ('queued', 'running')"
            | Outstanding_integrity_audit | All_durable_records -> "") ^ " ORDER BY sequence")
        (fun stmt ->
          let rec read acc =
            let rc = Sqlite3.step stmt in
            if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
            else if rc = Sqlite3.Rc.ROW then
              let* operation = Rows.operation stmt in
              let* operation = Keeper_chat_operation_store.project_batch_with_db db operation in
              let keep = match scope with
                | All_durable_records -> true
                | Outstanding_integrity_audit | Pending_inputs -> not (Operation.is_terminal operation.state) in
              read (if keep then operation :: acc else acc)
            else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure db "inspect durable operations" rc))
          in read [])
    in
    let* batch_member_inputs =
      match scope with
      | All_durable_records -> read_batch_member_inputs db
      | Outstanding_integrity_audit | Pending_inputs -> Ok []
    in
    let* semantic_executions = match scope with
      | Pending_inputs -> Ok []
      | All_durable_records -> Keeper_chat_operation_store.semantic_rows db ~active_only:false
      | Outstanding_integrity_audit ->
        (* The selection passes over settled records. An audit decodes them
           too, and refuses the store when one does not decode. *)
        let* () = Schema.validate_saved_state db in
        Keeper_chat_execution_record.outstanding_semantic_rows db in
    let* input_history = Schema.read_input_history db in
    let* input_checkpoints = match scope with
      | Pending_inputs -> Ok []
      | All_durable_records | Outstanding_integrity_audit -> Keeper_chat_operation_store.input_checkpoint_rows db in
    let* () = exec db ~operation:"end read-only inspection" "COMMIT" in
    Ok (Some (chat_operations, batch_member_inputs, semantic_executions, input_checkpoints, input_history))
  in
  inspect_file ~path inspect
;;

let inspect_outstanding ~path =
  inspect_store_with ~scope:Outstanding_integrity_audit ~path |> Result.map (function
    | None -> Missing_store
    | Some (chat_operations, _batch_member_inputs, semantic_executions, input_checkpoints, input_history) ->
      Stored_operations { chat_operations; semantic_executions; input_checkpoints; input_history })
;;

let inspect_durable_records ~path =
  inspect_store_with ~scope:All_durable_records ~path |> Result.map (function
    | None -> Missing_durable_store
    | Some (chat_operations, batch_member_inputs, semantic_executions, input_checkpoints, input_history) ->
      Stored_durable_records { chat_operations; batch_member_inputs; semantic_executions; input_checkpoints; input_history })
;;

let inspect_pending_inputs ~path =
  inspect_store_with ~scope:Pending_inputs ~path |> Result.map (function
    | None -> None
    | Some (chat_operations, _, _, _, _) -> Some chat_operations)
;;

type request_approvals =
  { request_state : Operation.state
  ; handed_over : bool
  ; approval_ids : string list
  }

let handed_over (execution : Semantic.t) =
  match execution.phase with
  | Settled {terminal = Handed_over; _} -> true
  | Settled {terminal = (Completed | Cancelled | Failed _); _}
  | Preparing | Ready | Running | Preparing_checkpoint _ | Resuming_runtime_retry _
  | Resuming_gate _ | Recovering _ | Preparation_wait _ | Suspended _ -> false
;;

let inspect_request_approvals ~path ~operation_id =
  inspect_file ~path (fun db ->
    let* () = exec db ~operation:"begin read-only inspection" "BEGIN" in
    let* () = Schema.validate_schema db in
    let* operation = Keeper_chat_operation_store.get_with_db db operation_id in
    let* execution =
      Keeper_chat_operation_store.semantic_get_with_db db
        (Keeper_execution_scope_id.direct_operation operation_id) in
    let* () = exec db ~operation:"end read-only inspection" "COMMIT" in
    Ok (Option.map (fun (operation : Operation.t) ->
      { request_state = operation.state
      ; handed_over = Option.exists handed_over execution
      ; approval_ids = Option.fold ~none:[] ~some:Semantic.gate_approval_ids execution
      }) operation))
;;

let inspect_batch_leader ~path ~operation_id =
  inspect_file ~path (fun db ->
    let* () = exec db ~operation:"begin batch inspection" "BEGIN" in
    let* () = Schema.validate_schema db in
    let* leader =
      match Keeper_chat_operation_store.get_with_db db operation_id with
      | Error _ as error -> error
      | Ok None -> Ok None
      | Ok (Some operation) ->
        let+ member = Keeper_chat_operation_store.project_batch_with_db db operation in
        Option.map (fun (binding : Operation.batch_membership) -> binding.execution_id)
          member.batch_membership
    in
    let* () = exec db ~operation:"end batch inspection" "COMMIT" in
    Ok leader)
;;

let inspect_native_history ~path ~operation_id =
  inspect_file ~path (fun db ->
    let* () = exec db ~operation:"begin native history inspection" "BEGIN" in
    let* () = Schema.validate_schema db in
    let* requested = Keeper_chat_operation_store.operation_or_unknown db operation_id in
    let* operation = match requested.batch_membership with
      | Some member when not (Id.equal member.execution_id operation_id) ->
        Keeper_chat_operation_store.operation_or_unknown db member.execution_id
      | Some _ | None -> Ok requested in
    let* execution = Keeper_chat_execution_record.direct_execution_with_db db operation in
    let calls = match execution with
      | None -> []
      | Some execution -> execution.Semantic.native_calls in
    let* () = exec db ~operation:"end native history inspection" "COMMIT" in
    Ok (Some {execution_operation_id=operation.operation_id; calls}))
