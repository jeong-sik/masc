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
let text_or_null = function Some value -> text value | None -> Sqlite3.Data.NULL
let number_or_null = function Some value -> number value | None -> Sqlite3.Data.NULL

let not_ours = Error "a record is not one that this worker wrote"
let at (row : row) column = if column < Array.length row then row.(column) else Sqlite3.Data.NONE

let text_at row column = match at row column with
  | Sqlite3.Data.TEXT value -> Ok value
  | NONE | NULL | INT _ | FLOAT _ | BLOB _ -> not_ours

let text_or_null_at row column = match at row column with
  | Sqlite3.Data.TEXT value -> Ok (Some value)
  | NULL -> Ok None
  | NONE | INT _ | FLOAT _ | BLOB _ -> not_ours

let number_at row column = match at row column with
  | Sqlite3.Data.INT value -> Ok (Int64.to_int value)
  | NONE | NULL | TEXT _ | FLOAT _ | BLOB _ -> not_ours

let number_or_null_at row column = match at row column with
  | Sqlite3.Data.INT value -> Ok (Some (Int64.to_int value))
  | NULL -> Ok None
  | NONE | TEXT _ | FLOAT _ | BLOB _ -> not_ours

let real_at row column = match at row column with
  | Sqlite3.Data.FLOAT value -> Ok value
  | NONE | NULL | TEXT _ | INT _ | BLOB _ -> not_ours

let bytes_at row column = match at row column with
  | Sqlite3.Data.BLOB value -> Ok value
  | NONE | NULL | TEXT _ | INT _ | FLOAT _ -> not_ours

let only = function [ row ] -> Ok row | [] | _ :: _ :: _ -> not_ours

let caught act = match act () with
  | result -> result
  | exception (Sqlite3.Error why | Sqlite3.SqliteError why | Sqlite3.DataTypeError why | Sqlite3.InternalError why) ->
    Error why
  | exception Unix.Unix_error (error, what, path) ->
    Error (Printf.sprintf "%s %s: %s" what path (Unix.error_message error))
  | exception Sys_error why -> Error why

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
