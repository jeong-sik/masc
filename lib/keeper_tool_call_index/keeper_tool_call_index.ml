(* A derived read index over the keeper tool-call ledger. See the .mli. The
   SQLite settings match Tool_metrics_store, which runs this shape: WAL so a
   reader does not block the writer, NORMAL because losing the index to a
   crash costs a rebuild rather than data, and a busy timeout so two fibers
   racing the same advance wait instead of failing. *)

open Result.Syntax

(* Bumped when the schema below changes. A file that does not carry this
   number is deleted and rebuilt: the index is derived, so there is nothing
   to migrate. *)
let schema_version = 9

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
  codebase TEXT,
  file_path TEXT,
  observation_invalid INTEGER NOT NULL,
  PRIMARY KEY (ledger_path, ledger_offset)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS rows_keeper_ts ON rows(keeper_name, ts);
CREATE INDEX IF NOT EXISTS rows_keeper_append ON rows(keeper_name, ledger_path, ledger_offset);
CREATE INDEX IF NOT EXISTS rows_ts ON rows(ts);
CREATE INDEX IF NOT EXISTS rows_keeper_execution ON rows(keeper_name, execution_id);
CREATE INDEX IF NOT EXISTS rows_codebase_ts ON rows(codebase, ts, ledger_path, ledger_offset);
CREATE INDEX IF NOT EXISTS rows_observation_invalid ON rows(observation_invalid);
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
  ; prefix_digest : string
  ; device : int
  ; inode : int
  }

(* Where a line of a proved prefix starts, and the chain's link before it. *)
type line_start =
  { at : int
  ; link : string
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
   a position held from the old run never covers a row of the new one. *)
type position =
  { path : string; device : int; inode : int; generation : string; offset : int }
type frontier = position list
type 'a positioned = { position : position; value : 'a }
type 'a batch = { frontier : frontier; retained : frontier; rows : 'a positioned list }

let new_generation =
  let generate = Uuidm.v4_gen (Random.State.make_self_init ()) in
  fun () -> Uuidm.to_string (generate ())

let empty_frontier = []
let identity (p : position) = p.path, p.device, p.inode, p.generation
let covers frontier (position : position) =
  List.exists (fun (held : position) ->
    identity held = identity position && held.offset >= position.offset) frontier

let merge_frontiers left right =
  List.fold_left (fun held (position : position) ->
    let offset = List.fold_left (fun offset (previous : position) ->
      if identity previous = identity position then max offset previous.offset else offset)
      position.offset held in
    { position with offset } :: List.filter (fun previous -> identity previous <> identity position) held)
    left right
  |> List.sort (fun a b -> compare (identity a) (identity b))

let equal_frontiers left right = left = right
let frontier_to_json frontier =
  `List (List.map (fun (p : position) -> `Assoc
    [ "path", `String p.path; "device", `Int p.device; "inode", `Int p.inode;
      "generation", `String p.generation; "offset", `Int p.offset ]) frontier)

let frontier_of_json = function
  | `List rows ->
    let rec decode acc = function
      | [] -> Ok (merge_frontiers [] acc)
      | `Assoc fields :: rest ->
        (match List.assoc_opt "path" fields, List.assoc_opt "device" fields,
           List.assoc_opt "inode" fields, List.assoc_opt "generation" fields,
           List.assoc_opt "offset" fields with
         | Some (`String path), Some (`Int device), Some (`Int inode),
           Some (`String generation), Some (`Int offset)
           when path <> "" && generation <> "" && offset >= 0 ->
           decode ({ path; device; inode; generation; offset } :: acc) rest
         | _ -> Error "invalid tool-call ledger position")
      | _ -> Error "invalid tool-call ledger position"
    in
    decode [] rows
  | _ -> Error "tool-call ledger frontier is not an array"

type cursor =
  { boundary : int
  ; device : int
  ; inode : int
  ; generation : string
  }

let sqlite_error db operation rc =
  Printf.sprintf
    "%s: rc=%s detail=%s"
    operation
    (Sqlite3.Rc.to_string rc)
    (Sqlite3.errmsg db)
;;

let exec db ~operation sql =
  let rc = Sqlite3.exec db sql in
  if Sqlite3.Rc.is_success rc then Ok () else Error (sqlite_error db operation rc)
;;

let close_db db =
  let closed = Sqlite3.db_close db in
  (* sqlite3-ocaml releases the OCaml runtime during close. Keep the wrapper
     reachable until the C call has returned. *)
  (* fire-and-forget: the value is only kept reachable, never read. *)
  ignore (Sys.opaque_identity db);
  closed
;;

(* A finalize that fails leaves nothing for a caller to do, and the statement
   is unreachable either way. *)
let finalize stmt =
  (* fire-and-forget: nothing to do with the code. *)
  ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)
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

(* Every statement runs through here so a caller cannot forget to finalize;
   an abandoned statement holds the WAL read lock open. *)
let with_stmt db ~operation sql f =
  match Sqlite3.prepare db sql with
  | exception Sqlite3.Error detail -> Error (operation ^ ": prepare failed: " ^ detail)
  | stmt ->
    Fun.protect ~finally:(fun () -> finalize stmt) (fun () ->
      try f stmt with Sqlite3.Error detail -> Error (operation ^ ": " ^ detail))
;;

let step_done db ~operation stmt =
  match Sqlite3.step stmt with
  | Sqlite3.Rc.DONE -> Ok ()
  | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.ROW | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error db operation rc)
;;

let single_int db ~operation sql =
  with_stmt db ~operation sql (fun stmt ->
    match Sqlite3.step stmt with
    | Sqlite3.Rc.ROW ->
      (match Sqlite3.column stmt 0 with
       | Sqlite3.Data.INT value -> Ok (Int64.to_int value)
       | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.FLOAT _ | Sqlite3.Data.TEXT _
       | Sqlite3.Data.BLOB _ -> Error (operation ^ ": expected an integer"))
    | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.DONE | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error db operation rc))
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
       ignore (exec db ~operation sql : (unit, string) result))
    tuning_pragmas_sql
;;

let configure ~stamp_version db =
  let* () = exec db ~operation:"set busy timeout" "PRAGMA busy_timeout=5000" in
  let* _ =
    with_stmt db ~operation:"set WAL journal mode" "PRAGMA journal_mode=WAL" (fun stmt ->
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW | Sqlite3.Rc.DONE -> Ok ()
      | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error db "set WAL journal mode" rc))
  in
  let* () = exec db ~operation:"set NORMAL synchronous" "PRAGMA synchronous=NORMAL" in
  apply_tuning_pragmas db;
  (* INSERT OR REPLACE deletes a prior indexed row. Its delete trigger must
     run too, so the derived identity witness counts retained rows exactly. *)
  let* () = exec db ~operation:"enable identity replacement triggers" "PRAGMA recursive_triggers=ON" in
  let* () = exec db ~operation:"enable derived source ownership" "PRAGMA foreign_keys=ON" in
  let* () = exec db ~operation:"create index schema" schema_sql in
  if stamp_version then
    exec
      db
      ~operation:"stamp schema version"
      (Printf.sprintf "PRAGMA user_version=%d" schema_version)
  else Ok ()
;;

let open_database ~path ~initialize =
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
  | Sqlite3.Error detail -> Error ("open index: " ^ detail)
  | Sys_error detail -> Error ("open index: " ^ detail)
;;

(* A file whose version does not match is not migrated. It is removed and
   made again from the ledger, which is the only authority either way. *)
let open_store ~ledger_dir =
  let path = database_path ~ledger_dir in
  let* db = open_database ~path ~initialize:(fun _ -> Ok ()) in
  let keep = ref false in
  let* existing =
    Fun.protect
      ~finally:(fun () ->
        (* fire-and-forget: the open failed or this handle will be replaced. *)
        if not !keep then ignore (close_db db : bool))
      (fun () ->
        let* version = single_int db ~operation:"read schema version" "PRAGMA user_version" in
        if version <> schema_version then Ok None
        else
          let* () = configure ~stamp_version:false db in
          keep := true;
          Ok (Some db))
  in
  match existing with
  | Some db ->
    Ok
      { db
      ; observations = Hashtbl.create 8
      ; continuity_names = Hashtbl.create 8
      }
  | None ->
    Sys.remove path;
    let* db = open_database ~path ~initialize:(configure ~stamp_version:true) in
    Ok
      { db
      ; observations = Hashtbl.create 8
      ; continuity_names = Hashtbl.create 8
      }
;;

let get_store ~ledger_dir =
  match Hashtbl.find_opt stores ledger_dir with
  | Some store -> Ok store
  | None ->
    let* store = open_store ~ledger_dir in
    Hashtbl.replace stores ledger_dir store;
    Ok store
;;

let drop_store ~ledger_dir =
  match Hashtbl.find_opt stores ledger_dir with
  | None -> ()
  | Some store ->
    Hashtbl.remove stores ledger_dir;
    (* fire-and-forget: the handle is already out of the table. *)
    ignore (close_db store.db : bool)
;;

let forget_for_ledger ~ledger_dir =
  with_store (fun () -> drop_store ~ledger_dir)
;;

let read_cursors store =
  with_stmt
    store.db
    ~operation:"read cursors"
    "SELECT ledger_path, boundary, device, inode, generation FROM cursors"
    (fun stmt ->
       let rec loop acc =
         match Sqlite3.step stmt with
         | Sqlite3.Rc.ROW ->
           if Sqlite3.column_count stmt <> 5 then
             Error "read cursors: unexpected column types"
           else
             (match
                ( text_cell (Sqlite3.column stmt 0)
                , int_cell (Sqlite3.column stmt 1)
                , int_cell (Sqlite3.column stmt 2)
                , int_cell (Sqlite3.column stmt 3)
                , text_cell (Sqlite3.column stmt 4) )
              with
              | Some path, Some boundary, Some device, Some inode, Some generation ->
                let cursor =
                  { boundary = Int64.to_int boundary; device = Int64.to_int device
                  ; inode = Int64.to_int inode; generation }
                in
                loop ((path, cursor) :: acc)
              | _ -> Error "read cursors: unexpected column types")
         | Sqlite3.Rc.DONE -> Ok acc
         | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error store.db "read cursors" rc)
       in
       loop [])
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

(* A row with no keeper or no timestamp cannot answer either query, so it is
   not indexed. It stays in the ledger, which is where it is authoritative. *)
let indexable line =
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error _ -> Ok None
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
       Ok (Some (keeper, ts, execution_id_of_row json, codebase, file_path, observation_invalid, answer_source_ids_of_row json))
     | _ -> Ok None)
;;

let insert_sql =
  "INSERT OR REPLACE INTO rows (ledger_path, ledger_offset, ledger_length, ts, \
   keeper_name, execution_id, codebase, file_path, observation_invalid) \
   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
;;

let insert_answer_source_sql =
  "INSERT INTO answer_sources (source_id, ledger_path, ledger_offset) VALUES (?, ?, ?)"
;;

let cursor_sql =
  "INSERT OR REPLACE INTO cursors \
   (ledger_path, boundary, device, inode, generation) \
   VALUES (?, ?, ?, ?, ?)"

let check_bind db ~operation rc =
  if Sqlite3.Rc.is_success rc then Ok () else Error (sqlite_error db operation rc)
;;

let bind_text db ~operation stmt index value =
  check_bind db ~operation (Sqlite3.bind_text stmt index value)
;;

let bind_int db ~operation stmt index value =
  check_bind db ~operation (Sqlite3.bind_int stmt index value)
;;

let bind_double db ~operation stmt index value =
  check_bind db ~operation (Sqlite3.bind_double stmt index value)
;;

let bind_opt_text db ~operation stmt index = function
  | Some value -> check_bind db ~operation (Sqlite3.bind_text stmt index value)
  | None -> check_bind db ~operation (Sqlite3.bind stmt index Sqlite3.Data.NULL)
;;

let reset_stmt stmt =
  (* fire-and-forget: reset returns the previous step error if any; clear
     bindings before reusing the prepared statement on the next row. *)
  ignore (Sqlite3.reset stmt : Sqlite3.Rc.t);
  ignore (Sqlite3.clear_bindings stmt : Sqlite3.Rc.t)
;;

let delete_path store ~table ~path =
  with_stmt store.db ~operation:"invalidate ledger path"
    ("DELETE FROM " ^ table ^ " WHERE ledger_path = ?")
    (fun stmt ->
      let* () = bind_text store.db ~operation:"bind ledger path" stmt 1 path in
      step_done store.db ~operation:"invalidate ledger path" stmt)
;;

let transaction store f =
  let* () = exec store.db ~operation:"begin advance" "BEGIN IMMEDIATE" in
  let committed = ref false in
  Fun.protect
    ~finally:(fun () ->
      if not !committed then
        (* fire-and-forget: preserve the original transaction failure. *)
        ignore (exec store.db ~operation:"rollback advance" "ROLLBACK"
                : (unit, string) result))
    (fun () ->
      let* value = f () in
      let* () = exec store.db ~operation:"commit advance" "COMMIT" in
      committed := true;
      Ok value)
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

exception Continuity_unavailable of string

(* A rebuild would meet the same file system: the read fails and the index
   stays. *)
let two_identities path =
  Continuity_unavailable ("ledger path and its opened file differ in identity: " ^ path)
;;

let continuity_dir ledger_dir = Filename.concat ledger_dir ".continuity"
let ledger_dir_of_day_path path = Filename.dirname (Filename.dirname path)

let continuity_filename path =
  Agent_core_sha256.(to_hex (digest_string path)) ^ ".json"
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
let empty_digest = Agent_core_sha256.(to_hex (digest_string ""))
let file_start = { at = 0; link = empty_digest }

(* The witness is a chain over complete lines: a line's link is SHA-256 of the
   previous link's hex, the line, and its newline. The hash takes the three
   pieces in turn, so no line is copied to form the input. *)
let extend_digest digest line =
  Agent_core_sha256.(to_hex (get (feed_string (feed_string (feed_string empty digest) line) "\n")))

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
         (match Agent_core_sha256.consistent_of_hex_opt prefix_digest with
          | Some digest when String.equal prefix_digest (Agent_core_sha256.to_hex digest) ->
            Ok (Some ({ generation; boundary; prefix_digest; device; inode }, stamp))
          | Some _ | None -> Error "invalid continuity digest")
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
    ; "prefix_digest", `String held.prefix_digest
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
    ; "prefix_digest", `String held.prefix_digest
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
      in_line ~link:(Agent_core_sha256.feed_string Agent_core_sha256.empty digest)
        ~fed:false ~buffer_start ~filled ~next
  and in_line ~link ~fed ~buffer_start ~filled ~next =
    if next < filled then
      match newline_from ~filled next with
      | Some ending ->
        let link = Agent_core_sha256.feed_bytes link ~off:next ~len:(ending + 1 - next) buffer in
        at_line_start ~digest:Agent_core_sha256.(to_hex (get link))
          ~offset:(buffer_start + ending + 1) ~buffer_start ~filled ~next:(ending + 1)
      | None ->
        let link = Agent_core_sha256.feed_bytes link ~off:next ~len:(filled - next) buffer in
        in_line ~link ~fed:true ~buffer_start ~filled ~next:filled
    else
      match input channel buffer 0 prefix_read_bytes with
      | 0 when fed ->
        let ended = Agent_core_sha256.(to_hex (get (feed_string link "\n"))) in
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
  | Read found -> Read (Option.equal String.equal found (Some digest))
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
    | Error detail -> raise (Continuity_unavailable detail)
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
        raise (Continuity_unavailable detail) in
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
        raise (Continuity_unavailable ("authoritative ledger continuity is missing: " ^ path))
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
    transaction store (fun () ->
      let* () = if invalidate then delete_path store ~table:"rows" ~path else Ok () in
      let scan_digest = ref (if from = held.boundary then held.prefix_digest else empty_digest) in
      let captured_prefix = ref (if from = held.boundary then Some held.prefix_digest else None) in
      let last_row = ref proved_last_row in
      let* boundary =
        with_stmt store.db ~operation:"insert row" insert_sql (fun insert ->
        with_stmt store.db ~operation:"insert answer source" insert_answer_source_sql (fun insert_source ->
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
                let* row = indexable line in
                match row with
                | None -> Ok ()
                | Some (keeper, ts, execution_id, codebase, file_path, observation_invalid, answer_sources) ->
                  last_row := here;
                  reset_stmt insert;
                  let* () = bind_text store.db ~operation:"bind row" insert 1 path in
                  let* () = bind_int store.db ~operation:"bind row" insert 2 offset in
                  let* () = bind_int store.db ~operation:"bind row" insert 3 (String.length line) in
                  let* () = bind_double store.db ~operation:"bind row" insert 4 ts in
                  let* () = bind_text store.db ~operation:"bind row" insert 5 keeper in
                  let* () = bind_opt_text store.db ~operation:"bind row" insert 6 execution_id in
                  let* () = bind_opt_text store.db ~operation:"bind row" insert 7 codebase in
                  let* () = bind_opt_text store.db ~operation:"bind row" insert 8 file_path in
                  let* () =
                    bind_int store.db ~operation:"bind row" insert 9
                      (if observation_invalid then 1 else 0)
                  in
                  let* () = step_done store.db ~operation:"insert row" insert in
                  match answer_sources with
                  | None -> Ok ()
                  | Some sources -> List.fold_left (fun acc source ->
                      let* () = acc in
                      reset_stmt insert_source;
                      let* () = bind_text store.db ~operation:"bind answer source" insert_source 1 source in
                      let* () = bind_text store.db ~operation:"bind answer source" insert_source 2 path in
                      let* () = bind_int store.db ~operation:"bind answer source" insert_source 3 offset in
                      step_done store.db ~operation:"insert answer source" insert_source)
                      (Ok ()) sources)))
          in
          Option.iter (fun act -> act Scan_ended ~path) on_scan;
          let* () = pending in
          Ok boundary))
      in
      let prefix_digest = !scan_digest in
      let* () =
        if !captured_prefix = Some held.prefix_digest then Ok ()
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
            raise (Continuity_unavailable detail))
        else saved_stamp
      in
      let+ () =
        with_stmt store.db ~operation:"write cursor" cursor_sql (fun stmt ->
          let* () = bind_text store.db ~operation:"bind cursor" stmt 1 path in
          let* () = bind_int store.db ~operation:"bind cursor" stmt 2 boundary in
          let* () = bind_int store.db ~operation:"bind cursor" stmt 3 after.st_dev in
          let* () = bind_int store.db ~operation:"bind cursor" stmt 4 after.st_ino in
          let* () = bind_text store.db ~operation:"bind cursor" stmt 5 held.generation in
          step_done store.db ~operation:"write cursor" stmt)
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
    | _ -> raise (Continuity_unavailable "continuity directory is not a directory")
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> [] in
  let managed_name name =
    match Filename.extension name with
    | ".json" ->
      let stem = Filename.remove_extension name in
      (match Agent_core_sha256.consistent_of_hex_opt stem with
       | Some digest -> String.equal stem (Agent_core_sha256.to_hex digest)
       | None -> false)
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
      | Yojson.Json_error detail -> raise (Continuity_unavailable detail) in
    let path = match json with
      | `Assoc fields ->
        (match List.assoc_opt "ledger_path" fields with
         | Some (`String path)
           when String.equal (ledger_dir_of_day_path path) ledger_dir
                && String.equal (continuity_path path) record_path -> path
         | _ -> raise (Continuity_unavailable "invalid continuity owner during retirement"))
      | _ -> raise (Continuity_unavailable "invalid continuity record during retirement") in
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
      transaction store (fun () ->
        with_stmt store.db ~operation:"invalidate ledger path"
          "DELETE FROM rows WHERE ledger_path = ?" (fun delete_rows ->
        with_stmt store.db ~operation:"invalidate ledger path"
          "DELETE FROM cursors WHERE ledger_path = ?" (fun delete_cursors ->
          List.fold_left
            (fun acc path ->
              let* () = acc in
              Hashtbl.remove store.observations path;
              Hashtbl.remove store.continuity_names path;
              reset_stmt delete_rows;
              let* () = bind_text store.db ~operation:"bind ledger path" delete_rows 1 path in
              let* () = step_done store.db ~operation:"invalidate ledger path" delete_rows in
              reset_stmt delete_cursors;
              let* () = bind_text store.db ~operation:"bind ledger path" delete_cursors 1 path in
              step_done store.db ~operation:"invalidate ledger path" delete_cursors)
            (Ok ()) stale_paths)))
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
        | exception Ledger_moved ->
          Hashtbl.remove store.observations path;
          raise Ledger_moved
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

(* Steps a statement over the six location columns. The query is newest
   first so a limit keeps the newest rows; the accumulator reverses it back
   to oldest first, which is the order the ledger readers return. *)
let collect_locations store stmt =
  let rec loop acc =
    match Sqlite3.step stmt with
    | Sqlite3.Rc.ROW ->
      if Sqlite3.column_count stmt <> 6 then
        Error "select rows: unexpected column types"
      else
        (match
           ( text_cell (Sqlite3.column stmt 0)
           , int_cell (Sqlite3.column stmt 1)
           , int_cell (Sqlite3.column stmt 2)
           , text_cell (Sqlite3.column stmt 3)
           , float_cell (Sqlite3.column stmt 4)
           , nullable_text_cell (Sqlite3.column stmt 5) )
         with
         | Some path, Some offset, Some length, Some keeper, Some ts, Some execution_id ->
           loop ((path, Int64.to_int offset, Int64.to_int length, keeper, ts,
                  execution_id) :: acc)
         | _ -> Error "select rows: unexpected column types")
    | Sqlite3.Rc.DONE -> Ok acc
    | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error store.db "select rows" rc)
  in
  loop []
;;

let select_with_stmt store stmt ~keeper_name ~n =
  let* () =
    match keeper_name with
    | Some name ->
      let* () = bind_text store.db ~operation:"bind select" stmt 1 name in
      bind_int store.db ~operation:"bind select" stmt 2 n
    | None -> bind_int store.db ~operation:"bind select" stmt 1 n
  in
  collect_locations store stmt
;;

let select_locations store ~keeper_name ~n =
  let filtered = Option.is_some keeper_name in
  with_stmt store.db ~operation:"select rows" (select_sql ~filtered) (fun stmt ->
    select_with_stmt store stmt ~keeper_name ~n)
;;

(* The oldest row the index still holds, across every Keeper: retention
   deletes whole day files for the ledger, not one Keeper's rows. *)
let select_oldest_ts store =
  with_stmt store.db ~operation:"select oldest row" "SELECT MIN(ts) FROM rows" (fun stmt ->
    match Sqlite3.step stmt with
    | Sqlite3.Rc.ROW ->
      (match Sqlite3.column stmt 0 with
       | Sqlite3.Data.FLOAT value -> Ok (Some value)
       | Sqlite3.Data.NULL -> Ok None
       | Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ ->
         Error "select oldest row: unexpected column type")
    | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.DONE | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error store.db "select oldest row" rc))
;;

let select_locations_between store ~keeper_name ~from ~until ~n =
  let filtered = Option.is_some keeper_name in
  with_stmt store.db ~operation:"select rows between" (select_between_sql ~filtered) (fun stmt ->
    let* () = bind_double store.db ~operation:"bind select between" stmt 1 from in
    let* () = bind_double store.db ~operation:"bind select between" stmt 2 until in
    let* () =
      match keeper_name with
      | Some name ->
        let* () = bind_text store.db ~operation:"bind select between" stmt 3 name in
        bind_int store.db ~operation:"bind select between" stmt 4 n
      | None -> bind_int store.db ~operation:"bind select between" stmt 3 n
    in
    collect_locations store stmt)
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
  with_stmt store.db ~operation:"select execution rows" sql
    (fun stmt ->
      let rec collect acc =
        match Sqlite3.step stmt with
        | Sqlite3.Rc.ROW ->
          if Sqlite3.column_count stmt <> 6 then
            Error "select execution rows: unexpected column types"
          else
            (match
               ( text_cell (Sqlite3.column stmt 0)
               , int_cell (Sqlite3.column stmt 1)
               , int_cell (Sqlite3.column stmt 2)
               , text_cell (Sqlite3.column stmt 3)
               , float_cell (Sqlite3.column stmt 4)
               , text_cell (Sqlite3.column stmt 5) )
             with
             | Some path, Some offset, Some length, Some keeper, Some ts, Some execution_id ->
               collect ((path, Int64.to_int offset, Int64.to_int length, keeper, ts,
                         Some execution_id) :: acc)
             | _ -> Error "select execution rows: unexpected column types")
        | Sqlite3.Rc.DONE -> Ok acc
        | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error store.db "select execution rows" rc)
      in
      let* batches =
        List.fold_left
          (fun acc execution_id ->
            let* batches = acc in
            reset_stmt stmt;
            let* () = bind_text store.db ~operation:"bind execution identity" stmt 1 keeper_name in
            let* () = bind_text store.db ~operation:"bind execution identity" stmt 2 execution_id in
            let* locations = collect [] in
            Ok (List.sort compare_execution_location locations :: batches))
          (Ok []) (List.sort_uniq String.compare identities)
      in
      Ok (List.concat (List.rev batches)))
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
  | exception ((Unix.Unix_error _ | Sys_error _ | Sqlite3.Error _) as exn) ->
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
          match project (fun () -> f location json) with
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

let rows_of_locations ~files locations = map_locations ~files ~f:(fun _ json -> Some json) locations

let with_index_opt ~on_scan ~store:ledger ~read =
  with_store (fun () ->
    let ledger_dir = Dated_jsonl.base_dir ledger in
    let attempt () =
      try
        let* store = get_store ~ledger_dir in
        (* Refresh only this ledger's directory listings. On a coarse clock a
           new segment can leave the directory stat unchanged, even before
           the first inspection of the new current file. *)
        let paths_now ~refresh =
          match
            Dated_jsonl.range_day_file_paths_result ~refresh ledger ~since:"1970-01-01"
              ~until:(Jsonl_writer.day_key ~ts:(Unix.gettimeofday ()))
          with
          | Ok paths -> Ok paths
          | Error (Dated_jsonl.Io_error
                    { operation = Dated_jsonl.Inspect | Dated_jsonl.List_directory; path; _ } as error) ->
            (match Unix.lstat path with
             | exception Unix.Unix_error (Unix.ENOENT, _, _) -> raise Ledger_moved
             | exception Unix.Unix_error _ -> Error (Dated_jsonl.read_error_to_string error)
             | (_ : Unix.stats) -> Error (Dated_jsonl.read_error_to_string error))
          | Error
              (( Dated_jsonl.Io_error { operation = Dated_jsonl.Open_file | Dated_jsonl.Read_file
                                | Dated_jsonl.Check_selection | Dated_jsonl.Check_terminator; _ }
               | Dated_jsonl.Invalid_offset _ | Dated_jsonl.Invalid_date_range _
               | Dated_jsonl.Not_a_directory _ | Dated_jsonl.Invalid_layout_entry _
               | Dated_jsonl.Non_regular_file _ ) as error) ->
            Error (Dated_jsonl.read_error_to_string error)
        in
        File_lock_eio.with_durable_lock
          ~lock_path:(Filename.concat ledger_dir ".continuity.lock") (fun () ->
            let advance_snapshot ~refresh =
              let* paths = paths_now ~refresh in
              let* cursors = read_cursors store in
              let expected_names =
                List.fold_left
                  (fun acc path -> String_set.add (continuity_filename_cached store path) acc)
                  String_set.empty
                  paths
              in
              retire_missing_continuities ~ledger_dir ~expected_names;
              let* files = advance store ~on_scan ~paths ~cursors in
              let reading = read ~files store in
              (* A previous read can finish after a rename and before the
                 writer recreates the current file. Every known inode may
                 still match, so only a fresh listing can reveal that name. *)
              let* after = paths_now ~refresh:true in
              if List.equal String.equal paths after then reading else raise Ledger_moved
            in
            (* Give a concurrent rotation a fresh snapshot. If that snapshot
               also moves, yield the shared lock and preserve the index. *)
            match advance_snapshot ~refresh:false with
            | result -> result
            | exception Ledger_moved ->
              (match advance_snapshot ~refresh:true with
               | result -> result
               | exception Ledger_moved ->
                 raise (Continuity_unavailable "ledger moved again during a fresh read")))
        |> Result.map_error File_lock_eio.durable_lock_error_to_string
        |> Result.join
      with
      | Sys_error detail -> Error ("read index: " ^ detail)
      | Unix.Unix_error (error, operation, path) ->
        Error (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error))
      | Sqlite3.Error detail -> Error ("read index: " ^ detail)
    in
    (* Rebuilding reads the whole ledger again while every other read waits
       for its turn, so each deletion says why. *)
    let discard ~because =
      Log.Keeper.warn "deleting tool-call read index %s to rebuild it from the ledger: %s"
        (database_path ~ledger_dir) because;
      drop_store ~ledger_dir;
      try Sys.remove (database_path ~ledger_dir) with Sys_error _ -> ()
    in
    try
      match attempt () with
      | Ok _ as result -> result
      | Error detail ->
        discard ~because:detail;
        match attempt () with
        | Ok _ as result -> result
        | Error detail as error -> discard ~because:detail; error
    with
    | Continuity_unavailable detail -> Error detail
    | Projection_raised (exn, trace) -> Printexc.raise_with_backtrace exn trace)
;;

let with_index ~store ~read = with_index_opt ~on_scan:None ~store ~read

let latest_by_keeper ~store ~keeper_names ~project =
  match List.sort_uniq String.compare keeper_names with
  | [] -> Ok (fun ~keeper_name:_ -> None)
  | names ->
    with_index ~store ~read:(fun ~files index ->
      with_stmt index.db ~operation:"select latest calls" (select_sql ~filtered:true)
        (fun stmt ->
          let rec collect rows = function
            | [] -> Ok (fun ~keeper_name -> String_map.find_opt keeper_name rows)
            | name :: rest ->
              reset_stmt stmt;
              let* locations = select_with_stmt index stmt ~keeper_name:(Some name) ~n:1 in
              let* values = map_locations ~files ~f:(fun _ row -> Some (project row)) locations in
              let rows = match values with
                | [] -> rows
                | value :: _ -> String_map.add name value rows
              in
              collect rows rest
          in
          collect String_map.empty names))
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
        let truncated = List.length locations > limit in
        let kept =
          match locations with
          | _oldest :: rest when truncated -> rest
          | _ :: _ | [] -> locations
        in
        let* entries = rows_of_locations ~files kept in
        Ok { entries; truncated; ledger_from })
;;

type span =
  { keeper_name : string
  ; from : float
  ; until : float
  }

(* SQLite reads a negative LIMIT as no limit. *)
let no_row_limit = -1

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
              ~f:(fun _ row ->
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
      let* _ = map_locations ~files ~f:(fun _ row ->
        accumulated := (let* value = !accumulated in f value row);
        None) locations in
      Ok !accumulated) in
    (* A caller's semantic refusal does not invalidate the source index. *)
    folded
;;

let addressed_rows ~store ~codebase ?keeper_name ~limit ~offset () =
  if limit <= 0 || offset < 0 then Error "invalid addressed-row pagination"
  else with_index ~store ~read:(fun ~files index ->
    let* invalid = single_int index.db ~operation:"check observation integrity"
        "SELECT EXISTS(SELECT 1 FROM rows WHERE observation_invalid = 1)" in
    let* ambiguous = single_int index.db ~operation:"check observation execution identity"
        "SELECT EXISTS(SELECT 1 FROM execution_identities WHERE row_count > 1)" in
    if invalid <> 0 then Error "canonical tool observation metadata is invalid"
    else if ambiguous <> 0 then Error "canonical tool observation execution identity is ambiguous"
    else
      let sql =
        "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
         FROM rows WHERE codebase = ?"
        ^ (match keeper_name with None -> "" | Some _ -> " AND keeper_name = ?")
        ^ " ORDER BY ts DESC, ledger_path DESC, ledger_offset DESC LIMIT ? OFFSET ?" in
      let* locations = with_stmt index.db ~operation:"select addressed observations" sql (fun stmt ->
        let* () = bind_text index.db ~operation:"bind observation query" stmt 1 codebase in
        let* next_idx =
          match keeper_name with
          | None -> Ok 2
          | Some name ->
            let* () = bind_text index.db ~operation:"bind observation query" stmt 2 name in
            Ok 3
        in
        let* () = bind_int index.db ~operation:"bind observation query" stmt next_idx limit in
        let* () = bind_int index.db ~operation:"bind observation query" stmt (next_idx + 1) offset in
        let rec loop acc =
          match Sqlite3.step stmt with
          | Sqlite3.Rc.ROW ->
            if Sqlite3.column_count stmt <> 6 then
              Error "addressed observation query has invalid columns"
            else
              (match
                 ( text_cell (Sqlite3.column stmt 0)
                 , int_cell (Sqlite3.column stmt 1)
                 , int_cell (Sqlite3.column stmt 2)
                 , text_cell (Sqlite3.column stmt 3)
                 , float_cell (Sqlite3.column stmt 4)
                 , text_cell (Sqlite3.column stmt 5) )
               with
               | Some path, Some offset, Some length, Some keeper, Some ts, Some execution ->
                 loop ((path, Int64.to_int offset, Int64.to_int length, keeper, ts, Some execution) :: acc)
               | _ -> Error "addressed observation query has invalid columns")
          | Sqlite3.Rc.DONE -> Ok (List.rev acc)
          | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error index.db "select addressed observations" rc)
        in
        loop []) in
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
    let* _ = map_locations ~files ~f:(fun _ row ->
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

let select_frontier store ~keeper_name =
  let sql =
    "SELECT r.ledger_path, c.device, c.inode, c.generation, MAX(r.ledger_offset) FROM rows r \
     JOIN cursors c ON c.ledger_path = r.ledger_path WHERE r.keeper_name = ? \
     GROUP BY r.ledger_path, c.device, c.inode, c.generation ORDER BY r.ledger_path" in
  with_stmt store.db ~operation:"select frontier" sql (fun stmt ->
    let* () = bind_text store.db ~operation:"bind frontier" stmt 1 keeper_name in
    let rec loop acc =
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW ->
        if Sqlite3.column_count stmt <> 5 then
          Error "select frontier: unexpected column types"
        else
          (match
             ( text_cell (Sqlite3.column stmt 0)
             , int_cell (Sqlite3.column stmt 1)
             , int_cell (Sqlite3.column stmt 2)
             , text_cell (Sqlite3.column stmt 3)
             , int_cell (Sqlite3.column stmt 4) )
           with
           | Some path, Some device, Some inode, Some generation, Some offset ->
             loop ({path; device = Int64.to_int device; inode = Int64.to_int inode;
               generation; offset = Int64.to_int offset} :: acc)
           | _ -> Error "select frontier: unexpected column types")
      | Sqlite3.Rc.DONE -> Ok (merge_frontiers [] acc)
      | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error store.db "select frontier" rc)
    in loop [])

let current_frontier ~store ~keeper_name =
  with_index ~store ~read:(fun ~files:_ index ->
    select_frontier index ~keeper_name)

let rows_after ~store ~keeper_name ~after ~project =
  with_index ~store ~read:(fun ~files index ->
    let* frontier = select_frontier index ~keeper_name in
    let sql =
      "SELECT ledger_path, ledger_offset, ledger_length, keeper_name, ts, execution_id \
       FROM rows WHERE keeper_name = ? AND ledger_path = ? AND ledger_offset > ? \
       AND ledger_offset <= ? ORDER BY ledger_offset DESC" in
    let* batches =
      with_stmt index.db ~operation:"select after frontier" sql (fun stmt ->
        List.fold_left (fun acc (head : position) ->
          let* batches = acc in
          let from = List.fold_left (fun offset (prior : position) ->
            if identity prior = identity head && prior.offset <= head.offset
            then max offset prior.offset else offset) (-1) after in
          reset_stmt stmt;
          let* () = bind_text index.db ~operation:"bind frontier range" stmt 1 keeper_name in
          let* () = bind_text index.db ~operation:"bind frontier range" stmt 2 head.path in
          let* () = bind_int index.db ~operation:"bind frontier range" stmt 3 from in
          let* () = bind_int index.db ~operation:"bind frontier range" stmt 4 head.offset in
          let rec loop acc =
            match Sqlite3.step stmt with
            | Sqlite3.Rc.ROW ->
              if Sqlite3.column_count stmt <> 6 then
                Error "select after frontier: unexpected column types"
              else
                (match
                   ( text_cell (Sqlite3.column stmt 0)
                   , int_cell (Sqlite3.column stmt 1)
                   , int_cell (Sqlite3.column stmt 2)
                   , text_cell (Sqlite3.column stmt 3)
                   , float_cell (Sqlite3.column stmt 4) )
                 with
                 | Some path, Some offset, Some length, Some keeper, Some ts ->
                   let* execution_id = match Sqlite3.column stmt 5 with
                     | Sqlite3.Data.TEXT value -> Ok (Some value)
                     | Sqlite3.Data.NULL -> Ok None
                     | Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.FLOAT _
                     | Sqlite3.Data.BLOB _ -> Error "select after frontier: invalid execution identity" in
                   loop ((path, Int64.to_int offset, Int64.to_int length, keeper, ts, execution_id) :: acc)
                 | _ -> Error "select after frontier: unexpected column types")
            | Sqlite3.Rc.DONE -> Ok (List.rev acc)
            | (Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _) as rc -> Error (sqlite_error index.db "select after frontier" rc)
          in
          let* locations = loop [] in
          let* positioned = map_locations ~files locations ~f:(fun (_, offset, _, _, _, _) row ->
            Option.map (fun value -> { position = {head with offset}; value }) (project row)) in
          Ok (positioned :: batches)) (Ok []) frontier) in
    let retained = List.filter (covers frontier) after in
    Ok {frontier; retained; rows = List.concat batches})
;;

module For_testing = struct
  let select_execution_sql = select_execution_sql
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
