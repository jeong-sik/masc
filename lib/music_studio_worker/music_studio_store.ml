type db = Sqlite3.db
type value = Sqlite3.Data.t
type row = Sqlite3.Data.t array

let ( let* ) = Result.bind
let trouble db = Error (Sqlite3.errmsg db)
let went_well db rc = if Sqlite3.Rc.is_success rc then Ok () else trouble db
let run db sql = went_well db (Sqlite3.exec db sql)
let text value = Sqlite3.Data.TEXT value
let number value = Sqlite3.Data.INT (Int64.of_int value)
let real value = Sqlite3.Data.FLOAT value
let bytes value = Sqlite3.Data.BLOB value

let not_ours = Error "a record is not one that this worker wrote"
let at (row : row) column = if column < Array.length row then row.(column) else Sqlite3.Data.NONE

let text_at row column = match at row column with
  | Sqlite3.Data.TEXT value -> Ok value
  | NONE | NULL | INT _ | FLOAT _ | BLOB _ -> not_ours

let number_at row column = match at row column with
  | Sqlite3.Data.INT value -> Ok (Int64.to_int value)
  | NONE | NULL | TEXT _ | FLOAT _ | BLOB _ -> not_ours

let real_at row column = match at row column with
  | Sqlite3.Data.FLOAT value -> Ok value
  | NONE | NULL | TEXT _ | INT _ | BLOB _ -> not_ours

let bytes_at row column = match at row column with
  | Sqlite3.Data.BLOB value -> Ok value
  | NONE | NULL | TEXT _ | INT _ | FLOAT _ -> not_ours

let only = function [ row ] -> Ok row | [] | _ :: _ :: _ -> not_ours

let caught path act =
  let result = match act () with
    | result -> result
    | exception (Sqlite3.Error why | Sqlite3.SqliteError why | Sqlite3.DataTypeError why | Sqlite3.InternalError why) ->
      Error why
    | exception Unix.Unix_error (error, what, path) ->
      Error (Printf.sprintf "%s %s: %s" what path (Unix.error_message error))
    | exception Sys_error why -> Error why in
  Result.iter_error (fun why -> prerr_endline (Printf.sprintf "Music Studio cannot use %s: %s" path why)) result;
  result

let statement db sql values act =
  let statement = Sqlite3.prepare db sql in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize statement : Sqlite3.Rc.t)) (fun () ->
      let* () = went_well db (Sqlite3.bind_values statement values) in
      act statement)

let rows db sql values read =
  statement db sql values (fun statement ->
      let rec next found =
        let rc = Sqlite3.step statement in
        if rc = Sqlite3.Rc.DONE then Ok (List.rev found)
        else if rc <> Sqlite3.Rc.ROW then trouble db
        else
          let* row = read (Array.init (Sqlite3.data_count statement) (Sqlite3.column statement)) in
          next (row :: found) in
      next [])

let change db sql values =
  statement db sql values (fun statement ->
      if Sqlite3.step statement = Sqlite3.Rc.DONE then Ok (Sqlite3.changes db) else trouble db)

let within db start act =
  let* () = run db start in
  let kept = ref false in
  Fun.protect ~finally:(fun () -> if not !kept then ignore (Sqlite3.exec db "ROLLBACK" : Sqlite3.Rc.t)) (fun () ->
      let* value = act db in
      let* () = run db "COMMIT" in
      kept := true;
      Ok value)

let using db act = Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () -> act db)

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
