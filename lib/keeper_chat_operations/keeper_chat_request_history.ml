open Keeper_chat_sqlite.Transaction
module Operation = Keeper_chat_operation
module Rows = Keeper_chat_operation_stored_row
module Schema = Keeper_chat_operation_schema
open Keeper_chat_operation_statement
open Result.Syntax
module Id = Operation.Operation_id
module Request_index = Keeper_chat_request_index

type request_history_cursor = Request_index.cursor =
  { created_at : float
  ; operation_id : Id.t
  }

type request_history_entry =
  { cursor : request_history_cursor
  ; state : Operation.State_name.t
  ; completed_at : float option
  }

type request_history_page =
  { entries : request_history_entry list
  ; next_cursor : request_history_cursor option
  }

type request_index_pin =
  { journal_path : string
  ; file_identity : int * int
  ; mutex : Mutex.t
  ; mutable pin : Sqlite3.db option
  }

type request_index =
  { generation : request_index_pin
  ; candidates : Request_index.t
  ; through_sequence : int64
  }

type request_history_index_advance =
  | Index_advance_behind of
      { index : request_index
      ; through_sequence : int64
      ; observed_next_sequence : int64
      }
  | Index_advance_ready of request_index
  | Index_advance_changed

type covered_request_history =
  | Covered_page of request_history_page
  | Covered_behind
  | Covered_source_changed

let request_history_row ~validate_source stmt =
  let integrity detail = Keeper_chat_operation_store.Integrity_error detail in
  let* operation_id = Id.of_string (Sqlite3.column_text stmt 0) |> Result.map_error integrity in
  let created_at = Sqlite3.column_double stmt 1 in
  let* () = Operation.validate_timestamp ~field:"created_at" created_at |> Result.map_error integrity in
  let* source = Rows.json_of_stored "source_json" (Sqlite3.column_text stmt 2)
    |> Result.map_error (fun _ -> integrity "direct request source is not canonical") in
  let* () = validate_source source in
  let* state = Rows.operation_state_name stmt 3 in
  let completed_at = Rows.float_option stmt 4 in
  let* () =
    match state, completed_at with
    | (Queued | Running), None -> Ok ()
    | (Succeeded | Failed | Cancelled), Some time ->
      Operation.validate_timestamp ~field:"completed_at" time |> Result.map_error integrity
    | (Queued | Running), Some _ | (Succeeded | Failed | Cancelled), None ->
      Error (Keeper_chat_operation_store.Integrity_error "direct request completion disagrees with its state")
  in
  Ok { cursor = { created_at; operation_id }; state; completed_at }
;;

let validate_request_history_page ~before ~limit =
  let* () =
    if limit >= 1 && limit <= 1_000 then Ok ()
    else Error (Keeper_chat_operation_store.Invalid_input "limit must be in 1..1000")
  in
  match before with
  | None -> Ok ()
  | Some cursor ->
    Operation.validate_timestamp ~field:"before.created_at" cursor.created_at
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail)
;;

let request_history_projection =
  "SELECT request.operation_id, request.created_at, request.source_json, \
   CASE WHEN member.operation_id IS NULL THEN request.state ELSE leader.state END, \
   CASE WHEN member.operation_id IS NULL THEN request.completed_at ELSE leader.completed_at END \
   FROM operations AS request \
   LEFT JOIN operation_batch_members AS member ON member.operation_id = request.operation_id \
   LEFT JOIN operations AS leader ON leader.operation_id = member.execution_id"
;;

(* Treat an unreadable source as having no established sender. SQLite CASE
   only evaluates the JSON field operations for a well-formed source. Match
   the typed decoder's ASCII trim and lowercase for historical spellings. *)
let request_history_sender =
  "CASE WHEN json_valid(request.source_json) THEN \
   CASE WHEN json_type(request.source_json, '$.sender_keeper') = 'text' \
   THEN lower(trim(json_extract(request.source_json, '$.sender_keeper'), char(32, 12, 10, 13, 9))) END END"
;;

let request_index_file path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG; st_dev; st_ino; _ } -> Ok (Some (st_dev, st_ino))
  | { Unix.st_kind = (Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK); _ } ->
    Error (Keeper_chat_operation_store.Integrity_error "operation store path is not a regular file")
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (error, _, _) -> Error (Keeper_chat_operation_store.Store_unavailable (Unix.error_message error))
;;

let open_request_index ~path =
  let* identity = request_index_file path in
  match identity with
  | None ->
    (* Let the existing inspector distinguish absence from an orphan journal. *)
    Keeper_chat_operation_inspection.inspect_file ~path (fun _ ->
      Error (Keeper_chat_operation_store.Store_unavailable "operation store appeared while opening request index"))
  | Some file_identity ->
    (* Holding a SQLite-managed connection pins the original inode. A raw
       Unix descriptor's close can release other SQLite locks in this
       process. The pin itself never takes a read snapshot. *)
    let* db =
      Sqlite_file.open_reader (Sqlite_file.Owned Keeper_chat_operation_store.sqlite_journal) path
      |> Result.map_error (fun detail -> Keeper_chat_operation_store.Store_unavailable detail)
    in
    match request_index_file path with
    | Ok (Some observed) when observed = file_identity ->
      Ok (Some
        { generation = { journal_path = path; file_identity; mutex = Mutex.create (); pin = Some db }
        ; candidates = Request_index.empty
        ; through_sequence = 0L
        })
    | (Ok _ | Error _) as changed ->
      ignore (Keeper_chat_operation_store.close_db db : bool);
      (match changed with
       | Error error -> Error error
       | Ok _ -> Error (Keeper_chat_operation_store.Store_unavailable "operation store changed while opening request index"))
;;

let close_request_index_pin generation =
  match generation.pin with
  | None -> Ok ()
  | Some db when Keeper_chat_operation_store.close_db db ->
    generation.pin <- None;
    Ok ()
  | Some _ -> Error (Keeper_chat_operation_store.Store_unavailable "failed to close request index pin")
;;

let close_request_index index =
  Mutex.protect index.generation.mutex (fun () -> close_request_index_pin index.generation)
;;

let request_index_slice db index ~next_sequence ~scan_limit =
  let operation = "read operation sequence for request index" in
  let sql =
    "SELECT request.sequence, request.operation_id, request.created_at, "
    ^ request_history_sender
    ^ " FROM operations AS request WHERE request.sequence >= ? AND request.sequence < ? \
       ORDER BY request.sequence LIMIT ?"
  in
  with_statement db ~operation sql (fun stmt ->
    let* () = bind_int64 db stmt ~operation 1 index.through_sequence in
    let* () = bind_int64 db stmt ~operation 2 next_sequence in
    let* () = bind_int64 db stmt ~operation 3 (Int64.of_int scan_limit) in
    let rec read remaining through_sequence candidates =
      if remaining = 0 then Ok { index with candidates; through_sequence }
      else
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE
        then Ok { index with candidates; through_sequence = next_sequence }
        else if rc = Sqlite3.Rc.ROW then
          let sequence = Sqlite3.column_int64 stmt 0 in
          if sequence < through_sequence || sequence >= next_sequence
          then Error (Keeper_chat_operation_store.Integrity_error "request index received an out-of-range sequence")
          else
            let* candidates =
              match Sqlite3.column stmt 3 with
              | Sqlite3.Data.NULL | Sqlite3.Data.TEXT "" -> Ok candidates
              | Sqlite3.Data.TEXT sender ->
                let* operation_id =
                  Id.of_string (Sqlite3.column_text stmt 1)
                  |> Result.map_error (fun detail -> Keeper_chat_operation_store.Integrity_error detail)
                in
                let created_at = Sqlite3.column_double stmt 2 in
                let* () =
                  Operation.validate_timestamp ~field:"created_at" created_at
                  |> Result.map_error (fun detail -> Keeper_chat_operation_store.Integrity_error detail)
                in
                Request_index.add candidates ~sender { created_at; operation_id }
                |> Result.map_error (fun _ -> Keeper_chat_operation_store.Integrity_error "request index admission changed")
              | Sqlite3.Data.(NONE | INT _ | FLOAT _ | BLOB _) ->
                Error (Keeper_chat_operation_store.Integrity_error "request index sender is not text")
            in
            read (remaining - 1) (Int64.succ sequence) candidates
        else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure db operation rc))
    in
    read scan_limit index.through_sequence index.candidates)
;;

let request_index_exact db ~sender ~validate_source cursor =
  let operation = "read indexed request evidence" in
  let sql =
    request_history_projection ^ " WHERE request.operation_id = ? AND " ^ request_history_sender ^ " = ?"
  in
  with_statement db ~operation sql (fun stmt ->
    let* () = bind_text db stmt ~operation 1 (Id.to_string cursor.operation_id) in
    let* () = bind_text db stmt ~operation 2 sender in
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW then
      let* row = request_history_row ~validate_source stmt in
      if row.cursor = cursor then Ok row
      else Error (Keeper_chat_operation_store.Integrity_error "indexed request admission no longer matches the journal")
    else if rc = Sqlite3.Rc.DONE
    then Error (Keeper_chat_operation_store.Integrity_error "indexed request no longer establishes the sender")
    else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure db operation rc)))
;;

let request_index_page db index ~sender ~validate_source ~before ~limit =
  let cursors = Request_index.select index.candidates ~sender ~before ~count:(limit + 1) in
  let rec read remaining entries = function
    | [] -> Ok { entries = List.rev entries; next_cursor = None }
    | cursor :: rest ->
      let* row = request_index_exact db ~sender ~validate_source cursor in
      (match remaining, entries with
       | 0, previous :: _ -> Ok { entries = List.rev entries; next_cursor = Some previous.cursor }
       | _, _ -> read (remaining - 1) (row :: entries) rest)
  in
  read limit [] cursors
;;

let with_request_index_snapshot index ~source_changed read =
  let generation = index.generation in
  let still_current () =
    request_index_file generation.journal_path
    |> Result.map (fun identity -> identity = Some generation.file_identity)
  in
  let inspect db =
    let* () = exec db ~operation:"begin indexed request history inspection" "BEGIN" in
    let* () = Schema.validate_schema db in
    let* next_sequence =
      single_int64 db ~operation:"read request index high water"
        "SELECT next_sequence FROM metadata WHERE singleton = 1"
    in
    let* outcome =
      if next_sequence < index.through_sequence then Ok source_changed
      else read db ~next_sequence
    in
    let* () = exec db ~operation:"end indexed request history inspection" "COMMIT" in
    Ok (Some outcome)
  in
  Mutex.protect generation.mutex (fun () ->
    match generation.pin with
    | None -> Ok source_changed
    | Some _ ->
      let* current = still_current () in
      if not current then Ok source_changed
      else
        let result = Keeper_chat_operation_inspection.inspect_file ~path:generation.journal_path inspect in
        let* current = still_current () in
        if not current then Ok source_changed
        else Result.map (Option.value ~default:source_changed) result)
;;

let advance_request_history_index index ~scan_limit =
  if scan_limit <= 0 then Error (Keeper_chat_operation_store.Invalid_input "scan_limit must be positive")
  else
    with_request_index_snapshot index ~source_changed:Index_advance_changed (fun db ~next_sequence ->
      let* index =
        if next_sequence = index.through_sequence then Ok index
        else request_index_slice db index ~next_sequence ~scan_limit
      in
      if index.through_sequence = next_sequence then Ok (Index_advance_ready index)
      else
        Ok (Index_advance_behind
              { index
              ; through_sequence = index.through_sequence
              ; observed_next_sequence = next_sequence
              }))
;;

let read_covered_request_history index ~sender ~validate_source ~before ~limit =
  let* () = validate_request_history_page ~before ~limit in
  with_request_index_snapshot index ~source_changed:Covered_source_changed (fun db ~next_sequence ->
    if next_sequence = index.through_sequence then
      let* page = request_index_page db index ~sender ~validate_source ~before ~limit in
      Ok (Covered_page page)
    else Ok Covered_behind)
;;
