include Addon_database

let ( let* ) = Result.bind

let caught path act =
  let result = Addon_database.caught act in
  Result.iter_error (fun why -> prerr_endline (Printf.sprintf "Music Studio cannot use %s: %s" path why)) result;
  result

(* A writer makes the file first and its tables after it. *)
let has_tables db =
  let* counted = rows db "SELECT COUNT(*) FROM sqlite_master" [] (fun row -> number_at row 0) in
  Result.map (fun count -> count > 0) (only counted)

let read path act =
  caught path (fun () -> match Unix.stat path with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
      | _ ->
        let* db = Sqlite_file.open_reader (Sqlite_file.Owned Sqlite_file.Wal) path in
        using db (fun db -> within db "BEGIN" (fun db ->
            let* made = has_tables db in
            if made then Result.map Option.some (act db) else Ok None)))

let only_for_us = 0o700
let file_only_for_us = 0o600

let rec folder path =
  if not (Sys.file_exists path) then begin
    folder (Filename.dirname path);
    match Unix.mkdir path only_for_us with
    | () | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write path ~tables act =
  caught path (fun () ->
      folder (Filename.dirname path);
      (* SQLite would make the file with the permissions of any other. *)
      Unix.close (Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_CLOEXEC ] file_only_for_us);
      using (Sqlite3.db_open path) (fun db ->
          let* () = Sqlite_file.configure_lock_wait db in
          let* () = Result.map_error Sqlite_file.journal_error_to_string (Sqlite_file.set_journal db Sqlite_file.Wal) in
          let* () = run db "PRAGMA synchronous=NORMAL" in
          within db "BEGIN IMMEDIATE" (fun db ->
              let* () = List.fold_left (fun made table ->
                  let* () = made in
                  run db table) (Ok ()) tables in
              act db)))
