open Alcotest

let with_temp_dir f =
  let root = Filename.temp_dir "masc-server-retention-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () -> f root)
;;

let exec_all path statements =
  let db = Sqlite3.db_open path in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       List.iter
         (fun sql ->
            match Sqlite3.exec db sql with
            | rc when Sqlite3.Rc.is_success rc -> ()
            | rc -> fail (Printf.sprintf "%s: %s" sql (Sqlite3.Rc.to_string rc)))
         statements)
;;

let pragma_int path sql =
  let db = Sqlite3.db_open ~mode:`READONLY path in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       let stmt = Sqlite3.prepare db sql in
       Fun.protect
         ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
         (fun () ->
            match Sqlite3.step stmt with
            | Sqlite3.Rc.ROW -> Sqlite3.column_int stmt 0
            | _ -> fail (Printf.sprintf "expected row from %s" sql)))
;;

let create_compaction_db_with_freelist path =
  exec_all
    path
    [ "PRAGMA auto_vacuum=INCREMENTAL;"
    ; "PRAGMA journal_mode=WAL;"
    ; "CREATE TABLE compaction_epochs (epoch_id INTEGER PRIMARY KEY, \
       frame TEXT NOT NULL CHECK (frame IN ('message_history', 'canonical_turns')), \
       anchor_json TEXT NOT NULL, trigger_json TEXT NOT NULL, previous_epoch_id INTEGER);"
    ; "PRAGMA user_version=1;"
    ; "CREATE TABLE scratch_pad (payload BLOB);"
    ; "WITH RECURSIVE cnt(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM cnt WHERE x<100) \
       INSERT INTO scratch_pad SELECT zeroblob(4096) FROM cnt;"
    ; "DELETE FROM scratch_pad;"
    ];
  let freelist = pragma_int path "PRAGMA freelist_count;" in
  check bool "created more than 64 freelist pages" true (freelist > 64);
  freelist
;;

let test_maintain_compaction_stores_skips_non_regular_and_empty_names () =
  with_temp_dir (fun root ->
    let base_path = Filename.concat root "workspace" in
    let outside_dir = Filename.concat root "outside" in
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    Fs_compat.mkdir_p keepers_dir;
    Fs_compat.mkdir_p outside_dir;
    let alpha_path = Filename.concat keepers_dir "alpha.compaction.db" in
    let zeta_path = Filename.concat keepers_dir "zeta.compaction.db" in
    let bare_path = Filename.concat keepers_dir ".compaction.db" in
    let outside_path = Filename.concat outside_dir "target.compaction.db" in
    let alpha_before = create_compaction_db_with_freelist alpha_path in
    let zeta_before = create_compaction_db_with_freelist zeta_path in
    let bare_before = create_compaction_db_with_freelist bare_path in
    let outside_before = create_compaction_db_with_freelist outside_path in
    Unix.symlink outside_path (Filename.concat keepers_dir "linked.compaction.db");
    let dir_path = Filename.concat keepers_dir "dir.compaction.db" in
    Unix.mkdir dir_path 0o755;
    Out_channel.with_open_bin (Filename.concat dir_path "marker") (fun oc ->
      output_string oc "keep");
    Server_retention.maintain_compaction_stores ~base_path;
    let alpha_after = pragma_int alpha_path "PRAGMA freelist_count;" in
    let zeta_after = pragma_int zeta_path "PRAGMA freelist_count;" in
    let bare_after = pragma_int bare_path "PRAGMA freelist_count;" in
    let outside_after = pragma_int outside_path "PRAGMA freelist_count;" in
    check bool "regular compaction DB is maintained" true (alpha_after <= alpha_before - 64);
    check bool "regular compaction DB after skipped entries is maintained" true
      (zeta_after <= zeta_before - 64);
    check int "symlink to compaction DB is skipped" outside_before outside_after;
    check int "bare .compaction.db with empty keeper name is skipped" bare_before bare_after;
    let dir_is_still_dir =
      match (Unix.lstat dir_path).Unix.st_kind with
      | Unix.S_DIR -> true
      | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> false
    in
    check bool "directory named *.compaction.db is skipped and untouched" true dir_is_still_dir)
;;

let test_maintain_compaction_stores_handles_missing_or_file_keepers_dir () =
  with_temp_dir (fun root ->
    let missing_base = Filename.concat root "missing-workspace" in
    Server_retention.maintain_compaction_stores ~base_path:missing_base;
    let file_base = Filename.concat root "file-workspace" in
    let keepers_path = Config_dir_resolver.keepers_dir_for_base_path ~base_path:file_base in
    Fs_compat.mkdir_p (Filename.dirname keepers_path);
    Out_channel.with_open_bin keepers_path (fun oc -> output_string oc "not a dir");
    Server_retention.maintain_compaction_stores ~base_path:file_base)
;;

let () =
  run "server retention"
    [ ( "compaction stores"
      , [ test_case "maintains regular DBs and skips symlinks, dirs, and bare suffix" `Quick
            test_maintain_compaction_stores_skips_non_regular_and_empty_names
        ; test_case "handles missing or non-directory keepers path" `Quick
            test_maintain_compaction_stores_handles_missing_or_file_keepers_dir
        ] )
    ]
