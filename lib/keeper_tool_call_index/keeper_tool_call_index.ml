(* A derived read index over the keeper tool-call ledger. See the .mli. The
   SQLite settings match Tool_metrics_store, which runs this shape: WAL so a
   reader does not block the writer, NORMAL because losing the index to a
   crash costs a rebuild rather than data, and a busy timeout so two fibers
   racing the same advance wait instead of failing. *)

open Result.Syntax

(* Bumped when a file made with the earlier schema could not answer a read
   below. A file that does not carry this number is deleted and rebuilt: the
   index is derived, so there is nothing to migrate. *)
let schema_version = 11

let database_path ~ledger_dir =
  Filename.concat ledger_dir Common.tool_call_read_index_basename

let schema_sql =
  {|
CREATE TABLE IF NOT EXISTS rows (
  ledger_path TEXT NOT NULL,
  ledger_offset INTEGER NOT NULL CHECK (ledger_offset >= 0),
  ledger_length INTEGER NOT NULL CHECK (ledger_length > 0),
  ts REAL NOT NULL,
  keeper_name TEXT NOT NULL,
  execution_id TEXT,
  trace_id TEXT,
  keeper_turn_id INTEGER,
  codebase TEXT,
  file_path TEXT,
  observation_invalid INTEGER NOT NULL,
  is_file_change INTEGER NOT NULL CHECK (is_file_change IN (0, 1)),
  repo_id TEXT,
  repo_file_path TEXT,
  unreadable_reason TEXT CHECK (unreadable_reason IS NULL OR unreadable_reason IN ('over_budget', 'malformed')),
  ur_has_location INTEGER NOT NULL CHECK (ur_has_location IN (0, 1)),
  PRIMARY KEY (ledger_path, ledger_offset)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS rows_keeper_ts ON rows(keeper_name, ts);
CREATE INDEX IF NOT EXISTS rows_ts ON rows(ts);
CREATE INDEX IF NOT EXISTS rows_keeper_turn
  ON rows(keeper_name, trace_id, keeper_turn_id, ts, ledger_path, ledger_offset);
CREATE INDEX IF NOT EXISTS rows_keeper_execution ON rows(keeper_name, execution_id);
CREATE INDEX IF NOT EXISTS rows_codebase_ts ON rows(codebase, ts, ledger_path, ledger_offset);
CREATE INDEX IF NOT EXISTS rows_observation_invalid ON rows(observation_invalid);
CREATE INDEX IF NOT EXISTS rows_fc_codebase_file_ts
  ON rows(codebase, file_path, ts, ledger_path, ledger_offset)
  WHERE is_file_change = 1 AND codebase IS NOT NULL;
CREATE INDEX IF NOT EXISTS rows_fc_repo_file_ts
  ON rows(repo_id, repo_file_path, ts, ledger_path, ledger_offset)
  WHERE is_file_change = 1 AND codebase IS NULL AND repo_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS rows_fc_codebase_ts
  ON rows(codebase, ts, ledger_path, ledger_offset)
  WHERE is_file_change = 1 AND codebase IS NOT NULL;
CREATE INDEX IF NOT EXISTS rows_fc_repo_ts
  ON rows(repo_id, ts, ledger_path, ledger_offset)
  WHERE is_file_change = 1 AND codebase IS NULL AND repo_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS rows_fc_unreadable_ts
  ON rows(ts, unreadable_reason, ur_has_location, codebase, file_path, repo_id, repo_file_path, ledger_path, ledger_offset)
  WHERE unreadable_reason IS NOT NULL;
CREATE TABLE IF NOT EXISTS keeperless_activity_rows (
  ledger_path TEXT NOT NULL,
  ledger_offset INTEGER NOT NULL CHECK (ledger_offset >= 0),
  ts REAL NOT NULL,
  repo_id TEXT,
  repo_file_path TEXT,
  unreadable_reason TEXT CHECK (unreadable_reason IS NULL OR unreadable_reason IN ('over_budget', 'malformed')),
  ur_has_location INTEGER NOT NULL CHECK (ur_has_location IN (0, 1)),
  PRIMARY KEY (ledger_path, ledger_offset)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS keeperless_activity_ts
  ON keeperless_activity_rows(ts);
CREATE INDEX IF NOT EXISTS keeperless_activity_unreadable_ts
  ON keeperless_activity_rows(ts, unreadable_reason, ur_has_location, repo_id, repo_file_path)
  WHERE unreadable_reason IS NOT NULL;
CREATE TABLE IF NOT EXISTS index_metadata (
  key TEXT PRIMARY KEY NOT NULL,
  value TEXT NOT NULL
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS execution_identities (
  keeper_name TEXT NOT NULL,
  execution_id TEXT NOT NULL,
  row_count INTEGER NOT NULL CHECK (row_count >= 0),
  PRIMARY KEY (keeper_name, execution_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS execution_ambiguities
  ON execution_identities(row_count) WHERE row_count > 1;
CREATE TRIGGER IF NOT EXISTS rows_execution_insert AFTER INSERT ON rows
WHEN NEW.execution_id IS NOT NULL
BEGIN
  INSERT INTO execution_identities(keeper_name, execution_id, row_count)
    VALUES(NEW.keeper_name, NEW.execution_id, 1)
    ON CONFLICT(keeper_name, execution_id) DO UPDATE SET row_count = row_count + 1;
END;
CREATE TRIGGER IF NOT EXISTS rows_execution_delete AFTER DELETE ON rows
WHEN OLD.execution_id IS NOT NULL
BEGIN
  UPDATE execution_identities SET row_count = row_count - 1
    WHERE keeper_name = OLD.keeper_name AND execution_id = OLD.execution_id;
  DELETE FROM execution_identities
    WHERE keeper_name = OLD.keeper_name AND execution_id = OLD.execution_id AND row_count = 0;
END;
CREATE TABLE IF NOT EXISTS answer_sources (
  source_id TEXT NOT NULL,
  ledger_path TEXT NOT NULL,
  ledger_offset INTEGER NOT NULL,
  PRIMARY KEY (source_id, ledger_path, ledger_offset),
  FOREIGN KEY (ledger_path, ledger_offset) REFERENCES rows(ledger_path, ledger_offset) ON DELETE CASCADE
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS answer_sources_by_row
  ON answer_sources(ledger_path, ledger_offset);
CREATE TABLE IF NOT EXISTS cursors (
  ledger_path TEXT PRIMARY KEY NOT NULL,
  boundary INTEGER NOT NULL CHECK (boundary >= 0),
  device INTEGER NOT NULL,
  inode INTEGER NOT NULL,
  generation TEXT NOT NULL
) WITHOUT ROWID;
|}

module String_set = Set.Make (String)
module String_map = Map.Make (String)

type continuity =
  { generation : string
  ; boundary : int
  ; prefix_digest : Agent_core_sha256.t
  ; device : int
  ; inode : int
  }

(* Where a line of a proved prefix starts, and the chain's link before it. *)
type line_start =
  { at : int
  ; link : Agent_core_sha256.t
  }

(* What this process last proved of a day file: while it reads as [stamp],
   [continuity]'s prefix is in it and no whole line lies past it. [stamp] is
   from before the scan: one from after it would also cover a row that landed
   between the two, and that row would not be read until the file changed
   again. [last_row] is
   the last row of that prefix this process scanned, or the start of the file
   when it scanned none.
   [on_record] says whether the observation is also written beside its
   continuity record, so a write that failed is tried again by
   the next read rather than left out until the file changes.
   [continuity] and [continuity_stamp] tie the cached observation to the
   exact continuity file and record it vouched for, so an unchanged file
   whose SQLite cursor and continuity file still match needs neither
   continuity JSON parsing nor a SQLite write transaction. *)
type observed =
  { stamp : Unix.stats
  ; continuity : continuity
  ; last_row : line_start
  ; continuity_stamp : Unix.stats
  ; on_record : bool
  }

type store =
  { db : Sqlite3.db
  ; db_dev : int
  ; db_ino : int
  ; observations : (string, observed) Hashtbl.t
  ; continuity_names : (string, string) Hashtbl.t
  }

let store_lock = Cross_context_mutex.create ()
let stores : (string, store) Hashtbl.t = Hashtbl.create 4

(* A system thread has no Eio effect handler: Fs_compat's filesystem helpers
   take their synchronous fallback even when the server installed global_fs.

   The thread belongs to the system-thread host's domain, not the caller's.
   A system thread shares its domain's runtime lock, and verifying a ledger
   this process has not read hashes all of it, so a thread of the main domain
   would hold that lock for most of the hash and keep the main scheduler, and
   every request it serves, waiting for its turn. A pool job keeps the thread
   on its own domain; outside Eio the work runs in place. *)
let blocking f = Systhread_host.run ~label:"keeper tool-call read index" f

(* One reader at a time works on the stores. The turn is waited for here, on
   the caller's side, before the work is handed to a thread: an Eio caller
   waits as a suspended fiber, so a reader queued behind a long prefix proof
   holds neither a system thread nor a pool worker. When the readers waited
   inside pool jobs instead, a 278 s proof after a restart kept all eight
   pool workers waiting and every other pool job behind them (#57004).
   [Systhread_host.run] returns only after the work has ended, even when the
   caller is cancelled, so the lock is never given to the next reader while
   the previous work still runs. *)
let with_store f = Cross_context_mutex.with_lock store_lock (fun () -> blocking f)

(* [generation] names one continuous append run of a file. A rewrite or
   shrink that a read finds under the same path and inode starts a new run, so
   a cursor left from the old run never vouches for a row of the new one. *)
let new_generation =
  let generate = Uuidm.v4_gen (Random.State.make_self_init ()) in
  fun () -> Uuidm.to_string (generate ())

type cursor =
  { boundary : int
  ; device : int
  ; inode : int
  ; generation : string
  }

module Sql = Sqlite_statement.Text

let close_db db =
  let closed = Sqlite3.db_close db in
  (* sqlite3-ocaml releases the OCaml runtime during close. Keep the wrapper
     reachable until the C call has returned. *)
  (* fire-and-forget: the value is only kept reachable, never read. *)
  ignore (Sys.opaque_identity db);
  closed
;;

(* Column decoders for result rows. Each lists every [Sqlite3.Data.t]
   constructor, so a row of unexpected shape is rejected by the caller
   without a wildcard over [Data.t]. *)
let text_cell = function
  | Sqlite3.Data.TEXT value -> Some value
  | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.INT _ | Sqlite3.Data.FLOAT _
  | Sqlite3.Data.BLOB _ -> None
;;

let int_cell = function
  | Sqlite3.Data.INT value -> Some value
  | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.TEXT _ | Sqlite3.Data.FLOAT _
  | Sqlite3.Data.BLOB _ -> None
;;

let float_cell = function
  | Sqlite3.Data.FLOAT value -> Some value
  | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.INT _ | Sqlite3.Data.TEXT _
  | Sqlite3.Data.BLOB _ -> None
;;

(* [Some None] is SQL NULL; [None] is any other non-text cell. *)
let nullable_text_cell = function
  | Sqlite3.Data.TEXT value -> Some (Some value)
  | Sqlite3.Data.NULL -> Some None
  | Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _ ->
    None
;;

let nullable_int_cell = function
  | Sqlite3.Data.INT value -> Some (Some (Int64.to_int value))
  | Sqlite3.Data.NULL -> Some None
  | Sqlite3.Data.NONE | Sqlite3.Data.TEXT _ | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _ ->
    None
;;

let tuning_pragmas_sql =
  [ "set cache size", "PRAGMA cache_size=-65536"
  ; "set mmap size", "PRAGMA mmap_size=268435456"
  ; "set temp store", "PRAGMA temp_store=MEMORY"
  ]
;;

let apply_tuning_pragmas db =
  List.iter
    (fun (operation, sql) ->
       (* fire-and-forget: best-effort tuning matching Tool_metrics_store;
          platforms without mmap or restricted pragmas keep SQLite defaults. *)
       ignore (Sql.exec db ~operation sql : (unit, string) result))
    tuning_pragmas_sql
;;

let classifier_version_key = "classifier_version"

let read_classifier_version db =
  let* has_meta = Sql.table_exists db "index_metadata" in
  if not has_meta then Ok None
  else
    Sql.first
      db
      ~operation:"read classifier version"
      "SELECT value FROM index_metadata WHERE key = ?"
      [ Sqlite3.Data.TEXT classifier_version_key ]
      (fun stmt ->
        match text_cell (Sqlite3.column stmt 0) with
        | Some value -> Ok value
        | None -> Error "read classifier version: unexpected column type")
;;

let stamp_classifier_version db =
  Sql.run
    db
    ~operation:"stamp classifier version"
    "INSERT OR REPLACE INTO index_metadata (key, value) VALUES (?, ?)"
    [ Sqlite3.Data.TEXT classifier_version_key
    ; Sqlite3.Data.TEXT Keeper_tool_call_file_change.classifier_version
    ]
;;

let stored_metadata_matches db =
  let* version = Sql.int64 db ~operation:"read schema version" "PRAGMA user_version" in
  if Int64.to_int version <> schema_version then Ok false
  else
    let+ stored_classifier = read_classifier_version db in
    Option.equal
      String.equal
      stored_classifier
      (Some Keeper_tool_call_file_change.classifier_version)
;;

let configure_connection_pragmas db =
  let* () = Sql.exec db ~operation:"set busy timeout" "PRAGMA busy_timeout=5000" in
  let* () =
    Sqlite_file.set_journal db Wal |> Result.map_error Sqlite_file.journal_error_to_string
  in
  let* () = Sql.exec db ~operation:"set NORMAL synchronous" "PRAGMA synchronous=NORMAL" in
  apply_tuning_pragmas db;
  (* INSERT OR REPLACE deletes a prior indexed row. Its delete trigger must
     run too, so the derived identity witness counts retained rows exactly. *)
  let* () = Sql.exec db ~operation:"enable identity replacement triggers" "PRAGMA recursive_triggers=ON" in
  Sql.exec db ~operation:"enable derived source ownership" "PRAGMA foreign_keys=ON"
;;

let configure ~stamp_version db =
  let* () = configure_connection_pragmas db in
  let* () = Sql.exec db ~operation:"create index schema" schema_sql in
  if stamp_version then
    let* () = stamp_classifier_version db in
    Sql.exec
      db
      ~operation:"stamp schema version"
      (Printf.sprintf "PRAGMA user_version=%d" schema_version)
  else Ok ()
;;

type index_failure =
  | Permanent_corruption of string
  | Consistency_mismatch of string
  | Scan_io_failure of string
  | Transient_failure of string

exception Database_transient of string
exception Database_corrupt of string

let is_permanent_corruption_rc = function
  | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTADB | Sqlite3.Rc.FORMAT -> true
  | Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM
  | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM
  | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR
  | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN
  | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA
  | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH
  | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.RANGE
  | Sqlite3.Rc.ROW | Sqlite3.Rc.DONE | Sqlite3.Rc.UNKNOWN _ -> false
;;

let is_transient_sqlite_rc = function
  | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY
  | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN
  | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.AUTH
  | Sqlite3.Rc.NOFLS | Sqlite3.Rc.SCHEMA -> true
  | Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.CORRUPT
  | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.EMPTY | Sqlite3.Rc.TOOBIG
  | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE
  | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.ROW
  | Sqlite3.Rc.DONE | Sqlite3.Rc.UNKNOWN _ -> false
;;

let classify_db_result ~db = function
  | Ok _ as ok -> ok
  | Error detail ->
    if is_permanent_corruption_rc (Sqlite3.errcode db)
    then Error (Permanent_corruption detail)
    else Error (Transient_failure detail)
;;

let transaction_write_classified db body =
  match classify_db_result ~db (Sql.exec db ~operation:"begin transaction" "BEGIN IMMEDIATE") with
  | Error _ as err -> err
  | Ok () ->
    let roll_back () =
      ignore (Sql.exec db ~operation:"roll back transaction" "ROLLBACK" : (unit, string) result)
    in
    let run () =
      let* value = body () in
      let+ () = classify_db_result ~db (Sql.exec db ~operation:"commit transaction" "COMMIT") in
      value
    in
    (match run () with
     | Ok _ as ok -> ok
     | Error _ as err ->
       roll_back ();
       err
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       roll_back ();
       Printexc.raise_with_backtrace exn backtrace)
;;

let transaction_write_guarded db body =
  match
    transaction_write_classified db (fun () ->
      match body () with
      | Ok _ as ok -> ok
      | Error detail ->
        let rc = Sqlite3.errcode db in
        if is_permanent_corruption_rc rc then Error (Permanent_corruption detail)
        else if is_transient_sqlite_rc rc then Error (Transient_failure detail)
        else Error (Consistency_mismatch detail))
  with
  | Ok _ as ok -> ok
  | Error (Transient_failure detail) -> raise (Database_transient detail)
  | Error (Permanent_corruption detail) -> raise (Database_corrupt detail)
  | Error (Consistency_mismatch detail | Scan_io_failure detail) -> Error detail
;;

let quote_sqlite_ident name =
  let buf = Buffer.create (String.length name + 2) in
  Buffer.add_char buf '"';
  String.iter
    (fun ch ->
      if ch = '"' then Buffer.add_string buf "\"\""
      else Buffer.add_char buf ch)
    name;
  Buffer.add_char buf '"';
  Buffer.contents buf
;;

(* Drop every existing user trigger, view, and table and recreate the current
   schema inside one atomic write transaction on the SAME database inode.
   Because neither the DB file nor its [-wal]/[-shm] sidecars are unlinked,
   another live process holding an open connection never writes to an unlinked
   inode or loses its sidecars. Transient SQLite failures (BUSY, FULL,
   READONLY, IOERR, etc.) are classified before ROLLBACK/PRAGMA reset so the
   caller preserves all files. *)
let reset_schema_in_place db =
  let check_rc result = classify_db_result ~db result in
  let* () = check_rc (configure_connection_pragmas db) in
  (* PRAGMA foreign_keys only takes effect outside a transaction. *)
  let* () =
    check_rc (Sql.exec db ~operation:"disable foreign keys for reset" "PRAGMA foreign_keys=OFF")
  in
  let rebuilt =
    transaction_write_classified db (fun () ->
      let* objects =
        check_rc
          (Sql.rows
             db
             ~operation:"list existing index objects"
             "SELECT type, name FROM sqlite_master \
              WHERE name NOT LIKE 'sqlite_%' AND type IN ('trigger', 'view', 'table')"
             []
             (fun stmt ->
               match text_cell (Sqlite3.column stmt 0), text_cell (Sqlite3.column stmt 1) with
               | Some kind, Some name -> Ok (kind, name)
               | _ -> Error "list existing index objects: unexpected column types"))
      in
      let drop_kind sql_kind obj_kind =
        List.fold_left
          (fun acc (kind, name) ->
            let* () = acc in
            if String.equal kind obj_kind then
              check_rc
                (Sql.exec
                   db
                   ~operation:("drop " ^ obj_kind)
                   (Printf.sprintf "DROP %s IF EXISTS %s" sql_kind (quote_sqlite_ident name)))
            else Ok ())
          (Ok ())
          objects
      in
      let* () = drop_kind "TRIGGER" "trigger" in
      let* () = drop_kind "VIEW" "view" in
      let* () = drop_kind "TABLE" "table" in
      let* () = check_rc (Sql.exec db ~operation:"create index schema" schema_sql) in
      let* () = check_rc (stamp_classifier_version db) in
      check_rc
        (Sql.exec
           db
           ~operation:"stamp schema version"
           (Printf.sprintf "PRAGMA user_version=%d" schema_version)))
  in
  let fk_result =
    check_rc (Sql.exec db ~operation:"enable derived source ownership" "PRAGMA foreign_keys=ON")
  in
  match rebuilt with
  | Error _ as err -> err
  | Ok () -> fk_result
;;

let open_database_classified ~path ~initialize =
  try
    Fs_compat.mkdir_p (Filename.dirname path);
    let db = Sqlite3.db_open path in
    let keep = ref false in
    Fun.protect
      ~finally:(fun () ->
        (* fire-and-forget: the open failed or this handle will be replaced. *)
        if not !keep then ignore (close_db db : bool))
      (fun () ->
        match initialize db with
        | Ok () -> keep := true; Ok db
        | Error _ as error -> error)
  with
  | Sqlite3.Error detail | Sqlite3.SqliteError detail ->
    Error (Transient_failure ("open index: " ^ detail))
  | Sys_error detail -> Error (Transient_failure ("open index: " ^ detail))
  | Unix.Unix_error (code, operation, target) ->
    Error
      (Transient_failure
         (Printf.sprintf "open index (%s %s): %s" operation target (Unix.error_message code)))
;;

let unlink_ignore_enoent path =
  try Unix.unlink path with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let remove_database_files path =
  unlink_ignore_enoent path;
  unlink_ignore_enoent (path ^ "-wal");
  unlink_ignore_enoent (path ^ "-shm")
;;

type lock_acquire =
  | Lock_absent
  | Lock_held of Unix.file_descr
  | Lock_busy of string

(* Caller MUST hold [.continuity.lock] and MUST already have closed this
   process's own SQLite handle on [path] (so closing any fd below cannot
   release POSIX locks of this process's SQLite connection). Because v11 uses
   its own generation filename ([read-index-v11.sqlite3]) and every v11 reader
   acquires [.continuity.lock] before opening SQLite, mixed-version v10 readers
   ([read-index.sqlite3]) never open this path. Acquiring an exclusive
   non-blocking [Unix.F_TLOCK] on [path], [-shm], and [-wal] and keeping every
   locked descriptor open until AFTER [Unix.unlink] completes closes the
   probe-to-unlink TOCTOU window even against external SQLite connections. *)
let acquire_exclusive_lock path =
  match Unix.openfile path [ Unix.O_RDWR; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Lock_absent
  | exception Unix.Unix_error (code, _, _) ->
    Lock_busy
      (Printf.sprintf "cannot verify exclusive access to %s: %s" path (Unix.error_message code))
  | fd ->
    let kept = ref false in
    Fun.protect
      ~finally:(fun () -> if not !kept then try Unix.close fd with Unix.Unix_error _ -> ())
      (fun () ->
        match Unix.lockf fd Unix.F_TLOCK 0 with
        | () ->
          let same_file =
            match Unix.fstat fd, Unix.lstat path with
            | fd_stat, path_stat ->
              fd_stat.st_dev = path_stat.st_dev && fd_stat.st_ino = path_stat.st_ino
            | exception Unix.Unix_error _ -> false
          in
          if same_file then (
            kept := true;
            Lock_held fd)
          else Lock_busy ("database file changed while acquiring exclusive lock on " ^ path)
        | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EACCES), _, _) ->
          Lock_busy ("another process still holds an open SQLite handle on " ^ path)
        | exception Unix.Unix_error (code, _, _) ->
          Lock_busy
            (Printf.sprintf "exclusive lock failed on %s: %s" path (Unix.error_message code)))
;;

let close_fds_noerr fds =
  List.iter (fun fd -> try Unix.close fd with Unix.Unix_error _ -> ()) fds
;;

let try_remove_unshared_database_files ~path =
  let targets = [ path; path ^ "-shm"; path ^ "-wal" ] in
  let held = ref [] in
  Fun.protect
    ~finally:(fun () -> close_fds_noerr !held)
    (fun () ->
      let rec lock_all = function
        | [] -> Ok ()
        | target :: rest ->
          (match acquire_exclusive_lock target with
           | Lock_absent -> lock_all rest
           | Lock_held fd ->
             held := fd :: !held;
             lock_all rest
           | Lock_busy reason -> Error reason)
      in
      let* () = lock_all targets in
      (* All existing database/sidecar descriptors stay exclusively locked via
         F_TLOCK across every unlink below and are closed only in [finally]. *)
      try
        remove_database_files path;
        Ok ()
      with
      | Unix.Unix_error (code, operation, target) ->
        Error
          (Printf.sprintf
             "remove index (%s %s): %s"
             operation
             target
             (Unix.error_message code)))
;;

let make_store ~path db =
  match Unix.lstat path with
  | stat ->
    Ok
      { db
      ; db_dev = stat.st_dev
      ; db_ino = stat.st_ino
      ; observations = Hashtbl.create 8
      ; continuity_names = Hashtbl.create 8
      }
  | exception Unix.Unix_error (code, operation, target) ->
    (* fire-and-forget: the handle will not be stored or returned. *)
    ignore (close_db db : bool);
    Error
      (Transient_failure
         (Printf.sprintf "%s %s: %s" operation target (Unix.error_message code)))
;;

(* Caller MUST hold [.continuity.lock]. A database whose schema version or
   classifier fingerprint does not match is reset in place inside one atomic
   write transaction so other live connections sharing this path never lose
   their inode or [-wal]/[-shm] sidecars. Transient failures (BUSY, FULL,
   READONLY, IOERR, etc.) preserve all files and return [Transient_failure].
   Unlinking [path] and its sidecars happens ONLY on permanent SQLite
   corruption ([CORRUPT]/[NOTADB]/[FORMAT]) AND only while POSIX [F_TLOCK]
   exclusively locks every existing file in [path]/[-shm]/[-wal] across unlink. *)
let open_store ~ledger_dir =
  let path = database_path ~ledger_dir in
  let open_or_reset () =
    open_database_classified ~path ~initialize:(fun db ->
      let* matches = classify_db_result ~db (stored_metadata_matches db) in
      if matches then classify_db_result ~db (configure ~stamp_version:false db)
      else reset_schema_in_place db)
  in
  match open_or_reset () with
  | Ok db -> make_store ~path db
  | Error (Transient_failure _ | Consistency_mismatch _ | Scan_io_failure _ as err) -> Error err
  | Error (Permanent_corruption detail) ->
    (match try_remove_unshared_database_files ~path with
     | Error busy -> Error (Transient_failure (detail ^ "; " ^ busy))
     | Ok () ->
       let* db =
         open_database_classified ~path ~initialize:(fun db ->
           classify_db_result ~db (configure ~stamp_version:true db))
       in
       make_store ~path db)
;;

let drop_store ~ledger_dir =
  match Hashtbl.find_opt stores ledger_dir with
  | None -> ()
  | Some store ->
    Hashtbl.remove stores ledger_dir;
    (* fire-and-forget: the handle is already out of the table. *)
    ignore (close_db store.db : bool)
;;

(* Caller MUST hold [.continuity.lock]. Revalidates both the DB inode and the
   stored schema/classifier metadata so a cached handle never touches an
   unlinked file or stale schema generation after another process rebuilt. *)
let get_store ~ledger_dir =
  let path = database_path ~ledger_dir in
  let reusable =
    match Hashtbl.find_opt stores ledger_dir with
    | None -> Ok None
    | Some store ->
      let same_inode =
        match Unix.lstat path with
        | stat -> stat.st_dev = store.db_dev && stat.st_ino = store.db_ino
        | exception Unix.Unix_error _ -> false
      in
      if not same_inode then (
        drop_store ~ledger_dir;
        Ok None)
      else (
        match classify_db_result ~db:store.db (stored_metadata_matches store.db) with
        | Ok true -> Ok (Some store)
        | Ok false ->
          drop_store ~ledger_dir;
          Ok None
        | Error (Permanent_corruption _) ->
          drop_store ~ledger_dir;
          Ok None
        | Error (Transient_failure _ | Consistency_mismatch _ | Scan_io_failure _ as err) ->
          Error err)
  in
  let* reusable = reusable in
  match reusable with
  | Some store -> Ok store
  | None ->
    let* store = open_store ~ledger_dir in
    Hashtbl.replace stores ledger_dir store;
    Ok store
;;

(* Caller MUST hold [.continuity.lock]. Transient failures never unlink files.
   Consistency mismatches reset valid SQLite files in place without unlinking;
   permanent corruption and unrecoverable scan I/O failures unlink DB/WAL/SHM
   ONLY while POSIX [F_TLOCK] exclusively locks every existing file across
   unlink. *)
let discard_store_under_lock ~ledger_dir ~failure =
  let path = database_path ~ledger_dir in
  match failure with
  | Transient_failure detail -> Error detail
  | Consistency_mismatch _ ->
    drop_store ~ledger_dir;
    (match open_database_classified ~path ~initialize:reset_schema_in_place with
     | Ok db ->
       ignore (close_db db : bool);
       Ok ()
     | Error (Transient_failure detail | Consistency_mismatch detail | Scan_io_failure detail) ->
       Error detail
     | Error (Permanent_corruption detail) ->
       (match try_remove_unshared_database_files ~path with
        | Ok () -> Ok ()
        | Error busy -> Error (detail ^ "; " ^ busy)))
  | Permanent_corruption detail | Scan_io_failure detail ->
    drop_store ~ledger_dir;
    (match try_remove_unshared_database_files ~path with
     | Ok () -> Ok ()
     | Error busy -> Error (detail ^ "; " ^ busy))
;;

let forget_for_ledger ~ledger_dir =
  with_store (fun () -> drop_store ~ledger_dir)
;;

let read_cursors store =
  Sql.rows
    store.db
    ~operation:"read cursors"
    "SELECT ledger_path, boundary, device, inode, generation FROM cursors"
    []
    (fun stmt ->
       match
         ( text_cell (Sqlite3.column stmt 0)
         , int_cell (Sqlite3.column stmt 1)
         , int_cell (Sqlite3.column stmt 2)
         , int_cell (Sqlite3.column stmt 3)
         , text_cell (Sqlite3.column stmt 4) )
       with
       | Some path, Some boundary, Some device, Some inode, Some generation ->
         Ok
           ( path
           , { boundary = Int64.to_int boundary
             ; device = Int64.to_int device
             ; inode = Int64.to_int inode
             ; generation
             } )
       | _ -> Error "read cursors: unexpected column types")
;;

let keeper_of_row json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "keeper" fields with
     | Some (`String value) -> Some value
     | Some _ | None -> None)
  | _ -> None
;;

let tool_of_row = function
  | `Assoc fields ->
    (match List.assoc_opt "tool" fields with
     | Some (`String value) -> Some value
     | Some _ | None -> None)
  | _ -> None
;;

let turn_identity json =
  match tool_of_row json, json with
  | Some _, `Assoc fields ->
    let trace =
      match List.assoc_opt "trace_id" fields with
      | Some (`String id) when String.trim id <> "" -> Some id
      | _ -> None
    in
    let turn =
      match List.assoc_opt "keeper_turn_id" fields with
      | Some (`Int n) -> Some n
      | Some (`String raw) -> int_of_string_opt (String.trim raw)
      | _ -> None
    in
    Option.map (fun turn -> trace, turn) turn
  | _ -> None
;;

let execution_id_of_row = function
  | `Assoc fields ->
    (match List.assoc_opt "execution_id" fields with
     | Some (`String value) -> Some value
     | Some _ | None -> None)
  | _ -> None
;;

let answer_source_ids_of_row = function
  | `Assoc fields ->
      (match List.filter (fun (key, _) -> key = "answer_source_ids") fields with
       | [] -> Some []
       | [_, `List values] ->
           let rec strings acc = function
             | [] -> Some (List.sort_uniq String.compare acc)
             | `String value :: rest when value <> "" -> strings (value :: acc) rest
             | _ -> None in
           strings [] values
       | _ -> None)
  | _ -> None
;;

let ts_of_row json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "ts" fields with
     | Some (`Float value) -> Some value
     | Some (`Int value) -> Some (Float.of_int value)
     | Some _ | None -> None)
  | _ -> None
;;

type indexed_row =
  { keeper : string
  ; ts : float
  ; execution_id : string option
  ; codebase : string option
  ; file_path : string option
  ; observation_invalid : bool
  ; answer_sources : string list option
  ; turn : (string option * int) option
  ; file_change_facts : Keeper_tool_call_file_change.index_facts
  }

type indexable_entry =
  | Index_skip
  | Indexed_row of indexed_row
  | Keeperless_activity of
      { ts : float
      ; file_change_facts : Keeper_tool_call_file_change.index_facts
      }

(* Rows carrying both [keeper] and [ts] enter the general [rows] table. Rows
   with a valid finite [ts] but no [keeper] (and no [tool_observation]) cannot
   answer per-keeper queries, yet fleet activity counts them in
   [calls_in_window] and classifies malformed/over-budget writes into
   incomplete/unattributed tallies, so they enter [keeperless_activity_rows].
   Rows without [ts] are skipped by both general and fleet readers. *)
let indexable line =
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error _ -> Ok Index_skip
  | json ->
    let observation = Tool_observation.of_row json in
    let observed = match observation with Ok None -> false | Ok (Some _) | Error _ -> true in
    let valid_identity = match json with
      | `Assoc fields ->
        List.for_all (fun name ->
          List.length (List.filter (fun (key, _) -> String.equal key name) fields) = 1)
          ["keeper"; "ts"; "execution_id"]
        && (match keeper_of_row json, ts_of_row json, execution_id_of_row json with
            | Some keeper, Some ts, Some execution ->
              String.trim keeper <> "" && Float.is_finite ts
              && String.trim execution <> "" && String.trim execution = execution
            | _ -> false)
      | _ -> false in
    if observed && not valid_identity then Error "canonical tool observation has invalid row identity"
    else
    (match keeper_of_row json, ts_of_row json with
     | Some keeper, Some ts ->
       let codebase, file_path, observation_invalid =
         match observation with
         | Ok None -> None, None, false
         | Error _ -> None, None, true
         | Ok (Some observation) ->
           (match Tool_observation.addressed observation with
            | None -> None, None, false
            | Some addressed ->
              let invalid = match execution_id_of_row json with
                | Some id -> String.trim id = ""
                | None -> true in
              Some (Agent_observation.Code_address.codebase addressed.address),
              Some (Agent_observation.Code_address.path addressed.address), invalid)
       in
       let file_change_facts = Keeper_tool_call_file_change.index_facts_of_row json in
       Ok
         (Indexed_row
            { keeper
            ; ts
            ; execution_id = execution_id_of_row json
            ; codebase
            ; file_path
            ; observation_invalid
            ; answer_sources = answer_source_ids_of_row json
            ; turn = turn_identity json
            ; file_change_facts
            })
     | None, Some ts when Float.is_finite ts ->
       Ok
         (Keeperless_activity
            { ts
            ; file_change_facts = Keeper_tool_call_file_change.index_facts_of_row json
            })
     | None, Some _ | (Some _ | None), None -> Ok Index_skip)
;;

let insert_sql =
  "INSERT OR REPLACE INTO rows (ledger_path, ledger_offset, ledger_length, ts, \
   keeper_name, execution_id, codebase, file_path, observation_invalid, trace_id, keeper_turn_id, \
   is_file_change, repo_id, repo_file_path, unreadable_reason, ur_has_location) \
   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
;;

let insert_keeperless_activity_sql =
  "INSERT OR REPLACE INTO keeperless_activity_rows \
   (ledger_path, ledger_offset, ts, repo_id, repo_file_path, unreadable_reason, ur_has_location) \
   VALUES (?, ?, ?, ?, ?, ?, ?)"
;;

let file_change_columns_of_facts (facts : Keeper_tool_call_file_change.index_facts) =
  match facts with
  | Keeper_tool_call_file_change.Indexed_not_file_change ->
    0, None, None, None, 0
  | Keeper_tool_call_file_change.Indexed_file_change { repo_location } ->
    let repo_id = Option.map (fun (r : Keeper_tool_call_file_change.indexed_repo_location) -> r.repo_id) repo_location in
    let repo_file_path = Option.map (fun (r : Keeper_tool_call_file_change.indexed_repo_location) -> r.relative_path) repo_location in
    1, repo_id, repo_file_path, None, 1
  | Keeper_tool_call_file_change.Indexed_unreadable { reason; has_location; repo_location } ->
    let reason_text =
      match reason with
      | Keeper_tool_call_file_change.Indexed_over_budget -> "over_budget"
      | Keeper_tool_call_file_change.Indexed_malformed -> "malformed"
    in
    let repo_id = Option.map (fun (r : Keeper_tool_call_file_change.indexed_repo_location) -> r.repo_id) repo_location in
    let repo_file_path = Option.map (fun (r : Keeper_tool_call_file_change.indexed_repo_location) -> r.relative_path) repo_location in
    0, repo_id, repo_file_path, Some reason_text, (if has_location then 1 else 0)
;;

let insert_answer_source_sql =
  "INSERT INTO answer_sources (source_id, ledger_path, ledger_offset) VALUES (?, ?, ?)"
;;

let cursor_sql =
  "INSERT OR REPLACE INTO cursors \
   (ledger_path, boundary, device, inode, generation) \
   VALUES (?, ?, ?, ?, ?)"

let int value = Sqlite3.Data.INT (Int64.of_int value)

let delete_path store ~table ~path =
  Sql.run store.db ~operation:"invalidate ledger path"
    ("DELETE FROM " ^ table ^ " WHERE ledger_path = ?")
    [ Sqlite3.Data.TEXT path ]
;;

(* A day file moved during its scan or before a selected row was read.
   Roll back the active transaction, then refresh the listing. The other
   committed day files and the index database remain valid. *)
exception Ledger_moved

(* What a day file's path names when a pass looks at it. *)
type path_now =
  | Regular of Unix.stats
  | Nothing  (* retention removed the file, or the writer renamed it away *)

let inspect_file path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok Nothing
  | stat ->
    if stat.Unix.st_kind = Unix.S_REG then Ok (Regular stat)
    else Error ("ledger path is not a regular file: " ^ path)
;;

let same_file (left : Unix.stats) (right : Unix.stats) =
  left.st_dev = right.st_dev && left.st_ino = right.st_ino
;;

(* What reading a day file at its path found. *)
type 'a ledger_read =
  | Read of 'a
  | Left_its_path  (* the path names another file now, or nothing *)
  | Two_identities
      (* the path still names the file while its open finds another: the
         file system gives one file two identities, and reading again finds
         the same *)

let close_descriptor_noerr descriptor =
  try Unix.close descriptor with Unix.Unix_error _ -> ()
;;

(* Every read of a day file during a pass opens it here, and reads it only
   while the path still names the file [before] describes. After a rotation
   the path names the fresh file. Reading that at the rotated-out file's
   offsets would put two files into one pass. [O_NONBLOCK] keeps a FIFO put
   at the path from holding the open, and the descriptor becomes a channel
   only once it is [before]'s file, which is regular. *)
let with_ledger_file ~(before : Unix.stats) path f =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Left_its_path
  | descriptor ->
    let channel =
      match
        let opened = Unix.fstat descriptor in
        if opened.st_kind = Unix.S_REG && same_file before opened
        then Some (Unix.in_channel_of_descr descriptor)
        else None
      with
      | channel -> channel
      | exception exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        close_descriptor_noerr descriptor;
        Printexc.raise_with_backtrace exn backtrace
    in
    (match channel with
     | Some channel ->
       Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () -> Read (f channel))
     | None ->
       close_descriptor_noerr descriptor;
       (match Unix.lstat path with
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Left_its_path
        | current when same_file before current -> Two_identities
        | (_ : Unix.stats) -> Left_its_path))
;;

(* Rebuilding SQLite cannot repair the authoritative ledger. Unwind any
   partial advance and retain the last committed index for a later retry. *)
exception Ledger_unavailable of string

(* A rebuild would meet the same file system: the read fails and the index
   stays. *)
let two_identities path =
  Ledger_unavailable ("ledger path and its opened file differ in identity: " ^ path)
;;

let continuity_dir ledger_dir =
  Filename.concat ledger_dir Common.tool_call_continuity_dirname
;;

let ledger_dir_of_day_path path = Filename.dirname (Filename.dirname path)

let continuity_filename path =
  Agent_core_sha256.hex path ^ ".json"
;;

let continuity_path path =
  Filename.concat (continuity_dir (ledger_dir_of_day_path path)) (continuity_filename path)
;;

let continuity_filename_cached store path =
  match Hashtbl.find_opt store.continuity_names path with
  | Some name -> name
  | None ->
    let name = continuity_filename path in
    Hashtbl.replace store.continuity_names path name;
    name
;;

let continuity_path_cached store path =
  Filename.concat
    (continuity_dir (ledger_dir_of_day_path path))
    (continuity_filename_cached store path)
;;

let lstat_opt path =
  try Some (Unix.lstat path) with
  | Unix.Unix_error _ -> None
;;

let same_observed_file (left : Unix.stats) (right : Unix.stats) =
  left.st_dev = right.st_dev && left.st_ino = right.st_ino
  && left.st_kind = right.st_kind && left.st_size = right.st_size
  && left.st_mtime = right.st_mtime && left.st_ctime = right.st_ctime
let empty_digest = Agent_core_sha256.digest_string ""
let file_start = { at = 0; link = empty_digest }

(* The witness is a chain over complete lines: a line's link is SHA-256 of the
   previous link's hex, the line, and its newline. The hash takes the three
   pieces in turn, so no line is copied to form the input. *)
let extend_digest digest line =
  Agent_core_sha256.(get (feed_string (feed_string (feed_string empty (to_hex digest)) line) "\n"))

let load_continuity_with_stamp ~record_path path =
  try
    let stamp = Unix.lstat record_path in
    if stamp.Unix.st_kind <> Unix.S_REG then
      Error "tool-call ledger continuity is not a regular file"
    else
    let bytes = Fs_compat.load_file record_path in
    match Yojson.Safe.from_string bytes with
    | `Assoc fields ->
      (match List.assoc_opt "ledger_path" fields,
             List.assoc_opt "generation" fields, List.assoc_opt "boundary" fields,
             List.assoc_opt "prefix_digest" fields, List.assoc_opt "device" fields,
             List.assoc_opt "inode" fields with
       | Some (`String ledger_path), Some (`String generation), Some (`Int boundary), Some (`String prefix_digest),
         Some (`Int device), Some (`Int inode)
         when String.equal ledger_path path && boundary >= 0 && Option.is_some (Uuidm.of_string generation) ->
         (match Agent_core_sha256.of_hex prefix_digest with
          | Ok prefix_digest ->
            Ok (Some ({ generation; boundary; prefix_digest; device; inode }, stamp))
          | Error _ -> Error "invalid continuity digest")
       | _ -> Error "invalid tool-call ledger continuity record")
    | _ -> Error "tool-call ledger continuity is not an object"
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)
  | Sys_error detail -> Error detail
  | Yojson.Json_error detail -> Error ("invalid tool-call ledger continuity: " ^ detail)

let save_continuity path (held : continuity) =
  let json = `Assoc
    [ "ledger_path", `String path
    ; "generation", `String held.generation; "boundary", `Int held.boundary
    ; "prefix_digest", `String (Agent_core_sha256.to_hex held.prefix_digest)
    ; "device", `Int held.device; "inode", `Int held.inode ] in
  let record_path = continuity_path path in
  Fs_compat.mkdir_p (continuity_dir (ledger_dir_of_day_path path));
  Fs_compat.save_file_atomic_strict record_path (Yojson.Safe.to_string json)

(* The unchanged-observation fast path lived only in this
   process's [store.observations], so a new process proved every day file's
   prefix again from its first byte: on 2026-10-29 the live ledger held 4.7 GB
   in 25 files, the witness reads about 175 MB/s, and the first reads after a
   boot waited up to 26.2 s on that proof behind the index's lock.

   The observation a read cached is now also written beside the continuity
   record it vouches for: the file's identity, size, mtime and ctime, and the
   generation, boundary and digest that held at that observation. A later
   process that finds the file reading exactly so, against exactly that
   continuity, has the evidence the in-process cache rests on and skips the
   proof. The record is derived like the SQLite index: written without fsync,
   trusted only when every field matches, and a missing, torn or stale one
   leaves the prefix to be read again. mtime and ctime are kept as hex floats
   so they compare exactly. *)
let observation_path path = Filename.remove_extension (continuity_path path) ^ ".observed"

let observation_json path (held : continuity) (stats : Unix.stats) =
  `Assoc
    [ "ledger_path", `String path
    ; "generation", `String held.generation; "boundary", `Int held.boundary
    ; "prefix_digest", `String (Agent_core_sha256.to_hex held.prefix_digest)
    ; "device", `Int stats.st_dev; "inode", `Int stats.st_ino; "size", `Int stats.st_size
    ; "mtime", `String (Printf.sprintf "%h" stats.st_mtime)
    ; "ctime", `String (Printf.sprintf "%h" stats.st_ctime) ]

let recorded_observation_matches path held (stats : Unix.stats) =
  match Fs_compat.load_file_opt (observation_path path) with
  | None -> false
  | Some bytes ->
    (match Yojson.Safe.from_string bytes with
     | json -> Yojson.Safe.equal json (observation_json path held stats)
     | exception Yojson.Json_error _ -> false)
  | exception Sys_error _ -> false

(* A record that fails to write is the record a power loss would have torn:
   the next process finds none, or a stale one, and reads the prefix again. No
   answer depends on it, so the read goes on; the result says whether it is on
   record, and the next read tries again when it is not. *)
let record_observation path held stats =
  match
    Fs_compat.save_file_atomic_rename_only (observation_path path)
      (Yojson.Safe.to_string (observation_json path held stats))
  with
  | Ok () -> true
  | Error _ -> false

(* Every later continuity of this path gets a new generation, so a record
   left behind by a failed unlink can never match again; failing the read
   for it would trade a stray file for every read. *)
let forget_recorded_observation path =
  try Unix.unlink (observation_path path) with Unix.Unix_error _ -> ()

(* How much of the ledger one read takes while a prefix is verified. *)
let prefix_read_bytes = 65536

(* Prefix verification runs in the index's blocking worker. Changed files
   require content evidence even for ordinary appends; filesystem timestamps
   alone cannot distinguish an append from a rewritten prefix plus growth.
   {!reread_start} says how much of it a file needs.

   The ledger is read through one buffer, and each line's bytes go to its link
   as they arrive, so the chain [extend_digest] defines comes out without a
   line being copied. Measured 2026-10-16 on a 77.6 MB day of the live ledger,
   one pass put 233.5 MB on the major heap when each line was read and joined
   to its link, and 0.1 MB this way, for the same digest. A final line with no
   newline links as if it had one and ends at the end of the file, as reading
   it with [input_line] did. *)
let digest_prefix channel ~from ~until digest =
  seek_in channel from;
  let buffer = Bytes.create prefix_read_bytes in
  (* [buffer] holds [filled] bytes of the file from [buffer_start]; [next]
     is the first of them no link has taken yet. *)
  let rec at_line_start ~digest ~offset ~buffer_start ~filled ~next =
    if offset = until then Some digest
    else if offset > until then None
    else
      in_line ~link:Agent_core_sha256.(feed_string empty (to_hex digest))
        ~fed:false ~buffer_start ~filled ~next
  and in_line ~link ~fed ~buffer_start ~filled ~next =
    if next < filled then
      match newline_from ~filled next with
      | Some ending ->
        let link = Agent_core_sha256.feed_bytes link ~off:next ~len:(ending + 1 - next) buffer in
        at_line_start ~digest:(Agent_core_sha256.get link)
          ~offset:(buffer_start + ending + 1) ~buffer_start ~filled ~next:(ending + 1)
      | None ->
        let link = Agent_core_sha256.feed_bytes link ~off:next ~len:(filled - next) buffer in
        in_line ~link ~fed:true ~buffer_start ~filled ~next:filled
    else
      match input channel buffer 0 prefix_read_bytes with
      | 0 when fed ->
        let ended = Agent_core_sha256.(get (feed_string link "\n")) in
        if buffer_start + filled = until then Some ended else None
      | 0 -> None
      | read -> in_line ~link ~fed ~buffer_start:(buffer_start + filled) ~filled:read ~next:0
  and newline_from ~filled index =
    if index >= filled then None
    else if Bytes.get buffer index = '\n' then Some index
    else newline_from ~filled (index + 1)
  in
  at_line_start ~digest ~offset:from ~buffer_start:from ~filled:0 ~next:0

(* Hash and index the same complete bytes. Blank lines participate in the
   witness even though they are not JSON rows; an incomplete final line does
   not advance either the digest or the indexed boundary. *)
let fold_indexed_lines channel ~from ~init ~f =
  seek_in channel from;
  let rec loop acc =
    let offset = pos_in channel in
    match input_line channel with
    | line ->
      let next = pos_in channel in
      if next - offset = String.length line + 1 then
        loop (f acc ~offset ~next line)
      else acc, offset
    | exception End_of_file -> acc, offset in
  loop init

(* Whether the lines from [start] on still lead to [digest] at [until]. *)
let still_reads ~before path ~start ~until digest =
  match
    with_ledger_file ~before path (fun channel ->
      digest_prefix channel ~from:start.at ~until start.link)
  with
  | Read found -> Read (Option.equal Agent_core_sha256.equal found (Some digest))
  | Left_its_path -> Left_its_path
  | Two_identities -> Two_identities

(* Where to read a file from to see that it still holds what was proved at
   [earlier]. The ledger is append-only, so a file that grew is read from the
   last row proved: one that was cut and grew again does not hold that row
   there. A file that changed without growing was not appended to, and is read
   from its first byte.

   On 2026-12-22 every read after an append read the whole file again, up to
   the 16 MiB it rotates at: in 120 s of the live server 76 reads took 57.9 s,
   the slowest tenth 2.7 s or more each, and every other read waited. *)
let reread_start ~(earlier : Unix.stats) ~(now : Unix.stats) last_row =
  if now.st_size > earlier.st_size then last_row else file_start

(* Where the evidence that [held]'s prefix is still the file's came from. *)
type prefix_proof =
  | Observed_here of { on_record : bool }
      (* this process saw the file read so after proving it *)
  | Recorded  (* the observation a process recorded beside [held] *)
  | Read_again  (* the prefix, or its last row and on, hashed now *)

(* Where a test acts on a file while a read of it is under way. *)
type scan_edge =
  | Scan_starts
  | Scan_ended

let cursor_matches_continuity ~(before : Unix.stats) ~(cursor : cursor option) (held : continuity) =
  match cursor with
  | Some cursor ->
    String.equal cursor.generation held.generation
    && cursor.device = before.st_dev
    && cursor.inode = before.st_ino
    && cursor.boundary = held.boundary
  | None -> false
;;

let advance_file
      store
      ~(on_scan : (scan_edge -> path:string -> unit) option)
      ~path
      ~(cursor : cursor option)
  =
  let still = function
    | Read value -> value
    | Left_its_path -> raise Ledger_moved
    | Two_identities ->
      Hashtbl.remove store.observations path;
      raise (two_identities path)
  in
  let regular_now () =
    match inspect_file path with
    | Ok (Regular stat) -> Ok stat
    | Ok Nothing -> raise Ledger_moved
    | Error detail -> raise (Ledger_unavailable detail)
  in
  let* before = regular_now () in
  let record_path = continuity_path_cached store path in
  let last_observed = Hashtbl.find_opt store.observations path in
  (* Warm fast path: when no test hook needs a scan callback, the day file,
     its SQLite cursor, and its continuity record file all carry the exact
     identity and stats already verified in this process. Skip continuity JSON
     parsing, day-file opens, and the SQLite write transaction. *)
  let warm_fast_path =
    match on_scan, last_observed with
    | None, Some observed
      when same_observed_file observed.stamp before
           && cursor_matches_continuity ~before ~cursor observed.continuity
           && Option.fold ~none:false ~some:(same_observed_file observed.continuity_stamp)
                (lstat_opt record_path) ->
      Some observed
    | (Some _ | None), (Some _ | None) -> None
  in
  match warm_fast_path with
  | Some observed ->
    if not observed.on_record && record_observation path observed.continuity before then
      Hashtbl.replace store.observations path { observed with on_record = true };
    Ok before
  | None ->
  let result =
    let saved_with_stamp = match load_continuity_with_stamp ~record_path path with
      | Ok saved -> saved
      | Error detail ->
        Hashtbl.remove store.observations path;
        raise (Ledger_unavailable detail) in
    let saved = Option.map fst saved_with_stamp in
    let saved_stamp = Option.map snd saved_with_stamp in
    let cursor_continues held = cursor_matches_continuity ~before ~cursor held in
    (* A recorded observation is consulted only where the scan would start at
       [held]'s boundary. Without that cursor the scan reads the prefix from
       its first byte anyway, and a record the content contradicts would turn
       the discard-and-retry recovery in [with_index] into a failure on every
       read: the retry would trust the record again instead of starting a new
       generation. *)
    let proof_of (held : continuity) =
      let reads_from start =
        still (still_reads ~before path ~start ~until:held.boundary held.prefix_digest) in
      if not (held.device = before.st_dev && held.inode = before.st_ino
              && held.boundary <= before.st_size) then None
      else match last_observed with
        | Some observed when observed.continuity = held ->
          if same_observed_file observed.stamp before then
            Some (Observed_here { on_record = observed.on_record }, observed.last_row)
          else if reads_from (reread_start ~earlier:observed.stamp ~now:before observed.last_row)
          then Some (Read_again, observed.last_row)
          else None
        | Some _ | None ->
          if cursor_continues held && recorded_observation_matches path held before
          then Some (Recorded, file_start)
          else if reads_from file_start then Some (Read_again, file_start)
          else None in
    let fresh () =
      { generation = new_generation (); boundary = 0; prefix_digest = empty_digest
      ; device = before.st_dev; inode = before.st_ino } in
    let* held, proof, proved_last_row = match saved with
      | None when Option.is_some cursor ->
        Hashtbl.remove store.observations path;
        raise (Ledger_unavailable ("authoritative ledger continuity is missing: " ^ path))
      | Some held ->
        (match proof_of held with
         | Some (proof, last_row) -> Ok (held, Some proof, last_row)
         | None -> Ok (fresh (), None, file_start))
      | None -> Ok (fresh (), None, file_start) in
    (* Cold/revalidated fast path: an unchanged closed file whose prefix is
       already proved, whose byte size equals [held.boundary], and whose
       SQLite cursor already matches [held] has zero bytes to scan. Confirm
       [before] did not move and cache it without a SQLite write transaction. *)
    let unchanged_at_boundary =
      match on_scan, proof, saved_stamp with
      | None, Some proof_kind, Some continuity_stamp
        when cursor_continues held && before.st_size = held.boundary ->
        (match regular_now () with
         | Ok after when same_observed_file before after ->
           let on_record =
             match proof_kind with
             | Observed_here { on_record } -> on_record
             | Recorded -> true
             | Read_again -> false
           in
           Some
             { stamp = before; continuity = held; last_row = proved_last_row; continuity_stamp
             ; on_record }
         | Ok _ | Error _ -> None)
      | (Some _ | None), (Some _ | None), (Some _ | None) -> None
    in
    match unchanged_at_boundary with
    | Some _ as unchanged -> Ok unchanged
    | None ->
    let from, invalidate = match cursor with
      | Some cursor when cursor_continues held -> cursor.boundary, false
      | Some _ -> 0, true
      | None -> 0, false in
    transaction_write_guarded store.db (fun () ->
      let* () = if invalidate then delete_path store ~table:"rows" ~path else Ok () in
      let* () =
        if invalidate then delete_path store ~table:"keeperless_activity_rows" ~path else Ok ()
      in
      let scan_digest = ref (if from = held.boundary then held.prefix_digest else empty_digest) in
      let captured_prefix = ref (if from = held.boundary then Some held.prefix_digest else None) in
      let last_row = ref proved_last_row in
      let* boundary =
        Sql.with_statement store.db ~operation:"insert row" insert_sql (fun insert ->
        Sql.with_statement store.db ~operation:"insert keeperless activity row" insert_keeperless_activity_sql (fun insert_keeperless ->
        Sql.with_statement store.db ~operation:"insert answer source" insert_answer_source_sql (fun insert_source ->
          Option.iter (fun act -> act Scan_starts ~path) on_scan;
          let pending, boundary =
            still (with_ledger_file ~before path (fun channel ->
            fold_indexed_lines
              channel ~from ~init:(Ok ())
              ~f:(fun acc ~offset ~next line ->
                let* () = acc in
                let here = { at = offset; link = !scan_digest } in
                scan_digest := extend_digest !scan_digest line;
                if next = held.boundary then captured_prefix := Some !scan_digest;
                let row =
                  match indexable line with
                  | Ok row -> row
                  | Error detail ->
                    raise (Ledger_unavailable (Printf.sprintf "%s at %s:%d" detail path offset))
                in
                match row with
                | Index_skip -> Ok ()
                | Keeperless_activity { ts; file_change_facts } ->
                  last_row := here;
                  let _is_file_change, repo_id, repo_file_path, unreadable_reason, ur_has_location =
                    file_change_columns_of_facts file_change_facts
                  in
                  Sql.run_prepared store.db ~operation:"insert keeperless activity row" insert_keeperless
                    [ Sqlite3.Data.TEXT path
                    ; int offset
                    ; Sqlite3.Data.FLOAT ts
                    ; Sqlite3.Data.opt_text repo_id
                    ; Sqlite3.Data.opt_text repo_file_path
                    ; Sqlite3.Data.opt_text unreadable_reason
                    ; int ur_has_location
                    ]
                | Indexed_row
                    { keeper
                    ; ts
                    ; execution_id
                    ; codebase
                    ; file_path
                    ; observation_invalid
                    ; answer_sources
                    ; turn
                    ; file_change_facts
                    } ->
                  last_row := here;
                  let is_file_change, repo_id, repo_file_path, unreadable_reason, ur_has_location =
                    file_change_columns_of_facts file_change_facts
                  in
                  let* () =
                    Sql.run_prepared store.db ~operation:"insert row" insert
                      [ Sqlite3.Data.TEXT path
                      ; int offset
                      ; int (String.length line)
                      ; Sqlite3.Data.FLOAT ts
                      ; Sqlite3.Data.TEXT keeper
                      ; Sqlite3.Data.opt_text execution_id
                      ; Sqlite3.Data.opt_text codebase
                      ; Sqlite3.Data.opt_text file_path
                      ; int (if observation_invalid then 1 else 0)
                      ; Sqlite3.Data.opt_text (Option.bind turn fst)
                      ; (match turn with None -> Sqlite3.Data.NULL | Some (_, n) -> int n)
                      ; int is_file_change
                      ; Sqlite3.Data.opt_text repo_id
                      ; Sqlite3.Data.opt_text repo_file_path
                      ; Sqlite3.Data.opt_text unreadable_reason
                      ; int ur_has_location
                      ]
                  in
                  match answer_sources with
                  | None -> Ok ()
                  | Some sources -> List.fold_left (fun acc source ->
                      let* () = acc in
                      Sql.run_prepared store.db ~operation:"insert answer source" insert_source
                        [ Sqlite3.Data.TEXT source; Sqlite3.Data.TEXT path; int offset ])
                      (Ok ()) sources)))
          in
          Option.iter (fun act -> act Scan_ended ~path) on_scan;
          let* () = pending in
          Ok boundary)))
      in
      let prefix_digest = !scan_digest in
      let* () =
        if Option.equal Agent_core_sha256.equal !captured_prefix (Some held.prefix_digest) then Ok ()
        else Error ("ledger prefix changed while rebuilding: " ^ path) in
      let* after = regular_now () in
      (* Appenders are not blocked by this scan; size growth alone is never
         continuity proof. The prefix was proved before the scan, by content
         or by an unchanged observation, and the scan read the rest. A file
         that reads the same before that proof and after the scan took no
         write in between, which is the evidence the unchanged-file cache
         rests on. Every write sets mtime and ctime and no call sets ctime
         back, so a write this misses keeps the size and lands in the same
         clock tick as the change [before] already shows; the interface
         states that limit. The same file reading otherwise is read again
         from the row the proof before the scan stood on, or from its first
         byte ([reread_start]). A different file at the path is a rotation
         that landed during the scan. *)
      let changed = Error ("ledger changed during indexing: " ^ path) in
      let* () =
        if not (same_file before after) then raise Ledger_moved
        else if boundary > after.st_size then changed
        else if same_observed_file before after then Ok ()
        else
          let start = reread_start ~earlier:before ~now:after proved_last_row in
          if still (still_reads ~before path ~start ~until:boundary prefix_digest) then Ok ()
          else changed in
      let next = { held with boundary; prefix_digest } in
      (* The record already says this when the prefix was proved by an
         observation that is on record and the read moved nothing: same
         continuity, and the file still reads as [before]. *)
      let on_record =
        (match proof with
         | Some (Observed_here { on_record }) -> on_record
         | Some Recorded -> true
         | Some Read_again | None -> false)
        && next = held && same_observed_file before after in
      (* Commit authoritative continuity before the disposable SQLite cursor.
         A failed SQLite commit is repaired from this same durable generation. *)
      let continuity_stamp =
        if Some next <> saved then (
          match save_continuity path next with
          | Ok () -> lstat_opt record_path
          | Error detail ->
            Hashtbl.remove store.observations path;
            raise (Ledger_unavailable detail))
        else saved_stamp
      in
      let+ () =
        Sql.run store.db ~operation:"write cursor" cursor_sql
          [ Sqlite3.Data.TEXT path
          ; int boundary
          ; int after.st_dev
          ; int after.st_ino
          ; Sqlite3.Data.TEXT held.generation
          ]
      in
      Option.map
        (fun continuity_stamp ->
           { stamp = before; continuity = next; last_row = !last_row; continuity_stamp; on_record })
        continuity_stamp) in
  (match result with
   | Ok (Some observed) ->
     (* An append can have landed since [stamp]. The observation is kept: the
        next read starts from its [last_row]. It is recorded for a later
        process only while the file still reads as [stamp]. *)
     let on_record =
       observed.on_record
       || (Option.fold ~none:false ~some:(same_observed_file observed.stamp) (lstat_opt path)
           && record_observation path observed.continuity observed.stamp) in
     Hashtbl.replace store.observations path { observed with on_record }
   | Ok None | Error _ -> Hashtbl.remove store.observations path);
  Result.map (fun (_ : observed option) -> before) result
;;

let retire_missing_continuities ~ledger_dir ~expected_names =
  let directory = continuity_dir ledger_dir in
  let entries =
    match Unix.lstat directory with
    | stat when stat.st_kind = Unix.S_DIR -> Sys.readdir directory |> Array.to_list
    | _ -> raise (Ledger_unavailable "continuity directory is not a directory")
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> [] in
  let managed_name name =
    match Filename.extension name with
    | ".json" -> Result.is_ok (Agent_core_sha256.of_hex (Filename.remove_extension name))
    | _ -> false in
  List.iter (fun name ->
    (* Live ledger files are validated in [advance_file] (including continuity
       file stats and JSON checks), so skip re-reading their continuity records
       here. Any record not belonging to the current live paths is still opened,
       validated, and retired if its ledger file is absent. *)
    if not (String_set.mem name expected_names) then (
    let record_path = Filename.concat directory name in
    let json =
      try Yojson.Safe.from_string (Fs_compat.load_file record_path) with
      | Yojson.Json_error detail -> raise (Ledger_unavailable detail) in
    let path = match json with
      | `Assoc fields ->
        (match List.assoc_opt "ledger_path" fields with
         | Some (`String path)
           when String.equal (ledger_dir_of_day_path path) ledger_dir
                && String.equal (continuity_path path) record_path -> path
         | _ -> raise (Ledger_unavailable "invalid continuity owner during retirement"))
      | _ -> raise (Ledger_unavailable "invalid continuity record during retirement") in
    match Unix.lstat path with
    | _ -> ()
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      (* The observation first, so a stop between the two never leaves one
         without the record it names. *)
      forget_recorded_observation path;
      Unix.unlink record_path))
    (List.filter managed_name entries)
;;

let advance store ~on_scan ~paths ~cursors =
  let path_set =
    List.fold_left (fun acc path -> String_set.add path acc) String_set.empty paths
  in
  let cursor_map =
    List.fold_left
      (fun acc (path, cursor) -> String_map.add path cursor acc)
      String_map.empty
      cursors
  in
  let stale_paths =
    List.filter_map
      (fun (path, _) -> if String_set.mem path path_set then None else Some path)
      cursors
  in
  let* () =
    match stale_paths with
    | [] -> Ok ()
    | _ ->
      transaction_write_guarded store.db (fun () ->
        List.fold_left
          (fun acc path ->
            let* () = acc in
            Hashtbl.remove store.observations path;
            Hashtbl.remove store.continuity_names path;
            let* () = delete_path store ~table:"rows" ~path in
            let* () = delete_path store ~table:"keeperless_activity_rows" ~path in
            delete_path store ~table:"cursors" ~path)
          (Ok ()) stale_paths)
  in
  (* The first file that moved ends the pass: the listing it came from is out
     of date. Files advanced before it keep what they committed. *)
  let rec advance_paths files = function
    | [] -> Ok files
    | path :: rest ->
      let cursor = String_map.find_opt path cursor_map in
      let* file =
        match advance_file store ~on_scan ~path ~cursor with
        | result -> result
        | exception ((Ledger_moved | Ledger_unavailable _) as exn) ->
          Hashtbl.remove store.observations path;
          raise exn
      in
      advance_paths (String_map.add path file files) rest
  in
  advance_paths String_map.empty paths
;;

let select_sql ~filtered =
  Printf.sprintf
    "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id FROM rows%s ORDER BY ts DESC, \
     ledger_path DESC, ledger_offset DESC LIMIT ?"
    (if filtered then " WHERE keeper_name = ?" else "")
;;

(* The same columns and order as [select_sql], over [from, until). *)
let select_between_sql ~filtered =
  Printf.sprintf
    "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id FROM rows \
     WHERE ts >= ? AND ts < ?%s ORDER BY ts DESC, ledger_path DESC, ledger_offset DESC LIMIT ?"
    (if filtered then " AND keeper_name = ?" else "")
;;

(* Reads the six location columns. The queries are newest first so a limit
   keeps the newest rows; the fold reverses them back to oldest first, which
   is the order the ledger readers return. *)
let location_of_stmt ~require_execution ~operation stmt =
    match
      ( text_cell (Sqlite3.column stmt 0)
      , int_cell (Sqlite3.column stmt 1)
      , int_cell (Sqlite3.column stmt 2)
      , text_cell (Sqlite3.column stmt 3)
      , float_cell (Sqlite3.column stmt 4)
      , nullable_text_cell (Sqlite3.column stmt 5) )
    with
    | Some path, Some offset, Some length, Some keeper, Some ts, Some execution_id
      when not require_execution || Option.is_some execution_id ->
      Ok (path, Int64.to_int offset, Int64.to_int length, keeper, ts, execution_id)
    | _ -> Error (operation ^ ": unexpected column types")
;;

let read_locations ?(require_execution = false) store ~operation sql values =
  Sql.fold store.db ~operation sql values ~init:[] (fun found stmt ->
    let+ location = location_of_stmt ~require_execution ~operation stmt in
    location :: found)
;;

let keeper_value keeper_name =
  Option.to_list (Option.map (fun name -> Sqlite3.Data.TEXT name) keeper_name)
;;

let select_locations store ~keeper_name ~n =
  let filtered = Option.is_some keeper_name in
  read_locations store ~operation:"select rows" (select_sql ~filtered)
    (keeper_value keeper_name @ [ int n ])
;;

(* The oldest row the index still holds, across every Keeper: retention
   deletes whole day files for the ledger, not one Keeper's rows. *)
let select_oldest_ts store =
  let operation = "select oldest row" in
  let+ oldest =
    Sql.first store.db ~operation "SELECT MIN(ts) FROM rows" [] (fun stmt ->
      match Sqlite3.column stmt 0 with
      | Sqlite3.Data.FLOAT value -> Ok (Some value)
      | Sqlite3.Data.NULL -> Ok None
      | Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ ->
        Error (operation ^ ": unexpected column type"))
  in
  Option.join oldest
;;

let select_locations_between store ~keeper_name ~from ~until ~n =
  let filtered = Option.is_some keeper_name in
  read_locations store ~operation:"select rows between" (select_between_sql ~filtered)
    ((Sqlite3.Data.FLOAT from :: Sqlite3.Data.FLOAT until :: keeper_value keeper_name)
     @ [ int n ])
;;

(* ORDER BY ts made SQLite prefer rows_keeper_ts and visit every record for
   the Keeper once per execution ID. The exact predicate uses both columns of
   rows_keeper_execution; sort only the selected matches below. This preserves
   duplicate evidence and its previous chronological order without rebuilding
   the index or growing a cache. *)
let select_execution_sql =
  "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
   FROM rows WHERE keeper_name = ? AND execution_id = ?"

let compare_execution_location
    (path_a, offset_a, _, _, ts_a, _) (path_b, offset_b, _, _, ts_b, _) =
  match Float.compare ts_a ts_b with
  | 0 -> (match String.compare path_a path_b with
      | 0 -> Int.compare offset_a offset_b
      | order -> order)
  | order -> order
;;

let select_identity_locations ~sql store ~keeper_name ~identities =
  let+ batches =
    List.fold_left
      (fun acc identity ->
        let* batches = acc in
        let+ locations =
          read_locations store ~operation:"select execution rows" sql
            [ Sqlite3.Data.TEXT keeper_name; Sqlite3.Data.TEXT identity ]
        in
        List.sort compare_execution_location locations :: batches)
      (Ok []) (List.sort_uniq String.compare identities)
  in
  List.concat (List.rev batches)
;;

let row_changed path = Error ("indexed ledger row no longer matches its identity: " ^ path)

(* The index names complete rows only, so a file too short for one is no
   longer the file it read. *)
let read_bytes channel ~path ~from ~len =
  seek_in channel from;
  match In_channel.really_input_string channel len with
  | Some bytes -> Ok bytes
  | None -> row_changed path
;;

let read_row channel (path, offset, length, keeper, ts, execution_id) =
  let* line = read_bytes channel ~path ~from:offset ~len:length in
  let* json =
    try Ok (Yojson.Safe.from_string line) with
    | Yojson.Json_error _ -> Error ("indexed ledger row is no longer readable: " ^ path)
  in
  if keeper_of_row json = Some keeper && ts_of_row json = Some ts
     && execution_id_of_row json = execution_id
  then Ok json
  else row_changed path
;;

(* Enough of a row to name its tool. The writer puts the name before the
   call's input and output, which are nearly all of a row: in 41,006 rows of
   17 day files read on 2026-12-23 the name ended by byte 133, and a row was
   6.6 KB on average. *)
let row_start_bytes = 256

(* The tool a row names, read from the start of the row. [None] when the start
   ends before the name does: then only the whole row can tell. *)
let tool_in_row_start start =
  let exception Named of string in
  let field () name lexer lexbuf =
    if String.equal name "tool"
    then raise_notrace (Named (Yojson.Safe.read_string lexer lexbuf))
    else Yojson.Safe.skip_json lexer lexbuf
  in
  match Yojson.Safe.read_fields field () (Yojson.init_lexer ()) (Lexing.from_string start) with
  | () -> None
  | exception Named tool -> Some tool
  | exception Yojson.Json_error _ -> None
;;

(* Failures in the caller's initializer, selector or projection say
   nothing about the ledger and must never trigger an index rebuild. *)
exception Projection_raised of exn * Printexc.raw_backtrace

let[@inline] project f =
  match f () with
  | value -> value
  | exception ((Unix.Unix_error _ | Sys_error _ | Sqlite3.Error _ | Sqlite3.SqliteError _) as exn) ->
    let trace = Printexc.get_raw_backtrace () in
    raise_notrace (Projection_raised (exn, trace))
;;

(* Each row is read, checked and handed to [f] before the next one is read,
   so a caller that keeps only a small projection never holds the parsed
   bodies of the whole selection at once. Rows that follow each other in one
   day file are read through one open of it.

   The rows of a tool [wants] refuses do not reach [f], and are parsed no
   further than the tool's name. On 2026-12-23 a page of the connector feed
   wanted 184 of 4,973 rows. Parsing every one of them whole, each through its
   own open, kept the other readers of the ledger waiting for up to 4.6 s. *)
let map_locations ?(wants = Fun.const true) ~files ~f locations =
  let refused = Option.fold ~none:false ~some:(fun tool -> not (project (fun () -> wants tool))) in
  let rec rows_of_file channel ~path acc = function
    | ((row_path, offset, length, _, _, _) as location) :: rest
      when String.equal row_path path ->
      let* start = read_bytes channel ~path ~from:offset ~len:(Int.min length row_start_bytes) in
      if refused (tool_in_row_start start)
      then rows_of_file channel ~path acc rest
      else
        let* json = read_row channel location in
        if refused (tool_of_row json)
        then rows_of_file channel ~path acc rest
        else (
          match project (fun () -> f json) with
          | Some value -> rows_of_file channel ~path (value :: acc) rest
          | None -> rows_of_file channel ~path acc rest)
    | ([] | _ :: _) as rest -> Ok (acc, rest)
  in
  let rec by_file acc = function
    | [] -> Ok (List.rev acc)
    | (path, _, _, _, _, _) :: _ as locations ->
      (match String_map.find_opt path files with
       | None -> Error ("no indexed day file for row: " ^ path)
       | Some before ->
         (match
            with_ledger_file ~before path (fun channel ->
              let read = rows_of_file channel ~path acc locations in
              (* A day file only grows. One that is shorter now was cut under
                 this read, and a row passed over by its tool may have lost
                 its end. *)
              if in_channel_length channel < before.Unix.st_size then raise Ledger_moved;
              read)
          with
          | Read read ->
            let* acc, rest = read in
            by_file acc rest
          | Left_its_path -> raise Ledger_moved
          | Two_identities -> raise (two_identities path)))
  in
  by_file [] locations
;;

let rows_of_locations ~files locations = map_locations ~files ~f:(fun json -> Some json) locations

let with_index_paths_opt ~on_scan ~store:ledger ~read =
  with_store (fun () ->
    let ledger_dir = Dated_jsonl.base_dir ledger in
    let paths_now () =
      match
        Dated_jsonl.range_day_file_paths_result ledger ~since:"1970-01-01"
          ~until:(Jsonl_writer.day_key ~ts:(Unix.gettimeofday ()))
      with
      | Ok paths -> paths
      | Error (Dated_jsonl.Io_error
                { operation = Dated_jsonl.Inspect | Dated_jsonl.List_directory; path; _ } as error) ->
        (match Unix.lstat path with
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> raise Ledger_moved
         | exception Unix.Unix_error _ -> raise (Ledger_unavailable (Dated_jsonl.read_error_to_string error))
         | (_ : Unix.stats) -> raise (Ledger_unavailable (Dated_jsonl.read_error_to_string error)))
      | Error
          (( Dated_jsonl.Io_error { operation = Dated_jsonl.Open_file | Dated_jsonl.Read_file
                            | Dated_jsonl.Check_selection | Dated_jsonl.Check_terminator; _ }
           | Dated_jsonl.Invalid_offset _ | Dated_jsonl.Invalid_date_range _
           | Dated_jsonl.Not_a_directory _ | Dated_jsonl.Invalid_layout_entry _
           | Dated_jsonl.Non_regular_file _ ) as error) ->
        raise (Ledger_unavailable (Dated_jsonl.read_error_to_string error))
    in
    try
      Fs_compat.mkdir_p ledger_dir;
      (* Both store open/validation and error-recovery reset/unlink run
         strictly under [.continuity.lock] so concurrent processes sharing the
         same ledger coordinate DB lifetime and never unlink live WAL/SHM. *)
      File_lock_eio.with_durable_lock
        ~lock_path:(Filename.concat ledger_dir ".continuity.lock")
        (fun () ->
          let attempt () =
            match get_store ~ledger_dir with
            | Error failure -> Error failure
            | Ok store ->
              try
                let advance_snapshot () =
                  let paths = paths_now () in
                  let* cursors = read_cursors store in
                  let expected_names =
                    List.fold_left
                      (fun acc path -> String_set.add (continuity_filename_cached store path) acc)
                      String_set.empty
                      paths
                  in
                  retire_missing_continuities ~ledger_dir ~expected_names;
                  let* files = advance store ~on_scan ~paths ~cursors in
                  let reading = read ~paths ~files store in
                  (* A previous read can finish after a rename and before the
                     writer recreates the current file. Every known inode may
                     still match, so only another listing can reveal that name. *)
                  let after = paths_now () in
                  if List.equal String.equal paths after then reading else raise Ledger_moved
                in
                (* Give a concurrent rotation a fresh snapshot. If that snapshot
                   also moves, yield the shared lock and preserve the index. *)
                let outcome =
                  match advance_snapshot () with
                  | result -> result
                  | exception Ledger_moved ->
                    (match advance_snapshot () with
                     | result -> result
                     | exception Ledger_moved ->
                       raise (Ledger_unavailable "ledger moved again during a fresh read"))
                in
                (match outcome with
                 | Ok _ as ok -> ok
                 | Error detail ->
                   let rc = Sqlite3.errcode store.db in
                   if is_permanent_corruption_rc rc then Error (Permanent_corruption detail)
                   else if is_transient_sqlite_rc rc then Error (Transient_failure detail)
                   else Error (Consistency_mismatch detail))
              with
              | Database_transient detail -> Error (Transient_failure detail)
              | Database_corrupt detail -> Error (Permanent_corruption detail)
              | Sys_error detail -> Error (Scan_io_failure ("read index: " ^ detail))
              | Unix.Unix_error (error, operation, path) ->
                Error
                  (Scan_io_failure
                     (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error)))
              | Sqlite3.Error detail | Sqlite3.SqliteError detail ->
                Error (Transient_failure ("read index: " ^ detail))
          in
          let detail_of_failure = function
            | Permanent_corruption detail
            | Consistency_mismatch detail
            | Scan_io_failure detail
            | Transient_failure detail -> detail
          in
          (* Rebuilding reads the whole ledger again while every other read
             waits for its turn, so each reset says why. Transient failures
             never reset or unlink DB/WAL/SHM files. *)
          let discard ~failure =
            Log.Keeper.warn "resetting tool-call read index %s to rebuild it from the ledger: %s"
              (database_path ~ledger_dir) (detail_of_failure failure);
            discard_store_under_lock ~ledger_dir ~failure
          in
          match attempt () with
          | Ok _ as result -> result
          | Error (Transient_failure detail) -> Error detail
          | Error ((Permanent_corruption _ | Consistency_mismatch _ | Scan_io_failure _) as failure) ->
            (match discard ~failure with
             | Error err -> Error err
             | Ok () ->
               (match attempt () with
                | Ok _ as result -> result
                | Error (Transient_failure detail) -> Error detail
                | Error ((Permanent_corruption _ | Consistency_mismatch _ | Scan_io_failure _) as second) ->
                  ignore (discard ~failure:second : (unit, string) result);
                  Error (detail_of_failure second))))
      |> function
      | Ok reading -> reading
      | Error error -> Error (File_lock_eio.durable_lock_error_to_string error)
    with
    | Ledger_unavailable detail -> Error detail
    | Projection_raised (exn, trace) -> Printexc.raise_with_backtrace exn trace
    | Sys_error detail -> Error ("read index: " ^ detail)
    | Unix.Unix_error (error, operation, path) ->
      Error (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error)))
;;

let with_index_opt ~on_scan ~store ~read =
  with_index_paths_opt ~on_scan ~store ~read:(fun ~paths:_ ~files index -> read ~files index)
;;

let with_index ~store ~read = with_index_opt ~on_scan:None ~store ~read

let latest_by_keeper ~store ~keeper_names ~project =
  match List.sort_uniq String.compare keeper_names with
  | [] -> Ok (fun ~keeper_name:_ -> None)
  | names ->
    with_index ~store ~read:(fun ~files index ->
      let+ rows =
        List.fold_left
          (fun acc name ->
            let* rows = acc in
            let* locations = select_locations index ~keeper_name:(Some name) ~n:1 in
            let+ values = map_locations ~files ~f:(fun row -> Some (project row)) locations in
            match values with
            | [] -> rows
            | value :: _ -> String_map.add name value rows)
          (Ok String_map.empty) names
      in
      fun ~keeper_name -> String_map.find_opt keeper_name rows)
;;

(* Visit only index entries until the requested number of turn starts has
   been reached. A later call of an earlier traced turn can be interleaved
   with the selected turns. Retain it only if its start was selected too.
   Without a trace, only the immediate predecessor can extend a turn. *)
let turn_rows_sql = {|
SELECT r.ledger_path, r.ledger_offset, r.ledger_length, r.keeper_name,
       r.ts, r.execution_id, r.trace_id, r.keeper_turn_id,
       CASE WHEN r.keeper_turn_id IS NULL THEN 0
       WHEN r.trace_id IS NULL THEN NOT COALESCE((
         SELECT p.trace_id IS NULL AND p.keeper_turn_id IS r.keeper_turn_id
         FROM rows p WHERE p.keeper_name = r.keeper_name AND
           (p.ts, p.ledger_path, p.ledger_offset) < (r.ts, r.ledger_path, r.ledger_offset)
         ORDER BY p.ts DESC, p.ledger_path DESC, p.ledger_offset DESC LIMIT 1
       ), 0)
       ELSE NOT EXISTS (
         SELECT 1 FROM rows p WHERE p.keeper_name = r.keeper_name
           AND p.trace_id = r.trace_id AND p.keeper_turn_id = r.keeper_turn_id
           AND (p.ts, p.ledger_path, p.ledger_offset) < (r.ts, r.ledger_path, r.ledger_offset)
       ) END
FROM rows r WHERE r.keeper_name = ?
ORDER BY r.ts DESC, r.ledger_path DESC, r.ledger_offset DESC
|}

module Traced_turns = Set.Make (struct
  type t = string * int
  let compare (a, n) (b, m) =
    let c = String.compare a b in
    if c <> 0 then c else Int.compare n m
end)

type turn_range =
  | All_turns
  | After_clear of { first_trace : string; first_turn : int; running_trace : string }

(* A timestamp alone cannot identify the clear: late rows of an older turn
   may follow the new one. Seek the earliest possible retained timestamp
   using the trace/turn index only when we reach excluded history. *)
let earliest_candidate store ~keeper_name ~first_trace ~first_turn ~running_trace =
  let oldest trace from_turn =
    let operation = "find earliest visible turn" in
    let+ found = Sql.first store.db ~operation
      "SELECT MIN(ts) FROM rows INDEXED BY rows_keeper_turn \
       WHERE keeper_name = ? AND trace_id = ? AND keeper_turn_id >= ?"
      [Sqlite3.Data.TEXT keeper_name; Sqlite3.Data.TEXT trace; int from_turn]
      (fun stmt -> match Sqlite3.column stmt 0 with
       | Sqlite3.Data.FLOAT ts -> Ok (Some ts)
       | Sqlite3.Data.NULL -> Ok None
       | Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ ->
         Error "invalid retained turn timestamp")
    in
    Option.join found
  in
  let* first = oldest first_trace first_turn in
  if String.equal running_trace first_trace then Ok first
  else
    let+ running = oldest running_trace Int.min_int in
    match first, running with
    | Some a, Some b -> Some (Float.min a b)
    | None, other | other, None -> other
;;

let turn_locations store ~keeper_name ~max_turns ~range ~holds =
  let before_range =
    match range with
    | All_turns -> (fun _ -> Ok false)
    | After_clear {first_trace;first_turn;running_trace} ->
      let earliest = lazy (earliest_candidate store ~keeper_name ~first_trace ~first_turn ~running_trace) in
      fun stmt ->
        let* oldest = Lazy.force earliest in
        match oldest, float_cell (Sqlite3.column stmt 4) with
        | None, _ -> Ok true
        | Some bound, Some ts -> Ok (ts < bound)
        | Some _, None -> Error "invalid candidate timestamp"
  in
  let operation = "select whole turns" in
  Sql.with_statement store.db ~operation turn_rows_sql (fun stmt ->
    let* () = Sql.bind store.db ~operation stmt [Sqlite3.Data.TEXT keeper_name] in
    let rec read remaining visited selected candidates =
      if remaining = 0 then Ok (visited, selected, candidates)
      else
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE then Ok (visited, selected, candidates)
        else if rc <> Sqlite3.Rc.ROW then Error (Sql.failure store.db ~operation rc)
        else
          let next = visited + 1 in
          let skip () =
            let* past = before_range stmt in
            if past then Ok (visited, selected, candidates)
            else read remaining next selected candidates
          in
          match nullable_text_cell (Sqlite3.column stmt 6), nullable_int_cell (Sqlite3.column stmt 7),
                int_cell (Sqlite3.column stmt 8) with
          | Some _, Some None, _ -> skip ()
          | Some trace, Some (Some turn), Some first ->
              if not (project (fun () -> holds ~trace ~turn))
              then skip ()
              else
                let* location = location_of_stmt ~require_execution:false ~operation stmt in
                let key = Option.map (fun id -> id, turn) trace in
                let selected =
                  match key with
                  | Some key when first = 1L -> Traced_turns.add key selected
                  | None | Some _ -> selected
                in
                read (if first = 1L then remaining - 1 else remaining) next selected
                  ((next, key, (trace, turn), location) :: candidates)
          | _ -> Error (operation ^ ": invalid turn metadata")
    in
    let+ visited, selected, candidates = read max_turns 0 Traced_turns.empty [] in
    List.filter_map (fun (rank, key, identity, location) ->
      match key with
      | Some key when not (Traced_turns.mem key selected) -> None
      | None | Some _ -> Some ((visited - rank, identity), location)) candidates)
;;

let recent_turn_rows ~store ~keeper_name ~max_turns ~range ~holds =
  if max_turns <= 0 then Ok []
  else with_index ~store ~read:(fun ~files index ->
    let* selection = turn_locations index ~keeper_name ~max_turns ~range ~holds in
    let positions, locations = List.split selection in
    let* rows = rows_of_locations ~files locations in
    let rec verify acc positions rows =
      match positions, rows with
      | [], [] -> Ok (List.rev acc)
      | (position, identity) :: positions, row :: rows when turn_identity row = Some identity ->
        verify ((position, row) :: acc) positions rows
      | _ -> Error "turn read disagrees with the ledger"
    in
    verify [] positions rows)
;;

let recent_rows_with ~on_scan ~store ?keeper_name ~n () =
  if n <= 0 then Ok []
  else with_index_opt ~on_scan ~store ~read:(fun ~files index ->
    let* locations = select_locations index ~keeper_name ~n in
    rows_of_locations ~files locations)
;;

let recent_rows ~store ?keeper_name ~n () =
  recent_rows_with ~on_scan:None ~store ?keeper_name ~n ()
;;

type window =
  { entries : Yojson.Safe.t list
  ; truncated : bool
  ; ledger_from : float option
  }

let read_window ~files ~ledger_from ~limit locations =
  let truncated = List.length locations > limit in
  let kept =
    match locations with
    | _oldest :: rest when truncated -> rest
    | _ :: _ | [] -> locations
  in
  let* entries = rows_of_locations ~files kept in
  Ok { entries; truncated; ledger_from }
;;

(* SQLite reads a negative LIMIT as no limit. *)
let no_row_limit = -1

let select_turn_locations index ~keeper_name ~trace_id ~keeper_turn_id ~count =
  read_locations index ~operation:"select turn"
    "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
     FROM rows WHERE keeper_name = ? AND trace_id = ? AND keeper_turn_id = ? \
     ORDER BY ts DESC, ledger_path DESC, ledger_offset DESC LIMIT ?"
    [ Sqlite3.Data.TEXT keeper_name; Sqlite3.Data.TEXT trace_id
    ; int keeper_turn_id; int count ]
;;

let check_turn ~trace_id ~keeper_turn_id rows =
  if List.for_all (fun row -> turn_identity row = Some (Some trace_id, keeper_turn_id)) rows
  then Ok ()
  else Error "selected turn disagrees with the ledger"
;;

let rows_for_turn ~store ~keeper_name ~trace_id ~keeper_turn_id ~limit =
  if limit <= 0 || limit = max_int then Error "rows_for_turn: invalid limit"
  else
    with_index ~store ~read:(fun ~files index ->
      let* ledger_from = select_oldest_ts index in
      let* locations =
        select_turn_locations index ~keeper_name ~trace_id ~keeper_turn_id ~count:(limit + 1)
      in
      let* window = read_window ~files ~ledger_from ~limit locations in
      let+ () = check_turn ~trace_id ~keeper_turn_id window.entries in
      window)
;;

let tool_rows_for_turn ~store ~keeper_name ~trace_id ~keeper_turn_id ~tool =
  with_index ~store ~read:(fun ~files index ->
    let* ledger_from = select_oldest_ts index in
    let* locations =
      select_turn_locations index ~keeper_name ~trace_id ~keeper_turn_id ~count:no_row_limit
    in
    let* rows =
      map_locations ~files ~wants:(String.equal tool) ~f:Option.some locations
    in
    let+ () = check_turn ~trace_id ~keeper_turn_id rows in
    { entries = rows; truncated = false; ledger_from })
;;

let rows_between ~store ?keeper_name ~from ~until ~limit () =
  if limit <= 0 then Error "rows_between: limit must be positive"
  else if not (Float.is_finite from && Float.is_finite until) then
    Error "rows_between: the window bounds must be finite"
  else if until < from then Error "rows_between: the window ends before it starts"
  else
    with_index ~store ~read:(fun ~files index ->
      let* ledger_from = select_oldest_ts index in
      if Float.equal until from then Ok { entries = []; truncated = false; ledger_from }
      else
        (* One row past the limit tells a full window from a cut one. *)
        let* locations =
          select_locations_between index ~keeper_name ~from ~until ~n:(limit + 1)
        in
        read_window ~files ~ledger_from ~limit locations)
;;

type span =
  { keeper_name : string
  ; from : float
  ; until : float
  }

let fold_spans ~store ~start ~wants ~f =
  let refused { from; until; keeper_name = _ } =
    if not (Float.is_finite from && Float.is_finite until) then
      Some "fold_spans: the window bounds must be finite"
    else if until < from then Some "fold_spans: the window ends before it starts"
    else None
  in
  let* folded = with_index ~store ~read:(fun ~files index ->
    let* ledger_from = select_oldest_ts index in
    let spans, init = project (fun () -> start ~ledger_from) in
    match List.find_map refused spans with
    (* A window that cannot be read says nothing about the index, and an
       [Error] of this read would delete it. *)
    | Some refusal -> Ok (Error refusal)
    | None ->
      List.fold_left
        (fun folded { keeper_name; from; until } ->
          let* folded = folded in
          let* locations =
            select_locations_between index ~keeper_name:(Some keeper_name) ~from ~until
              ~n:no_row_limit
          in
          let accumulated = ref folded in
          let* (_ : unit list) =
            map_locations ~files locations
              ~wants:(fun tool -> wants ~keeper_name ~tool)
              ~f:(fun row ->
                accumulated := f !accumulated ~keeper_name row;
                None)
          in
          Ok !accumulated)
        (Ok init) spans
      |> Result.map Result.ok) in
  folded
;;

let by_execution_ids ~store ~keeper_name ~execution_ids =
  match execution_ids with
  | [] -> Ok []
  | _ ->
    with_index ~store ~read:(fun ~files index ->
      let* locations = select_identity_locations ~sql:select_execution_sql index ~keeper_name ~identities:execution_ids in
      rows_of_locations ~files locations)
;;

let fold_by_execution_ids ~store ~keeper_name ~execution_ids ~init ~f =
  match execution_ids with
  | [] -> Ok init
  | _ ->
    let* folded = with_index ~store ~read:(fun ~files index ->
      let* locations = select_identity_locations ~sql:select_execution_sql index
          ~keeper_name ~identities:execution_ids in
      let accumulated = ref (Ok init) in
      let* _ = map_locations ~files ~f:(fun row ->
        accumulated := (let* value = !accumulated in f value row);
        None) locations in
      Ok !accumulated) in
    (* A caller's semantic refusal does not invalidate the source index. *)
    folded
;;

let addressed_rows ~store ~codebase ~keeper_names ~limit ~offset =
  if limit <= 0 || offset < 0 then Error "invalid addressed-row pagination"
  else with_index ~store ~read:(fun ~files index ->
    let holds ~operation sql =
      Result.map (Int64.equal 1L) (Sql.int64 index.db ~operation sql) in
    let* invalid = holds ~operation:"check observation integrity"
        "SELECT EXISTS(SELECT 1 FROM rows WHERE observation_invalid = 1)" in
    let* ambiguous = holds ~operation:"check observation execution identity"
        "SELECT EXISTS(SELECT 1 FROM execution_identities WHERE row_count > 1)" in
    if invalid then raise (Ledger_unavailable "canonical tool observation metadata is invalid")
    else if ambiguous then raise (Ledger_unavailable "canonical tool observation execution identity is ambiguous")
    else
      (* The Keepers are part of the query, so a row of another Keeper neither
         shortens a page nor shifts the next one. *)
      let sql =
        "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
         FROM rows WHERE codebase = ? AND keeper_name IN (SELECT value FROM json_each(?)) \
         ORDER BY ts DESC, ledger_path DESC, ledger_offset DESC LIMIT ? OFFSET ?" in
      let names = Yojson.Safe.to_string (Json_encode.string_list keeper_names) in
      let* locations =
        read_locations ~require_execution:true index ~operation:"select addressed observations" sql
          [ Sqlite3.Data.TEXT codebase; Sqlite3.Data.TEXT names; int limit; int offset ] in
      let locations = List.rev locations in
      let* rows = rows_of_locations ~files locations in
      let* () = List.fold_left (fun acc row ->
        let* () = acc in
        let* observation = Tool_observation.of_row row in
        match Option.bind observation Tool_observation.addressed with
        | Some addressed when String.equal codebase
            (Agent_observation.Code_address.codebase addressed.address) -> Ok ()
        | Some _ | None -> Error "indexed observation no longer matches its codebase") (Ok ()) rows in
      Ok rows)
;;

let select_answer_source_sql =
  "SELECT r.ledger_path, r.ledger_offset, r.ledger_length, r.keeper_name, r.ts, r.execution_id \
   FROM answer_sources s JOIN rows r ON r.ledger_path = s.ledger_path AND r.ledger_offset = s.ledger_offset \
   WHERE r.keeper_name = ? AND s.source_id = ?"
;;

let fold_by_answer_source ~store ~keeper_name ~source_id ~init ~f =
  if String.equal source_id "" then Error "answer source identity is empty"
  else
    let* folded = with_index ~store ~read:(fun ~files index ->
    let* locations = select_identity_locations ~sql:select_answer_source_sql index
        ~keeper_name ~identities:[source_id] in
    let accumulated = ref (Ok init) in
    let source_matches = ref true in
    let* _ = map_locations ~files ~f:(fun row ->
      (match answer_source_ids_of_row row with
       | Some sources when List.mem source_id sources ->
           accumulated := (let* value = !accumulated in f value row)
       | Some _ | None -> source_matches := false);
      None) locations in
    if !source_matches then Ok !accumulated
    else Error "indexed answer source no longer matches its ledger row") in
    (* A caller's semantic refusal does not mean SQLite is stale. Preserve the
       valid derived index instead of rebuilding the entire ledger on each poll. *)
    folded
;;

type file_activity =
  { calls_in_window : int
  ; changes : Keeper_tool_call_file_change.t list
  ; incomplete_over_budget : int
  ; incomplete_malformed : int
  ; unattributed_over_budget : int
  ; unattributed_malformed : int
  }

type repository_activity =
  { changes : Keeper_tool_call_file_change.t list
  ; incomplete : int
  ; unattributed : int
  }

let calls_in_window_sql =
  "SELECT COUNT(*) FROM rows WHERE ts >= ? AND ts < ?"
;;

let keeperless_calls_in_window_sql =
  "SELECT COUNT(*) FROM keeperless_activity_rows WHERE ts >= ? AND ts < ?"
;;

let file_activity_changes_sql =
  "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
   FROM rows \
   WHERE is_file_change = 1 AND codebase IS NOT NULL \
     AND codebase = ? AND file_path = ? AND ts >= ? AND ts < ? \
   UNION ALL \
   SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
   FROM rows \
   WHERE is_file_change = 1 AND codebase IS NULL AND repo_id IS NOT NULL \
     AND repo_id = ? AND repo_file_path = ? AND ts >= ? AND ts < ?"
;;

let file_activity_unreadable_counters_sql =
  "SELECT \
     COALESCE(SUM(CASE WHEN unreadable_reason = 'over_budget' \
                       AND ((codebase = ? AND file_path = ?) \
                            OR (codebase IS NULL AND repo_id = ? AND repo_file_path = ?)) \
                       THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN unreadable_reason = 'malformed' \
                       AND ((codebase = ? AND file_path = ?) \
                            OR (codebase IS NULL AND repo_id = ? AND repo_file_path = ?)) \
                       THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN unreadable_reason = 'over_budget' AND ur_has_location = 0 \
                       THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN unreadable_reason = 'malformed' AND ur_has_location = 0 \
                       THEN 1 ELSE 0 END), 0) \
   FROM rows \
   WHERE unreadable_reason IS NOT NULL AND ts >= ? AND ts < ?"
;;

let file_activity_keeperless_unreadable_counters_sql =
  "SELECT \
     COALESCE(SUM(CASE WHEN unreadable_reason = 'over_budget' \
                       AND repo_id = ? AND repo_file_path = ? \
                       THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN unreadable_reason = 'malformed' \
                       AND repo_id = ? AND repo_file_path = ? \
                       THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN unreadable_reason = 'over_budget' AND ur_has_location = 0 \
                       THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN unreadable_reason = 'malformed' AND ur_has_location = 0 \
                       THEN 1 ELSE 0 END), 0) \
   FROM keeperless_activity_rows \
   WHERE unreadable_reason IS NOT NULL AND ts >= ? AND ts < ?"
;;

let repository_activity_changes_with_codebase_sql =
  "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
   FROM rows \
   WHERE is_file_change = 1 AND codebase IS NOT NULL \
     AND codebase = ? AND ts >= ? AND ts < ? \
   UNION ALL \
   SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
   FROM rows \
   WHERE is_file_change = 1 AND codebase IS NULL AND repo_id IS NOT NULL \
     AND repo_id = ? AND ts >= ? AND ts < ?"
;;

let repository_activity_changes_without_codebase_sql =
  "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
   FROM rows \
   WHERE is_file_change = 1 AND codebase IS NULL AND repo_id IS NOT NULL \
     AND repo_id = ? AND ts >= ? AND ts < ?"
;;

let repository_activity_unreadable_counters_with_codebase_sql =
  "SELECT \
     COALESCE(SUM(CASE WHEN codebase = ? OR (codebase IS NULL AND repo_id = ?) \
                       THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN ur_has_location = 0 AND codebase IS NULL \
                       THEN 1 ELSE 0 END), 0) \
   FROM rows \
   WHERE unreadable_reason IS NOT NULL AND ts >= ? AND ts < ?"
;;

let repository_activity_unreadable_counters_without_codebase_sql =
  "SELECT \
     COALESCE(SUM(CASE WHEN codebase IS NULL AND repo_id = ? \
                       THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN ur_has_location = 0 AND codebase IS NULL \
                       THEN 1 ELSE 0 END), 0) \
   FROM rows \
   WHERE unreadable_reason IS NOT NULL AND ts >= ? AND ts < ?"
;;

let repository_activity_keeperless_unreadable_counters_sql =
  "SELECT \
     COALESCE(SUM(CASE WHEN repo_id = ? THEN 1 ELSE 0 END), 0), \
     COALESCE(SUM(CASE WHEN ur_has_location = 0 THEN 1 ELSE 0 END), 0) \
   FROM keeperless_activity_rows \
   WHERE unreadable_reason IS NOT NULL AND ts >= ? AND ts < ?"
;;

let validate_time_bounds ~operation ~from ~until =
  if not (Float.is_finite from && Float.is_finite until) then
    Error (operation ^ ": the window bounds must be finite")
  else if until < from then
    Error (operation ^ ": the window ends before it starts")
  else Ok ()
;;

(* Preserve exact Dated_jsonl day/segment append order across clock inversions
   and rotated-vs-active segment ties by sorting matched locations using the
   snapshot's authoritative [paths] ordinal and byte offset. *)
let sort_locations_by_ledger_order ~paths locations =
  let path_order =
    let rec loop idx map = function
      | [] -> map
      | path :: rest -> loop (idx + 1) (String_map.add path idx map) rest
    in
    loop 0 String_map.empty paths
  in
  let compare_location (path_a, offset_a, _, _, _, _) (path_b, offset_b, _, _, _, _) =
    let rank path =
      match String_map.find_opt path path_order with
      | Some idx -> idx
      | None -> max_int
    in
    match Int.compare (rank path_a) (rank path_b) with
    | 0 -> Int.compare offset_a offset_b
    | order -> order
  in
  List.sort compare_location locations
;;

let select_single_count index ~operation sql ~from ~until =
  let* found =
    Sql.first index.db ~operation sql
      [ Sqlite3.Data.FLOAT from; Sqlite3.Data.FLOAT until ]
      (fun stmt ->
        match int_cell (Sqlite3.column stmt 0) with
        | Some count -> Ok (Int64.to_int count)
        | None -> Error (operation ^ ": unexpected column type"))
  in
  match found with
  | Some count -> Ok count
  | None -> Error (operation ^ ": missing aggregate row")
;;

let select_calls_in_window index ~from ~until =
  let* keyed =
    select_single_count index ~operation:"count calls in window"
      calls_in_window_sql ~from ~until
  in
  let+ keeperless =
    select_single_count index ~operation:"count keeperless calls in window"
      keeperless_calls_in_window_sql ~from ~until
  in
  keyed + keeperless
;;

let decode_four_counters ~operation stmt =
  match
    ( int_cell (Sqlite3.column stmt 0)
    , int_cell (Sqlite3.column stmt 1)
    , int_cell (Sqlite3.column stmt 2)
    , int_cell (Sqlite3.column stmt 3) )
  with
  | Some iob, Some im, Some uob, Some um ->
    Ok (Int64.to_int iob, Int64.to_int im, Int64.to_int uob, Int64.to_int um)
  | _ -> Error (operation ^ ": unexpected column types")
;;

let select_file_activity_unreadable_counters index ~codebase ~repo_id ~file_path ~from ~until =
  let operation = "count file-activity unreadable rows" in
  let* keyed =
    Sql.first index.db ~operation file_activity_unreadable_counters_sql
      [ Sqlite3.Data.TEXT codebase
      ; Sqlite3.Data.TEXT file_path
      ; Sqlite3.Data.TEXT repo_id
      ; Sqlite3.Data.TEXT file_path
      ; Sqlite3.Data.TEXT codebase
      ; Sqlite3.Data.TEXT file_path
      ; Sqlite3.Data.TEXT repo_id
      ; Sqlite3.Data.TEXT file_path
      ; Sqlite3.Data.FLOAT from
      ; Sqlite3.Data.FLOAT until
      ]
      (decode_four_counters ~operation)
  in
  let* iob1, im1, uob1, um1 =
    match keyed with
    | Some counts -> Ok counts
    | None -> Error (operation ^ ": missing aggregate row")
  in
  let keeperless_op = "count file-activity keeperless unreadable rows" in
  let* keeperless =
    Sql.first index.db ~operation:keeperless_op
      file_activity_keeperless_unreadable_counters_sql
      [ Sqlite3.Data.TEXT repo_id
      ; Sqlite3.Data.TEXT file_path
      ; Sqlite3.Data.TEXT repo_id
      ; Sqlite3.Data.TEXT file_path
      ; Sqlite3.Data.FLOAT from
      ; Sqlite3.Data.FLOAT until
      ]
      (decode_four_counters ~operation:keeperless_op)
  in
  match keeperless with
  | Some (iob2, im2, uob2, um2) -> Ok (iob1 + iob2, im1 + im2, uob1 + uob2, um1 + um2)
  | None -> Error (keeperless_op ^ ": missing aggregate row")
;;

let decode_two_counters ~operation stmt =
  match int_cell (Sqlite3.column stmt 0), int_cell (Sqlite3.column stmt 1) with
  | Some incomplete, Some unattributed ->
    Ok (Int64.to_int incomplete, Int64.to_int unattributed)
  | _ -> Error (operation ^ ": unexpected column types")
;;

let select_repository_activity_unreadable_counters index ~repo_id ~codebase ~from ~until =
  let operation = "count repository-activity unreadable rows" in
  let sql, values =
    match codebase with
    | Some codebase ->
      ( repository_activity_unreadable_counters_with_codebase_sql
      , [ Sqlite3.Data.TEXT codebase
        ; Sqlite3.Data.TEXT repo_id
        ; Sqlite3.Data.FLOAT from
        ; Sqlite3.Data.FLOAT until
        ] )
    | None ->
      ( repository_activity_unreadable_counters_without_codebase_sql
      , [ Sqlite3.Data.TEXT repo_id
        ; Sqlite3.Data.FLOAT from
        ; Sqlite3.Data.FLOAT until
        ] )
  in
  let* keyed = Sql.first index.db ~operation sql values (decode_two_counters ~operation) in
  let* inc1, unattr1 =
    match keyed with
    | Some counts -> Ok counts
    | None -> Error (operation ^ ": missing aggregate row")
  in
  let keeperless_op = "count repository-activity keeperless unreadable rows" in
  let* keeperless =
    Sql.first index.db ~operation:keeperless_op
      repository_activity_keeperless_unreadable_counters_sql
      [ Sqlite3.Data.TEXT repo_id
      ; Sqlite3.Data.FLOAT from
      ; Sqlite3.Data.FLOAT until
      ]
      (decode_two_counters ~operation:keeperless_op)
  in
  match keeperless with
  | Some (inc2, unattr2) -> Ok (inc1 + inc2, unattr1 + unattr2)
  | None -> Error (keeperless_op ^ ": missing aggregate row")
;;

let classify_indexed_changes rows =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest ->
      (match Keeper_tool_call_file_change.classify row with
       | Keeper_tool_call_file_change.File_change change -> loop (change :: acc) rest
       | Keeper_tool_call_file_change.Not_a_file_change
       | Keeper_tool_call_file_change.Unreadable _ ->
         Error "indexed file change no longer classifies as a file change")
  in
  loop [] rows
;;

let file_activity ~store ~codebase ~repo_id ~file_path ~from ~until =
  let* () = validate_time_bounds ~operation:"file_activity" ~from ~until in
  if Float.equal until from then
    Ok
      { calls_in_window = 0
      ; changes = []
      ; incomplete_over_budget = 0
      ; incomplete_malformed = 0
      ; unattributed_over_budget = 0
      ; unattributed_malformed = 0
      }
  else
    with_index_paths_opt ~on_scan:None ~store ~read:(fun ~paths ~files index ->
      let* calls_in_window = select_calls_in_window index ~from ~until in
      let* raw_locations =
        read_locations index ~operation:"select file-activity changes"
          file_activity_changes_sql
          [ Sqlite3.Data.TEXT codebase
          ; Sqlite3.Data.TEXT file_path
          ; Sqlite3.Data.FLOAT from
          ; Sqlite3.Data.FLOAT until
          ; Sqlite3.Data.TEXT repo_id
          ; Sqlite3.Data.TEXT file_path
          ; Sqlite3.Data.FLOAT from
          ; Sqlite3.Data.FLOAT until
          ]
      in
      let locations = sort_locations_by_ledger_order ~paths raw_locations in
      let* rows = rows_of_locations ~files locations in
      let* classified = classify_indexed_changes rows in
      let changes =
        Keeper_tool_call_file_change.for_repo_file
          ~repo_id ~codebase:(Some codebase) ~relative_path:file_path classified
      in
      let* () =
        if Int.equal (List.length changes) (List.length locations) then Ok ()
        else Error "indexed file-activity change no longer matches its target file"
      in
      let+ incomplete_over_budget, incomplete_malformed, unattributed_over_budget, unattributed_malformed =
        select_file_activity_unreadable_counters index ~codebase ~repo_id ~file_path ~from ~until
      in
      { calls_in_window
      ; changes
      ; incomplete_over_budget
      ; incomplete_malformed
      ; unattributed_over_budget
      ; unattributed_malformed
      })
;;

let repository_activity ~store ~repo_id ~codebase ~from ~until =
  let* () = validate_time_bounds ~operation:"repository_activity" ~from ~until in
  if Float.equal until from then
    Ok { changes = []; incomplete = 0; unattributed = 0 }
  else
    with_index_paths_opt ~on_scan:None ~store ~read:(fun ~paths ~files index ->
      let* raw_locations =
        match codebase with
        | Some codebase ->
          read_locations index ~operation:"select repository-activity changes"
            repository_activity_changes_with_codebase_sql
            [ Sqlite3.Data.TEXT codebase
            ; Sqlite3.Data.FLOAT from
            ; Sqlite3.Data.FLOAT until
            ; Sqlite3.Data.TEXT repo_id
            ; Sqlite3.Data.FLOAT from
            ; Sqlite3.Data.FLOAT until
            ]
        | None ->
          read_locations index ~operation:"select repository-activity changes"
            repository_activity_changes_without_codebase_sql
            [ Sqlite3.Data.TEXT repo_id
            ; Sqlite3.Data.FLOAT from
            ; Sqlite3.Data.FLOAT until
            ]
      in
      let locations = sort_locations_by_ledger_order ~paths raw_locations in
      let* rows = rows_of_locations ~files locations in
      let* classified = classify_indexed_changes rows in
      let changes =
        Keeper_tool_call_file_change.in_repository ~repo_id ~codebase classified
      in
      let* () =
        if Int.equal (List.length changes) (List.length locations) then Ok ()
        else Error "indexed repository-activity change no longer matches its repository"
      in
      let+ incomplete, unattributed =
        select_repository_activity_unreadable_counters index ~repo_id ~codebase ~from ~until
      in
      { changes; incomplete; unattributed })
;;

module For_testing = struct
  let schema_version = schema_version
  let select_execution_sql = select_execution_sql
  let calls_in_window_sql = calls_in_window_sql
  let keeperless_calls_in_window_sql = keeperless_calls_in_window_sql
  let file_activity_changes_sql = file_activity_changes_sql
  let file_activity_unreadable_counters_sql = file_activity_unreadable_counters_sql
  let file_activity_keeperless_unreadable_counters_sql = file_activity_keeperless_unreadable_counters_sql
  let repository_activity_changes_with_codebase_sql = repository_activity_changes_with_codebase_sql
  let repository_activity_changes_without_codebase_sql = repository_activity_changes_without_codebase_sql
  let repository_activity_unreadable_counters_with_codebase_sql = repository_activity_unreadable_counters_with_codebase_sql
  let repository_activity_unreadable_counters_without_codebase_sql = repository_activity_unreadable_counters_without_codebase_sql
  let repository_activity_keeperless_unreadable_counters_sql = repository_activity_keeperless_unreadable_counters_sql
  let recent_rows ?(after_scan = fun ~path:_ -> ()) ~before_scan ~store ?keeper_name ~n () =
    let on_scan edge ~path =
      match edge with
      | Scan_starts -> before_scan ~path
      | Scan_ended -> after_scan ~path
    in
    recent_rows_with ~on_scan:(Some on_scan) ~store ?keeper_name ~n ()
  let empty_digest = empty_digest
  let extend_digest = extend_digest
  let digest_prefix ~path ~from ~until digest =
    let channel = open_in_bin path in
    Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
      digest_prefix channel ~from ~until digest)
  let blocking = blocking
end
