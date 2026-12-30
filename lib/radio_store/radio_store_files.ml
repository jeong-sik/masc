module Db = Addon_database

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

let refuse form = Printf.ksprintf Result.error form

let same_column there wanted =
  match List.find_opt (fun column -> column.table = wanted.table && column.name = wanted.name) there with
  | None when wanted.table = "tracks" && wanted.name = "youtube_explicit_credit" -> Ok ()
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
let check db ~name ~schema =
  Result.map_error (fun why -> name ^ " is not of this station: " ^ why) @@
  Db.using (Sqlite3.db_open ":memory:") (fun fresh ->
    let* () = Db.run fresh schema in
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

let check_folder path =
  let there = Unix.lstat path in
  if there.st_kind = Unix.S_DIR && there.st_uid = Unix.geteuid () && there.st_perm land of_others = 0 then Ok ()
  else Error (path ^ " must be a folder that only its owner can use")

let folder path =
  (match Unix.mkdir path only_for_us with
   | () | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  check_folder path

let station_file = "radio.sqlite3"
let journal = Sqlite_file.Wal

(* The station plays at once. *)
let first_rows =
  "INSERT OR IGNORE INTO meta(key, value) VALUES('mode', 'live')"

(* Whether the file has tables, which must then be those of this station. *)
let made db ~name ~schema =
  let* made = has_tables db in
  if made then Result.map (fun () -> true) (check db ~name ~schema) else Ok false

let prepare db ~name ~schema ~initialize ~durable =
  let* () = Sqlite_file.configure_lock_wait db in
  (* A file that is refused stays as it was, also its journal. *)
  let* (_ : bool) = made db ~name ~schema in
  let* () = Result.map_error Sqlite_file.journal_error_to_string (Sqlite_file.set_journal db journal) in
  let* () = Db.run db (if durable then "PRAGMA synchronous = FULL" else "PRAGMA synchronous = NORMAL") in
  let* () = Db.run db "PRAGMA foreign_keys = ON" in
  Db.within db "BEGIN IMMEDIATE" (fun db ->
    let* made = made db ~name ~schema in
    let* () = if made then Ok () else Db.run db schema in
    initialize db)

let check_file path =
  let info = Unix.lstat path in
  (* Keep the access mode of existing station files in the private folder.
     A link must not redirect one file to the other's database. *)
  if info.st_kind = Unix.S_REG && info.st_uid = Unix.geteuid () then Ok path
  else Error (path ^ " must be a regular file owned by the station")

let private_file state name =
  let path = Filename.concat state name in
  (match Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] file_only_for_us with
   | fd -> Unix.close fd
   | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  check_file path

let open_file ~state ~name ~schema ~initialize ~durable =
  Db.caught (fun () ->
    let* () = folder state in
    let* path = private_file state name in
    let db = Sqlite3.db_open ~mode:`NO_CREATE path in
    let close () = ignore (Sqlite3.db_close db : bool) in
    match Db.caught (fun () -> prepare db ~name ~schema ~initialize ~durable) with
    | Ok () -> Ok db
    | Error _ as error -> close (); error
    | exception exn -> close (); raise exn)

let station ~state ~durable =
  open_file ~state ~name:station_file ~schema:Radio_store_ddl.text ~durable
    ~initialize:(fun db ->
      let* existing = columns db in
      let* () =
        if List.exists (fun column -> column.table = "tracks" && column.name = "youtube_explicit_credit") existing
        then Ok ()
        else Db.run db "ALTER TABLE tracks ADD COLUMN youtube_explicit_credit INTEGER NOT NULL DEFAULT 0"
      in
      Db.run db first_rows)

(* The archive never initializes the station or takes its writer
   transaction. Read only the file the owner has already opened. *)
let archive ~state =
  Db.caught (fun () ->
    let* () = check_folder state in
    let* path = check_file (Filename.concat state station_file) in
    let* db = Sqlite_file.open_reader (Sqlite_file.Owned journal) path in
    let close () = ignore (Sqlite3.db_close db : bool) in
    match Db.caught (fun () -> check db ~name:station_file ~schema:Radio_store_ddl.text) with
    | Ok () -> Ok db
    | Error _ as error -> close (); error
    | exception exn -> close (); raise exn)

let broadcast ~state =
  open_file ~state ~name:"broadcast.sqlite3" ~schema:Radio_store_ddl.broadcast ~durable:true
    ~initialize:(fun _ -> Ok ())

let notes ~directory =
  open_file ~state:directory ~name:"song-notes.sqlite3" ~schema:Radio_store_ddl.notes ~durable:false
    ~initialize:(fun _ -> Ok ())
