open Keeper_chat_sqlite.Transaction
module Operation = Keeper_chat_operation
module Rows = Keeper_chat_operation_stored_row
open Keeper_chat_operation_statement
open Keeper_chat_sqlite.Store_error
open Result.Syntax

type input_history = Fresh_input_history | Prior_input_history_unavailable
(** A prior journal cannot prove that a missing trace row never had input.
    This durable global floor also covers omitted historical traces. *)
let database_schema = "masc.keeper_chat_operations.v3"
let application_id = 0x4d4b4f50L
let database_user_version = 3L

let metadata_table_sql =
  Printf.sprintf "CREATE TABLE metadata (singleton INTEGER PRIMARY KEY CHECK (singleton = 1), schema TEXT NOT NULL CHECK (schema = '%s'), next_sequence INTEGER NOT NULL CHECK (next_sequence >= 0)) STRICT" database_schema
;;

let semantic_table_sql =
  "CREATE TABLE semantic_executions (scope_key TEXT PRIMARY KEY, revision INTEGER NOT NULL CHECK (revision >= 0), phase TEXT NOT NULL CHECK (phase IN ('preparing', 'ready', 'running', 'suspended', 'recovering', 'settled')), record_json TEXT NOT NULL) STRICT"
;;
let semantic_running_index_sql =
  "CREATE UNIQUE INDEX semantic_single_running ON semantic_executions(phase) WHERE phase = 'running'"
;;
let semantic_terminal_update_sql =
  "CREATE TRIGGER semantic_terminal_update_immutable BEFORE UPDATE ON semantic_executions WHEN OLD.phase = 'settled' BEGIN SELECT RAISE(ABORT, 'terminal semantic execution is immutable'); END"
;;
let semantic_terminal_delete_sql =
  "CREATE TRIGGER semantic_terminal_delete_immutable BEFORE DELETE ON semantic_executions WHEN OLD.phase = 'settled' BEGIN SELECT RAISE(ABORT, 'terminal semantic execution is immutable'); END"
;;
let failure_kind_database_values =
  Operation.all_failure_kinds
  |> List.map (fun kind -> "'" ^ Operation.failure_kind_to_string kind ^ "'")
  |> String.concat ", "
;;

type operation_layout = Without_issue | With_issue

let failure_issue_column =
  let tags = Connector_laws.all_issues
    |> List.map (fun issue -> "'" ^ Connector_notice.to_wire issue ^ "'")
    |> String.concat ", "
  in
  Printf.sprintf
    "failure_issue TEXT CHECK (failure_issue IS NULL OR (state = 'failed' AND failure_issue IN (%s)))"
    tags
;;

let operations_table_sql layout =
  Printf.sprintf
    "CREATE TABLE operations (operation_id TEXT PRIMARY KEY, admission_digest TEXT NOT NULL CHECK (length(admission_digest) = 64), execution_digest TEXT NOT NULL CHECK (length(execution_digest) = 64), sequence INTEGER NOT NULL UNIQUE CHECK (sequence >= 0), source_json TEXT NOT NULL, input_json TEXT, state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'succeeded', 'failed', 'cancelled')), created_at REAL NOT NULL CHECK (created_at >= 0), started_at REAL, completed_at REAL, outcome_ref TEXT, failure_kind TEXT CHECK (failure_kind IS NULL OR failure_kind IN (%s)), failure_detail TEXT%s, CHECK ((state = 'queued' AND input_json IS NOT NULL AND started_at IS NULL AND completed_at IS NULL AND outcome_ref IS NULL AND failure_kind IS NULL AND failure_detail IS NULL) OR (state = 'running' AND input_json IS NOT NULL AND started_at IS NOT NULL AND completed_at IS NULL AND outcome_ref IS NULL AND failure_kind IS NULL AND failure_detail IS NULL) OR (state = 'succeeded' AND input_json IS NULL AND started_at IS NOT NULL AND completed_at IS NOT NULL AND outcome_ref IS NOT NULL AND failure_kind IS NULL AND failure_detail IS NULL) OR (state = 'failed' AND input_json IS NULL AND started_at IS NOT NULL AND completed_at IS NOT NULL AND failure_kind IS NOT NULL AND failure_detail IS NOT NULL) OR (state = 'cancelled' AND input_json IS NULL AND started_at IS NULL AND completed_at IS NOT NULL AND outcome_ref IS NULL AND failure_kind IS NULL AND failure_detail IS NULL))) STRICT"
    failure_kind_database_values
    (match layout with Without_issue -> "" | With_issue -> ", " ^ failure_issue_column)
;;

let operations_state_sequence_index_sql =
  "CREATE INDEX operations_state_sequence ON operations(state, sequence)"
;;

let operations_single_running_index_sql =
  "CREATE UNIQUE INDEX operations_single_running ON operations(state) WHERE state = 'running'"
;;

let terminal_update_trigger_sql =
  "CREATE TRIGGER operations_terminal_update_immutable BEFORE UPDATE ON operations WHEN OLD.state IN ('succeeded', 'failed', 'cancelled') BEGIN SELECT RAISE(ABORT, 'terminal operation is immutable'); END"
;;

let terminal_delete_trigger_sql =
  "CREATE TRIGGER operations_terminal_delete_immutable BEFORE DELETE ON operations WHEN OLD.state IN ('succeeded', 'failed', 'cancelled') BEGIN SELECT RAISE(ABORT, 'terminal operation is immutable'); END"
;;

let batch_table_sql =
  "CREATE TABLE operation_batch_members (operation_id TEXT PRIMARY KEY REFERENCES operations(operation_id), execution_id TEXT NOT NULL REFERENCES operations(operation_id), position INTEGER NOT NULL CHECK (position >= 0), admitted_digest TEXT NOT NULL CHECK (length(admitted_digest) = 64), admitted_input_json TEXT, UNIQUE(execution_id, position)) STRICT"
;;
let input_checkpoint_table_sql =
  "CREATE TABLE input_checkpoints (trace_id TEXT PRIMARY KEY, turn_count INTEGER NOT NULL CHECK (turn_count >= 0), sha256 TEXT NOT NULL CHECK (length(sha256) = 64)) STRICT"
let input_history_table_sql =
  "CREATE TABLE input_history (singleton INTEGER PRIMARY KEY CHECK (singleton = 1), basis TEXT NOT NULL CHECK (basis IN ('fresh', 'prior_unavailable'))) STRICT"
let definition ?operation kind name sql =
  Option.value operation ~default:("create " ^ name), (kind, name, sql)

let definitions layout =
  [ definition ~operation:"create operation metadata" "table" "metadata" metadata_table_sql
  ; definition ~operation:"create operations" "table" "operations" (operations_table_sql layout)
  ; definition ~operation:"create state sequence index" "index" "operations_state_sequence" operations_state_sequence_index_sql
  ; definition ~operation:"create single running index" "index" "operations_single_running" operations_single_running_index_sql
  ; definition ~operation:"create terminal update trigger" "trigger" "operations_terminal_update_immutable" terminal_update_trigger_sql
  ; definition ~operation:"create terminal delete trigger" "trigger" "operations_terminal_delete_immutable" terminal_delete_trigger_sql
  ; definition "table" "semantic_executions" semantic_table_sql
  ; definition "index" "semantic_single_running" semantic_running_index_sql
  ; definition "trigger" "semantic_terminal_update_immutable" semantic_terminal_update_sql
  ; definition "trigger" "semantic_terminal_delete_immutable" semantic_terminal_delete_sql
  ; definition "table" "operation_batch_members" batch_table_sql
  ; definition "trigger" "batch_members_update_immutable"
      "CREATE TRIGGER batch_members_update_immutable BEFORE UPDATE ON operation_batch_members WHEN NEW.operation_id <> OLD.operation_id OR NEW.execution_id <> OLD.execution_id OR NEW.position <> OLD.position OR NEW.admitted_digest <> OLD.admitted_digest OR OLD.admitted_input_json IS NULL OR NEW.admitted_input_json IS NOT NULL OR NOT EXISTS (SELECT 1 FROM operations WHERE operation_id = OLD.execution_id AND state IN ('succeeded', 'failed', 'cancelled')) BEGIN SELECT RAISE(ABORT, 'batch membership is immutable'); END"
  ; definition "trigger" "batch_members_delete_immutable"
      "CREATE TRIGGER batch_members_delete_immutable BEFORE DELETE ON operation_batch_members BEGIN SELECT RAISE(ABORT, 'batch membership is immutable'); END"
  ; definition ~operation:"create input checkpoint ownership" "table" "input_checkpoints" input_checkpoint_table_sql
  ; definition ~operation:"create input history floor" "table" "input_history" input_history_table_sql
  ]
;;

let compare_schema_object (t1, n1, s1) (t2, n2, s2) =
  let c = String.compare t1 t2 in
  if c <> 0
  then c
  else (
    let c = String.compare n1 n2 in
    if c <> 0 then c else String.compare s1 s2)
;;
let schema_objects layout =
  List.sort compare_schema_object (List.map snd (definitions layout))

let expected_schema_objects = schema_objects With_issue
let unclassified_schema_objects = schema_objects Without_issue

let read_schema_objects db =
  with_statement
    db
    ~operation:"read operation schema"
    "SELECT type, name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name"
    (fun stmt ->
       let rec loop objects =
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.DONE
         then Ok (List.rev objects)
         else if rc = Sqlite3.Rc.ROW
         then
           loop
             (( Sqlite3.column_text stmt 0
              , Sqlite3.column_text stmt 1
              , Sqlite3.column_text stmt 2 )
              :: objects)
         else Error (Store_unavailable (Sqlite_file.failure db "read operation schema" rc))
       in
       loop [])
;;

let initialize_schema db =
  let* () =
    List.fold_left (fun result (operation, (_, _, sql)) ->
      let* () = result in
      exec db ~operation sql) (Ok ()) (definitions With_issue)
  in
  let* () = exec db ~operation:"initialize fresh input history"
    "INSERT INTO input_history(singleton, basis) VALUES (1, 'fresh')" in
  let* () =
    exec
      db
      ~operation:"initialize operation sequence"
      (Printf.sprintf "INSERT INTO metadata(singleton, schema, next_sequence) VALUES (1, '%s', 0)" database_schema)
  in
  let* () =
    exec
      db
      ~operation:"set operation application id"
      (Printf.sprintf "PRAGMA application_id=%Ld" application_id)
  in
  exec
    db
    ~operation:"set operation user version"
    (Printf.sprintf "PRAGMA user_version=%Ld" database_user_version)
;;

let validate_objects db =
  let* observed_application_id = single_int64 db ~operation:"read application id" "PRAGMA application_id" in
  let* user_version = single_int64 db ~operation:"read user version" "PRAGMA user_version" in
  if observed_application_id <> application_id || user_version <> database_user_version then
    Error (Integrity_error "operation store application_id or user_version mismatch")
  else
    let* schema = single_text db ~operation:"read schema identity" "SELECT schema FROM metadata WHERE singleton = 1" in
    if schema <> database_schema then Error (Integrity_error "operation store schema identity mismatch")
    else
      let* observed = read_schema_objects db in
      if observed = expected_schema_objects then Ok With_issue
      else if observed = unclassified_schema_objects then Ok Without_issue
      else Error (Integrity_error "operation store schema objects do not exactly match")
;;

let ensure_failure_issue db =
  let* layout = validate_objects db in
  match layout with
  | With_issue -> Ok ()
  | Without_issue ->
    let* () = exec db ~operation:"add failure issue to operations"
      ("ALTER TABLE operations ADD COLUMN " ^ failure_issue_column) in
    let* layout = validate_objects db in
    (match layout with
     | With_issue -> Ok ()
     | Without_issue -> Error (Integrity_error "operation failure issue column is missing"))
;;

let read_input_history db =
  let* basis = single_text db ~operation:"read input history floor"
    "SELECT basis FROM input_history WHERE singleton=1" in
  match basis with
  | "fresh" -> Ok Fresh_input_history
  | "prior_unavailable" -> Ok Prior_input_history_unavailable
  | _ -> Error (Integrity_error "input history floor is unknown")

let validate_schema db =
  let* _layout = validate_objects db in
  let* _history = read_input_history db in
  Ok ()
;;

let validate_saved_state db =
  let* () = validate_schema db in
  let operation = "validate saved semantic executions" in
  with_statement db ~operation
    ("SELECT " ^ Rows.semantic_columns ^ " FROM semantic_executions ORDER BY scope_key")
    (fun stmt ->
      let rec loop () =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE then Ok ()
        else if rc = Sqlite3.Rc.ROW then
          let* _execution = Rows.semantic stmt in
          loop ()
        else Error (Store_unavailable (Sqlite_file.failure db operation rc))
      in
      loop ())
;;

let validate_open_candidate db =
  let* count = single_int64 db ~operation:"inspect candidate schema" "SELECT COUNT(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'" in
  if count = 0L then
    let* application_id = single_int64 db ~operation:"inspect empty application id" "PRAGMA application_id" in
    let* version = single_int64 db ~operation:"inspect empty schema version" "PRAGMA user_version" in
    if application_id = 0L && version = 0L then Ok ()
    else Error (Integrity_error "empty database has a foreign or damaged identity")
  else validate_saved_state db
;;
