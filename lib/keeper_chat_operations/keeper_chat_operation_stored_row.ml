module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution
module Id = Operation.Operation_id

open Keeper_chat_sqlite.Store_error
open Result.Syntax

let scope_key id = Yojson.Safe.to_string (Keeper_execution_scope_id.to_json id)

let validate_digest field value =
  if String_util.is_lowercase_sha256_hex value
  then Ok value
  else Error (Integrity_error (field ^ " is not lowercase SHA-256 hex"))
;;

let json_of_stored field stored =
  try
    let parsed = Yojson.Safe.from_string stored in
    match Operation.canonical_json_string parsed with
    | Error detail -> Error (Integrity_error (field ^ ": " ^ detail))
    | Ok canonical when String.equal canonical stored -> Ok parsed
    | Ok _ -> Error (Integrity_error (field ^ " is not canonical JSON"))
  with
  | Yojson.Json_error detail -> Error (Integrity_error (field ^ ": " ^ detail))
;;

let text_option stmt index =
  match Sqlite3.column stmt index with
  | Sqlite3.Data.NULL -> None
  | Sqlite3.Data.TEXT value -> Some value
  | NONE | INT _ | FLOAT _ | BLOB _ -> None
;;

let float_option stmt index =
  match Sqlite3.column stmt index with
  | Sqlite3.Data.NULL -> None
  | Sqlite3.Data.FLOAT value -> Some value
  | Sqlite3.Data.INT value -> Some (Int64.to_float value)
  | NONE | TEXT _ | BLOB _ -> None
;;

let required_option field = function
  | Some value -> Ok value
  | None -> Error (Integrity_error (field ^ " is missing"))
;;

let operation_state_name stmt index =
  match Sqlite3.column_text stmt index with
  | "queued" -> Ok Operation.State_name.Queued
  | "running" -> Ok Operation.State_name.Running
  | "succeeded" -> Ok Operation.State_name.Succeeded
  | "failed" -> Ok Operation.State_name.Failed
  | "cancelled" -> Ok Operation.State_name.Cancelled
  | value -> Error (Integrity_error (Printf.sprintf "unknown state %S" value))
;;

(* Both accepted layouts have exactly the same leading columns. Selecting
   the whole table row also works for an inspection that cannot add the
   nullable final column to a journal without one. *)
let operation_columns = "operations.*"

let failure_issue stmt =
  match Sqlite3.column_count stmt with
  | 13 -> Ok None
  | 14 ->
    (match Sqlite3.column stmt 13 with
     | Sqlite3.Data.NULL -> Ok None
     | TEXT tag ->
       (match Connector_notice.of_wire tag with
        | Some _ as issue -> Ok issue
        | None -> Error (Integrity_error "unknown operation failure issue"))
     | NONE | INT _ | FLOAT _ | BLOB _ ->
       Error (Integrity_error "operation failure issue is not text"))
  | _ -> Error (Integrity_error "unexpected operation columns")
;;

let operation stmt =
  let* operation_id =
    Id.of_string (Sqlite3.column_text stmt 0)
    |> Result.map_error (fun detail -> Integrity_error detail)
  in
  let* admission_digest =
    validate_digest "admission_digest" (Sqlite3.column_text stmt 1)
  in
  let* execution_digest =
    validate_digest "execution_digest" (Sqlite3.column_text stmt 2)
  in
  let sequence = Sqlite3.column_int64 stmt 3 in
  if Int64.compare sequence 0L < 0
  then Error (Integrity_error "sequence is negative")
  else
    let* source = json_of_stored "source_json" (Sqlite3.column_text stmt 4) in
    let* input =
      match text_option stmt 5 with
      | None -> Ok None
      | Some stored -> json_of_stored "input_json" stored |> Result.map Option.some
    in
    let* () = match input with
      | None -> Ok ()
      | Some input ->
          let* actual = Operation.execution_digest input
            |> Result.map_error (fun detail -> Integrity_error detail) in
          if String.equal (Agent_core_sha256.to_hex actual) execution_digest then Ok ()
          else Error (Integrity_error "input_json does not match execution_digest")
    in
    let created_at = Sqlite3.column_double stmt 7 in
    let started_at = float_option stmt 8 in
    let completed_at = float_option stmt 9 in
    let outcome_ref = text_option stmt 10 in
    let failure_kind = text_option stmt 11 in
    let failure_detail = text_option stmt 12 in
    let* issue = failure_issue stmt in
    let* () =
      Operation.validate_timestamp ~field:"created_at" created_at
      |> Result.map_error (fun detail -> Integrity_error detail)
    in
    let* () = List.fold_left (fun result (field, value) ->
      let* () = result in
      match value with
      | None -> Ok ()
      | Some value -> Operation.validate_timestamp ~field value
          |> Result.map_error (fun detail -> Integrity_error detail))
      (Ok ()) ["started_at", started_at; "completed_at", completed_at] in
    let* state =
      let* state_name = operation_state_name stmt 6 in
      let* () = match state_name, issue with
        | Failed, _ | (Queued | Running | Succeeded | Cancelled), None -> Ok ()
        | (Queued | Running | Succeeded | Cancelled), Some _ ->
          Error (Integrity_error "operation failure issue on a non-failed operation")
      in
      match state_name with
      | Queued -> Ok Operation.Queued
      | Running ->
        let* started_at = required_option "started_at" started_at in
        Ok (Operation.Running { started_at })
      | Succeeded ->
        let* completed_at = required_option "completed_at" completed_at in
        let* outcome_ref = required_option "outcome_ref" outcome_ref in
        Ok (Operation.Succeeded { completed_at; outcome_ref })
      | Failed ->
        let* completed_at = required_option "completed_at" completed_at in
        let* kind = required_option "failure_kind" failure_kind in
        let* kind =
          Operation.failure_kind_of_string kind
          |> Result.map_error (fun detail -> Integrity_error detail)
        in
        let* detail = required_option "failure_detail" failure_detail in
        Ok
          (Operation.Failed
             { completed_at
             ; failure = { kind; detail; outcome_ref; issue }
             })
      | Cancelled ->
        let* completed_at = required_option "completed_at" completed_at in
        Ok (Operation.Cancelled { completed_at })
    in
    Ok
      { Operation.operation_id
      ; batch_membership = None
      ; admission_digest
      ; execution_digest
      ; sequence
      ; source
      ; input
      ; state
      ; created_at
      }
;;

let semantic_columns = "scope_key, revision, phase, record_json"

let semantic stmt =
  let identity = "semantic execution " ^ Sqlite3.column_text stmt 0 in
  let* json = json_of_stored identity (Sqlite3.column_text stmt 3) in
  let* execution = Semantic.of_json json
    |> Result.map_error (fun error ->
      Integrity_error (identity ^ ": " ^ Semantic.error_to_string error)) in
  if scope_key execution.id <> Sqlite3.column_text stmt 0
     || execution.revision <> Sqlite3.column_int64 stmt 1
     || Semantic.phase_name execution.phase <> Sqlite3.column_text stmt 2 then
    Error (Integrity_error (identity ^ ": index and record disagree"))
  else Ok execution
;;

let input_checkpoint_columns = "trace_id, turn_count, sha256"

let input_checkpoint stmt =
  let* trace_id = Keeper_id.Trace_id.of_string (Sqlite3.column_text stmt 0)
    |> Result.map_error (fun detail -> Integrity_error ("input checkpoint trace: " ^ detail)) in
  let turn_count = Sqlite3.column_int64 stmt 1 in
  if turn_count < 0L || turn_count > Int64.of_int max_int then
    Error (Integrity_error "input checkpoint turn is outside the host integer range")
  else
    let stored_digest = Sqlite3.column_text stmt 2 in
    let* sha256 = Agent_core_sha256.of_hex stored_digest
      |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
        Integrity_error (Printf.sprintf "input checkpoint trace %s has invalid SHA-256 %S"
          (Keeper_id.Trace_id.to_string trace_id) stored_digest)) in
    Keeper_checkpoint_ref.of_persisted ~trace_id ~turn_count:(Int64.to_int turn_count) ~sha256
    |> Result.map_error (fun (Keeper_checkpoint_ref.Negative_turn_count turn) ->
      Integrity_error (Printf.sprintf "input checkpoint trace %s has negative turn %d"
        (Keeper_id.Trace_id.to_string trace_id) turn))


let batch_membership stmt =
  let* execution_id = Id.of_string (Sqlite3.column_text stmt 0)
    |> Result.map_error (fun detail -> Integrity_error detail) in
  let* input_digest = validate_digest "batch admitted digest" (Sqlite3.column_text stmt 1) in
  Ok { Operation.execution_id; input_digest }
;;

let check_batch_digest input raw =
  let* digest = validate_digest "batch admitted digest" raw in
  match input with
  | None -> Ok digest
  | Some input ->
    let* actual = Operation.execution_digest input
      |> Result.map_error (fun detail -> Integrity_error detail) in
    if String.equal (Agent_core_sha256.to_hex actual) digest then Ok digest
    else Error (Integrity_error "batch original input digest mismatch")
;;

let batch_member stmt =
  let* id = Id.of_string (Sqlite3.column_text stmt 0)
    |> Result.map_error (fun detail -> Integrity_error detail) in
  let* input = match text_option stmt 1 with
    | None -> Ok None
    | Some raw -> json_of_stored "batch original input" raw |> Result.map Option.some in
  let* digest = check_batch_digest input (Sqlite3.column_text stmt 2) in
  Ok (id, input, digest)
;;

let retained_batch_input stmt =
  let* input = json_of_stored "batch original input" (Sqlite3.column_text stmt 0) in
  let* _digest = check_batch_digest (Some input) (Sqlite3.column_text stmt 1) in
  Ok input
;;
