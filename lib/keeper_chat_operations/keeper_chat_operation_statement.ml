module Transaction = Keeper_chat_operation_transaction
open Keeper_chat_operation_store_error

let sqlite_error = Transaction.sqlite_error

let exec db ~operation sql =
  Transaction.exec db ~operation ~error:(fun detail -> Store_unavailable detail) sql
;;

let prepare db ~operation sql =
  try Ok (Sqlite3.prepare db sql) with
  | Sqlite3.Error detail -> Error (Store_unavailable (operation ^ ": " ^ detail))
;;

let finalize db stmt result =
  let cleanup =
    try
      let rc = Sqlite3.finalize stmt in
      if Sqlite3.Rc.is_success rc
      then Ok ()
      else Error (Store_unavailable (sqlite_error db "finalize statement" rc))
    with
    | Sqlite3.Error detail ->
      Error (Store_unavailable ("finalize statement: " ^ detail))
  in
  match result, cleanup with
  | Ok value, Ok () -> Ok value
  | Error _ as error, Ok () -> error
  | Ok _, (Error _ as error) -> error
  | Error first, Error second ->
    Error (Store_unavailable (Keeper_chat_operation_store_error.to_string first ^ "; " ^ Keeper_chat_operation_store_error.to_string second))
;;

let with_statement db ~operation sql f =
  match prepare db ~operation sql with
  | Error _ as error -> error
  | Ok stmt ->
    (match f stmt with
     | result -> finalize db stmt result
     | exception Sqlite3.Error detail ->
       finalize db stmt (Error (Store_unavailable (operation ^ ": " ^ detail)))
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       (try ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t) with
        | Sqlite3.Error _ -> ());
       Printexc.raise_with_backtrace exn backtrace)
;;

let bind db stmt ~operation index data =
  let rc = Sqlite3.bind stmt index data in
  if Sqlite3.Rc.is_success rc
  then Ok ()
  else Error (Store_unavailable (sqlite_error db operation rc))
;;

let expect_done db stmt ~operation =
  let rc = Sqlite3.step stmt in
  if rc = Sqlite3.Rc.DONE
  then Ok ()
  else Error (Store_unavailable (sqlite_error db operation rc))
;;


let bind_text db stmt ~operation index value =
  bind db stmt ~operation index (Sqlite3.Data.TEXT value)
;;

let bind_int64 db stmt ~operation index value =
  bind db stmt ~operation index (Sqlite3.Data.INT value)
;;

let bind_float db stmt ~operation index value =
  bind db stmt ~operation index (Sqlite3.Data.FLOAT value)
;;

let bind_optional_text db stmt ~operation index = function
  | None -> bind db stmt ~operation index Sqlite3.Data.NULL
  | Some value -> bind_text db stmt ~operation index value
;;

let single_int64 db ~operation sql =
  with_statement db ~operation sql (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc <> Sqlite3.Rc.ROW
    then Error (Store_unavailable (sqlite_error db operation rc))
    else
      let value = Sqlite3.column_int64 stmt 0 in
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.DONE
      then Ok value
      else Error (Store_unavailable (sqlite_error db (operation ^ " completion") rc)))
;;

let single_text db ~operation sql =
  with_statement db ~operation sql (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc <> Sqlite3.Rc.ROW
    then Error (Store_unavailable (sqlite_error db operation rc))
    else
      let value = Sqlite3.column_text stmt 0 in
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.DONE
      then Ok value
      else Error (Store_unavailable (sqlite_error db (operation ^ " completion") rc)))
;;
