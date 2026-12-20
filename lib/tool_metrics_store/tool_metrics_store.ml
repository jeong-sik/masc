type row = {
  record_id : string;
  ts : float;
  tool_name : string;
  disposition : string;
  duration_ms : float;
}

type summary = {
  path : string;
  exists : bool;
  entry_count : int;
  latest_ts : float option;
}

type summary_cache = {
  data_version : int;
  mutable entry_count : int;
  mutable latest_ts : float option;
}

module File = Sqlite_database_file

type store = {
  file : File.t;
  masc_root : string;
  db : Sqlite3.db;
  insert_event_stmt : Sqlite3.stmt;
  insert_size_stmt : Sqlite3.stmt;
  insert_class_stmt : Sqlite3.stmt;
  insert_caller_stmt : Sqlite3.stmt;
  mutable summary_cache : summary_cache option;
}

(* Serialises every use of [current_store], the open SQLite handle. Opening a
   store suspends the calling fiber: [Fs_compat.mkdir_p] runs the mkdir on a
   worker thread through Eio. The fibers of one domain share one thread, and a
   [Stdlib.Mutex] raises [Sys_error "Mutex.lock: Resource deadlock avoided"]
   when the thread that holds it locks it again, so the next caller of the
   domain raised instead of waiting. [Cross_context_mutex] makes a fiber wait
   cooperatively, and system threads and other domains still wait on the
   underlying mutex. The SQLite calls are blocking C calls and do not suspend. *)
let store_lock = Cross_context_mutex.create ()
let current_store : store option ref = ref None
let database_filename = "tool-metrics.sqlite3"

open Result.Syntax

let database_path ~masc_root = Filename.concat masc_root database_filename

let sqlite_error db operation rc =
  Printf.sprintf
    "%s: rc=%s detail=%s"
    operation
    (Sqlite3.Rc.to_string rc)
    (Sqlite3.errmsg db)

let exec db ~operation sql =
  let rc = Sqlite3.exec db sql in
  if Sqlite3.Rc.is_success rc
  then Ok ()
  else Error (sqlite_error db operation rc)

let close_db db =
  let closed = Sqlite3.db_close db in
  (* sqlite3-ocaml releases the OCaml runtime during close. Keep the wrapper
     reachable until the C call has returned. *)
  ignore (Sys.opaque_identity db);
  closed

let prepare db ~operation sql =
  try Ok (Sqlite3.prepare db sql) with
  | Sqlite3.Error detail -> Error (operation ^ ": " ^ detail)

let finalize db statement result =
  let cleanup =
    try
      let rc = Sqlite3.finalize statement in
      ignore (Sys.opaque_identity statement);
      if Sqlite3.Rc.is_success rc
      then Ok ()
      else Error (sqlite_error db "finalize statement" rc)
    with
    | Sqlite3.Error detail -> Error ("finalize statement: " ^ detail)
  in
  match result, cleanup with
  | Ok value, Ok () -> Ok value
  | Error _ as error, Ok () -> error
  | Ok _, (Error _ as error) -> error
  | Error first, Error second -> Error (first ^ "; " ^ second)

let finalize_quietly stmt =
  try
    ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t);
    ignore (Sys.opaque_identity stmt)
  with Sqlite3.Error _ | Sqlite3.SqliteError _ -> ()

let with_statement db ~operation sql f =
  let* statement = prepare db ~operation sql in
  let result =
    try f statement with
    | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error (operation ^ ": " ^ detail)
    | exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      finalize_quietly statement;
      Printexc.raise_with_backtrace exn backtrace
  in
  finalize db statement result

let bind db statement ~operation index data =
  let rc = Sqlite3.bind statement index data in
  if Sqlite3.Rc.is_success rc
  then Ok ()
  else Error (sqlite_error db operation rc)

let bind_all db statement ~operation values =
  let rec loop index = function
    | [] -> Ok ()
    | value :: rest ->
      let* () = bind db statement ~operation index value in
      loop (index + 1) rest
  in
  loop 1 values

let expect_done db statement ~operation =
  let rc = Sqlite3.step statement in
  if rc = Sqlite3.Rc.DONE
  then Ok ()
  else Error (sqlite_error db operation rc)

let single_int db ~operation sql =
  with_statement db ~operation sql (fun statement ->
    let rc = Sqlite3.step statement in
    if rc <> Sqlite3.Rc.ROW
    then Error (sqlite_error db operation rc)
    else
      let value = Sqlite3.column_int statement 0 in
      let rc = Sqlite3.step statement in
      if rc = Sqlite3.Rc.DONE
      then Ok value
      else Error (sqlite_error db (operation ^ " completion") rc))

let schema_sql =
  {|
CREATE TABLE IF NOT EXISTS tool_metric_events (
  record_id TEXT PRIMARY KEY NOT NULL,
  ts REAL NOT NULL CHECK (ts >= 0),
  tool_name TEXT NOT NULL CHECK (tool_name <> ''),
  disposition TEXT NOT NULL
    CHECK (disposition IN ('completed', 'deferred', 'failed')),
  duration_ms REAL NOT NULL CHECK (duration_ms >= 0)
)
|}

(* The bytes of the result a call returned. It is a table of its own: the 800,000
   rows written before it existed have no size, and a row without a size is a
   call whose size was not observed, which is not a call of size zero. *)
let result_sizes_schema_sql =
  {|
CREATE TABLE IF NOT EXISTS tool_metric_result_sizes (
  record_id TEXT PRIMARY KEY NOT NULL,
  result_bytes INTEGER NOT NULL CHECK (result_bytes >= 0)
) WITHOUT ROWID
|}

(* The class of a failed call. Like the size, it is a table of its own: the
   rows written before it existed, and a failure that carried no class, have no
   row here, and a failure without a row is an unclassified failure. The column
   holds [Tool_result.tool_failure_class_to_string] and is parsed back strictly
   when read, so a database never carries a second copy of the set of classes. *)
let failure_classes_schema_sql =
  {|
CREATE TABLE IF NOT EXISTS tool_metric_failure_classes (
  record_id TEXT PRIMARY KEY NOT NULL,
  failure_class TEXT NOT NULL CHECK (failure_class <> '')
) WITHOUT ROWID
|}

(* The Keeper that made a call. It is a table of its own for the same reason as
   the two above: the rows written before it existed, and calls made outside any
   Keeper, have no row here, and a call without a row is a call whose caller was
   not observed. The column holds the Keeper name as {!Dispatch_caller} carried
   it. [ts] duplicates the event timestamp so caller-filtered recency queries
   can scan the covering index without sorting. *)
let callers_schema_sql =
  {|
CREATE TABLE IF NOT EXISTS tool_metric_callers (
  record_id TEXT PRIMARY KEY NOT NULL,
  caller TEXT NOT NULL,
  ts REAL
) WITHOUT ROWID
|}

let busy_timeout_ms = 5000
let busy_timeout_sql = Printf.sprintf "PRAGMA busy_timeout=%d" busy_timeout_ms
let incremental_vacuum_pages = 1024
let post_prune_maintenance_sql =
  [ "incremental vacuum"
  , Printf.sprintf "PRAGMA incremental_vacuum(%d)" incremental_vacuum_pages
  ; "optimize query planner statistics", "PRAGMA optimize"
  ; "truncate WAL checkpoint", "PRAGMA wal_checkpoint(TRUNCATE)"
  ]

let run_post_prune_maintenance db =
  List.iter
    (fun (operation, sql) ->
       match exec db ~operation sql with
       | Ok () -> ()
       | Error err ->
         Log.Metrics.debug
           "tool_metrics_store: post-prune maintenance skipped (%s): %s"
           operation
           err)
    post_prune_maintenance_sql

let tuning_pragmas_sql =
  [ "set cache size", "PRAGMA cache_size=-65536"
  ; "set mmap size", "PRAGMA mmap_size=268435456"
  ; "set temp store", "PRAGMA temp_store=MEMORY"
  ]

let apply_tuning_pragmas db =
  List.iter
    (fun (operation, sql) ->
       match exec db ~operation sql with
       | Ok () -> ()
       | Error err ->
         Log.Metrics.warn
           "tool_metrics_store: tuning pragma skipped (%s): %s"
           operation
           err)
    tuning_pragmas_sql

(* The writer sets this journal and the series readers open with it. *)
let sqlite_journal = Sqlite_file.Wal

(* Runs [f] between BEGIN and COMMIT on the connection [with_store] holds, so
   a call's event and its size are written together or not at all. *)
let in_transaction db ~operation f =
  let* () = exec db ~operation:(operation ^ ": begin") "BEGIN IMMEDIATE" in
  let rollback () = ignore (Sqlite3.exec db "ROLLBACK" : Sqlite3.Rc.t) in
  match f () with
  | Ok value ->
    (match exec db ~operation:(operation ^ ": commit") "COMMIT" with
     | Ok () -> Ok value
     | Error _ as error ->
       rollback ();
       error)
  | Error _ as error ->
    rollback ();
    error
  | exception exn ->
    rollback ();
    raise exn

(* Calls [f] for every row [statement] yields and returns how many rows it
   yielded. *)
let fold_statement db statement ~operation ~f =
  let rec loop count =
    match Sqlite3.step statement with
    | Sqlite3.Rc.ROW ->
      let* () = f statement in
      loop (count + 1)
    | Sqlite3.Rc.DONE -> Ok count
    | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error db operation rc)
  in
  loop 0
;;

let callers_table_has_ts db =
  let has_ts = ref false in
  let* _ =
    with_statement
      db
      ~operation:"inspect tool_metric_callers columns"
      "PRAGMA table_info(tool_metric_callers)"
      (fun statement ->
        fold_statement
          db
          statement
          ~operation:"inspect tool_metric_callers columns"
          ~f:(fun row ->
            (match Sqlite3.column row 1 with
             | Sqlite3.Data.TEXT "ts" -> has_ts := true
             | Sqlite3.Data.TEXT _
             | Sqlite3.Data.NONE
             | Sqlite3.Data.NULL
             | Sqlite3.Data.INT _
             | Sqlite3.Data.FLOAT _
             | Sqlite3.Data.BLOB _ -> ());
            Ok ()))
  in
  Ok !has_ts

let ensure_callers_caller_ts_index db =
  exec
    db
    ~operation:"create tool metric caller-timestamp index"
    "CREATE INDEX IF NOT EXISTS tool_metric_callers_caller_ts \
     ON tool_metric_callers(caller, ts DESC, record_id DESC)"

let migrate_callers_to_v1 db =
  let* has_ts = callers_table_has_ts db in
  let* user_version =
    single_int db ~operation:"read schema version" "PRAGMA user_version"
  in
  let* () =
    if not has_ts || user_version < 1
    then
      in_transaction
        db
        ~operation:"migrate tool_metric_callers to v1"
        (fun () ->
          let* () =
            exec
              db
              ~operation:"drop legacy tool metric caller index"
              "DROP INDEX IF EXISTS tool_metric_callers_caller"
          in
          let* () =
            if not has_ts
            then
              let* () =
                exec
                  db
                  ~operation:"create tool_metric_callers_v1 table"
                  {|
CREATE TABLE tool_metric_callers_v1 (
  record_id TEXT PRIMARY KEY NOT NULL,
  caller TEXT NOT NULL,
  ts REAL
) WITHOUT ROWID
|}
              in
              let* () =
                exec
                  db
                  ~operation:"backfill tool_metric_callers_v1"
                  "INSERT INTO tool_metric_callers_v1 (record_id, caller, ts) \
                   SELECT c.record_id, c.caller, e.ts \
                   FROM tool_metric_callers c \
                   LEFT JOIN tool_metric_events e ON e.record_id = c.record_id"
              in
              let* () =
                exec
                  db
                  ~operation:"drop v0 tool_metric_callers table"
                  "DROP TABLE tool_metric_callers"
              in
              exec
                db
                ~operation:"rename tool_metric_callers_v1"
                "ALTER TABLE tool_metric_callers_v1 RENAME TO tool_metric_callers"
            else Ok ()
          in
          let* () = ensure_callers_caller_ts_index db in
          exec
            db
            ~operation:"set schema version to 1"
            "PRAGMA user_version = 1")
    else Ok ()
  in
  ensure_callers_caller_ts_index db

(* The journal mode decides how the series readers open
   this file (#36195). *)
let configure db =
  let* () = exec db ~operation:"set busy timeout" busy_timeout_sql in
  (* auto_vacuum must be set before the first table is created so SQLite
     persists INCREMENTAL (2) in the header; on an already populated database
     this pragma is a silent no-op. *)
  let* () =
    exec
      db
      ~operation:"set auto_vacuum incremental"
      "PRAGMA auto_vacuum=INCREMENTAL"
  in
  match Sqlite_file.set_journal db sqlite_journal with
  | Error error -> Error (Sqlite_file.journal_error_to_string error)
  | Ok () ->
    let* () =
      exec db ~operation:"set NORMAL synchronous" "PRAGMA synchronous=NORMAL"
    in
    let* synchronous =
      single_int db ~operation:"read synchronous mode" "PRAGMA synchronous"
    in
    if synchronous <> 1
    then Error "SQLite synchronous mode is not NORMAL"
    else
      let () = apply_tuning_pragmas db in
      let* () = exec db ~operation:"create tool metric table" schema_sql in
      let* () =
        exec
          db
          ~operation:"create tool metric result size table"
          result_sizes_schema_sql
      in
      let* () =
        exec
          db
          ~operation:"create tool metric failure class table"
          failure_classes_schema_sql
      in
      let* () =
        exec
          db
          ~operation:"create tool metric caller table"
          callers_schema_sql
      in
      let* () = migrate_callers_to_v1 db in
      let* () =
        exec
          db
          ~operation:"create tool metric timestamp index"
          "CREATE INDEX IF NOT EXISTS tool_metric_events_ts \
           ON tool_metric_events(ts)"
      in
      let* () =
        exec
          db
          ~operation:"create tool metric tool-timestamp index"
          "CREATE INDEX IF NOT EXISTS tool_metric_events_tool_ts \
           ON tool_metric_events(tool_name, ts)"
      in
      exec
        db
        ~operation:"create tool metric disposition-timestamp index"
        "CREATE INDEX IF NOT EXISTS tool_metric_events_disp_ts \
         ON tool_metric_events(disposition, ts)"

let prepare_store_statements db =
  let* insert_event_stmt =
    prepare db ~operation:"prepare insert tool metric"
      "INSERT INTO tool_metric_events \
       (record_id, ts, tool_name, disposition, duration_ms) \
       VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT(record_id) DO NOTHING"
  in
  let* insert_size_stmt =
    match
      prepare db ~operation:"prepare insert tool metric result size"
        (* A fresh event cannot inherit orphan annotations. Check both
           optional tables while claiming the mandatory size row. A size
           already present fails the primary key constraint. *)
        "INSERT INTO tool_metric_result_sizes (record_id, result_bytes) \
         SELECT ?1, ?2 \
         WHERE NOT EXISTS (SELECT 1 FROM tool_metric_callers WHERE record_id = ?1) \
           AND NOT EXISTS (SELECT 1 FROM tool_metric_failure_classes WHERE record_id = ?1)"
    with
    | Ok s -> Ok s
    | Error _ as err -> finalize_quietly insert_event_stmt; err
  in
  let* insert_class_stmt =
    match
      prepare db ~operation:"prepare insert tool metric failure class"
        "INSERT INTO tool_metric_failure_classes \
         (record_id, failure_class) VALUES (?1, ?2)"
    with
    | Ok s -> Ok s
    | Error _ as err ->
      finalize_quietly insert_size_stmt;
      finalize_quietly insert_event_stmt;
      err
  in
  match
    prepare db ~operation:"prepare insert tool metric caller"
      "INSERT INTO tool_metric_callers (record_id, caller, ts) \
       VALUES (?1, ?2, ?3)"
  with
  | Ok insert_caller_stmt ->
    Ok (insert_event_stmt, insert_size_stmt, insert_class_stmt, insert_caller_stmt)
  | Error _ as err ->
    finalize_quietly insert_class_stmt;
    finalize_quietly insert_size_stmt;
    finalize_quietly insert_event_stmt;
    err

let ensure_private_file path =
  match
    Unix.openfile
      path
      [ Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC ]
      0o600
  with
  | fd -> Unix.close fd
  | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ()

let open_store ~masc_root ~selected =
  let path = database_path ~masc_root in
  try
    if Option.is_none selected then Fs_compat.mkdir_p (Filename.dirname path);
    let* opened_as = File.path_for_open ~path selected in
    if Option.is_none selected then ensure_private_file opened_as;
    let db = Sqlite3.db_open ~mode:`NO_CREATE opened_as in
    let fail error =
      ignore (close_db db : bool);
      Error error
    in
    (match
       let* file = File.verify ~path ~opened_as ~expected:selected in
       let* () = configure db in
       let* insert_event_stmt, insert_size_stmt, insert_class_stmt, insert_caller_stmt =
         prepare_store_statements db
       in
       Ok
         { masc_root
         ; file
         ; db
         ; insert_event_stmt
         ; insert_size_stmt
         ; insert_class_stmt
         ; insert_caller_stmt
         ; summary_cache = None
         }
     with
     | Ok store -> Ok store
     | Error error -> fail error
     | exception Sqlite3.Error detail -> fail ("configure database: " ^ detail)
     | exception Sys_error detail -> fail ("configure database: " ^ detail)
     | exception Unix.Unix_error (error, operation, argument) ->
       fail
         (Printf.sprintf
            "configure database: %s(%s): %s"
            operation
            argument
            (Unix.error_message error))
     | exception exn ->
       ignore (close_db db : bool);
       raise exn)
  with
  | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error ("open database: " ^ detail)
  | Sys_error detail -> Error ("open database: " ^ detail)
  | Unix.Unix_error (error, operation, argument) ->
    Error
      (Printf.sprintf
         "open database: %s(%s): %s"
         operation
         argument
         (Unix.error_message error))

type series_cache_key =
  Tool_metrics_series.width * int * int * string option * int option

type cached_series =
  { since : float
  ; until : float
  ; first_index : int
  ; oldest_sample : float option
  ; next_sample : float option
  ; series : Tool_metrics_series.t
  }

(* A month-long scan never holds [store_lock]. The cache uses the same
   journal policy as the writer, with an independent connection per scan. *)
let series_cache : (series_cache_key, cached_series) Sqlite_read_cache.t =
  Sqlite_read_cache.create ~storage:(Sqlite_file.Owned sqlite_journal)
    ~capacity:32 ~max_idle_per_path:4 ~configure:apply_tuning_pragmas
;;

let close_current_store_locked () =
  match !current_store with
  | None -> ()
  | Some store ->
    current_store := None;
    finalize_quietly store.insert_caller_stmt;
    finalize_quietly store.insert_class_stmt;
    finalize_quietly store.insert_size_stmt;
    finalize_quietly store.insert_event_stmt;
    ignore (close_db store.db : bool)

let get_or_open_locked ~masc_root ~selected =
  match !current_store, selected with
  | Some store, Some file
    when String.equal store.masc_root masc_root && File.same store.file file ->
    Ok store
  | (Some _ | None), (Some _ | None) ->
    close_current_store_locked ();
    let* store = open_store ~masc_root ~selected in
    current_store := Some store;
    Ok store

let with_store ?if_missing ~masc_root f =
  Cross_context_mutex.with_lock store_lock (fun () ->
    let* selected = File.inspect ~follow:true (database_path ~masc_root) in
    match selected, if_missing with
    | None, Some answer -> Ok answer
    | Some _, _ | None, None ->
      let* store = get_or_open_locked ~masc_root ~selected in
      try f store with
      | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error ("SQLite operation: " ^ detail)
      | Sys_error detail -> Error ("storage operation: " ^ detail)
      | Unix.Unix_error (error, operation, argument) ->
        Error
          (Printf.sprintf
             "%s(%s): %s"
             operation
             argument
             (Unix.error_message error)))

let reset_for_testing () =
  Sqlite_read_cache.clear series_cache;
  Cross_context_mutex.with_lock store_lock close_current_store_locked

let run_cached_insert db statement ~operation ~bind_operation values =
  let reset () =
    ignore (Sqlite3.reset statement : Sqlite3.Rc.t);
    ignore (Sqlite3.clear_bindings statement : Sqlite3.Rc.t)
  in
  reset ();
  Fun.protect ~finally:reset (fun () ->
    let* () = bind_all db statement ~operation:bind_operation values in
    expect_done db statement ~operation)

let insert ~masc_root ~result_bytes ~failure_class ?caller row =
  let* disposition = Tool_metrics_series.disposition_of_string row.disposition in
  let* () =
    Tool_metrics_series.validate_sample
      { ts = row.ts
      ; tool_name = row.tool_name
      ; disposition
      ; duration_ms = row.duration_ms
      ; result_bytes = Some result_bytes
      ; failure_class
      ; caller
      }
  in
  with_store ~masc_root (fun store ->
    let* inserted =
      in_transaction store.db ~operation:"insert tool metric" (fun () ->
        let* () =
          run_cached_insert
            store.db
            store.insert_event_stmt
            ~operation:"insert tool metric"
            ~bind_operation:"bind tool metric row"
            [ Sqlite3.Data.TEXT row.record_id
            ; Sqlite3.Data.FLOAT row.ts
            ; Sqlite3.Data.TEXT row.tool_name
            ; Sqlite3.Data.TEXT row.disposition
            ; Sqlite3.Data.FLOAT row.duration_ms
            ]
        in
        (* A replay owns none of the original event's annotations, including
           the fact that its caller or failure class was unobserved. *)
        if Sqlite3.changes store.db = 0 then Ok false
        else (
          let* () =
            run_cached_insert
              store.db
              store.insert_size_stmt
              ~operation:"insert tool metric result size"
              ~bind_operation:"bind tool metric result size"
              [ Sqlite3.Data.TEXT row.record_id
              ; Sqlite3.Data.INT (Int64.of_int result_bytes)
              ]
          in
          let* () =
            if Sqlite3.changes store.db = 1 then Ok ()
            else Error "a tool metric annotation exists without its event"
          in
          let* () =
            match failure_class with
            | None -> Ok ()
            | Some failure_class ->
              run_cached_insert
                store.db
                store.insert_class_stmt
                ~operation:"insert tool metric failure class"
                ~bind_operation:"bind tool metric failure class"
                [ Sqlite3.Data.TEXT row.record_id
                ; Sqlite3.Data.TEXT
                    (Tool_result.tool_failure_class_to_string failure_class)
                ]
          in
          let* () =
            match caller with
            | None -> Ok ()
            | Some caller ->
              run_cached_insert
                store.db
                store.insert_caller_stmt
                ~operation:"insert tool metric caller"
                ~bind_operation:"bind tool metric caller"
                [ Sqlite3.Data.TEXT row.record_id
                ; Sqlite3.Data.TEXT caller
                ; Sqlite3.Data.FLOAT row.ts
                ]
          in
          Ok true))
    in
    (if inserted then
       match store.summary_cache with
       | Some cached ->
         (match Sqlite_read_cache.data_version store.db with
          | Ok dv when dv = cached.data_version ->
            cached.entry_count <- cached.entry_count + 1;
            cached.latest_ts <-
              (match cached.latest_ts with
               | None -> Some row.ts
               | Some prev -> Some (Float.max prev row.ts))
          | Ok _ | Error _ -> store.summary_cache <- None)
       | None -> ());
    Ok ())

let prune ~masc_root ~retention_days =
  if retention_days <= 0
  then Ok 0
  else
    with_store ~masc_root (fun store ->
      store.summary_cache <- None;
      let cutoff =
        Unix.gettimeofday ()
        -. (Float.of_int retention_days *. Masc_time_constants.day)
      in
      let delete ~operation sql =
        with_statement store.db ~operation sql (fun statement ->
          let* () =
            bind_all
              store.db
              statement
              ~operation:"bind tool metric retention cutoff"
              [ Sqlite3.Data.FLOAT cutoff ]
          in
          let* () = expect_done store.db statement ~operation in
          Ok (Sqlite3.changes store.db))
      in
      let* pruned =
        in_transaction store.db ~operation:"prune tool metrics" (fun () ->
          let* _sizes =
            delete
              ~operation:"prune tool metric result sizes"
              "DELETE FROM tool_metric_result_sizes WHERE record_id IN \
               (SELECT record_id FROM tool_metric_events WHERE ts < ?1)"
          in
          let* _classes =
            delete
              ~operation:"prune tool metric failure classes"
              "DELETE FROM tool_metric_failure_classes WHERE record_id IN \
               (SELECT record_id FROM tool_metric_events WHERE ts < ?1)"
          in
          let* _callers =
            delete
              ~operation:"prune tool metric callers"
              "DELETE FROM tool_metric_callers WHERE record_id IN \
               (SELECT record_id FROM tool_metric_events WHERE ts < ?1)"
          in
          delete
            ~operation:"prune tool metrics"
            "DELETE FROM tool_metric_events WHERE ts < ?1")
      in
      run_post_prune_maintenance store.db;
      Ok pruned)

let row_of_statement statement =
  { record_id = Sqlite3.column_text statement 0
  ; ts = Sqlite3.column_double statement 1
  ; tool_name = Sqlite3.column_text statement 2
  ; disposition = Sqlite3.column_text statement 3
  ; duration_ms = Sqlite3.column_double statement 4
  }

let iter_all ~masc_root ~f =
  with_store ~masc_root (fun store ->
    with_statement
      store.db
      ~operation:"read retained tool metrics"
      "SELECT record_id, ts, tool_name, disposition, duration_ms \
       FROM tool_metric_events ORDER BY ts, record_id"
      (fun statement ->
        let count = ref 0 in
        let rec loop () =
          match Sqlite3.step statement with
          | Sqlite3.Rc.ROW ->
            let* () = f (row_of_statement statement) in
            Stdlib.incr count;
            loop ()
          | Sqlite3.Rc.DONE -> Ok !count
          | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error store.db "read retained tool metrics" rc)
        in
        loop ()))

let count_and_latest_ts db =
  with_statement
    db
    ~operation:"read tool metrics summary"
    "SELECT COUNT(*), MAX(ts) FROM tool_metric_events"
    (fun statement ->
      let rc = Sqlite3.step statement in
      if rc <> Sqlite3.Rc.ROW
      then Error (sqlite_error db "read tool metrics summary" rc)
      else
        let count_res =
          match Sqlite3.column statement 0 with
          | Sqlite3.Data.INT value -> Ok (Int64.to_int value)
          | ( Sqlite3.Data.NONE
            | Sqlite3.Data.NULL
            | Sqlite3.Data.FLOAT _
            | Sqlite3.Data.TEXT _
            | Sqlite3.Data.BLOB _ ) as other ->
            Error ("tool metrics count is not an integer: " ^ Sqlite3.Data.to_string_debug other)
        in
        let latest =
          match Sqlite3.column statement 1 with
          | Sqlite3.Data.NULL -> None
          | Sqlite3.Data.FLOAT value -> Some value
          | Sqlite3.Data.INT value -> Some (Int64.to_float value)
          | Sqlite3.Data.NONE | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ -> None
        in
        let rc = Sqlite3.step statement in
        if rc = Sqlite3.Rc.DONE
        then Result.map (fun count -> count, latest) count_res
        else
          Error
            (sqlite_error db "read tool metrics summary completion" rc))

let summary ~masc_root =
  let path = database_path ~masc_root in
  with_store ~masc_root ~if_missing:{ path; exists = false; entry_count = 0; latest_ts = None }
    (fun store ->
      let dv_before = Sqlite_read_cache.data_version store.db in
      let hit =
        match store.summary_cache, dv_before with
        | Some cached, Ok dv when dv = cached.data_version -> Some cached
        | Some _, (Ok _ | Error _) | None, (Ok _ | Error _) -> None
      in
      match hit with
      | Some cached ->
        Ok { path; exists = true; entry_count = cached.entry_count; latest_ts = cached.latest_ts }
      | None ->
        let* entry_count, latest_ts = count_and_latest_ts store.db in
        (match dv_before, Sqlite_read_cache.data_version store.db with
         | Ok dv1, Ok dv2 when dv1 = dv2 ->
           store.summary_cache <- Some { data_version = dv2; entry_count; latest_ts }
         | Ok _, Ok _ | Ok _, Error _ | Error _, (Ok _ | Error _) ->
           store.summary_cache <- None);
        Ok { path; exists = true; entry_count; latest_ts })

let caller_of_statement statement index =
  match Sqlite3.column statement index with
  | Sqlite3.Data.NULL -> Ok None
  | Sqlite3.Data.TEXT text ->
    Ok (if String.trim text = "" then None else Some text)
  | ( Sqlite3.Data.NONE
    | Sqlite3.Data.INT _
    | Sqlite3.Data.FLOAT _
    | Sqlite3.Data.BLOB _ ) as other ->
    Error ("tool metric caller is not text: " ^ Sqlite3.Data.to_string_debug other)

let read_recent_with_caller ~masc_root ?caller ?since_ts ?until_ts ~n () =
  if n <= 0
  then Ok []
  else
    with_store ~masc_root ~if_missing:[] (fun store ->
        (* Optional-bound OR predicates force an index scan even when the
           requested window has no rows. Keep each supplied range visible to
           SQLite's planner. SQLite binds NaN as NULL, which is an absent
           bound under this reader's existing NULL semantics. *)
        let predicate column operator = function
          | None -> [], []
          | Some value when Float.is_nan value -> [], []
          | Some value -> [column ^ " " ^ operator ^ " ?"], [Sqlite3.Data.FLOAT value]
        in
        let from_clause, ts_col, order_col, caller_pred, caller_values =
          match caller with
          | None ->
            ( "tool_metric_events e LEFT JOIN tool_metric_callers c ON c.record_id = e.record_id"
            , "e.ts"
            , "e.record_id"
            , []
            , [] )
          | Some k ->
            ( "tool_metric_callers c INNER JOIN tool_metric_events e ON e.record_id = c.record_id"
            , "c.ts"
            , "c.record_id"
            , ["c.caller = ?"]
            , [Sqlite3.Data.TEXT k] )
        in
        let lower, lower_values = predicate ts_col ">=" since_ts in
        let upper, upper_values = predicate ts_col "<=" until_ts in
        let where = match caller_pred @ lower @ upper with
          | [] -> ""
          | predicates -> " WHERE " ^ String.concat " AND " predicates
        in
        with_statement
          store.db
          ~operation:"read recent tool metrics"
          ("SELECT e.record_id, e.ts, e.tool_name, e.disposition, e.duration_ms, c.caller \
            FROM " ^ from_clause ^ where
           ^ " ORDER BY " ^ ts_col ^ " DESC, " ^ order_col ^ " DESC LIMIT ?")
          (fun statement ->
            let* () =
              bind_all
                store.db
                statement
                ~operation:"bind tool metric read filters"
                (caller_values @ lower_values @ upper_values
                 @ [Sqlite3.Data.INT (Int64.of_int n)])
            in
            let rec loop rows =
              match Sqlite3.step statement with
              | Sqlite3.Rc.ROW ->
                let row = row_of_statement statement in
                let* row_caller = caller_of_statement statement 5 in
                loop ((row, row_caller) :: rows)
              | Sqlite3.Rc.DONE -> Ok (List.rev rows)
              | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error store.db "read recent tool metrics" rc)
            in
            loop []))

let read_recent ~masc_root ?since_ts ?until_ts ~n () =
  read_recent_with_caller ~masc_root ?since_ts ?until_ts ~n ()
  |> Result.map (List.map fst)

let series_select =
  "SELECT e.ts, e.tool_name, e.disposition, e.duration_ms, s.result_bytes, \
   c.failure_class, k.caller \
   FROM tool_metric_events e \
   LEFT JOIN tool_metric_result_sizes s ON s.record_id = e.record_id \
   LEFT JOIN tool_metric_failure_classes c ON c.record_id = e.record_id \
   LEFT JOIN tool_metric_callers k ON k.record_id = e.record_id \
   WHERE e.ts >= ?1 AND e.ts < ?2"
;;

let series_sql = function
  | None -> series_select
  | Some _ -> series_select ^ " AND e.tool_name = ?3"
;;

let sample_of_statement statement =
  let* disposition =
    Tool_metrics_series.disposition_of_string (Sqlite3.column_text statement 2)
  in
  (* NULL is a call whose size was not recorded, not a call of size zero. *)
  let* result_bytes =
    match Sqlite3.column statement 4 with
    | Sqlite3.Data.NULL -> Ok None
    | Sqlite3.Data.INT bytes -> Ok (Some (Int64.to_int bytes))
    | (Sqlite3.Data.NONE | Sqlite3.Data.FLOAT _ | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _) as other ->
      Error
        ("tool metric result size is not an integer: " ^ Sqlite3.Data.to_string_debug other)
  in
  (* NULL is a failure whose class was not recorded, or a call that did not fail. *)
  let* failure_class =
    match Sqlite3.column statement 5 with
    | Sqlite3.Data.NULL -> Ok None
    | Sqlite3.Data.TEXT text ->
      (match Tool_result.tool_failure_class_of_string text with
       | Some failure_class -> Ok (Some failure_class)
       | None -> Error ("unknown persisted tool metric failure class: " ^ text))
    | (Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _) as other ->
      Error
        ("tool metric failure class is not text: " ^ Sqlite3.Data.to_string_debug other)
  in
  let* caller = caller_of_statement statement 6 in
  Ok
    { Tool_metrics_series.ts = Sqlite3.column_double statement 0
    ; tool_name = Sqlite3.column_text statement 1
    ; disposition
    ; duration_ms = Sqlite3.column_double statement 3
    ; result_bytes
    ; failure_class
    ; caller
    }
;;

let read_series_rows db ~window ?tool_name add =
  let since, until = Tool_metrics_series.window_bounds window in
  let bounds = [ Sqlite3.Data.FLOAT since; Sqlite3.Data.FLOAT until ] in
  let values = match tool_name with
    | None -> bounds
    | Some name -> bounds @ [ Sqlite3.Data.TEXT name ] in
  let operation = "read tool metric series" in
  with_statement db ~operation (series_sql tool_name) (fun statement ->
    let* () = bind_all db statement ~operation:"bind tool metric series filters" values in
    fold_statement db statement ~operation ~f:(fun row ->
      let* sample = sample_of_statement row in
      add sample))
;;

type series_observation = {
  series : Tool_metrics_series.t;
  next_change_at : float;
}

let first_future_sample db ~until ?tool_name () =
  let sql = "SELECT MIN(ts) FROM tool_metric_events WHERE ts >= ?1" in
  let sql, values = match tool_name with
    | None -> sql, [Sqlite3.Data.FLOAT until]
    | Some name -> sql ^ " AND tool_name = ?2", [Sqlite3.Data.FLOAT until; Sqlite3.Data.TEXT name] in
  let operation = "read next tool metric admission" in
  with_statement db ~operation sql (fun statement ->
    let* () = bind_all db statement ~operation values in
    let found = ref None in
    let* _ = fold_statement db statement ~operation ~f:(fun row ->
      if Sqlite3.column row 0 = Sqlite3.Data.NULL then Ok ()
      else
        let ts = Sqlite3.column_double row 0 in
        if Float.is_finite ts then (found := Some ts; Ok ())
        else Error "next tool metric timestamp is not finite") in
    Ok !found)
;;

let observe_series_with_callers ~masc_root ~window ?tool_name ~max_callers () =
  let since, until, width, utc_offset_s, first_index, bucket_count =
    Tool_metrics_series.window_shape window
  in
  let valid cached =
    Int.equal cached.first_index first_index
    && since >= cached.since
    && until >= cached.until
    && Option.fold ~none:true ~some:(fun ts -> since <= ts) cached.oldest_sample
    && Option.fold ~none:true ~some:(fun ts -> until <= ts) cached.next_sample
  in
  let finish builder oldest_sample next_sample =
    { since; until; first_index; oldest_sample; next_sample
    ; series = Tool_metrics_series.finish ~max_callers builder }
  in
  let load db =
    let builder = Tool_metrics_series.builder window in
    let oldest = ref None in
    let* () = exec db ~operation:"begin series observation" "BEGIN" in
    let rows =
      let* _ =
        read_series_rows db ~window ?tool_name (fun sample ->
          let* () = Tool_metrics_series.add builder sample in
          oldest := Some (match !oldest with None -> sample.ts | Some ts -> min ts sample.ts);
          Ok ())
      in
      first_future_sample db ~until ?tool_name ()
    in
    match rows with
    | Ok next ->
      let* () = exec db ~operation:"finish series observation" "COMMIT" in
      Ok (finish builder !oldest next)
    | Error _ as error ->
      ignore (exec db ~operation:"rollback series observation" "ROLLBACK");
      error
  in
  let path = database_path ~masc_root in
  let key = width, utc_offset_s, bucket_count, tool_name, max_callers in
  let* answer =
    Sqlite_read_cache.read series_cache ~path ~follow:true ~present:(Fun.const true) ~key
      ~valid ~cacheable:(Fun.const true) ~error:Fun.id ~load
  in
  let observed =
    match answer with
    | None -> finish (Tool_metrics_series.builder window) None None
    | Some result -> result
  in
  Ok
    { series = { observed.series with Tool_metrics_series.window }
    ; next_change_at =
        Tool_metrics_series.next_change_at window
          ~oldest_sample:observed.oldest_sample ~next_sample:observed.next_sample
    }
;;

let read_series ~masc_root ~window ?tool_name ?max_callers () =
  let effective_max_callers =
    match max_callers with
    | None -> Some Tool_metrics_series.top_caller_limit
    | Some limit -> limit
  in
  observe_series_with_callers
    ~masc_root
    ~window
    ?tool_name
    ~max_callers:effective_max_callers
    ()
  |> Result.map (fun obs -> obs.series)
;;

let observe_series ~masc_root ~window ?tool_name () =
  observe_series_with_callers
    ~masc_root
    ~window
    ?tool_name
    ~max_callers:(Some Tool_metrics_series.top_caller_limit)
    ()
;;

let row_to_json ?caller row =
  let base =
    [ "record_id", `String row.record_id
    ; "ts", `Float row.ts
    ; "tool_name", `String row.tool_name
    ; "disposition", `String row.disposition
    ; "duration_ms", `Float row.duration_ms
    ]
  in
  `Assoc
    (match caller with
     | None -> base
     | Some name -> base @ [ "caller", `String name ])
