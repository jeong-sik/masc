module Sql = Keeper_sqlite_observation_io

type collection = Postcards | Scenes
type t = { root : string; directory : string; database : string; memory_id : string; collection : collection }
type error = Invalid_id | Missing_version | Scene_retired | Store_failure
type inventory = { selected_version_id : string option; versions : string list }
type 'a generation = Available of 'a | Completed of inventory | Outcome_unknown

type reservation = { scope : t; version_id : string; attempt_id : string }

let ( let* ) = Result.bind
let empty = { selected_version_id = None; versions = [] }

let dirname = "memory-postcards"
let scenes_dirname = "memory-scenes"

let media_scope ~base_path ~keeper ~collection ~memory_id =
  let root = Common.masc_dir_from_base_path ~base_path in
  let name = match collection with Postcards -> dirname | Scenes -> scenes_dirname in
  let directory = Filename.concat (Filename.concat root name) keeper in
  { root; directory; database = Filename.concat directory "editions.sqlite3"; memory_id; collection }

let scope ~base_path ~keeper ~memory_id =
  if Keeper_config.validate_name keeper && Keeper_memory_os_types.is_memory_id memory_id
  then Ok (media_scope ~base_path ~keeper ~collection:Postcards ~memory_id)
  else Error Invalid_id

let is_scene_revision revision =
  String.length revision = 64 &&
  String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) revision

let scene_scope ~base_path ~keeper ~revision =
  if Keeper_config.validate_name keeper && is_scene_revision revision then
    let scope = media_scope ~base_path ~keeper ~collection:Scenes ~memory_id:revision in
    Ok (scope, Uuidm.(to_string (v5 ns_url revision)))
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
  let sql = {|SELECT v.version, s.version IS NOT NULL, length(v.image)
              FROM versions v LEFT JOIN selection s
              ON s.memory = v.memory AND s.version = v.version
              WHERE v.memory = ? ORDER BY v.rowid|} in
  statement db sql [Sqlite3.Data.TEXT scope.memory_id] (fun stmt ->
    let rec next selected acc =
      match Sql.step stmt with
      | Row when scope.collection = Scenes && Sqlite3.column_int stmt 2 = 0 -> Error Scene_retired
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
               |}

let reservation_schema =
  {|CREATE TABLE IF NOT EXISTS generation_reservations (
      memory TEXT NOT NULL, version TEXT NOT NULL, attempt TEXT NOT NULL,
      PRIMARY KEY (memory, version));
    PRAGMA user_version = 2;|}

type access = Read | Generate | Mutate
type schema_version = Legacy | With_reservations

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
          | Mutate | Read -> Sqlite3.db_open ~mode:`NO_CREATE path
        in
        let journal = Sqlite_file.Delete in
        Sql.with_database ~open_writer ~label:__FUNCTION__ ~before_open:(fun () -> Ok ())
          ~error ~on_cleanup:report ~close:Sqlite3.db_close ~journal
          ~create:(access <> Read) ~path:scope.database (fun db ->
            let* () =
              match access with
              | Read -> exec db "BEGIN"
              | Generate | Mutate ->
                let* () = exec db "PRAGMA busy_timeout=5000" in
                let* () = Sqlite_file.set_journal db journal
                  |> Result.map_error (fun reason -> error ~operation:"journal" ~detail:(Sqlite_file.journal_error_to_string reason)) in
                exec db "PRAGMA synchronous=EXTRA; PRAGMA foreign_keys=ON; BEGIN IMMEDIATE"
            in
            (* Closing a handle rolls back a transaction whose body failed. *)
            let* version = Sql.scalar ~error ~on_cleanup:report db "PRAGMA user_version" in
            let* result =
              match Sqlite3.Data.to_int64 version, access with
              | Some 2L, (Read | Generate | Mutate) -> f With_reservations db
              | Some 1L, Generate ->
                let* () = exec db reservation_schema in
                f With_reservations db
              | Some 1L, (Read | Mutate) -> f Legacy db
              | Some 0L, Generate ->
                let* () = exec db schema in
                let* () = exec db reservation_schema in
                f With_reservations db
              | Some 0L, (Read | Mutate) -> absent
              | (None | Some _), (Read | Generate | Mutate) -> Error Store_failure
            in
            let* () = exec db "COMMIT" in
            if access = Generate then Keeper_fs_durable_directory.fsync_directory scope.directory;
            Ok result)
    with
    | Sys_error detail | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error (error ~operation:"open" ~detail)
    | Unix.Unix_error (code, op, _) -> Error (error ~operation:op ~detail:(Unix.error_message code)))

let list scope = with_db scope Read ~absent:(Ok empty) (fun _ db -> rows scope db)

let version_values scope version_id = Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id]

let exists db sql values =
  statement db sql values (fun stmt ->
    match Sql.step stmt with
    | Row -> Ok (Sqlite3.column_int stmt 0 = 1)
    | Done -> Error Store_failure
    | Failed rc -> Error (Sql.failure ~error db ~operation:"inspect postcard generation" rc))

let generation scope ~version_id schema_version db =
  let values = version_values scope version_id in
  let* completed =
    exists db "SELECT EXISTS (SELECT 1 FROM versions WHERE memory=? AND version=?)" values
  in
  if completed then Result.map (fun gallery -> Completed gallery) (rows scope db)
  else
    match schema_version with
    | Legacy -> Ok (Available ())
    | With_reservations ->
      let* reserved =
        exists db
          "SELECT EXISTS (SELECT 1 FROM generation_reservations WHERE memory=? AND version=?)"
          values
      in
      Ok (if reserved then Outcome_unknown else Available ())

let generation_status scope ~version_id =
  if not (is_version_id version_id) then Error Invalid_id
  else with_db scope Read ~absent:(Ok (Available ())) (generation scope ~version_id)

let reserve scope ~version_id =
  if not (is_version_id version_id) then Error Invalid_id
  else
    with_db scope Generate ~absent:(Error Store_failure) (fun schema_version db ->
      match generation scope ~version_id schema_version db with
      | Error reason -> Error reason
      | Ok (Completed gallery) -> Ok (Completed gallery)
      | Ok Outcome_unknown -> Ok Outcome_unknown
      | Ok (Available ()) ->
        let attempt_id = Random_id.uuid_v7 () in
        let* () =
          write db "INSERT INTO generation_reservations(memory,version,attempt) VALUES (?,?,?)"
            Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id; TEXT attempt_id]
        in
        Ok (Available { scope; version_id; attempt_id }))

let retire db { scope; version_id; attempt_id } =
  let* () =
    write db "DELETE FROM generation_reservations WHERE memory=? AND version=? AND attempt=?"
      Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id; TEXT attempt_id]
  in
  if Sqlite3.changes db = 1 then Ok () else Error Store_failure

let with_reservation ({ scope; _ } as reservation) work =
  with_db scope Mutate ~absent:(Error Store_failure) (fun schema_version db ->
    match schema_version with
    | Legacy -> Error Store_failure
    | With_reservations ->
      let* () = retire db reservation in
      work db)

let release_before_dispatch reservation = with_reservation reservation (fun _ -> Ok ())

(* A zero-length scene blob records a successful dispatch whose raster has
   been evicted. A model image is always nonempty. Keep these receipts so a
   retry of the same moment cannot spend again. Postcards have their own DB. *)
let trim_scene_rasters db =
  let sql = {|WITH newest AS (
    SELECT rowid AS id, row_number() OVER by_age AS position,
           sum(length(image)) OVER by_age AS byte_count
    FROM versions WHERE length(image) > 0
    WINDOW by_age AS (ORDER BY rowid DESC ROWS UNBOUNDED PRECEDING)
  ) UPDATE versions SET image=x'' WHERE rowid IN
    (SELECT id FROM newest WHERE position > 1 AND (position > ? OR byte_count > ?))|} in
  write db sql Sqlite3.Data.[
    INT (Int64.of_int Attachment_store.default_ephemeral_max_entries);
    INT (Int64.of_int Attachment_store.default_ephemeral_max_bytes)]

let complete ({ scope; version_id; _ } as reservation) ~mime_type ~bytes =
  if scope.collection = Scenes && String.length bytes = 0 then Error Store_failure else
  with_reservation reservation (fun db ->
    let* () = write db "INSERT INTO versions(memory,version,mime,image) VALUES (?,?,?,?)"
        Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id; TEXT mime_type; BLOB bytes] in
    let* () = match scope.collection with Postcards -> Ok () | Scenes -> trim_scene_rasters db in
    rows scope db)

let select scope ~version_id =
  if not (is_version_id version_id) then Error Invalid_id else
    with_db scope Mutate ~absent:(Error Missing_version) (fun _ db ->
      let* () = write db
          {|INSERT INTO selection(memory,version)
            SELECT memory,version FROM versions WHERE memory=? AND version=?
            ON CONFLICT(memory) DO UPDATE SET version=excluded.version|}
          Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id] in
      if Sqlite3.changes db = 0 then Error Missing_version else rows scope db)

let image scope ~version_id =
  if not (is_version_id version_id) then Error Invalid_id else
    with_db scope Read ~absent:(Error Missing_version) (fun _ db ->
      statement db "SELECT mime,image FROM versions WHERE memory=? AND version=?"
        Sqlite3.Data.[TEXT scope.memory_id; TEXT version_id] (fun stmt ->
          match Sql.step stmt with
          | Row ->
            let image = Sqlite3.column_blob stmt 1 in
            if scope.collection = Scenes && String.length image = 0 then Error Scene_retired
            else Ok (Sqlite3.column_text stmt 0, image)
          | Done -> Error Missing_version
          | Failed rc -> Error (Sql.failure ~error db ~operation:"read postcard image" rc)))
