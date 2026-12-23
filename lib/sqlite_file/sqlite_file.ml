(* Storage-integrity boundary (#36195). Every reader of a
   file masc writes opens here. *)

type journal =
  | Wal
  | Delete

type t =
  | Owned of journal
  | External

type journal_error =
  | Journal_pragma_failed of string
  | Journal_kept of { requested : journal; reply : string }

let busy_timeout_ms = 5000

let journal_mode_sql = function
  | Wal -> "PRAGMA journal_mode=WAL"
  | Delete -> "PRAGMA journal_mode=DELETE"
;;

let journal_error_to_string = function
  | Journal_pragma_failed detail -> detail
  | Journal_kept { requested; reply } ->
    Printf.sprintf "%s: SQLite kept journal_mode=%s" (journal_mode_sql requested) reply
;;

let failure db operation rc =
  Printf.sprintf
    "%s: rc=%s extended_rc=%d detail=%s"
    operation
    (Sqlite3.Rc.to_string rc)
    (Sqlite3.extended_errcode_int db)
    (Sqlite3.errmsg db)
;;

(* PRAGMA journal_mode answers with the mode in force, in lower case. *)
let journal_of_reply reply =
  match String.lowercase_ascii reply with
  | "wal" -> Some Wal
  | "delete" -> Some Delete
  | _ -> None
;;

let confirm requested reply =
  match journal_of_reply reply, requested with
  | Some Wal, Wal | Some Delete, Delete -> Ok ()
  | Some Wal, Delete | Some Delete, Wal | None, (Wal | Delete) ->
    Error (Journal_kept { requested; reply })
;;

let exec db sql =
  match Sqlite3.exec db sql with
  | rc when Sqlite3.Rc.is_success rc -> Ok ()
  | rc -> Error (failure db sql rc)
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    Error (sql ^ ": " ^ detail)
;;

type pragma_reply =
  | Mode_in_force of string
  | Writer_active
  | Refused of string

let journal_pragma db sql =
  match Sqlite3.prepare db sql with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    Refused (sql ^ ": " ^ detail)
  | stmt ->
    let reply =
      match Sqlite3.step stmt with
      | rc when rc = Sqlite3.Rc.ROW -> Mode_in_force (Sqlite3.column_text stmt 0)
      | rc when rc = Sqlite3.Rc.BUSY -> Writer_active
      | rc -> Refused (failure db sql rc)
      | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
        Refused (sql ^ ": " ^ detail)
    in
    let finalized = Sqlite3.finalize stmt in
    (match reply with
     | Mode_in_force _ when not (Sqlite3.Rc.is_success finalized) ->
       Refused (failure db sql finalized)
     | Mode_in_force _ | Writer_active | Refused _ -> reply)
;;

(* The pragma that changes the mode reads the file first and only then takes the
   write lock, and SQLite does not wait for a lock it wants to raise: with
   another writer active the pragma answers BUSY at once, whatever busy_timeout
   says. BEGIN IMMEDIATE does wait, so that writer's end is awaited there. *)
let rec set_journal db journal =
  match journal_pragma db (journal_mode_sql journal) with
  | Mode_in_force reply -> confirm journal reply
  | Refused detail -> Error (Journal_pragma_failed detail)
  | Writer_active ->
    (match Result.bind (exec db "BEGIN IMMEDIATE") (fun () -> exec db "COMMIT") with
     | Ok () -> set_journal db journal
     | Error detail -> Error (Journal_pragma_failed detail))
;;

let open_mode = function
  | Owned Delete -> `NO_CREATE
  | Owned Wal | External -> `READONLY
;;

let configure_lock_wait db =
  match Sqlite3.busy_timeout db busy_timeout_ms with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    Error ("busy_timeout: " ^ detail)
  | () -> Ok ()
;;

let setup db file =
  match configure_lock_wait db with
  | Error _ as error -> error
  | Ok () ->
    (match file with
     | Owned Delete -> exec db "PRAGMA query_only=1"
     | Owned Wal | External -> Ok ())
;;

let open_reader file path =
  match Sqlite3.db_open ~mode:(open_mode file) path with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) -> Error detail
  | db ->
    let close () = ignore (Sqlite3.db_close db : bool) in
    (match setup db file with
     | Ok () -> Ok db
     | Error _ as error ->
       close ();
       error)
;;
