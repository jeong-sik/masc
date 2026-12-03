module Sql = Keeper_sqlite_observation_io

type t = { root : string; directory : string; database : string; memory_id : string }
type error = Invalid_id | Missing_version | Store_failure
type inventory = { selected_version_id : string option; versions : string list }

let ( let* ) = Result.bind
let empty = { selected_version_id = None; versions = [] }

let dirname = "memory-postcards"

let scope ~base_path ~keeper ~memory_id =
  if Keeper_config.validate_name keeper && Keeper_memory_os_types.is_memory_id memory_id
  then
    let root = Common.masc_dir_from_base_path ~base_path in
    let directory = Filename.concat (Filename.concat root dirname) keeper in
    Ok { root; directory; database = Filename.concat directory "editions.sqlite3"; memory_id }
  else Error Invalid_id

let is_version_id text =
  match Uuidm.of_string text with
  | Some id -> String.equal text (Uuidm.to_string id)
  | None -> false

let report ~operation ~detail =
  Log.Keeper.warn "memory postcard storage %s: %s" operation detail

let error ~operation ~detail =
  report ~operation ~detail;
  Store_failure

let exec db = Sql.exec ~error db ~operation:"execute postcard transaction"

let statement db sql values f =
  Sql.statement ~error ~on_cleanup:report db ~operation:"postcard statement" sql
    (fun stmt ->
      let* () = Sql.bind ~error db stmt values in
      f stmt)

let write db sql values =
  statement db sql values (fun stmt -> Sql.done_ ~error db stmt ~operation:"write postcard")

let rows scope db =
  let sql = {|SELECT v.version, s.version IS NOT NULL
              FROM versions v LEFT JOIN selection s
              ON s.memory = v.memory AND s.version = v.version
              WHERE v.memory = ? ORDER BY v.rowid|} in
  statement db sql [Sqlite3.Data.TEXT scope.memory_id] (fun stmt ->
    let rec next selected acc =
      match Sql.step stmt with
      | Row ->
        let id = Sqlite3.column_text stmt 0 in
        next (if Sqlite3.column_int stmt 1 = 1 then Some id else selected) (id :: acc)
      | Done -> Ok { selected_version_id = selected; versions = List.rev acc }
      | Failed rc -> Error (Sql.failure ~error db ~operation:"list postcard versions" rc)
    in
    next None [])

let schema = {|CREATE TABLE IF NOT EXISTS versions (
                 memory TEXT NOT NULL, version TEXT NOT NULL,
                 mime TEXT NOT NULL, image BLOB NOT NULL,
                 UNIQUE (memory, version));
               CREATE TABLE IF NOT EXISTS selection (
                 memory TEXT PRIMARY KEY NOT NULL, version TEXT NOT NULL,
                 FOREIGN KEY (memory, version) REFERENCES versions(memory, version));
               PRAGMA user_version = 1;|}

type access = Read | Generate | Select

(* The private directory also contains SQLite's rollback journal. No file in
   it is published by the attachment service. Keep SQLite's data fd entirely
   under SQLite control, including when checking whether the file exists. *)
let directory_present access ~private_dir directory =
  if access = Generate then (
    try
      Unix.mkdir directory 0o700;
      Keeper_fs_durable_directory.fsync_directory (Filename.dirname directory)
    with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  match Unix.lstat directory with
  | stat when stat.st_kind = S_DIR && stat.st_uid = Unix.geteuid ()
           && (not private_dir || stat.st_perm land 0o077 = 0) -> Ok true
  | _ -> Error Store_failure
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false

let database_present path =
  match Unix.lstat path with
  | stat when stat.st_kind = S_REG && stat.st_uid = Unix.geteuid () && stat.st_nlink = 1 ->
    Ok true
  | _ -> Error Store_failure
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false

let with_db scope access ~absent f =
  Eio_guard.run_in_systhread ~label:__FUNCTION__ (fun () ->
    try
      let* root = directory_present access ~private_dir:false scope.root in
      let* media = if root then directory_present access ~private_dir:true (Filename.dirname scope.directory) else Ok false in
      let* dir = if media then directory_present access ~private_dir:true scope.directory else Ok false in
      let* present = if dir then database_present scope.database else Ok false in
      if not present && access <> Generate then absent else
        let open_writer path =
          match access with
          | Generate -> Sqlite3.db_open path
          | Select | Read -> Sqlite3.db_open ~mode:`NO_CREATE path
        in
        let journal = Sqlite_file.Delete in
        Sql.with_database ~open_writer ~label:__FUNCTION__ ~before_open:(fun () -> Ok ())
          ~error ~on_cleanup:report ~close:Sqlite3.db_close ~journal
          ~create:(access <> Read) ~path:scope.database (fun db ->
            let* () =
              match access with
              | Read -> exec db "BEGIN"
              | Generate | Select ->
                let* () = exec db "PRAGMA busy_timeout=5000" in
                let* () = Sqlite_file.set_journal db journal
                  |> Result.map_error (fun reason -> error ~operation:"journal" ~detail:(Sqlite_file.journal_error_to_string reason)) in
                exec db "PRAGMA synchronous=EXTRA; PRAGMA foreign_keys=ON; BEGIN IMMEDIATE"
            in
            (* Closing a handle rolls back a transaction whose body failed. *)
            let* version = Sql.scalar ~error ~on_cleanup:report db "PRAGMA user_version" in
            let* result =
              match Sqlite3.Data.to_int64 version, access with
              | Some 1L, _ -> f db
              | Some 0L, Generate -> let* () = exec db schema in f db
              | Some 0L, (Read | Select) -> absent
              | _ -> Error Store_failure
            in
            let* () = exec db "COMMIT" in
            if access = Generate then Keeper_fs_durable_directory.fsync_directory scope.directory;
            Ok result)
    with
    | Sys_error detail | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error (error ~operation:"open" ~detail)
    | Unix.Unix_error (code, op, _) -> Error (error ~operation:op ~detail:(Unix.error_message code)))

let list scope = with_db scope Read ~absent:(Ok empty) (rows scope)

let add scope ~version_id ~mime_type ~bytes =
  if not (is_version_id version_id) then Error Invalid_id else
    with_db scope Generate ~absent:(Error Store_failure) (fun db ->
      let* () = write db
          {|INSERT INTO versions(memory,version,mime,image) VALUES (?,?,?,?)
            ON CONFLICT(memory,version) DO NOTHING|}
          Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id; TEXT mime_type; BLOB bytes] in
      rows scope db)

let select scope ~version_id =
  if not (is_version_id version_id) then Error Invalid_id else
    with_db scope Select ~absent:(Error Missing_version) (fun db ->
      let* () = write db
          {|INSERT INTO selection(memory,version)
            SELECT memory,version FROM versions WHERE memory=? AND version=?
            ON CONFLICT(memory) DO UPDATE SET version=excluded.version|}
          Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id] in
      if Sqlite3.changes db = 0 then Error Missing_version else rows scope db)

let image scope ~version_id =
  if not (is_version_id version_id) then Error Invalid_id else
    with_db scope Read ~absent:(Error Missing_version) (fun db ->
      statement db "SELECT mime,image FROM versions WHERE memory=? AND version=?"
        Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id] (fun stmt ->
          match Sql.step stmt with
          | Row -> Ok (Sqlite3.column_text stmt 0, Sqlite3.column_blob stmt 1)
          | Done -> Error Missing_version
          | Failed rc -> Error (Sql.failure ~error db ~operation:"read postcard image" rc)))
