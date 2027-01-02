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
  | None when wanted.table = "tracks" && wanted.name = "youtube_credit_names" -> Ok ()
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

let folder_info path =
  let there = Unix.lstat path in
  if there.st_kind = Unix.S_DIR && there.st_uid = Unix.geteuid () && there.st_perm land of_others = 0 then Ok there
  else Error (path ^ " must be a folder that only its owner can use")

let check_folder path = Result.map ignore (folder_info path)

let folder validate path =
  (match Unix.mkdir path only_for_us with
   | () | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  validate path

(* The installer's data directory can already contain a public music
   library. Only its owner may write it. This is not the state directory. *)
let check_data path =
  let info = Unix.lstat path in
  if info.st_kind = Unix.S_DIR && info.st_uid = Unix.geteuid ()
     && info.st_perm land 0o022 = 0 then Ok ()
  else Error "The song data directory must be owned by the station and writable only by its owner"

let station_file = "radio.sqlite3"
let broadcast_file = "broadcast.sqlite3"
let notes_file = "song-notes.sqlite3"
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

let file_info path =
  let info = Unix.lstat path in
  (* Keep the access mode of existing station files in the private folder.
     A link must not redirect one file to the other's database. *)
  if info.st_kind = Unix.S_REG && info.st_uid = Unix.geteuid () then Ok info
  else Error (path ^ " must be a regular file owned by the station")

let check_file path = Result.map (Fun.const path) (file_info path)

let check_notes path =
  let* info = file_info path in
  if info.st_perm land 0o022 <> 0 || info.st_nlink <> 1 then
    Error "The song notes need a single link and only the station may write them"
  else Ok path

type location = State | Data

let private_file location state name =
  let* () = folder (match location with State -> check_folder | Data -> check_data) state in
  let path = Filename.concat state name in
  (match Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] file_only_for_us with
   | fd -> Unix.close fd
   | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  match location with State -> check_file path | Data -> check_notes path

let writer path setup =
  let db = Sqlite3.db_open ~mode:`NO_CREATE path in
  let close () = ignore (Sqlite3.db_close db : bool) in
  match Db.caught (fun () -> setup db) with
  | Ok () -> Ok db
  | Error _ as error -> close (); error
  | exception exn -> close (); raise exn

let open_file location ~state ~name ~schema ~initialize ~durable =
  Db.caught (fun () ->
    let* path = private_file location state name in
    writer path (fun db -> prepare db ~name ~schema ~initialize ~durable))

(* The owner has already opened its station. A failed recovery must not
   create a replacement database or commit initialization on its own. *)
let resume ~state =
  Db.caught (fun () ->
    let* () = check_folder state in
    let* path = check_file (Filename.concat state station_file) in
    writer path (fun db ->
      let* () = Sqlite_file.configure_lock_wait db in
      let* () = check db ~name:station_file ~schema:Radio_store_ddl.text in
      let* () = Db.run db "PRAGMA synchronous = FULL" in
      Db.run db "PRAGMA foreign_keys = ON"))

let station ~state ~durable =
  open_file State ~state ~name:station_file ~schema:Radio_store_ddl.text ~durable
    ~initialize:(fun db ->
      let* existing = columns db in
      let* () =
        if List.exists (fun column -> column.table = "tracks" && column.name = "youtube_credit_names") existing
        then Ok ()
        else Db.run db "ALTER TABLE tracks ADD COLUMN youtube_credit_names TEXT NOT NULL DEFAULT ''"
      in
      Db.run db first_rows)

let reader file path validate =
  let* db = Sqlite_file.open_reader file path in
  let close () = ignore (Sqlite3.db_close db : bool) in
  match Db.caught (fun () -> validate db) with
  | Ok () -> Ok db
  | Error _ as error -> close (); error
  | exception exn -> close (); raise exn

(* Readers of live databases must see the writer's committed WAL. *)
let live_reader path ~name ~schema =
  reader (Sqlite_file.Owned journal) path (fun db -> check db ~name ~schema)

let archive ~state =
  Db.caught (fun () ->
    let* () = check_folder state in
    let* path = check_file (Filename.concat state station_file) in
    live_reader path ~name:station_file ~schema:Radio_store_ddl.text)

let broadcast ~state =
  open_file State ~state ~name:broadcast_file ~schema:Radio_store_ddl.broadcast ~durable:true
    ~initialize:(fun _ -> Ok ())

let notes ~directory =
  open_file Data ~state:directory ~name:notes_file ~schema:Radio_store_ddl.notes ~durable:false
    ~initialize:(fun _ -> Ok ())

let notes_archive ~directory =
  Db.caught (fun () ->
    let* () = check_data directory in
    (* Only a missing directory entry is optional. A failure after the
       ownership check must reach the caller, even if the file vanished. *)
    match check_notes (Filename.concat directory notes_file) with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
    | checked ->
      let* path = checked in
      let+ db = live_reader path ~name:notes_file ~schema:Radio_store_ddl.notes in
      Some db)

(* The comparison reads two closed backups. Even a read-only SQLite
   connection may create a WAL index in a writable directory. Inspect the
   file format before SQLite sees either path, without opening a writer.
   https://www.sqlite.org/fileformat2.html#file_format_version_numbers *)
type copies = {
  named : string;
  state : string;
  folder : Unix.stats;
  station : Unix.stats;
  broadcast : Unix.stats;
}

let directory copies = copies.state

let same_entry (a : Unix.stats) (b : Unix.stats) =
  a.st_dev = b.st_dev && a.st_ino = b.st_ino && a.st_kind = b.st_kind
  && a.st_uid = b.st_uid && a.st_perm = b.st_perm

let verify_folder path expected =
  if same_entry expected (Unix.lstat path) then Ok ()
  else refuse "Offline radio directory changed: %s" path

let verify path expected now =
  if same_entry expected now && expected.st_nlink = now.st_nlink
     && expected.st_size = now.st_size && expected.st_mtime = now.st_mtime && expected.st_ctime = now.st_ctime
  then Ok () else refuse "Offline radio copy changed: %s" path

let no_sidecars path =
  let absent suffix =
    let sidecar = path ^ suffix in
    match Unix.lstat sidecar with
    | _ -> refuse "Offline radio copy has a SQLite sidecar: %s" sidecar
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok () in
  Masc_result_list.iter absent [ "-journal"; "-wal"; "-shm" ]

let rollback_header path channel =
  let signature = "SQLite format 3\000" in
  match In_channel.really_input_string channel (String.length signature) with
  | Some magic when String.equal magic signature ->
    (* The write and read versions are bytes 18 and 19 of the SQLite header. *)
    In_channel.seek channel 18L;
    let writing = In_channel.input_byte channel in
    let reading = In_channel.input_byte channel in
    (match writing, reading with
     | Some 1, Some 1 -> Ok ()
     | Some 2, Some 2 ->
       refuse "%s is in WAL mode. Provide a closed backup prepared with journal_mode=DELETE." path
     | Some _, Some _ -> refuse "Unsupported SQLite file format for the offline copy %s" path
     | None, _ | Some _, None -> refuse "Truncated SQLite header for the offline copy %s" path)
  | None | Some _ -> refuse "Invalid SQLite header for the offline copy %s" path

let copy state name =
  let path = Filename.concat state name in
  let* () = no_sidecars path in
  let* selected = file_info path in
  if selected.st_nlink <> 1 then refuse "Offline radio copy must have one link: %s" path
  else
    let fd = Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0 in
    let channel = match Unix.in_channel_of_descr fd with
      | channel -> channel
      | exception exn -> Unix.close fd; raise exn in
    Fun.protect ~finally:(fun () -> In_channel.close_noerr channel) (fun () ->
      let* () = verify path selected (Unix.fstat fd) in
      let* () = rollback_header path channel in
      let+ () = verify path selected (Unix.fstat fd) in
      selected)

let unchanged copies =
  Db.caught (fun () ->
    let file name expected =
      let path = Filename.concat copies.state name in
      let* () = no_sidecars path in
      verify path expected (Unix.lstat path) in
    let* () = verify_folder copies.named copies.folder in
    let* () = verify_folder copies.state copies.folder in
    let* () = file station_file copies.station in
    file broadcast_file copies.broadcast)

let copies ~state =
  Db.caught (fun () ->
    let* () = if String.equal state "" then Error "Missing offline radio directory" else Ok () in
    (* A trailing slash or dot must not hide a symbolic link from lstat. *)
    let root = if Filename.is_relative state then Sys.getcwd () else Filename.dir_sep in
    let named = List.fold_left (fun dir -> function
      | "" | "." -> dir
      | part -> Filename.concat dir part) root (String.split_on_char '/' state) in
    let* folder = folder_info named in
    let state = Unix.realpath named in
    let* () = verify_folder state folder in
    let* station = copy state station_file in
    let* broadcast = copy state broadcast_file in
    let pair = { named; state; folder; station; broadcast } in
    let+ () = unchanged pair in
    pair)

let broadcast_copy copies =
  let* () = unchanged copies in
  let path = Filename.concat copies.state broadcast_file in
  reader Sqlite_file.External path (fun db ->
    let* () = unchanged copies in
    let* () = Db.run db "PRAGMA temp_store=MEMORY" in
    let* () = Db.run db "PRAGMA query_only=ON" in
    let* () = check db ~name:broadcast_file ~schema:Radio_store_ddl.broadcast in
    unchanged copies)
