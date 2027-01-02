include Addon_database

open Result.Syntax

type t = { path : string; mutable made : bool }

let create ~state = { path = Filename.concat state "design-1.sqlite3"; made = false }

(* The rows of every table but [drawings] are facts that stay as they are.
   [drawings] can be emptied at any time: what is drawn follows from the words. *)
let tables = [
  "CREATE TABLE IF NOT EXISTS designs (name TEXT PRIMARY KEY, brief TEXT NOT NULL, lang TEXT NOT NULL, \
   frames TEXT NOT NULL, owner TEXT NOT NULL, at REAL NOT NULL) STRICT, WITHOUT ROWID";
  "CREATE TABLE IF NOT EXISTS readers (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, keeper TEXT NOT NULL, \
   enabled INTEGER NOT NULL, at REAL NOT NULL) STRICT";
  "CREATE INDEX IF NOT EXISTS readers_of ON readers(design, keeper, seq)";
  "CREATE TABLE IF NOT EXISTS projects (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, project TEXT, who TEXT, \
   at REAL NOT NULL) STRICT";
  "CREATE INDEX IF NOT EXISTS projects_of ON projects(design, seq)";
  "CREATE TABLE IF NOT EXISTS drafts (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, n INTEGER NOT NULL, \
   parent INTEGER, took TEXT NOT NULL, wears TEXT, words TEXT NOT NULL, frames TEXT NOT NULL, note TEXT NOT NULL, \
   change TEXT, who TEXT NOT NULL, call TEXT NOT NULL, at REAL NOT NULL, \
   UNIQUE (design, n), UNIQUE (design, who, call), CHECK ((parent IS NULL) = (change IS NULL))) STRICT";
  "CREATE TABLE IF NOT EXISTS imports (design TEXT NOT NULL, draft INTEGER NOT NULL, source TEXT NOT NULL, \
   bytes TEXT NOT NULL, told TEXT NOT NULL, lost TEXT NOT NULL, PRIMARY KEY (design, draft)) STRICT";
  "CREATE TABLE IF NOT EXISTS draft_links (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, draft INTEGER NOT NULL, \
   url TEXT, at REAL NOT NULL) STRICT";
  "CREATE INDEX IF NOT EXISTS draft_links_of ON draft_links(design, draft, seq)";
  "CREATE TABLE IF NOT EXISTS element_sources (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, draft INTEGER NOT NULL, \
   mark TEXT NOT NULL, view_url TEXT, behavior_url TEXT, at REAL NOT NULL) STRICT";
  "CREATE INDEX IF NOT EXISTS element_sources_of ON element_sources(design, draft, mark, seq)";
  "CREATE TABLE IF NOT EXISTS flows (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, draft INTEGER NOT NULL, \
   name TEXT NOT NULL, revision INTEGER NOT NULL, body TEXT NOT NULL, keeper TEXT, at REAL NOT NULL, \
   UNIQUE (design, draft, name, revision)) STRICT";
  "CREATE TABLE IF NOT EXISTS drawings (seq INTEGER PRIMARY KEY, what TEXT NOT NULL, made_by TEXT NOT NULL, \
   drawn TEXT NOT NULL, at REAL NOT NULL, UNIQUE (what, made_by)) STRICT";
  "CREATE TABLE IF NOT EXISTS rounds (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, round INTEGER NOT NULL, \
   ask TEXT NOT NULL UNIQUE, request TEXT NOT NULL, question TEXT NOT NULL, lot TEXT NOT NULL, differ TEXT NOT NULL, \
   shown TEXT NOT NULL, who TEXT NOT NULL, at REAL NOT NULL, UNIQUE (design, round)) STRICT";
  "CREATE TABLE IF NOT EXISTS round_decides (design TEXT NOT NULL, round INTEGER NOT NULL, decides TEXT NOT NULL, \
   PRIMARY KEY (design, round)) STRICT, WITHOUT ROWID";
  "CREATE TABLE IF NOT EXISTS round_because (design TEXT NOT NULL, round INTEGER NOT NULL, because TEXT NOT NULL, \
   PRIMARY KEY (design, round)) STRICT, WITHOUT ROWID";
  "CREATE TABLE IF NOT EXISTS taken_back (design TEXT NOT NULL, round INTEGER NOT NULL, why TEXT NOT NULL, \
   who TEXT NOT NULL, at REAL NOT NULL, PRIMARY KEY (design, round)) STRICT, WITHOUT ROWID";
  "CREATE TABLE IF NOT EXISTS picks (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, round INTEGER NOT NULL, \
   answer TEXT NOT NULL, draft INTEGER, because TEXT NOT NULL, words TEXT NOT NULL, who TEXT, at REAL NOT NULL, \
   UNIQUE (design, round), CHECK ((answer = 'this') = (draft IS NOT NULL))) STRICT";
  "CREATE TABLE IF NOT EXISTS pins (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, draft INTEGER NOT NULL, \
   frame TEXT NOT NULL, x INTEGER NOT NULL, y INTEGER NOT NULL, say TEXT NOT NULL, at REAL NOT NULL) STRICT";
  "CREATE INDEX IF NOT EXISTS pins_of ON pins(design, seq)";
  "CREATE TABLE IF NOT EXISTS pin_pictures (pin INTEGER PRIMARY KEY, picture TEXT NOT NULL) STRICT";
  "CREATE TABLE IF NOT EXISTS pin_levels (pin INTEGER PRIMARY KEY, mark TEXT NOT NULL) STRICT";
  "CREATE TABLE IF NOT EXISTS pin_writers (pin INTEGER PRIMARY KEY, keeper TEXT NOT NULL) STRICT";
  "CREATE TABLE IF NOT EXISTS pinned_on (pin INTEGER PRIMARY KEY, mark TEXT, words TEXT NOT NULL) STRICT";
  "CREATE TABLE IF NOT EXISTS unpinned (pin INTEGER PRIMARY KEY, at REAL NOT NULL) STRICT";
  "CREATE TABLE IF NOT EXISTS releases (seq INTEGER PRIMARY KEY, design TEXT NOT NULL, version TEXT NOT NULL, \
   draft INTEGER NOT NULL, kind TEXT NOT NULL, round INTEGER, note TEXT NOT NULL, tar TEXT NOT NULL, \
   bytes INTEGER NOT NULL, who TEXT NOT NULL, at REAL NOT NULL, UNIQUE (design, version)) STRICT" ]

let caught { path; made = _ } act =
  let result = Addon_database.caught act in
  Result.iter_error (fun why -> prerr_endline (Printf.sprintf "Design Studio cannot use %s: %s" path why)) result;
  result

let only_for_us = 0o600

let write store act =
  caught store (fun () ->
      let* () = Result.map_error Addon_records.Errors.message
          (Addon_records.Disk.make_directory ~fsync:Unix.fsync (Filename.dirname store.path)) in
      (* SQLite would make the file with the permissions of any other. *)
      Unix.close (Unix.openfile store.path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_CLOEXEC ] only_for_us);
      using (Sqlite3.db_open store.path) (fun db ->
          let* () = Sqlite_file.configure_lock_wait db in
          let* () = Result.map_error Sqlite_file.journal_error_to_string (Sqlite_file.set_journal db Sqlite_file.Wal) in
          let* () = run db "PRAGMA synchronous=FULL" in
          within db "BEGIN IMMEDIATE" (fun db ->
              let* () = List.fold_left (fun made table ->
                  let* () = made in
                  run db table) (Ok ()) tables in
              act db)))

let read store act =
  let* () = if store.made then Ok () else write store (fun _ -> Ok ()) in
  store.made <- true;
  caught store (fun () ->
      let* db = Sqlite_file.open_reader (Sqlite_file.Owned Sqlite_file.Wal) store.path in
      using db (fun db -> within db "BEGIN" act))

let first db sql values of_row =
  Result.map (function [] -> None | found :: _ -> Some found) (rows db sql values of_row)

let add db sql values = Result.map (fun (_ : int) -> ()) (change db sql values)
let json value = text (Yojson.Safe.to_string value)

let json_at shape row column =
  let* text = text_at row column in
  match Yojson.Safe.from_string text with
  | value -> Argument_shape.read shape "a record" value
  | exception Yojson.Json_error why -> Error why

let texts list = json (`List (List.map (fun text -> `String text) list))
let texts_at row column = json_at Argument_shape.(many any_text) row column
