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

type store = {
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

let with_statement db ~operation sql f =
  let* statement = prepare db ~operation sql in
  let result =
    try f statement with
    | Sqlite3.Error detail -> Error (operation ^ ": " ^ detail)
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
   it. *)
let callers_schema_sql =
  {|
CREATE TABLE IF NOT EXISTS tool_metric_callers (
  record_id TEXT PRIMARY KEY NOT NULL,
  caller TEXT NOT NULL
) WITHOUT ROWID
|}

let busy_timeout_ms = 5000
let busy_timeout_sql = Printf.sprintf "PRAGMA busy_timeout=%d" busy_timeout_ms
let tuning_pragmas_sql =
  [ "set cache size", "PRAGMA cache_size=-65536"
  ; "set mmap size", "PRAGMA mmap_size=268435456"
  ; "set temp store", "PRAGMA temp_store=MEMORY"
  ]

let apply_tuning_pragmas db =
  List.iter
    (fun (operation, sql) ->
       ignore (exec db ~operation sql : (unit, string) result))
    tuning_pragmas_sql

(* The writer sets this journal and the series readers open with it. *)
let sqlite_journal = Sqlite_file.Wal

(* The journal mode decides how the series readers open
   this file (#36195). *)
let configure db =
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
      let* () = exec db ~operation:"set busy timeout" busy_timeout_sql in
      apply_tuning_pragmas db;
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
      let* () =
        exec
          db
          ~operation:"create tool metric caller index"
          "CREATE INDEX IF NOT EXISTS tool_metric_callers_caller \
           ON tool_metric_callers(caller)"
      in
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

let finalize_quietly stmt =
  try
    ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t);
    ignore (Sys.opaque_identity stmt)
  with Sqlite3.Error _ -> ()

let prepare_store_statements db =
  let* insert_event_stmt =
    prepare db ~operation:"prepare insert tool metric"
      "INSERT OR IGNORE INTO tool_metric_events \
       (record_id, ts, tool_name, disposition, duration_ms) \
       VALUES (?1, ?2, ?3, ?4, ?5)"
  in
  let* insert_size_stmt =
    match
      prepare db ~operation:"prepare insert tool metric result size"
        "INSERT OR IGNORE INTO tool_metric_result_sizes (record_id, result_bytes) \
         VALUES (?1, ?2)"
    with
    | Ok s -> Ok s
    | Error _ as err -> finalize_quietly insert_event_stmt; err
  in
  let* insert_class_stmt =
    match
      prepare db ~operation:"prepare insert tool metric failure class"
        "INSERT OR IGNORE INTO tool_metric_failure_classes \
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
      "INSERT OR IGNORE INTO tool_metric_callers (record_id, caller) \
       VALUES (?1, ?2)"
  with
  | Ok insert_caller_stmt ->
    Ok (insert_event_stmt, insert_size_stmt, insert_class_stmt, insert_caller_stmt)
  | Error _ as err ->
    finalize_quietly insert_class_stmt;
    finalize_quietly insert_size_stmt;
    finalize_quietly insert_event_stmt;
    err

let open_store ~masc_root =
  let path = database_path ~masc_root in
  try
    Fs_compat.mkdir_p (Filename.dirname path);
    let db = Sqlite3.db_open path in
    let fail error =
      ignore (close_db db : bool);
      Error error
    in
    (match
       let* () = configure db in
       let* insert_event_stmt, insert_size_stmt, insert_class_stmt, insert_caller_stmt =
         prepare_store_statements db
       in
       Ok
         { masc_root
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
  | Sqlite3.Error detail -> Error ("open database: " ^ detail)
  | Sys_error detail -> Error ("open database: " ^ detail)
  | Unix.Unix_error (error, operation, argument) ->
    Error
      (Printf.sprintf
         "open database: %s(%s): %s"
         operation
         argument
         (Unix.error_message error))

type ro_handle = {
  ro_dev : int;
  ro_ino : int;
  ro_db : Sqlite3.db;
}

let ro_pool_mu = Stdlib.Mutex.create ()
let ro_pool : (string, ro_handle list) Hashtbl.t = Hashtbl.create 4
let ro_pool_max_per_path = 4
let ro_pool_max_paths = 32

let drain_ro_pool_for_path path =
  let handles =
    Stdlib.Mutex.protect ro_pool_mu (fun () ->
      match Hashtbl.find_opt ro_pool path with
      | None -> []
      | Some hs ->
        Hashtbl.remove ro_pool path;
        hs)
  in
  List.iter (fun h -> ignore (close_db h.ro_db : bool)) handles

let drain_ro_pool () =
  let handles =
    Stdlib.Mutex.protect ro_pool_mu (fun () ->
      let acc =
        Hashtbl.fold (fun _ hs acc -> List.rev_append hs acc) ro_pool []
      in
      Hashtbl.clear ro_pool;
      acc)
  in
  List.iter (fun h -> ignore (close_db h.ro_db : bool)) handles

let close_current_store_locked () =
  match !current_store with
  | None -> ()
  | Some store ->
    let old_path = database_path ~masc_root:store.masc_root in
    current_store := None;
    finalize_quietly store.insert_caller_stmt;
    finalize_quietly store.insert_class_stmt;
    finalize_quietly store.insert_size_stmt;
    finalize_quietly store.insert_event_stmt;
    ignore (close_db store.db : bool);
    drain_ro_pool_for_path old_path

let get_or_open_locked ~masc_root =
  match !current_store with
  | Some store when String.equal store.masc_root masc_root -> Ok store
  | Some _ ->
    close_current_store_locked ();
    let* store = open_store ~masc_root in
    current_store := Some store;
    Ok store
  | None ->
    let* store = open_store ~masc_root in
    current_store := Some store;
    Ok store

let with_store ~masc_root f =
  Cross_context_mutex.with_lock store_lock (fun () ->
    let* store = get_or_open_locked ~masc_root in
    try f store with
    | Sqlite3.Error detail -> Error ("SQLite operation: " ^ detail)
    | Sys_error detail -> Error ("storage operation: " ^ detail)
    | Unix.Unix_error (error, operation, argument) ->
      Error
        (Printf.sprintf
           "%s(%s): %s"
           operation
           argument
           (Unix.error_message error)))

let write_generation_counter = Atomic.make 0
let write_generation () = Atomic.get write_generation_counter

type sqlite_fp =
  { db_stat : File_version_cache.Strict.version
  ; db_change_counter : string
  ; wal_stat : File_version_cache.Strict.version option
  ; wal_salts : string option
  ; shm_stat : File_version_cache.Strict.version option
  ; shm_hdr : string option
  ; journal_stat : File_version_cache.Strict.version option
  }

type series_fp =
  | Db_absent
  | Db_present of sqlite_fp

type series_cache_key =
  string * Tool_metrics_series.width * int * int * string option * int option

type cached_series =
  { write_gen : int
  ; fp : series_fp
  ; since : float
  ; until : float
  ; first_index : int
  ; bucket_count : int
  ; oldest_sample : float option
  ; next_sample : float option
  ; series : Tool_metrics_series.t
  }

let series_cache_max_entries = 32
let series_cache_mu = Stdlib.Mutex.create ()
let series_cache : (series_cache_key, cached_series) Hashtbl.t = Hashtbl.create 16

let clear_series_cache () =
  Stdlib.Mutex.protect series_cache_mu (fun () -> Hashtbl.clear series_cache)

let reset_for_testing () =
  Atomic.incr write_generation_counter;
  clear_series_cache ();
  drain_ro_pool ();
  Cross_context_mutex.with_lock store_lock close_current_store_locked

(* Runs [f] between BEGIN and COMMIT on the connection [with_store] holds, so
   a call's event and its size are written together or not at all. *)
let in_transaction db ~operation f =
  let* () = exec db ~operation:(operation ^ ": begin") "BEGIN IMMEDIATE" in
  let rollback () = ignore (Sqlite3.exec db "ROLLBACK" : Sqlite3.Rc.t) in
  match f () with
  | Ok value ->
    (match exec db ~operation:(operation ^ ": commit") "COMMIT" with
     | Ok () ->
       Atomic.incr write_generation_counter;
       Ok value
     | Error _ as error ->
       rollback ();
       error)
  | Error _ as error ->
    rollback ();
    error
  | exception exn ->
    rollback ();
    raise exn

let run_cached_insert db statement ~operation ~bind_operation values =
  let reset () =
    ignore (Sqlite3.reset statement : Sqlite3.Rc.t);
    ignore (Sqlite3.clear_bindings statement : Sqlite3.Rc.t)
  in
  reset ();
  Fun.protect ~finally:reset (fun () ->
    let* () = bind_all db statement ~operation:bind_operation values in
    expect_done db statement ~operation)

let read_data_version db =
  single_int db ~operation:"read SQLite data_version" "PRAGMA data_version"

let insert ~masc_root ~result_bytes ~failure_class ?caller row =
  if result_bytes < 0
  then Error (Printf.sprintf "tool metric %s has a negative result size" row.record_id)
  else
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
          let event_inserted = Sqlite3.changes store.db > 0 in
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
                [ Sqlite3.Data.TEXT row.record_id; Sqlite3.Data.TEXT caller ]
          in
          Ok event_inserted)
      in
      (if inserted then
         match store.summary_cache with
         | Some cached ->
           (match read_data_version store.db with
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
          "DELETE FROM tool_metric_events WHERE ts < ?1"))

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

type database_entry =
  | Missing
  | Regular of Unix.stats
  | Linked

(* Only a genuinely absent database represents an empty history. ENOENT
   beneath a broken directory link also needs checking. A valid link is
   readable, but the adjacent WAL paths may belong to its target. *)
let inspect_database path =
  let rec check_parent child =
    let parent = Filename.dirname child in
    if String.equal parent child then Error "missing filesystem root"
    else
      match Unix.lstat parent with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check_parent parent
      | stat ->
        let target = if stat.st_kind = Unix.S_LNK then Unix.stat parent else stat in
        if target.st_kind = Unix.S_DIR then Ok Missing
        else Error "tool metrics database parent is not a directory"
  in
  try
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check_parent path
    | { Unix.st_kind = Unix.S_REG; _ } as stat -> Ok (Regular stat)
    | { Unix.st_kind = Unix.S_LNK; _ } when (Unix.stat path).st_kind = Unix.S_REG ->
      Ok Linked
    | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
      Error "tool metrics database is not a regular file"
  with Unix.Unix_error (error, operation, _) ->
    Error (Printf.sprintf "inspect tool metrics database (%s): %s" operation
             (Unix.error_message error))
;;

let summary ~masc_root =
  let path = database_path ~masc_root in
  let* entry = inspect_database path in
  match entry with
  | Missing -> Ok { path; exists = false; entry_count = 0; latest_ts = None }
  | Regular _ | Linked ->
    with_store ~masc_root (fun store ->
      let dv_before = read_data_version store.db in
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
        (match dv_before, read_data_version store.db with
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
    let path = database_path ~masc_root in
    let* entry = inspect_database path in
    match entry with
    | Missing -> Ok []
    | Regular _ | Linked ->
      with_store ~masc_root (fun store ->
        (* Optional-bound OR predicates force an index scan even when the
           requested window has no rows. Keep each supplied range visible to
           SQLite's planner. SQLite binds NaN as NULL, which is an absent
           bound under this reader's existing NULL semantics. *)
        let predicate column operator = function
          | None -> [], []
          | Some value when Float.is_nan value -> [], []
          | Some value -> [column ^ " " ^ operator ^ " ?"], [Sqlite3.Data.FLOAT value]
        in
        let lower, lower_values = predicate "e.ts" ">=" since_ts in
        let upper, upper_values = predicate "e.ts" "<=" until_ts in
        let join_clause, caller_pred, caller_values =
          match caller with
          | None ->
            " LEFT JOIN tool_metric_callers c ON c.record_id = e.record_id", [], []
          | Some k ->
            ( " INNER JOIN tool_metric_callers c ON c.record_id = e.record_id"
            , ["c.caller = ?"]
            , [Sqlite3.Data.TEXT k] )
        in
        let where = match caller_pred @ lower @ upper with
          | [] -> ""
          | predicates -> " WHERE " ^ String.concat " AND " predicates
        in
        with_statement
          store.db
          ~operation:"read recent tool metrics"
          ("SELECT e.record_id, e.ts, e.tool_name, e.disposition, e.duration_ms, c.caller \
            FROM tool_metric_events e"
           ^ join_clause ^ where ^ " ORDER BY e.ts DESC, e.record_id DESC LIMIT ?")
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

let stat_dev_ino path =
  match Unix.stat path with
  | stat -> Some (stat.Unix.st_dev, stat.Unix.st_ino)
  | exception Unix.Unix_error _ -> None

let checkout_ro_handle ~path ~dev ~ino =
  let rec take_matching stale = function
    | [] -> None, stale
    | h :: rest ->
      if h.ro_dev = dev && h.ro_ino = ino then Some h, (List.rev_append stale rest)
      else take_matching (h :: stale) rest
  in
  let found, to_close =
    Stdlib.Mutex.protect ro_pool_mu (fun () ->
      match Hashtbl.find_opt ro_pool path with
      | None -> None, []
      | Some hs ->
        let found, remaining = take_matching [] hs in
        let keep, close =
          List.partition (fun h -> h.ro_dev = dev && h.ro_ino = ino) remaining
        in
        if keep = [] then Hashtbl.remove ro_pool path
        else Hashtbl.replace ro_pool path keep;
        found, close)
  in
  List.iter (fun h -> ignore (close_db h.ro_db : bool)) to_close;
  found

let return_ro_handle ~path handle =
  let keep =
    match stat_dev_ino path with
    | Some (dev, ino) when dev = handle.ro_dev && ino = handle.ro_ino -> true
    | Some _ | None -> false
  in
  if not keep then ignore (close_db handle.ro_db : bool)
  else
    let to_close =
      Stdlib.Mutex.protect ro_pool_mu (fun () ->
        let evicted =
          if Hashtbl.length ro_pool >= ro_pool_max_paths && not (Hashtbl.mem ro_pool path) then begin
            let acc = Hashtbl.fold (fun _ hs acc -> List.rev_append hs acc) ro_pool [] in
            Hashtbl.clear ro_pool;
            acc
          end else []
        in
        let existing = Option.value ~default:[] (Hashtbl.find_opt ro_pool path) in
        if List.length existing >= ro_pool_max_per_path then
          handle :: evicted
        else begin
          Hashtbl.replace ro_pool path (handle :: existing);
          evicted
        end)
    in
    List.iter (fun h -> ignore (close_db h.ro_db : bool)) to_close

(* The series is read on a connection of its own. A scan over a month of rows
   then neither holds [store_lock] nor makes [insert] wait, and WAL mode lets
   the reader run beside the writer. Reusing warm read-only handles per file
   inode avoids cold SQLite page-cache / schema re-parses on every request.
   Every handle opens through Sqlite_file.open_reader
   with the journal the writer sets (#36195). *)
let with_read_only_db ~path f =
  match stat_dev_ino path with
  | None ->
    (match Sqlite_file.open_reader (Sqlite_file.Owned sqlite_journal) path with
     | Error detail -> Error ("open read-only database: " ^ detail)
     | Ok db ->
       Fun.protect
         ~finally:(fun () -> ignore (close_db db : bool))
         (fun () ->
           try
             apply_tuning_pragmas db;
             f db
           with Sqlite3.Error detail -> Error ("SQLite read: " ^ detail)))
  | Some (dev, ino) ->
    let handle_res =
      match checkout_ro_handle ~path ~dev ~ino with
      | Some h -> Ok h
      | None ->
        (match Sqlite_file.open_reader (Sqlite_file.Owned sqlite_journal) path with
         | Error detail -> Error ("open read-only database: " ^ detail)
         | Ok db ->
           (match apply_tuning_pragmas db with
            | () -> Ok { ro_dev = dev; ro_ino = ino; ro_db = db }
            | exception Sqlite3.Error detail ->
              ignore (close_db db : bool);
              Error ("SQLite read: " ^ detail)
            | exception exn ->
              ignore (close_db db : bool);
              raise exn))
    in
    match handle_res with
    | Error _ as err -> err
    | Ok handle ->
      (match f handle.ro_db with
       | Ok _ as ok ->
         return_ro_handle ~path handle;
         ok
       | Error _ as err ->
         ignore (close_db handle.ro_db : bool);
         err
       | exception Sqlite3.Error detail ->
         ignore (close_db handle.ro_db : bool);
         Error ("SQLite read: " ^ detail)
       | exception exn ->
         ignore (close_db handle.ro_db : bool);
         raise exn)
;;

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
  (* NULL is a call made outside any Keeper, or stored before callers were kept. *)
  let* caller =
    match Sqlite3.column statement 6 with
    | Sqlite3.Data.NULL -> Ok None
    | Sqlite3.Data.TEXT text -> Ok (Some text)
    | (Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _) as other ->
      Error ("tool metric caller is not text: " ^ Sqlite3.Data.to_string_debug other)
  in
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

let same_sqlite_fp a b =
  File_version_cache.Strict.same_version a.db_stat b.db_stat
  && String.equal a.db_change_counter b.db_change_counter
  && Option.equal File_version_cache.Strict.same_version a.wal_stat b.wal_stat
  && Option.equal String.equal a.wal_salts b.wal_salts
  && Option.equal File_version_cache.Strict.same_version a.shm_stat b.shm_stat
  && Option.equal String.equal a.shm_hdr b.shm_hdr
  && Option.equal File_version_cache.Strict.same_version a.journal_stat b.journal_stat
;;

let same_series_fp a b =
  match a, b with
  | Db_absent, Db_absent -> true
  | Db_present x, Db_present y -> same_sqlite_fp x y
  | Db_absent, Db_present _ | Db_present _, Db_absent -> false
;;

let read_file_slice ~offset ~len path =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error _ -> None
  | fd ->
    Fun.protect
      ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
      (fun () ->
         match Unix.fstat fd with
         | exception Unix.Unix_error _ -> None
         | { Unix.st_kind = Unix.S_REG; st_size; _ } ->
           if st_size < offset + len
           then Some ""
           else (
             match Unix.lseek fd offset Unix.SEEK_SET with
             | exception Unix.Unix_error _ -> None
             | _ ->
               let buf = Bytes.create len in
               let rec fill pos rem =
                 if rem = 0
                 then Some (Bytes.unsafe_to_string buf)
                 else (
                   match Unix.read fd buf pos rem with
                   | 0 -> None
                   | n -> fill (pos + n) (rem - n)
                   | exception Unix.Unix_error (Unix.EINTR, _, _) -> fill pos rem
                   | exception Unix.Unix_error _ -> None)
               in
               fill 0 len)
         | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
           None)
;;

let inspect_optional_regular path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Some None
  | exception Unix.Unix_error _ -> None
  | { Unix.st_kind = Unix.S_REG; _ } as stats ->
    Some (Some (File_version_cache.Strict.version_of_stats stats))
  | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } -> None
;;

let inspect_series_fp db_path = function
  | Missing -> Some Db_absent
  | Linked -> None
  | Regular stats ->
    let db_stat = File_version_cache.Strict.version_of_stats stats in
    (match read_file_slice ~offset:24 ~len:4 db_path with
     | Some db_change_counter when String.length db_change_counter = 4 ->
       let wal_path = db_path ^ "-wal" in
       let shm_path = db_path ^ "-shm" in
       let journal_path = db_path ^ "-journal" in
       (match
          ( inspect_optional_regular wal_path
          , inspect_optional_regular shm_path
          , inspect_optional_regular journal_path )
        with
        | Some wal_stat, Some shm_stat, Some journal_stat ->
          let wal_salts_ok =
            match wal_stat with
            | None -> Some None
            | Some _ ->
              (match read_file_slice ~offset:16 ~len:8 wal_path with
               | Some s -> Some (Some s)
               | None -> None)
          in
          let shm_hdr_ok =
            match wal_stat, shm_stat with
            | Some _, None -> None
            | None, None -> Some None
            | (Some _ | None), Some _ ->
              (match read_file_slice ~offset:0 ~len:96 shm_path with
               | Some s when String.length s = 96 ->
                 let h1 = String.sub s 0 48 in
                 let h2 = String.sub s 48 48 in
                 if String.equal h1 h2 then Some (Some h1) else None
               | Some "" when Option.is_none wal_stat -> Some (Some "")
               | Some _ | None -> None)
          in
          (match wal_salts_ok, shm_hdr_ok with
           | Some wal_salts, Some shm_hdr ->
             Some
               (Db_present
                  { db_stat
                  ; db_change_counter
                  ; wal_stat
                  ; wal_salts
                  ; shm_stat
                  ; shm_hdr
                  ; journal_stat
                  })
           | (Some _ | None), (Some _ | None) -> None)
        | (Some _ | None), (Some _ | None), (Some _ | None) -> None)
     | Some _ | None -> None)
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
  let path = database_path ~masc_root in
  let key : series_cache_key =
    masc_root, width, utc_offset_s, bucket_count, tool_name, max_callers
  in
  let gen_before = Atomic.get write_generation_counter in
  let* entry = inspect_database path in
  let fp_before = inspect_series_fp path entry in
  let cached =
    match fp_before with
    | None -> None
    | Some fp ->
      Stdlib.Mutex.protect series_cache_mu (fun () ->
        match Hashtbl.find_opt series_cache key with
        | Some entry
          when Int.equal entry.write_gen gen_before
               && same_series_fp entry.fp fp
               && Int.equal entry.first_index first_index
               && Int.equal entry.bucket_count bucket_count
               && since >= entry.since
               && until >= entry.until
               && (match entry.oldest_sample with
                   | None -> true
                   | Some ts -> since <= ts)
               && (match entry.next_sample with
                   | None -> true
                   | Some ts -> until <= ts) ->
          Some
            { series = { entry.series with Tool_metrics_series.window }
            ; next_change_at =
                Tool_metrics_series.next_change_at
                  window
                  ~oldest_sample:entry.oldest_sample
                  ~next_sample:entry.next_sample
            }
        | Some _ | None -> None)
  in
  match cached with
  | Some obs -> Ok obs
  | None ->
    let builder = Tool_metrics_series.builder window in
    let oldest = ref None in
    let finish next_sample =
      let series = Tool_metrics_series.finish ~max_callers builder in
      let oldest_sample = !oldest in
      ( series
      , oldest_sample
      , next_sample
      , Tool_metrics_series.next_change_at window ~oldest_sample ~next_sample )
    in
    let observed =
      match entry with
      | Missing -> Ok (finish None)
      | Regular _ | Linked ->
        with_read_only_db ~path (fun db ->
          let* () = exec db ~operation:"begin series observation" "BEGIN" in
          let result =
            let* _ =
              read_series_rows db ~window ?tool_name (fun sample ->
                let* () = Tool_metrics_series.add builder sample in
                oldest :=
                  Some (match !oldest with None -> sample.ts | Some ts -> min ts sample.ts);
                Ok ())
            in
            let* next_sample = first_future_sample db ~until ?tool_name () in
            Ok (finish next_sample)
          in
          match result with
          | Ok _ ->
            let* () = exec db ~operation:"finish series observation" "COMMIT" in
            result
          | Error _ ->
            ignore (exec db ~operation:"rollback series observation" "ROLLBACK");
            result)
    in
    (match observed with
     | Error _ as err ->
       Stdlib.Mutex.protect series_cache_mu (fun () -> Hashtbl.remove series_cache key);
       err
     | Ok (series, oldest_sample, next_sample, next_change_at) ->
       (match fp_before with
        | Some fp when Int.equal (Atomic.get write_generation_counter) gen_before ->
          (match Option.bind (Result.to_option (inspect_database path)) (inspect_series_fp path) with
           | Some fp_after when same_series_fp fp fp_after ->
             Stdlib.Mutex.protect series_cache_mu (fun () ->
               if Int.equal (Atomic.get write_generation_counter) gen_before
               then (
                 if not (Hashtbl.mem series_cache key)
                    && Hashtbl.length series_cache >= series_cache_max_entries
                 then Hashtbl.clear series_cache;
                 Hashtbl.replace series_cache key
                   { write_gen = gen_before
                   ; fp
                   ; since
                   ; until
                   ; first_index
                   ; bucket_count
                   ; oldest_sample
                   ; next_sample
                   ; series
                   }))
           | Some _ | None -> ())
        | Some _ | None -> ());
       Ok { series; next_change_at })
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
