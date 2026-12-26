module Db = Addon_database

type owner = Fiber of Eio.Private.Fiber_context.t | Thread of int

type t = {
  sql : Db.db;
  serial : Cross_context_mutex.t;
  owner : owner option Atomic.t;
}

type writing = { file : t; mutable over : bool }

open Result.Syntax

(* Everything but the tables SQLite keeps for itself. *)
let ours = "name NOT LIKE 'sqlite_%'"

type column = { table : string; name : string; shape : string; optional : bool }

let columns db =
  Db.rows db
    ("SELECT s.name, c.name, c.type || CASE c.\"notnull\" WHEN 1 THEN ' NOT NULL' ELSE '' END \
      || coalesce(' DEFAULT ' || c.dflt_value, '') || CASE c.pk WHEN 0 THEN '' ELSE ' KEY ' || c.pk END, \
      (c.\"notnull\" = 0 OR c.dflt_value IS NOT NULL) AND c.pk = 0 \
      FROM sqlite_schema s JOIN pragma_table_info(s.name) c WHERE s.type = 'table' AND s." ^ ours) []
    (fun row ->
      let* table = Db.text_at row 0 in
      let* name = Db.text_at row 1 in
      let* shape = Db.text_at row 2 in
      let* optional = Db.number_at row 3 in
      Ok { table; name; shape; optional = optional = 1 })

(* A definition without the line breaks and blanks it was written with. *)
let one_line text =
  String.map (function '\n' | '\t' | '\r' -> ' ' | c -> c) text
  |> String.split_on_char ' ' |> List.filter (fun word -> word <> "") |> String.concat " "

(* Indexes and triggers, by name. An index SQLite made for a key has no text. *)
let definitions db =
  Db.rows db ("SELECT name, sql FROM sqlite_schema WHERE type <> 'table' AND sql IS NOT NULL AND " ^ ours) []
    (fun row ->
      let* name = Db.text_at row 0 in
      let* sql = Db.text_at row 1 in
      Ok (name, one_line sql))

let has_tables db =
  let* counted = Db.rows db ("SELECT count(*) FROM sqlite_schema WHERE " ^ ours) [] (fun row -> Db.number_at row 0) in
  Result.map (fun count -> count > 0) (Db.only counted)

let refuse form = Printf.ksprintf (fun reason -> Error ("radio.sqlite3 is not of this station: " ^ reason)) form

let same_column there wanted =
  match List.find_opt (fun column -> column.table = wanted.table && column.name = wanted.name) there with
  | None -> refuse "%s has no %s" wanted.table wanted.name
  | Some column when column.shape = wanted.shape -> Ok ()
  | Some column -> refuse "%s.%s is %s, not %s" wanted.table wanted.name column.shape wanted.shape

let not_asked_for wanted column =
  let table = List.filter (fun other -> other.table = column.table) wanted in
  if column.optional || table = [] || List.exists (fun other -> other.name = column.name) table then Ok ()
  else refuse "%s.%s needs a value that this station does not know" column.table column.name

let same_definition there (name, sql) = match List.assoc_opt name there with
  | Some found when String.equal found sql -> Ok ()
  | Some _ -> refuse "%s is defined in another way" name
  | None -> refuse "%s is missing" name

(* What the schema makes is asked of SQLite, in a file of its own in memory. *)
let check db =
  Db.using (Sqlite3.db_open ":memory:") (fun fresh ->
    let* () = Db.run fresh Radio_store_ddl.text in
    let* wanted = columns fresh in
    let* there = columns db in
    let* () = Masc_result_list.iter (same_column there) wanted in
    let* () = Masc_result_list.iter (not_asked_for wanted) there in
    let* wanted = definitions fresh in
    let* there = definitions db in
    Masc_result_list.iter (same_definition there) wanted)

let only_for_us = 0o700
let file_only_for_us = 0o600
let of_others = 0o077

let folder path =
  (match Unix.mkdir path only_for_us with
   | () | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let there = Unix.lstat path in
  if there.st_kind = Unix.S_DIR && there.st_uid = Unix.geteuid () && there.st_perm land of_others = 0 then Ok ()
  else Error (path ^ " must be a folder that only its owner can use")

(* The station plays at once. *)
let first_rows =
  "INSERT OR IGNORE INTO meta(key, value) VALUES('mode', 'live')"

(* Whether the file has tables, which must then be those of this station. *)
let made db =
  let* made = has_tables db in
  if made then Result.map (fun () -> true) (check db) else Ok false

let prepare db =
  let* () = Sqlite_file.configure_lock_wait db in
  (* A file that is refused stays as it was, also its journal. *)
  let* (_ : bool) = made db in
  let* () = Result.map_error Sqlite_file.journal_error_to_string (Sqlite_file.set_journal db Sqlite_file.Wal) in
  let* () = Db.run db "PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON" in
  Db.within db "BEGIN IMMEDIATE" (fun db ->
    let* made = made db in
    let* () = if made then Ok () else Db.run db Radio_store_ddl.text in
    Db.run db first_rows)

(* A settings read can suspend after BEGIN. Other operations on this
   connection must wait until COMMIT or ROLLBACK, including ordinary
   reads outside a transaction. Queries made by the transaction itself
   already hold the connection. A fiber-local binding would be inherited
   by children and could let them see their parent's uncommitted rows. *)
let caller () =
  match Effect.perform Eio.Private.Effects.Get_context with
  | context -> Fiber context
  | exception Effect.Unhandled Eio.Private.Effects.Get_context -> Thread (Thread.id (Thread.self ()))

let owns who db = match who, Atomic.get db.owner with
  | Fiber current, Some (Fiber active) -> current == active
  | Thread current, Some (Thread active) -> Int.equal current active
  | Fiber _, (Some (Thread _) | None) | Thread _, (Some (Fiber _) | None) -> false

let using db work =
  let who = caller () in
  if owns who db then work db.sql
  else
    Cross_context_mutex.with_lock db.serial (fun () ->
      Atomic.set db.owner (Some who);
      Fun.protect ~finally:(fun () -> Atomic.set db.owner None) (fun () -> work db.sql))

let close_file db = ignore (Sqlite3.db_close db : bool)
let close db = using db close_file

let open_ ~state =
  Db.caught (fun () ->
    let* () = folder state in
    let path = Filename.concat state "radio.sqlite3" in
    (* SQLite would make the file with the permissions of any other. *)
    Unix.close (Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_CLOEXEC ] file_only_for_us);
    let db = Sqlite3.db_open path in
    match Db.caught (fun () -> prepare db) with
    | Ok () -> Ok { sql = db; serial = Cross_context_mutex.create (); owner = Atomic.make None }
    | Error _ as error -> close_file db; error)

let snapshot db act =
  using db (fun sql -> Db.caught (fun () -> Db.within sql "BEGIN" (fun _ -> act db)))

let transaction db act =
  using db (fun sql ->
    let writing = { file = db; over = false } in
    Fun.protect ~finally:(fun () -> writing.over <- true) (fun () ->
      Db.caught (fun () -> Db.within sql "BEGIN IMMEDIATE" (fun _ -> act writing))))

let reading writing = writing.file
let rows db sql values read = using db (fun file -> Db.caught (fun () -> Db.rows file sql values read))

let change writing sql values =
  if not (owns (caller ()) writing.file) then Error "a change belongs to the caller that opened its transaction"
  else if writing.over then Error "the transaction of this change is over"
  else Db.caught (fun () -> Db.change writing.file.sql sql values)

let fresh_id writing =
  Result.bind (rows (reading writing) "SELECT lower(hex(randomblob(32)))" [] (fun row -> Db.text_at row 0)) Db.only

let meta db key =
  let* found = rows db "SELECT value FROM meta WHERE key = ?" [ Db.text key ] (fun row -> Db.text_at row 0) in
  Ok (List.nth_opt found 0)

let set_meta db key value =
  Result.map ignore
    (change db "INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
       [ Db.text key; Db.text value ])
