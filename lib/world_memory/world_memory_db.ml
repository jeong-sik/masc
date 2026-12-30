open Result.Syntax

type error =
  | Db_unavailable of string
  | Invalid_state of string

let error_to_string = function
  | Db_unavailable detail -> "world_memory_db_unavailable: " ^ detail
  | Invalid_state detail -> "world_memory_invalid_state: " ^ detail
;;

let invalid answer = Result.map_error (fun detail -> Invalid_state detail) answer
let unavailable answer = Result.map_error (fun detail -> Db_unavailable detail) answer
let database_filename = Masc_entry.(name World_memory_db)

let db_path ~base_path =
  Filename.concat (Filename.concat base_path Common.masc_dirname) database_filename
;;

let commits : (string -> unit) Subscriber_list.t = Subscriber_list.create ()

let subscribe_commits ~base_path changed =
  let path = db_path ~base_path in
  Subscriber_list.add commits (fun written -> if String.equal path written then changed ())
;;

let regular_nonempty_file path =
  match Unix.lstat path with
  | st -> st.Unix.st_kind = Unix.S_REG && st.Unix.st_size > 0
  | exception Unix.Unix_error _ -> false
;;

type presence =
  | Absent
  | Present
  | Unreadable of string

(* A database may have data in its journal before the first checkpoint. *)
let has_data path file =
  Sqlite_database_file.size file > 0
  || regular_nonempty_file (path ^ "-wal")
  || regular_nonempty_file (path ^ "-journal")
;;

let presence ~base_path =
  let path = db_path ~base_path in
  match Sqlite_database_file.inspect ~follow:false path with
  | Ok (Some file) when has_data path file -> Present
  | Ok (Some _ | None) -> Absent
  | Error detail -> Unreadable detail
;;

module Sql = Sqlite_statement.Make (struct
    type t = error

    let sqlite ~operation ~detail = Db_unavailable (operation ^ ": " ^ detail)
  end)

let int number = Sqlite3.Data.INT (Int64.of_int number)

(* The writer creates this file with this journal and readers open it with it. *)
let journal = Sqlite_file.Wal

let search_schema =
  {|CREATE VIRTUAL TABLE IF NOT EXISTS world_memory_fts USING
      fts5(entry_type UNINDEXED, target_id UNINDEXED, title, body, facets, tokenize='trigram');|}
;;

let schema =
  {|CREATE TABLE IF NOT EXISTS world_meta (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      next_seq INTEGER NOT NULL
    );
    INSERT OR IGNORE INTO world_meta(id, next_seq) VALUES (1, 1);
    CREATE TABLE IF NOT EXISTS world_facts (
      fact_id TEXT PRIMARY KEY,
      claim TEXT NOT NULL,
      category TEXT NOT NULL,
      facets_json TEXT NOT NULL,
      scope TEXT NOT NULL,
      provenance_json TEXT NOT NULL,
      lifecycle TEXT NOT NULL,
      revision INTEGER NOT NULL,
      created_seq INTEGER NOT NULL,
      updated_seq INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_world_facts_updated_seq ON world_facts(updated_seq);
    CREATE TABLE IF NOT EXISTS world_edges (
      from_fact_id TEXT NOT NULL,
      to_fact_id TEXT NOT NULL,
      kind TEXT NOT NULL,
      reason TEXT NOT NULL,
      created_seq INTEGER NOT NULL,
      PRIMARY KEY (from_fact_id, to_fact_id, kind),
      FOREIGN KEY (from_fact_id) REFERENCES world_facts(fact_id),
      FOREIGN KEY (to_fact_id) REFERENCES world_facts(fact_id)
    );
    CREATE INDEX IF NOT EXISTS idx_world_edges_to_fact ON world_edges(to_fact_id);
    CREATE INDEX IF NOT EXISTS idx_world_edges_created_seq ON world_edges(created_seq);
    CREATE TABLE IF NOT EXISTS world_index (
      entry_id TEXT PRIMARY KEY,
      kind TEXT NOT NULL,
      title TEXT NOT NULL,
      uri TEXT NOT NULL,
      summary TEXT NOT NULL,
      facets_json TEXT NOT NULL,
      sha256 TEXT,
      updated_seq INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS world_digests (
      digest_revision INTEGER PRIMARY KEY,
      digest_sha256 TEXT NOT NULL,
      fact_count INTEGER NOT NULL,
      canonical_count INTEGER NOT NULL,
      wiki_count INTEGER NOT NULL,
      artifact_count INTEGER NOT NULL,
      resource_count INTEGER NOT NULL,
      rendered TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS world_change_log (
      seq INTEGER PRIMARY KEY,
      kind TEXT NOT NULL,
      target_id TEXT NOT NULL,
      summary TEXT NOT NULL,
      actor TEXT NOT NULL,
      recorded_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS world_change_log_target_seq
      ON world_change_log(target_id, seq);
    CREATE TABLE IF NOT EXISTS world_change_evidence (
      seq INTEGER PRIMARY KEY REFERENCES world_change_log(seq) ON DELETE CASCADE,
      evidence TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS world_fact_history (
      fact_id TEXT NOT NULL,
      seq INTEGER NOT NULL,
      revision INTEGER NOT NULL,
      claim TEXT NOT NULL,
      scope TEXT NOT NULL,
      previous_scope TEXT,
      lifecycle TEXT NOT NULL,
      action TEXT NOT NULL,
      actor TEXT NOT NULL,
      recorded_at REAL NOT NULL,
      writer_keeper_id TEXT,
      PRIMARY KEY(fact_id, seq),
      UNIQUE(fact_id, revision)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS world_fact_promotion_sources (
      fact_id TEXT NOT NULL,
      seq INTEGER NOT NULL,
      receipt TEXT NOT NULL,
      PRIMARY KEY(fact_id, seq),
      FOREIGN KEY(fact_id, seq) REFERENCES world_fact_history(fact_id, seq)
        ON DELETE CASCADE
    ) WITHOUT ROWID;|}
  ^ search_schema
;;

(* One transaction makes every table, so the last one stands for all. *)
let has_schema db = Sql.table_exists db "world_memory_fts"

let require_schema db =
  let* ready = has_schema db in
  if ready then Ok () else Error (Invalid_state "world memory schema is not initialized")
;;

(* Two processes can find the file without a schema. The second one waits for
   the first one's transaction and finds every table there. *)
let create_schema db =
  let* () =
    Sqlite_file.set_journal db journal
    |> Result.map_error (fun error ->
      Db_unavailable ("set journal_mode: " ^ Sqlite_file.journal_error_to_string error))
  in
  Sql.transaction db Sqlite_statement.Write (fun () ->
    Sql.exec db ~operation:"create the schema" schema)
;;

let with_connection db body =
  Fun.protect
    ~finally:(fun () ->
      try ignore (Sqlite3.db_close db : bool) with
      | Sqlite3.Error _ -> ())
    (fun () -> body db)
;;

let with_search_table body =
  match Sqlite3.db_open ":memory:" with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) -> Error (Db_unavailable detail)
  | db ->
    with_connection db (fun db ->
      let* () = Sql.exec db ~operation:"create reader search table" search_schema in
      body db)
;;

let read ~base_path body =
  match presence ~base_path with
  | Unreadable detail -> Error (Db_unavailable detail)
  | Absent -> Ok None
  | Present ->
    let* db = Sqlite_file.open_reader (Sqlite_file.Owned journal) (db_path ~base_path) |> unavailable in
    with_connection db (fun db ->
      let* () = require_schema db in
      let+ value = Sql.transaction db Sqlite_statement.Read (fun () -> body db) in
      Some value)
;;

let write_transaction path ~without_schema body =
  match Sqlite3.db_open ~mode:`NO_CREATE path with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) -> Error (Db_unavailable detail)
  | db ->
    let+ value =
      with_connection db (fun db ->
        let* () = Sqlite_file.configure_lock_wait db |> unavailable in
        let* () =
          Sql.exec db ~operation:"set the writer's options"
            "PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;"
        in
        let* ready = has_schema db in
        let* () = if ready then Ok () else without_schema db in
        Sql.transaction db Sqlite_statement.Write (fun () -> body db))
    in
    Subscriber_list.notify commits ~name:"World memory commit" (fun tell -> tell path);
    value
;;

let update ~base_path ~now ~actor body =
  let* () = World_memory_write.event ~now ~actor |> invalid in
  match presence ~base_path with
  | Unreadable detail -> Error (Db_unavailable detail)
  | Absent -> Ok None
  | Present ->
    let+ value = write_transaction (db_path ~base_path) ~without_schema:require_schema body in
    Some value
;;

let make_private_file path =
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Db_unavailable (Printexc.to_string exn))
  | () ->
    (match
       Unix.openfile path [ Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC ] 0o600
     with
     | fd ->
       Unix.close fd;
       Ok ()
     | exception Unix.Unix_error (Unix.EEXIST, _, _) -> Ok ()
     | exception Unix.Unix_error (code, fn, arg) ->
       Error (Db_unavailable (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))))
;;

let write ~base_path ~now ~actor body =
  let* () = World_memory_write.event ~now ~actor |> invalid in
  match presence ~base_path with
  | Unreadable detail -> Error (Db_unavailable detail)
  | Absent | Present ->
    let path = db_path ~base_path in
    let* () = make_private_file path in
    write_transaction path ~without_schema:create_schema body
;;

let cursor db =
  Sql.int64 db ~operation:"read the next sequence" "SELECT next_seq FROM world_meta WHERE id = 1"
  |> Result.map Int64.to_int
;;

let next_seq db =
  let* seq = cursor db in
  let+ () =
    Sql.run db ~operation:"take the next sequence"
      "UPDATE world_meta SET next_seq = next_seq + 1 WHERE id = 1" []
  in
  seq
;;

let cached_reader ~load ~cacheable =
  let cache =
    Sqlite_read_cache.create ~storage:(Sqlite_file.Owned journal)
      ~capacity:16 ~max_idle_per_path:1 ~configure:ignore
  in
  let load ~file:_ db =
    let+ value =
      Sql.transaction db Sqlite_statement.Read (fun () ->
        let* () = require_schema db in
        load db)
    in
    value, cacheable value
  in
  fun ~base_path ->
    let path = db_path ~base_path in
    Sqlite_read_cache.read cache ~path ~follow:false ~present:(has_data path)
      ~key:() ~valid:(Fun.const true) ~cacheable:snd
      ~error:(fun detail -> Db_unavailable detail) ~load
    |> Result.map (Option.map fst)
;;
