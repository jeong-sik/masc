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

(* The extended code distinguishes failing syscalls that share IOERR. *)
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
  | Locked of string
  | Refused of string

let journal_pragma db sql =
  match Sqlite3.prepare db sql with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    Refused (sql ^ ": " ^ detail)
  | stmt ->
    let reply =
      match Sqlite3.step stmt with
      | rc when rc = Sqlite3.Rc.ROW -> Mode_in_force (Sqlite3.column_text stmt 0)
      | rc when rc = Sqlite3.Rc.BUSY -> Locked (failure db sql rc)
      | rc -> Refused (failure db sql rc)
      | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
        Refused (sql ^ ": " ^ detail)
    in
    let finalized = Sqlite3.finalize stmt in
    (match reply with
     | Mode_in_force _ when not (Sqlite3.Rc.is_success finalized) ->
       Refused (failure db sql finalized)
     | Mode_in_force _ | Locked _ | Refused _ -> reply)
;;

let lock_wait_ms db =
  let sql = "PRAGMA busy_timeout" in
  match Sqlite3.prepare db sql with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) -> Error (sql ^ ": " ^ detail)
  | stmt ->
    let answer =
      match Sqlite3.step stmt with
      | rc when rc = Sqlite3.Rc.ROW -> Ok (Sqlite3.column_int stmt 0)
      | rc -> Error (failure db sql rc)
      | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
        Error (sql ^ ": " ^ detail)
    in
    ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t);
    answer
;;

(* Between two questions while the file stays locked by a connection that is
   not writing: BEGIN IMMEDIATE does not wait for that one. *)
let ask_again_after_s = 0.01

(* The pragma that changes the mode reads the file first and only then takes the
   write lock, and SQLite does not wait for a lock it wants to raise: with
   another writer active the pragma answers BUSY at once, whatever busy_timeout
   says. BEGIN IMMEDIATE does wait, so that writer's end is awaited there. It is
   rolled back, because a COMMIT can itself be BUSY and leave the transaction
   open.

   A connection that only reads, or only holds a WAL file open, also makes the
   pragma BUSY and may stay for good. So one deadline covers every question, and
   each wait gets what is left of it. *)
let set_journal db journal =
  match lock_wait_ms db with
  | Error detail -> Error (Journal_pragma_failed detail)
  | Ok wait_ms ->
    let started = Mtime_clock.counter () in
    let left_ms () =
      wait_ms - int_of_float (Mtime.Span.to_float_ns (Mtime_clock.count started) /. 1e6)
    in
    let rec ask () =
      match journal_pragma db (journal_mode_sql journal) with
      | Mode_in_force reply -> confirm journal reply
      | Refused detail -> Error (Journal_pragma_failed detail)
      | Locked detail ->
        let left = left_ms () in
        if left <= 0
        then Error (Journal_pragma_failed detail)
        else (
          Sqlite3.busy_timeout db left;
          match
            Result.bind (exec db "BEGIN IMMEDIATE") (fun () -> exec db "ROLLBACK")
          with
          | Error detail -> Error (Journal_pragma_failed detail)
          | Ok () ->
            Thread.delay ask_again_after_s;
            Sqlite3.busy_timeout db (max 0 (left_ms ()));
            ask ())
    in
    Fun.protect ~finally:(fun () -> Sqlite3.busy_timeout db wait_ms) ask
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
