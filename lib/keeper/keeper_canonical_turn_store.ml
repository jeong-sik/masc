module Turn_id = Ids.Turn_id
open Result.Syntax

type runtime_kind =
  | Agent_core_http
  | Acp_cli
  | Official_cli

let runtime_kind_to_string = function
  | Agent_core_http -> "agent_core_http"
  | Acp_cli -> "acp_cli"
  | Official_cli -> "official_cli"
;;

let runtime_kind_of_string = function
  | "agent_core_http" -> Ok Agent_core_http
  | "acp_cli" -> Ok Acp_cli
  | "official_cli" -> Ok Official_cli
  | other -> Error (Printf.sprintf "unknown canonical runtime_kind: %S" other)
;;

type canonical_turn =
  { turn_id : Turn_id.t
  ; parent_turn_id : Turn_id.t option
  ; runtime_kind : runtime_kind
  ; runtime_id : string
  ; user_input : string
  ; tool_calls_json : Yojson.Safe.t
  ; assistant_output : string
  ; usage_json : Yojson.Safe.t
  ; compaction_epoch_id : int option
  ; created_at : float
  ; input_speaker : Keeper_input_speaker.t option
  }

type handoff_context =
  { anchor : Keeper_compaction.compaction_anchor option
  ; turns_after_anchor : canonical_turn list
  ; messages : Agent_core.Types.message list
  }

type stats =
  { present : bool
  ; turn_count : int
  ; latest_turn_id : Turn_id.t option
  ; latest_runtime_kind : runtime_kind option
  ; latest_runtime_id : string option
  ; latest_created_at : float option
  ; compaction_watermark_seq : int64 option
  ; compaction_watermark_epoch : int option
  ; history_resets_count : int
  ; latest_reset_at : float option
  }

type store_error =
  | Sqlite_error of
      { operation : string
      ; detail : string
      }
  | Corrupt_record of
      { context : string
      ; detail : string
      }
  | Schema_not_current of
      { path : string
      ; found : int64
      }
  | Compaction_store of Keeper_compaction.store_error

(* Version 1: watermarks name the settled turn (RFC
   compaction-anchor-names-a-turn-atom). Version 2: each row keeps the input
   speaker (RFC the-anchor-keeps-what-a-person-asked). A store written before
   either has another user_version and is refused. *)
let schema_version = 2L

let store_error_to_string = function
  | Sqlite_error { operation; detail } ->
    Printf.sprintf "canonical turn store sqlite error (%s): %s" operation detail
  | Corrupt_record { context; detail } ->
    Printf.sprintf "canonical turn store corrupt record (%s): %s" context detail
  | Schema_not_current { path; found } ->
    Printf.sprintf
      "canonical turn store %s has user_version %Ld; this build reads %Ld only (fresh state required)"
      path
      found
      schema_version
  | Compaction_store err -> Keeper_compaction.store_error_to_string err
;;

let db_suffix = ".canonical-turns.db"
let max_retained_turns = 2000

let db_path ~keepers_dir ~keeper_id =
  Filename.concat keepers_dir (keeper_id ^ db_suffix)
;;

let delete_store ~keepers_dir ~keeper_id =
  let base = db_path ~keepers_dir ~keeper_id in
  let paths = [ base; base ^ "-wal"; base ^ "-shm"; base ^ "-journal" ] in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let rec unlink_all = function
      | [] -> Ok ()
      | path :: rest ->
        (match Unix.unlink path with
         | () -> unlink_all rest
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> unlink_all rest
         | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
         | exception Unix.Unix_error (code, fn, arg) ->
           Error
             (Sqlite_error
                { operation = "delete_store"
                ; detail =
                    Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
                })
         | exception Sys_error detail ->
           Error (Sqlite_error { operation = "delete_store"; detail }))
    in
    unlink_all paths)
;;

(* --- SQLite WAL helpers (off-domain via Domain_pool_ref) --- *)

let sqlite_err db operation rc =
  Sqlite_error
    { operation
    ; detail = Printf.sprintf "%s: %s" (Sqlite3.Rc.to_string rc) (Sqlite3.errmsg db)
    }
;;

let exec_sql db operation sql =
  match Sqlite3.exec db sql with
  | rc when Sqlite3.Rc.is_success rc -> Ok ()
  | rc -> Error (sqlite_err db operation rc)
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    Error (Sqlite_error { operation; detail })
;;

let with_stmt db operation sql f =
  match Sqlite3.prepare db sql with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    Error (Sqlite_error { operation; detail })
  | stmt ->
    Fun.protect
      ~finally:(fun () ->
        try ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t) with
        | Sqlite3.Error _ | Sqlite3.SqliteError _ -> ())
      (fun () ->
         try f stmt with
         | Sqlite3.Error detail | Sqlite3.SqliteError detail ->
           Error (Sqlite_error { operation; detail }))
;;

let bind_values db operation stmt values =
  let rec loop idx = function
    | [] -> Ok ()
    | v :: rest ->
      let rc = Sqlite3.bind stmt idx v in
      if Sqlite3.Rc.is_success rc
      then loop (idx + 1) rest
      else Error (sqlite_err db operation rc)
  in
  loop 1 values
;;

let table_exists db table_name =
  with_stmt
    db
    "check_table"
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1 LIMIT 1"
    (fun stmt ->
       let* () = bind_values db "bind_table_name" stmt [ Sqlite3.Data.TEXT table_name ] in
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.ROW
       then Ok true
       else if rc = Sqlite3.Rc.DONE
       then Ok false
       else Error (sqlite_err db "check_table" rc))
;;

let read_user_version db =
  with_stmt db "read_user_version" "PRAGMA user_version" (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW
    then Ok (Sqlite3.column_int64 stmt 0)
    else Error (sqlite_err db "read_user_version" rc))
;;

(* [`Absent] when the file holds no canonical turn tables yet. *)
let schema_state db ~path =
  let* present = table_exists db "canonical_turns" in
  if not present
  then Ok `Absent
  else
    let* found = read_user_version db in
    if Int64.equal found schema_version
    then Ok `Current
    else Error (Schema_not_current { path; found })
;;

let create_schema_in_tx db ~path =
  let* state = schema_state db ~path in
  match state with
  | `Current -> Ok ()
  | `Absent ->
    let* () =
      exec_sql
        db
        "create_canonical_turns"
        "CREATE TABLE canonical_turns (\
         seq INTEGER PRIMARY KEY AUTOINCREMENT, \
         turn_id TEXT NOT NULL UNIQUE, \
         parent_turn_id TEXT, \
         runtime_kind TEXT NOT NULL, \
         runtime_id TEXT NOT NULL, \
         user_input TEXT NOT NULL, \
         tool_calls_json TEXT NOT NULL, \
         assistant_output TEXT NOT NULL, \
         usage_json TEXT NOT NULL, \
         compaction_epoch_id INTEGER, \
         created_at REAL NOT NULL, \
         input_speaker_json TEXT)"
    in
    let* () =
      exec_sql
        db
        "create_idx_canonical_turns_seq"
        "CREATE INDEX idx_canonical_turns_seq ON canonical_turns(seq)"
    in
    let* () =
      exec_sql
        db
        "create_compaction_watermarks"
        "CREATE TABLE compaction_watermarks (\
         epoch_id INTEGER PRIMARY KEY, \
         settled_turn_id TEXT NOT NULL, \
         cutoff_seq INTEGER NOT NULL, \
         recorded_at REAL NOT NULL)"
    in
    let* () =
      exec_sql
        db
        "create_history_resets"
        "CREATE TABLE history_resets (\
         id INTEGER PRIMARY KEY CHECK (id = 1), \
         reset_after_seq INTEGER NOT NULL, \
         reset_after_anchor_epoch INTEGER NOT NULL, \
         recorded_at REAL NOT NULL)"
    in
    exec_sql
      db
      "set_user_version"
      (Printf.sprintf "PRAGMA user_version=%Ld;" schema_version)
;;

let prune_turns_through_seq_in_tx db ~max_seq =
  if max_seq <= 0L
  then Ok false
  else
    with_stmt
      db
      "prune_turns_through_seq"
      "DELETE FROM canonical_turns WHERE seq <= ?1"
      (fun stmt ->
         let* () = bind_values db "bind_prune_max_seq" stmt [ Sqlite3.Data.INT max_seq ] in
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.DONE
         then Ok (Sqlite3.changes db > 0)
         else Error (sqlite_err db "prune_turns_through_seq" rc))
;;

let prune_retention_cap_in_tx db ~retain =
  let keep = Int.max 1 retain in
  with_stmt
    db
    "prune_retention_cap"
    "DELETE FROM canonical_turns \
     WHERE seq NOT IN (SELECT seq FROM canonical_turns ORDER BY seq DESC LIMIT ?1)"
    (fun stmt ->
       let* () =
         bind_values db "bind_prune_retention_cap" stmt [ Sqlite3.Data.INT (Int64.of_int keep) ]
       in
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.DONE
       then Ok (Sqlite3.changes db > 0)
       else Error (sqlite_err db "prune_retention_cap" rc))
;;

let run_incremental_vacuum_if_pruned db ~keeper_id pruned =
  if not pruned
  then ()
  else (
    match exec_sql db "incremental_vacuum" "PRAGMA incremental_vacuum(64);" with
    | Ok () -> ()
    | Error err ->
      Log.Keeper.debug
        ~keeper_name:keeper_id
        "canonical turn store incremental_vacuum skipped: %s"
        (store_error_to_string err))
;;

let with_transaction db ~begin_sql f =
  let* () = exec_sql db "begin_tx" begin_sql in
  let rollback () =
    ignore (exec_sql db "rollback_tx" "ROLLBACK;" : (unit, store_error) result)
  in
  match f () with
  | Ok value ->
    (match exec_sql db "commit_tx" "COMMIT;" with
     | Ok () -> Ok value
     | Error _ as err ->
       rollback ();
       err)
  | Error _ as err ->
    rollback ();
    err
  | exception exn ->
    rollback ();
    raise exn
;;

(* The writer creates this file with this journal and readers open it with it. *)
let sqlite_journal = Sqlite_file.Wal

let set_journal db =
  Sqlite_file.set_journal db sqlite_journal
  |> Result.map_error (fun error ->
    Sqlite_error { operation = "pragma_wal"; detail = Sqlite_file.journal_error_to_string error })
;;

let configure_writer db =
  let* () = exec_sql db "pragma_busy" "PRAGMA busy_timeout=5000;" in
  let* () = exec_sql db "pragma_fk" "PRAGMA foreign_keys=ON;" in
  exec_sql db "pragma_sync" "PRAGMA synchronous=NORMAL;"
;;

let init_schema db ~path =
  let* () = configure_writer db in
  let* state = schema_state db ~path in
  match state with
  | `Current -> Ok ()
  | `Absent ->
    (* auto_vacuum must be set before the first table is created so SQLite
       persists INCREMENTAL (2) in the header, and journal_mode cannot change
       inside a transaction. The tables and the version are written under one
       write lock, so a second process never reads the tables at version 0. *)
    let* () = exec_sql db "pragma_auto_vacuum" "PRAGMA auto_vacuum=INCREMENTAL;" in
    let* () = set_journal db in
    with_transaction db ~begin_sql:"BEGIN IMMEDIATE;" (fun () ->
      create_schema_in_tx db ~path)
;;

(* A read opens through Sqlite_file.open_reader with the
   journal the writer sets (#36195). *)
type database_access = Read_existing | Write_existing | Write_or_create

let with_db ~access ~keepers_dir ~keeper_id f =
  let path = db_path ~keepers_dir ~keeper_id in
  let open_writer ?mode () =
    try Ok (Sqlite3.db_open ?mode path) with
    | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error detail
  in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    if access <> Write_or_create && not (Sys.file_exists path)
    then Ok None
    else (
      match
        match access with
        | Read_existing -> Sqlite_file.open_reader (Sqlite_file.Owned sqlite_journal) path
        | Write_existing -> open_writer ~mode:`NO_CREATE ()
        | Write_or_create ->
          Fs_compat.mkdir_p keepers_dir;
          (match
             Unix.openfile
               path
               [ Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC ]
               0o600
           with
           | fd ->
             Unix.close fd;
             open_writer ~mode:`NO_CREATE ()
           | exception Unix.Unix_error (Unix.EEXIST, _, _) ->
             open_writer ~mode:`NO_CREATE ()
           | exception Unix.Unix_error (code, fn, arg) ->
             Error
               (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)))
      with
      | Error detail -> Error (Sqlite_error { operation = "db_open"; detail })
      | Ok db ->
        Fun.protect
          ~finally:(fun () ->
            try ignore (Sqlite3.db_close db : bool) with
            | Sqlite3.Error _ | Sqlite3.SqliteError _ -> ())
          (fun () ->
             match access with
             | Write_or_create ->
               let* () = init_schema db ~path in
               f db
             | Write_existing ->
               let* state = schema_state db ~path in
               (match state with
                | `Absent -> Ok None
                | `Current ->
                  let* () = configure_writer db in
                  f db)
             | Read_existing ->
               let* (`Absent | `Current) = schema_state db ~path in
               f db)))
;;

let decode_json_column ~context raw =
  match Yojson.Safe.from_string raw with
  | json -> Ok json
  | exception Yojson.Json_error detail -> Error (Corrupt_record { context; detail })
;;

let decode_int64_column ~context stmt col =
  match Sqlite3.column stmt col with
  | Sqlite3.Data.INT i -> Ok i
  | Sqlite3.Data.NONE
  | Sqlite3.Data.NULL
  | Sqlite3.Data.FLOAT _
  | Sqlite3.Data.TEXT _
  | Sqlite3.Data.BLOB _ ->
    Error (Corrupt_record { context; detail = "expected INTEGER column" })
;;

let decode_opt_int64_column ~context stmt col =
  match Sqlite3.column stmt col with
  | Sqlite3.Data.NULL -> Ok None
  | Sqlite3.Data.INT i -> Ok (Some i)
  | Sqlite3.Data.NONE
  | Sqlite3.Data.FLOAT _
  | Sqlite3.Data.TEXT _
  | Sqlite3.Data.BLOB _ ->
    Error (Corrupt_record { context; detail = "expected INTEGER or NULL column" })
;;

let inspect_stats ~keepers_dir ~keeper_id =
  let* res =
    with_db ~access:Read_existing ~keepers_dir ~keeper_id (fun db ->
      let* has_turns = table_exists db "canonical_turns" in
      let* turn_count, latest_turn_id, latest_runtime_kind, latest_runtime_id, latest_created_at =
        if not has_turns
        then Ok (0, None, None, None, None)
        else (
          let* count =
            with_stmt db "count_canonical_turns" "SELECT COUNT(*) FROM canonical_turns" (fun stmt ->
              let rc = Sqlite3.step stmt in
              if rc = Sqlite3.Rc.ROW
              then Ok (Int64.to_int (Sqlite3.column_int64 stmt 0))
              else if rc = Sqlite3.Rc.DONE
              then Ok 0
              else Error (sqlite_err db "count_canonical_turns" rc))
          in
          let* latest =
            with_stmt
              db
              "latest_canonical_turn_meta"
              "SELECT turn_id, runtime_kind, runtime_id, created_at \
               FROM canonical_turns ORDER BY seq DESC LIMIT 1"
              (fun stmt ->
                 let rc = Sqlite3.step stmt in
                 if rc = Sqlite3.Rc.ROW
                 then (
                   let tid = Turn_id.of_string (Sqlite3.column_text stmt 0) in
                   let rk_raw = Sqlite3.column_text stmt 1 in
                   let* rk =
                     runtime_kind_of_string rk_raw
                     |> Result.map_error (fun detail ->
                       Corrupt_record { context = "inspect_stats.runtime_kind"; detail })
                   in
                   let rid = Sqlite3.column_text stmt 2 in
                   let created_at = Sqlite3.column_double stmt 3 in
                   Ok (Some tid, Some rk, Some rid, Some created_at))
                 else if rc = Sqlite3.Rc.DONE
                 then Ok (None, None, None, None)
                 else Error (sqlite_err db "latest_canonical_turn_meta" rc))
          in
          let tid, rk, rid, cat = latest in
          Ok (count, tid, rk, rid, cat))
      in
      let* has_watermarks = table_exists db "compaction_watermarks" in
      let* compaction_watermark_seq, compaction_watermark_epoch =
        if not has_watermarks
        then Ok (None, None)
        else
          with_stmt
            db
            "latest_compaction_watermark_meta"
            "SELECT cutoff_seq, epoch_id FROM compaction_watermarks ORDER BY epoch_id DESC LIMIT 1"
            (fun stmt ->
               let rc = Sqlite3.step stmt in
               if rc = Sqlite3.Rc.ROW
               then
                 Ok
                   ( Some (Sqlite3.column_int64 stmt 0)
                   , Some (Int64.to_int (Sqlite3.column_int64 stmt 1)) )
               else if rc = Sqlite3.Rc.DONE
               then Ok (None, None)
               else Error (sqlite_err db "latest_compaction_watermark_meta" rc))
      in
      let* has_resets = table_exists db "history_resets" in
      let* history_resets_count, latest_reset_at =
        if not has_resets
        then Ok (0, None)
        else
          with_stmt
            db
            "inspect_history_resets"
            "SELECT COUNT(*), MAX(recorded_at) FROM history_resets"
            (fun stmt ->
               let rc = Sqlite3.step stmt in
               if rc = Sqlite3.Rc.ROW
               then (
                 let cnt = Int64.to_int (Sqlite3.column_int64 stmt 0) in
                 let ts =
                   match Sqlite3.column stmt 1 with
                   | Sqlite3.Data.FLOAT f -> Some f
                   | Sqlite3.Data.INT i -> Some (Int64.to_float i)
                   | Sqlite3.Data.NULL
                   | Sqlite3.Data.NONE
                   | Sqlite3.Data.TEXT _
                   | Sqlite3.Data.BLOB _ -> None
                 in
                 Ok (cnt, ts))
               else if rc = Sqlite3.Rc.DONE
               then Ok (0, None)
               else Error (sqlite_err db "inspect_history_resets" rc))
      in
      Ok
        (Some
           { present = true
           ; turn_count
           ; latest_turn_id
           ; latest_runtime_kind
           ; latest_runtime_id
           ; latest_created_at
           ; compaction_watermark_seq
           ; compaction_watermark_epoch
           ; history_resets_count
           ; latest_reset_at
           }))
  in
  match res with
  | Some s -> Ok s
  | None ->
    Ok
      { present = false
      ; turn_count = 0
      ; latest_turn_id = None
      ; latest_runtime_kind = None
      ; latest_runtime_id = None
      ; latest_created_at = None
      ; compaction_watermark_seq = None
      ; compaction_watermark_epoch = None
      ; history_resets_count = 0
      ; latest_reset_at = None
      }
;;

(* NULL is a turn whose input carried no readable speaker; anything else is
   the speaker [Keeper_input_speaker.to_json] wrote. *)
let decode_input_speaker_column stmt index =
  match Sqlite3.column stmt index with
  | Sqlite3.Data.NULL -> Ok None
  | Sqlite3.Data.TEXT raw ->
    let* json = decode_json_column ~context:"input_speaker_json" raw in
    Keeper_input_speaker.of_json json
    |> Result.map Option.some
    |> Result.map_error (fun detail -> Corrupt_record { context = "input_speaker_json"; detail })
  | Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _ ->
    Error
      (Corrupt_record
         { context = "input_speaker_json"; detail = "expected TEXT or NULL for input_speaker_json" })
;;

let decode_row stmt =
  let* turn_id =
    match Sqlite3.column stmt 0 with
    | Sqlite3.Data.TEXT s when not (String.equal (String.trim s) "") ->
      Ok (Turn_id.of_string s)
    | Sqlite3.Data.NONE
    | Sqlite3.Data.NULL
    | Sqlite3.Data.INT _
    | Sqlite3.Data.FLOAT _
    | Sqlite3.Data.TEXT _
    | Sqlite3.Data.BLOB _ ->
      Error
        (Corrupt_record
           { context = "turn_id"
           ; detail = "expected non-blank TEXT for turn_id"
           })
  in
  let* parent_turn_id =
    match Sqlite3.column stmt 1 with
    | Sqlite3.Data.NULL -> Ok None
    | Sqlite3.Data.TEXT s when not (String.equal (String.trim s) "") ->
      Ok (Some (Turn_id.of_string s))
    | Sqlite3.Data.NONE
    | Sqlite3.Data.INT _
    | Sqlite3.Data.FLOAT _
    | Sqlite3.Data.TEXT _
    | Sqlite3.Data.BLOB _ ->
      Error
        (Corrupt_record
           { context = "parent_turn_id"
           ; detail = "expected NULL or non-blank TEXT for parent_turn_id"
           })
  in
  let* runtime_kind =
    runtime_kind_of_string (Sqlite3.column_text stmt 2)
    |> Result.map_error (fun detail -> Corrupt_record { context = "runtime_kind"; detail })
  in
  let runtime_id = Sqlite3.column_text stmt 3 in
  let user_input = Sqlite3.column_text stmt 4 in
  let* tool_calls_json =
    decode_json_column ~context:"tool_calls_json" (Sqlite3.column_text stmt 5)
  in
  let assistant_output = Sqlite3.column_text stmt 6 in
  let* usage_json =
    decode_json_column ~context:"usage_json" (Sqlite3.column_text stmt 7)
  in
  let* compaction_epoch_id =
    match Sqlite3.column stmt 8 with
    | Sqlite3.Data.NULL -> Ok None
    | Sqlite3.Data.INT i -> Ok (Some (Int64.to_int i))
    | Sqlite3.Data.NONE
    | Sqlite3.Data.FLOAT _
    | Sqlite3.Data.TEXT _
    | Sqlite3.Data.BLOB _ ->
      Error
        (Corrupt_record
           { context = "compaction_epoch_id"
           ; detail = "expected INTEGER or NULL for compaction_epoch_id"
           })
  in
  let created_at = Sqlite3.column_double stmt 9 in
  let* input_speaker = decode_input_speaker_column stmt 10 in
  Ok
    { turn_id
    ; parent_turn_id
    ; runtime_kind
    ; runtime_id
    ; user_input
    ; tool_calls_json
    ; assistant_output
    ; usage_json
    ; compaction_epoch_id
    ; created_at
    ; input_speaker
    }
;;

let select_columns =
  "turn_id, parent_turn_id, runtime_kind, runtime_id, user_input, \
   tool_calls_json, assistant_output, usage_json, compaction_epoch_id, created_at, \
   input_speaker_json"
;;

let lookup_history_reset_in_tx db =
  let* ready = table_exists db "history_resets" in
  if not ready
  then Ok (0L, 0)
  else
    with_stmt
      db
      "select_history_reset"
      "SELECT reset_after_seq, reset_after_anchor_epoch FROM history_resets WHERE id = 1 LIMIT 1"
      (fun stmt ->
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.ROW
         then (
           let* reset_after_seq =
             decode_int64_column ~context:"history_resets.reset_after_seq" stmt 0
           in
           let* reset_after_anchor_epoch =
             decode_int64_column ~context:"history_resets.reset_after_anchor_epoch" stmt 1
           in
           Ok (reset_after_seq, Int64.to_int reset_after_anchor_epoch))
         else if rc = Sqlite3.Rc.DONE
         then Ok (0L, 0)
         else Error (sqlite_err db "select_history_reset" rc))
;;

let lookup_watermark_cutoff_seq_in_tx db ~epoch_id =
  let* ready = table_exists db "compaction_watermarks" in
  if not ready
  then Ok None
  else
    with_stmt
      db
      "select_compaction_watermark"
      "SELECT cutoff_seq FROM compaction_watermarks WHERE epoch_id = ?1 LIMIT 1"
      (fun stmt ->
         let* () =
           bind_values
             db
             "bind_watermark_epoch_id"
             stmt
             [ Sqlite3.Data.INT (Int64.of_int epoch_id) ]
         in
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.ROW
         then (
           let* cutoff =
             decode_int64_column ~context:"compaction_watermarks.cutoff_seq" stmt 0
           in
           Ok (Some cutoff))
         else if rc = Sqlite3.Rc.DONE
         then Ok None
         else Error (sqlite_err db "select_compaction_watermark" rc))
;;

let lookup_prior_watermark_cutoff_seq_in_tx db ~before_epoch_id =
  let* ready = table_exists db "compaction_watermarks" in
  if not ready
  then Ok None
  else
    with_stmt
      db
      "select_prior_compaction_watermark"
      "SELECT MAX(cutoff_seq) FROM compaction_watermarks WHERE epoch_id < ?1"
      (fun stmt ->
         let* () =
           bind_values
             db
             "bind_prior_watermark_epoch_id"
             stmt
             [ Sqlite3.Data.INT (Int64.of_int before_epoch_id) ]
         in
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.ROW
         then
           decode_opt_int64_column
             ~context:"compaction_watermarks.prior_max_cutoff_seq"
             stmt
             0
         else if rc = Sqlite3.Rc.DONE
         then Ok None
         else Error (sqlite_err db "select_prior_compaction_watermark" rc))
;;

let latest_turn_id_in_tx db ~excluding_turn_id =
  let* reset_after_seq, reset_after_anchor_epoch = lookup_history_reset_in_tx db in
  let excluding_str = Turn_id.to_string excluding_turn_id in
  let* from_live =
    with_stmt
      db
      "select_parent_turn"
      "SELECT turn_id FROM canonical_turns WHERE turn_id <> ?1 AND seq > ?2 ORDER BY seq DESC LIMIT 1"
      (fun stmt ->
         let* () =
           bind_values
             db
             "bind_excluding_turn_id"
             stmt
             [ Sqlite3.Data.TEXT excluding_str; Sqlite3.Data.INT reset_after_seq ]
         in
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.ROW
         then Ok (Some (Turn_id.of_string (Sqlite3.column_text stmt 0)))
         else if rc = Sqlite3.Rc.DONE
         then Ok None
         else Error (sqlite_err db "select_parent_turn" rc))
  in
  match from_live with
  | Some _ as hit -> Ok hit
  | None ->
    (* When compaction pruned all post-reset turns, preserve parent_turn_id
       continuity across the compaction boundary using the latest post-reset
       watermark's settled turn id (never crossing a history reset). *)
    let* watermarks_ready = table_exists db "compaction_watermarks" in
    if not watermarks_ready
    then Ok None
    else
      with_stmt
        db
        "select_parent_turn_from_watermark"
        "SELECT settled_turn_id FROM compaction_watermarks \
         WHERE epoch_id > ?1 AND cutoff_seq > ?2 AND settled_turn_id <> ?3 \
         ORDER BY epoch_id DESC LIMIT 1"
        (fun stmt ->
           let* () =
             bind_values
               db
               "bind_parent_watermark"
               stmt
               [ Sqlite3.Data.INT (Int64.of_int reset_after_anchor_epoch)
               ; Sqlite3.Data.INT reset_after_seq
               ; Sqlite3.Data.TEXT excluding_str
               ]
           in
           let rc = Sqlite3.step stmt in
           if rc = Sqlite3.Rc.ROW
           then (
             match Sqlite3.column stmt 0 with
             | Sqlite3.Data.TEXT s when not (String.equal (String.trim s) "") ->
               Ok (Some (Turn_id.of_string s))
             | Sqlite3.Data.NULL
             | Sqlite3.Data.NONE
             | Sqlite3.Data.INT _
             | Sqlite3.Data.FLOAT _
             | Sqlite3.Data.TEXT _
             | Sqlite3.Data.BLOB _ ->
               Error
                 (Corrupt_record
                    { context = "compaction_watermarks.settled_turn_id"
                    ; detail = "expected non-blank TEXT for settled_turn_id"
                    }))
           else if rc = Sqlite3.Rc.DONE
           then Ok None
           else Error (sqlite_err db "select_parent_turn_from_watermark" rc))
;;

let existing_parent_in_tx db turn_id =
  with_stmt
    db
    "select_existing_parent_turn"
    "SELECT parent_turn_id FROM canonical_turns WHERE turn_id = ?1 LIMIT 1"
    (fun stmt ->
       let* () =
         bind_values
           db
           "bind_existing_turn_id"
           stmt
           [ Sqlite3.Data.TEXT (Turn_id.to_string turn_id) ]
       in
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.ROW
       then (
         match Sqlite3.column stmt 0 with
         | Sqlite3.Data.NULL -> Ok (`Exists None)
         | Sqlite3.Data.TEXT s when not (String.equal (String.trim s) "") ->
           Ok (`Exists (Some (Turn_id.of_string s)))
         | Sqlite3.Data.NONE
         | Sqlite3.Data.INT _
         | Sqlite3.Data.FLOAT _
         | Sqlite3.Data.TEXT _
         | Sqlite3.Data.BLOB _ ->
           Error
             (Corrupt_record
                { context = "existing_parent_turn_id"
                ; detail = "expected NULL or non-blank TEXT for parent_turn_id"
                }))
       else if rc = Sqlite3.Rc.DONE
       then Ok `Absent
       else Error (sqlite_err db "select_existing_parent_turn" rc))
;;

let commit_turn
      ~keepers_dir
      ~keeper_id
      ?parent_turn_id
      ~turn_id
      ~runtime_kind
      ~runtime_id
      ~user_input
      ~input_speaker
      ~tool_calls_json
      ~assistant_output
      ~usage_json
      ?compaction_epoch_id
      ?(max_retained_turns = max_retained_turns)
      ~created_at
      ()
  =
  let turn_id_str = Turn_id.to_string turn_id in
  if String.equal (String.trim turn_id_str) ""
  then
    Error
      (Corrupt_record
         { context = "commit_turn.turn_id"; detail = "turn_id must be non-blank" })
  else (
    let parent_valid =
      match parent_turn_id with
      | None -> Ok ()
      | Some pid ->
        let pid_str = Turn_id.to_string pid in
        if String.equal (String.trim pid_str) ""
        then
          Error
            (Corrupt_record
               { context = "commit_turn.parent_turn_id"
               ; detail = "parent_turn_id must be non-blank"
               })
        else if String.equal pid_str turn_id_str
        then
          Error
            (Corrupt_record
               { context = "commit_turn.parent_turn_id"
               ; detail = "parent_turn_id cannot reference turn_id itself"
               })
        else Ok ()
    in
    let* () = parent_valid in
    let* committed =
      with_db ~access:Write_or_create ~keepers_dir ~keeper_id (fun db ->
        let* turn, pruned =
          with_transaction db ~begin_sql:"BEGIN IMMEDIATE;" (fun () ->
            let* existing = existing_parent_in_tx db turn_id in
            let* resolved_parent =
              match parent_turn_id, existing with
              | Some _ as explicit, (`Exists _ | `Absent) -> Ok explicit
              | None, `Exists preserved_parent ->
                (* Preserve original parent_turn_id on idempotent re-commit so
                   re-writing an older turn never points forward in time. *)
                Ok preserved_parent
              | None, `Absent -> latest_turn_id_in_tx db ~excluding_turn_id:turn_id
            in
            let turn =
              { turn_id
              ; parent_turn_id = resolved_parent
              ; runtime_kind
              ; runtime_id
              ; user_input
              ; tool_calls_json
              ; assistant_output
              ; usage_json
              ; compaction_epoch_id
              ; created_at
              ; input_speaker
              }
            in
            let parent_data =
              match resolved_parent with
              | None -> Sqlite3.Data.NULL
              | Some pid -> Sqlite3.Data.TEXT (Turn_id.to_string pid)
            in
            let epoch_data =
              match compaction_epoch_id with
              | None -> Sqlite3.Data.NULL
              | Some ep -> Sqlite3.Data.INT (Int64.of_int ep)
            in
            let* () =
              with_stmt
                db
                "upsert_canonical_turn"
                "INSERT INTO canonical_turns \
                 (turn_id, parent_turn_id, runtime_kind, runtime_id, user_input, \
                  tool_calls_json, assistant_output, usage_json, compaction_epoch_id, created_at, \
                  input_speaker_json) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11) \
                 ON CONFLICT(turn_id) DO UPDATE SET \
                   parent_turn_id = excluded.parent_turn_id, \
                   runtime_kind = excluded.runtime_kind, \
                   runtime_id = excluded.runtime_id, \
                   user_input = excluded.user_input, \
                   tool_calls_json = excluded.tool_calls_json, \
                   assistant_output = excluded.assistant_output, \
                   usage_json = excluded.usage_json, \
                   compaction_epoch_id = excluded.compaction_epoch_id, \
                   created_at = excluded.created_at, \
                   input_speaker_json = excluded.input_speaker_json"
                (fun stmt ->
                   let* () =
                     bind_values
                       db
                       "bind_canonical_turn"
                       stmt
                       [ Sqlite3.Data.TEXT turn_id_str
                       ; parent_data
                       ; Sqlite3.Data.TEXT (runtime_kind_to_string runtime_kind)
                       ; Sqlite3.Data.TEXT runtime_id
                       ; Sqlite3.Data.TEXT user_input
                       ; Sqlite3.Data.TEXT (Yojson.Safe.to_string tool_calls_json)
                       ; Sqlite3.Data.TEXT assistant_output
                       ; Sqlite3.Data.TEXT (Yojson.Safe.to_string usage_json)
                       ; epoch_data
                       ; Sqlite3.Data.FLOAT created_at
                       ; (match input_speaker with
                          | None -> Sqlite3.Data.NULL
                          | Some speaker ->
                            Sqlite3.Data.TEXT
                              (Yojson.Safe.to_string (Keeper_input_speaker.to_json speaker)))
                       ]
                   in
                   let rc = Sqlite3.step stmt in
                   if rc = Sqlite3.Rc.DONE
                   then Ok ()
                   else Error (sqlite_err db "upsert_canonical_turn" rc))
            in
            let* pruned = prune_retention_cap_in_tx db ~retain:max_retained_turns in
            Ok (turn, pruned))
        in
        run_incremental_vacuum_if_pruned db ~keeper_id pruned;
        Ok (Some turn))
    in
    match committed with
    | Some turn -> Ok turn
    | None ->
      Error
        (Sqlite_error
           { operation = "commit_turn"
           ; detail = "write connection unexpectedly returned no committed turn"
           }))
;;

let step_all_turns db operation stmt =
  let rec loop acc =
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW
    then (
      let* row = decode_row stmt in
      loop (row :: acc))
    else if rc = Sqlite3.Rc.DONE
    then Ok (List.rev acc)
    else Error (sqlite_err db operation rc)
  in
  loop []
;;

let list_turns ~keepers_dir ~keeper_id =
  let* res =
    with_db ~access:Read_existing ~keepers_dir ~keeper_id (fun db ->
      with_transaction db ~begin_sql:"BEGIN DEFERRED;" (fun () ->
        let* ready = table_exists db "canonical_turns" in
        if not ready
        then Ok (Some [])
        else
          with_stmt
            db
            "list_turns"
            ("SELECT " ^ select_columns ^ " FROM canonical_turns ORDER BY seq ASC")
            (fun stmt ->
               let* rows = step_all_turns db "list_turns" stmt in
               Ok (Some rows))))
  in
  Ok (Option.value ~default:[] res)
;;

let canonical_turn_id_metadata_key = Keeper_turn_ref_metadata.canonical_key

let tool_context_summary_of_json = function
  | `List [] | `Null -> None
  | (`List (_ :: _) | `Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _) as json ->
    Some (Printf.sprintf "[canonical tool calls] %s" (Yojson.Safe.to_string json))
;;

let messages_of_canonical_turn (turn : canonical_turn) =
  let turn_meta = [ canonical_turn_id_metadata_key, `String (Turn_id.to_string turn.turn_id) ] in
  (* The rebuilt input says who said it, as the message the turn ran with
     did. A turn recorded without a speaker gets no entry: its readers report
     it as unknown rather than guess. *)
  let speaker_meta =
    match turn.input_speaker with
    | Some speaker -> Keeper_input_speaker.metadata speaker
    | None -> []
  in
  let user_msgs =
    if String.equal (String.trim turn.user_input) ""
    then []
    else
      [ { (Agent_core.Types.make_message
             ~role:Agent_core.Types.User
             [ Agent_core.Types.Text turn.user_input ]) with
          metadata = turn_meta @ speaker_meta
        }
      ]
  in
  let assistant_parts =
    Option.to_list
      (Option.map
         (fun summary -> Agent_core.Types.Text summary)
         (tool_context_summary_of_json turn.tool_calls_json))
    @
    if String.equal (String.trim turn.assistant_output) ""
    then []
    else [ Agent_core.Types.Text turn.assistant_output ]
  in
  let assistant_msgs =
    match assistant_parts with
    | [] -> []
    | blocks ->
      [ { (Agent_core.Types.make_message ~role:Agent_core.Types.Assistant blocks) with
          metadata = turn_meta
        }
      ]
  in
  user_msgs @ assistant_msgs
;;

let joined_text_of_message (msg : Agent_core.Types.message) =
  let parts =
    msg.content
    |> List.filter_map (function
      | Agent_core.Types.Text s -> Some s
      | Agent_core.Types.Thinking _
      | Agent_core.Types.ReasoningDetails _
      | Agent_core.Types.RedactedThinking _
      | Agent_core.Types.ToolUse _
      | Agent_core.Types.ToolResult _
      | Agent_core.Types.ToolReference _
      | Agent_core.Types.Image _
      | Agent_core.Types.Document _
      | Agent_core.Types.Audio _ -> None)
  in
  let joined = String.trim (String.concat "\n" parts) in
  let singles =
    parts
    |> List.filter_map (fun s ->
      let trimmed = String.trim s in
      if String.equal trimmed "" then None else Some trimmed)
  in
  if String.equal joined ""
  then singles
  else if List.exists (String.equal joined) singles
  then singles
  else joined :: singles
;;

let canonical_turn_id_of_message msg =
  Option.map Turn_id.to_string (Keeper_turn_ref_metadata.turn_of_message msg)
;;

type indexed_msg =
  { msg_role : Agent_core.Types.role
  ; msg_turn_id : string option
  ; msg_texts : string list
  }

let index_messages (messages : Agent_core.Types.message list) : indexed_msg array =
  Array.of_list
    (List.map
       (fun (msg : Agent_core.Types.message) ->
          { msg_role = msg.role
          ; msg_turn_id = canonical_turn_id_of_message msg
          ; msg_texts = joined_text_of_message msg
          })
       messages)
;;

(* A user message with text or a turn mark ends the search for a turn's
   reply: what follows answers that message, not the turn's input. *)
let ends_reply_search m =
  m.msg_role = Agent_core.Types.User && (m.msg_texts <> [] || Option.is_some m.msg_turn_id)
;;

(* Order-aware matching starting at [cursor]:
   1. Structural [canonical_turn_id] / [masc.bridged_turn_ref] match always wins,
      advancing past the last message carrying that turn_id.
   2. Legacy fallback ONLY matches untagged messages (never crossing or matching
      a message tagged with a different structural turn_id, and never re-matching
      messages already consumed by earlier turns). Joined per-message text
      matches [Llm_provider.Types.text_of_content], and tool-result User frames
      (empty [msg_texts]) do not prematurely terminate a multi-round turn. *)
let match_turn_from (msgs : indexed_msg array) ~cursor (turn : canonical_turn) =
  let n = Array.length msgs in
  let tid = Turn_id.to_string turn.turn_id in
  let rec find_structural i last_hit =
    if i >= n
    then last_hit
    else
      match msgs.(i).msg_turn_id with
      | Some m_tid when String.equal m_tid tid -> find_structural (i + 1) (Some (i + 1))
      | Some _ | None -> find_structural (i + 1) last_hit
  in
  match find_structural cursor None with
  | Some _ as next_cursor -> next_cursor
  | None ->
    let u = String.trim turn.user_input in
    let a = String.trim turn.assistant_output in
    let has_u = not (String.equal u "") in
    let has_a = not (String.equal a "") in
    let matches_untagged role needle m =
      m.msg_role = role
      && Option.is_none m.msg_turn_id
      && List.exists (String.equal needle) m.msg_texts
    in
    let rec find_next role needle i =
      if i >= n
      then None
      else if matches_untagged role needle msgs.(i)
      then Some i
      else find_next role needle (i + 1)
    in
    (match has_u, has_a with
     | true, true ->
       let rec find_reply i =
         if i >= n
         then None
         else if ends_reply_search msgs.(i)
         then None
         else if matches_untagged Agent_core.Types.Assistant a msgs.(i)
         then Some (i + 1)
         else find_reply (i + 1)
       in
       let rec find_pair i =
         match find_next Agent_core.Types.User u i with
         | None -> None
         | Some u_idx ->
           (match find_reply (u_idx + 1) with
            | Some _ as hit -> hit
            | None -> find_pair (u_idx + 1))
       in
       find_pair cursor
     | true, false ->
       Option.map (fun u_idx -> u_idx + 1) (find_next Agent_core.Types.User u cursor)
     | false, true ->
       Option.map (fun a_idx -> a_idx + 1) (find_next Agent_core.Types.Assistant a cursor)
     | false, false -> None)
;;

let list_turns_with_seq_in_tx db =
  let* ready = table_exists db "canonical_turns" in
  if not ready
  then Ok []
  else
    with_stmt
      db
      "list_turns_with_seq"
      ("SELECT seq, " ^ select_columns ^ " FROM canonical_turns ORDER BY seq ASC")
      (fun stmt ->
         let rec loop acc =
           let rc = Sqlite3.step stmt in
           if rc = Sqlite3.Rc.ROW
           then (
             let* seq = decode_int64_column ~context:"canonical_turns.seq" stmt 0 in
             let* turn_id =
               match Sqlite3.column stmt 1 with
               | Sqlite3.Data.TEXT s when not (String.equal (String.trim s) "") ->
                 Ok (Turn_id.of_string s)
               | Sqlite3.Data.NONE
               | Sqlite3.Data.NULL
               | Sqlite3.Data.INT _
               | Sqlite3.Data.FLOAT _
               | Sqlite3.Data.TEXT _
               | Sqlite3.Data.BLOB _ ->
                 Error
                   (Corrupt_record
                      { context = "turn_id"; detail = "expected non-blank TEXT for turn_id" })
             in
             let* parent_turn_id =
               match Sqlite3.column stmt 2 with
               | Sqlite3.Data.NULL -> Ok None
               | Sqlite3.Data.TEXT s when not (String.equal (String.trim s) "") ->
                 Ok (Some (Turn_id.of_string s))
               | Sqlite3.Data.NONE
               | Sqlite3.Data.INT _
               | Sqlite3.Data.FLOAT _
               | Sqlite3.Data.TEXT _
               | Sqlite3.Data.BLOB _ ->
                 Error
                   (Corrupt_record
                      { context = "parent_turn_id"
                      ; detail = "expected NULL or non-blank TEXT for parent_turn_id"
                      })
             in
             let* runtime_kind =
               runtime_kind_of_string (Sqlite3.column_text stmt 3)
               |> Result.map_error (fun detail ->
                 Corrupt_record { context = "runtime_kind"; detail })
             in
             let runtime_id = Sqlite3.column_text stmt 4 in
             let user_input = Sqlite3.column_text stmt 5 in
             let* tool_calls_json =
               decode_json_column ~context:"tool_calls_json" (Sqlite3.column_text stmt 6)
             in
             let assistant_output = Sqlite3.column_text stmt 7 in
             let* usage_json =
               decode_json_column ~context:"usage_json" (Sqlite3.column_text stmt 8)
             in
             let* compaction_epoch_id =
               match Sqlite3.column stmt 9 with
               | Sqlite3.Data.NULL -> Ok None
               | Sqlite3.Data.INT i -> Ok (Some (Int64.to_int i))
               | Sqlite3.Data.NONE
               | Sqlite3.Data.FLOAT _
               | Sqlite3.Data.TEXT _
               | Sqlite3.Data.BLOB _ ->
                 Error
                   (Corrupt_record
                      { context = "compaction_epoch_id"
                      ; detail = "expected INTEGER or NULL for compaction_epoch_id"
                      })
             in
             let created_at = Sqlite3.column_double stmt 10 in
             let* input_speaker = decode_input_speaker_column stmt 11 in
             let row =
               { turn_id
               ; parent_turn_id
               ; runtime_kind
               ; runtime_id
               ; user_input
               ; tool_calls_json
               ; assistant_output
               ; usage_json
               ; compaction_epoch_id
               ; created_at
               ; input_speaker
               }
             in
             loop ((seq, row) :: acc))
           else if rc = Sqlite3.Rc.DONE
           then Ok (List.rev acc)
           else Error (sqlite_err db "list_turns_with_seq" rc)
         in
         loop [])
;;

let lookup_turn_seq_in_tx db turn_id =
  with_stmt
    db
    "select_turn_seq"
    "SELECT seq FROM canonical_turns WHERE turn_id = ?1 LIMIT 1"
    (fun stmt ->
       let* () =
         bind_values db "bind_turn_seq" stmt [ Sqlite3.Data.TEXT (Turn_id.to_string turn_id) ]
       in
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.ROW
       then (
         let* seq = decode_int64_column ~context:"canonical_turns.seq" stmt 0 in
         Ok (Some seq))
       else if rc = Sqlite3.Rc.DONE
       then Ok None
       else Error (sqlite_err db "select_turn_seq" rc))
;;

(* Rows through the anchor's settled turn are covered: every atom of that
   turn and of every turn committed before it is in the anchor. When the
   anchor names no settled turn, or no row carries it, the cutoff stays. *)
let record_compaction_watermark
      ~keepers_dir
      ~keeper_id
      ~(anchor : Keeper_compaction.compaction_anchor)
  =
  match Keeper_compaction_atom.settled_turn anchor.coverage with
  | None -> Ok None
  | Some settled ->
    let path = db_path ~keepers_dir ~keeper_id in
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      if not (Sys.file_exists path)
      then Ok None
      else (
        match Sqlite3.db_open ~mode:`NO_CREATE path with
        | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
          Error (Sqlite_error { operation = "record_compaction_watermark.db_open"; detail })
        | db ->
          Fun.protect
            ~finally:(fun () ->
              try ignore (Sqlite3.db_close db : bool) with
              | Sqlite3.Error _ | Sqlite3.SqliteError _ -> ())
            (fun () ->
               let* () = init_schema db ~path in
               let* cutoff_opt, pruned =
                 with_transaction db ~begin_sql:"BEGIN IMMEDIATE;" (fun () ->
                   let* reset_after_seq, (_ : int) = lookup_history_reset_in_tx db in
                   let* prior_cutoff =
                     lookup_prior_watermark_cutoff_seq_in_tx
                       db
                       ~before_epoch_id:anchor.epoch_id
                   in
                   let floor_seq =
                     Int64.max reset_after_seq (Option.value ~default:0L prior_cutoff)
                   in
                   let* settled_seq = lookup_turn_seq_in_tx db settled in
                   match settled_seq with
                   | None -> Ok (None, false)
                   | Some seq when seq <= floor_seq -> Ok (None, false)
                   | Some cutoff_seq ->
                     let* () =
                       with_stmt
                         db
                         "upsert_compaction_watermark"
                         "INSERT INTO compaction_watermarks \
                          (epoch_id, settled_turn_id, cutoff_seq, recorded_at) \
                          VALUES (?1, ?2, ?3, ?4) \
                          ON CONFLICT(epoch_id) DO UPDATE SET \
                            settled_turn_id = excluded.settled_turn_id, \
                            cutoff_seq = MAX(compaction_watermarks.cutoff_seq, excluded.cutoff_seq), \
                            recorded_at = excluded.recorded_at"
                         (fun stmt ->
                            let* () =
                              bind_values
                                db
                                "bind_compaction_watermark"
                                stmt
                                [ Sqlite3.Data.INT (Int64.of_int anchor.epoch_id)
                                ; Sqlite3.Data.TEXT (Turn_id.to_string settled)
                                ; Sqlite3.Data.INT cutoff_seq
                                ; Sqlite3.Data.FLOAT (Time_compat.now ())
                                ]
                            in
                            let rc = Sqlite3.step stmt in
                            if rc = Sqlite3.Rc.DONE
                            then Ok ()
                            else Error (sqlite_err db "upsert_compaction_watermark" rc))
                     in
                     let* pruned = prune_turns_through_seq_in_tx db ~max_seq:cutoff_seq in
                     Ok (Some cutoff_seq, pruned))
               in
               run_incremental_vacuum_if_pruned db ~keeper_id pruned;
               Ok cutoff_opt)))
;;

let record_history_reset ~keepers_dir ~keeper_id =
  let* latest_anchor =
    Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id
    |> Result.map_error (fun err -> Compaction_store err)
  in
  let latest_epoch =
    match latest_anchor with
    | Some a -> a.Keeper_compaction.epoch_id
    | None -> 0
  in
  let path = db_path ~keepers_dir ~keeper_id in
  if (not (Sys.file_exists path)) && latest_epoch = 0
  then Ok ()
  else
    let* _ =
      with_db ~access:Write_or_create ~keepers_dir ~keeper_id (fun db ->
        let* pruned =
          with_transaction db ~begin_sql:"BEGIN IMMEDIATE;" (fun () ->
            let* max_seq =
              with_stmt
                db
                "select_max_seq_for_reset"
                "SELECT COALESCE(MAX(seq), 0) FROM canonical_turns"
                (fun stmt ->
                   let rc = Sqlite3.step stmt in
                   if rc = Sqlite3.Rc.ROW
                   then decode_int64_column ~context:"canonical_turns.max_seq" stmt 0
                   else if rc = Sqlite3.Rc.DONE
                   then Ok 0L
                   else Error (sqlite_err db "select_max_seq_for_reset" rc))
            in
            let* () =
              with_stmt
                db
                "upsert_history_reset"
                "INSERT INTO history_resets \
                 (id, reset_after_seq, reset_after_anchor_epoch, recorded_at) \
                 VALUES (1, ?1, ?2, ?3) \
                 ON CONFLICT(id) DO UPDATE SET \
                   reset_after_seq = MAX(history_resets.reset_after_seq, excluded.reset_after_seq), \
                   reset_after_anchor_epoch = MAX(history_resets.reset_after_anchor_epoch, excluded.reset_after_anchor_epoch), \
                   recorded_at = excluded.recorded_at"
                (fun stmt ->
                   let* () =
                     bind_values
                       db
                       "bind_history_reset"
                       stmt
                       [ Sqlite3.Data.INT max_seq
                       ; Sqlite3.Data.INT (Int64.of_int latest_epoch)
                       ; Sqlite3.Data.FLOAT (Time_compat.now ())
                       ]
                   in
                   let rc = Sqlite3.step stmt in
                   if rc = Sqlite3.Rc.DONE
                   then Ok ()
                   else Error (sqlite_err db "upsert_history_reset" rc))
            in
            prune_turns_through_seq_in_tx db ~max_seq)
        in
        run_incremental_vacuum_if_pruned db ~keeper_id pruned;
        Ok (Some ()))
    in
    Ok ()
;;

let suppress_assistant_output ~keepers_dir ~keeper_id ~turn_id =
  let* _ =
    with_db ~access:Write_existing ~keepers_dir ~keeper_id (fun db ->
      with_stmt
        db
        "suppress_assistant_output"
        "UPDATE canonical_turns SET assistant_output = '' WHERE turn_id = ?1"
        (fun stmt ->
           let* () =
             bind_values db "bind_suppress_assistant_output" stmt
               [ Sqlite3.Data.TEXT (Turn_id.to_string turn_id) ]
           in
           let rc = Sqlite3.step stmt in
           if rc = Sqlite3.Rc.DONE
           then Ok (Some ())
           else Error (sqlite_err db "suppress_assistant_output" rc)))
  in
  Ok ()
;;

let () =
  Keeper_compaction.set_on_canonical_epoch_committed
    (Some
       (fun ~keepers_dir ~keeper_id anchor ->
          match record_compaction_watermark ~keepers_dir ~keeper_id ~anchor with
          | Ok _ -> ()
          | Error err ->
            Log.Keeper.warn
              ~keeper_name:keeper_id
              "canonical turn compaction watermark update skipped: %s"
              (store_error_to_string err)))
;;

(* The anchor covers the rows through its settled turn. Its own watermark
   holds that cutoff once those rows are pruned; with neither the row nor the
   watermark, it covers no row past the earlier cutoffs. *)
let load_handoff_context ~keepers_dir ~keeper_id =
  let* raw_anchor =
    Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id
    |> Result.map_error (fun err -> Compaction_store err)
  in
  let* db_snapshot =
    with_db ~access:Read_existing ~keepers_dir ~keeper_id (fun db ->
      with_transaction db ~begin_sql:"BEGIN DEFERRED;" (fun () ->
        let* reset_after_seq, reset_after_anchor_epoch = lookup_history_reset_in_tx db in
        let effective_anchor =
          match raw_anchor with
          | Some a when a.Keeper_compaction.epoch_id > reset_after_anchor_epoch -> Some a
          | Some _ | None -> None
        in
        let* all_rows = list_turns_with_seq_in_tx db in
        let post_reset_rows = List.filter (fun (seq, _) -> seq > reset_after_seq) all_rows in
        match effective_anchor with
        | None -> Ok (Some (None, List.map snd post_reset_rows))
        | Some a ->
          let* prior_cutoff =
            lookup_prior_watermark_cutoff_seq_in_tx db ~before_epoch_id:a.epoch_id
          in
          let floor_seq =
            Int64.max reset_after_seq (Option.value ~default:0L prior_cutoff)
          in
          let settled_seq =
            Option.bind (Keeper_compaction_atom.settled_turn a.coverage) (fun settled ->
              List.find_map
                (fun (seq, (row : canonical_turn)) ->
                   if Turn_id.equal row.turn_id settled then Some seq else None)
                post_reset_rows)
          in
          let* own_cutoff =
            match settled_seq with
            | Some _ as hit -> Ok hit
            | None -> lookup_watermark_cutoff_seq_in_tx db ~epoch_id:a.epoch_id
          in
          let min_seq = Int64.max floor_seq (Option.value ~default:0L own_cutoff) in
          let remaining =
            List.filter_map
              (fun (seq, row) -> if seq > min_seq then Some row else None)
              post_reset_rows
          in
          Ok (Some (Some a, remaining))))
  in
  let anchor, turns_after_anchor =
    match db_snapshot with
    | None -> raw_anchor, []
    | Some (anchor, turns) -> anchor, turns
  in
  let anchor_messages =
    match anchor with
    | None -> []
    | Some a -> [ Keeper_compaction.anchor_to_message a ]
  in
  let turn_messages = List.concat_map messages_of_canonical_turn turns_after_anchor in
  Ok { anchor; turns_after_anchor; messages = anchor_messages @ turn_messages }
;;

let has_conversation_messages messages =
  List.exists
    (fun (m : Agent_core.Types.message) -> m.role <> Agent_core.Types.System)
    messages
;;

(* The index of the last stored turn [msgs] holds: each turn is matched from
   where the one before it ended. *)
let last_present_from msgs ~cursor ~last_present indexed_turns =
  snd
    (List.fold_left
       (fun (cursor, last_present) (i, t) ->
          match match_turn_from msgs ~cursor t with
          | Some next_cursor -> next_cursor, Some i
          | None -> cursor, last_present)
       (cursor, last_present)
       indexed_turns)
;;

let messages_after last_present indexed_turns =
  indexed_turns
  |> List.filter (fun (i, _) ->
    match last_present with
    | Some idx -> i > idx
    | None -> true)
  |> List.concat_map (fun (_, t) -> messages_of_canonical_turn t)
;;

let hydrate_missing_turns ~keepers_dir ~keeper_id ~existing_messages =
  let* handoff = load_handoff_context ~keepers_dir ~keeper_id in
  if not (has_conversation_messages existing_messages)
  then Ok handoff.messages
  else (
    match handoff.turns_after_anchor with
    | [] -> Ok []
    | turns ->
      let indexed_turns = List.mapi (fun i t -> i, t) turns in
      let last_present =
        last_present_from
          (index_messages existing_messages)
          ~cursor:0
          ~last_present:None
          indexed_turns
      in
      Ok (messages_after last_present indexed_turns))
;;

type whole_history_required =
  | No_conversation_in_tail
  | No_stored_turn_in_tail
  | Earlier_turn_marked_after_newest of
      { turn_id : Turn_id.t
      ; newest : Turn_id.t
      }
  | No_user_message_up_to_newest of { newest : Turn_id.t }
  | Earlier_turn_text_after_newest of
      { turn_id : Turn_id.t
      ; newest : Turn_id.t
      }

let whole_history_required_to_string = function
  | No_conversation_in_tail -> "the tail holds no conversation message"
  | No_stored_turn_in_tail -> "the tail marks no stored turn"
  | Earlier_turn_marked_after_newest { turn_id; newest } ->
    Printf.sprintf
      "stored turn %s is marked at or after the last mark of the later turn %s"
      (Turn_id.to_string turn_id)
      (Turn_id.to_string newest)
  | No_user_message_up_to_newest { newest } ->
    Printf.sprintf
      "no user message in the tail ends a reply search up to the last mark of %s"
      (Turn_id.to_string newest)
  | Earlier_turn_text_after_newest { turn_id; newest } ->
    Printf.sprintf
      "the text of stored turn %s is unmarked in the tail after the later turn %s"
      (Turn_id.to_string turn_id)
      (Turn_id.to_string newest)
;;

type tail_hydration =
  | Hydrated of Agent_core.Types.message list
  | Whole_history_required of whole_history_required

(* The whole history's matching, run over a tail, reaches the newest stored
   turn the tail marks (index [newest], last mark at [mark]) with its cursor
   at or before [mark], when no earlier turn can end a match after [mark]:
   - a structural match ends after a turn's last mark, so no earlier turn is
     marked at or after [mark];
   - a reply search stops at the last user message up to [mark] that
     {!ends_reply_search} ([barrier]), so an earlier turn's input matched
     before it ends there, and none of its inputs is unmarked from [barrier];
   - a turn with no input matches by its reply alone, so none of those
     replies is unmarked after [mark].
   Then the newest turn matches at its last mark, which no message before
   the tail can follow, and every later turn reads only the tail from
   [mark + 1], as the whole history's matching does. *)
let tail_matching_start msgs indexed_turns =
  let last_mark = Hashtbl.create 64 in
  Array.iteri
    (fun pos m -> Option.iter (fun tid -> Hashtbl.replace last_mark tid pos) m.msg_turn_id)
    msgs;
  let mark_of (t : canonical_turn) = Hashtbl.find_opt last_mark (Turn_id.to_string t.turn_id) in
  let newest =
    List.fold_left
      (fun newest (i, t) ->
         match mark_of t with
         | Some mark -> Some (i, t, mark)
         | None -> newest)
      None
      indexed_turns
  in
  match newest with
  | None -> Error No_stored_turn_in_tail
  | Some (index, (newest_turn : canonical_turn), mark) ->
    let newest = newest_turn.turn_id in
    let earlier = List.filter_map (fun (i, t) -> if i < index then Some t else None) indexed_turns in
    let marked_after (t : canonical_turn) =
      match mark_of t with
      | Some at -> at >= mark
      | None -> false
    in
    let rec barrier pos =
      if pos < 0 then None else if ends_reply_search msgs.(pos) then Some pos else barrier (pos - 1)
    in
    (match List.find_opt marked_after earlier, barrier mark with
     | Some (t : canonical_turn), _ ->
       Error (Earlier_turn_marked_after_newest { turn_id = t.turn_id; newest })
     | None, None -> Error (No_user_message_up_to_newest { newest })
     | None, Some barrier ->
       let unmarked_texts role ~from =
         let texts = Hashtbl.create 16 in
         Array.iteri
           (fun pos m ->
              if pos >= from && m.msg_role = role && Option.is_none m.msg_turn_id
              then List.iter (fun text -> Hashtbl.replace texts text ()) m.msg_texts)
           msgs;
         texts
       in
       let inputs = unmarked_texts Agent_core.Types.User ~from:barrier in
       let replies = unmarked_texts Agent_core.Types.Assistant ~from:(mark + 1) in
       let may_match_after (t : canonical_turn) =
         let input = String.trim t.user_input in
         let reply = String.trim t.assistant_output in
         if not (String.equal input "")
         then Hashtbl.mem inputs input
         else (not (String.equal reply "")) && Hashtbl.mem replies reply
       in
       (match List.find_opt may_match_after earlier with
        | Some (t : canonical_turn) ->
          Error (Earlier_turn_text_after_newest { turn_id = t.turn_id; newest })
        | None -> Ok (index, mark + 1)))
;;

let hydrate_missing_turns_after ~keepers_dir ~keeper_id ~first_message ~tail_messages =
  if first_message = 0
  then
    Result.map
      (fun messages -> Hydrated messages)
      (hydrate_missing_turns ~keepers_dir ~keeper_id ~existing_messages:tail_messages)
  else if not (has_conversation_messages tail_messages)
  then Ok (Whole_history_required No_conversation_in_tail)
  else (
    let* handoff = load_handoff_context ~keepers_dir ~keeper_id in
    match handoff.turns_after_anchor with
    | [] -> Ok (Hydrated [])
    | turns ->
      let indexed_turns = List.mapi (fun i t -> i, t) turns in
      let msgs = index_messages tail_messages in
      (match tail_matching_start msgs indexed_turns with
       | Error reason -> Ok (Whole_history_required reason)
       | Ok (newest, cursor) ->
         let later = List.filter (fun (i, _) -> i > newest) indexed_turns in
         let last_present = last_present_from msgs ~cursor ~last_present:(Some newest) later in
         Ok (Hydrated (messages_after last_present indexed_turns))))
;;

(* --- Tool_blob_maintenance sweep-root scanner --- *)

let sqlite_companions_absent path =
  let rec check = function
    | [] -> Ok true
    | suffix :: rest ->
      (match Unix.lstat (path ^ suffix) with
       | _ -> Ok false
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check rest
       | exception Unix.Unix_error (code, fn, arg) ->
         Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)))
  in
  check
    [ Common.sqlite_journal_suffix
    ; Common.sqlite_wal_suffix
    ; Common.sqlite_shm_suffix
    ]
;;

let decode_live_blob_references_json path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
    | exception Unix.Unix_error (code, fn, arg) ->
      Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
    | { Unix.st_size = 0; _ } ->
      (match sqlite_companions_absent path with
       | Ok true -> Ok None
       | Error reason -> Error reason
       | Ok false ->
         Error "empty canonical turns database with present sqlite companions")
    | _ ->
      (* Opens through Sqlite_file.open_reader (#36195). *)
      (match Sqlite_file.open_reader (Sqlite_file.Owned sqlite_journal) path with
       | Error detail ->
         Error (Printf.sprintf "canonical turns sqlite db_open failed: %s" detail)
       | Ok db ->
         Fun.protect
           ~finally:(fun () ->
             try ignore (Sqlite3.db_close db : bool) with
             | Sqlite3.Error _ | Sqlite3.SqliteError _ -> ())
           (fun () ->
              let res =
                with_transaction db ~begin_sql:"BEGIN DEFERRED;" (fun () ->
                  let* present = table_exists db "canonical_turns" in
                  if not present
                  then Ok None
                  else
                    with_stmt
                      db
                      "scan_canonical_turns_blobs"
                      "SELECT tool_calls_json, usage_json FROM canonical_turns ORDER BY seq ASC"
                      (fun stmt ->
                         let rec loop acc =
                           let rc = Sqlite3.step stmt in
                           if rc = Sqlite3.Rc.ROW
                           then (
                             let* tc =
                               decode_json_column
                                 ~context:"scan.tool_calls_json"
                                 (Sqlite3.column_text stmt 0)
                             in
                             let* usage =
                               decode_json_column
                                 ~context:"scan.usage_json"
                                 (Sqlite3.column_text stmt 1)
                             in
                             loop (usage :: tc :: acc))
                           else if rc = Sqlite3.Rc.DONE
                           then Ok (Some (`List (List.rev acc)))
                           else Error (sqlite_err db "scan_canonical_turns_blobs" rc)
                         in
                         loop []))
              in
              Result.map_error store_error_to_string res)))
;;
