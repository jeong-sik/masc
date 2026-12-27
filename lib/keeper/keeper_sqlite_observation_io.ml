let sqlite_error error db operation rc =
  error ~operation ~detail:(Sqlite3.Rc.to_string rc ^ ": " ^ Sqlite3.errmsg db)
type step = Row | Done | Failed of Sqlite3.Rc.t
let step stmt =
  let rc = Sqlite3.step stmt in
  if rc = Sqlite3.Rc.ROW then Row
  else if rc = Sqlite3.Rc.DONE then Done
  else Failed rc
let failure ~error db ~operation rc = sqlite_error error db operation rc
let done_ ~error db stmt ~operation =
  let rc = Sqlite3.step stmt in
  if rc = Sqlite3.Rc.DONE then Ok () else Error (sqlite_error error db operation rc)
let exec ~error db ~operation sql =
  match Sqlite3.exec db sql with
  | rc when Sqlite3.Rc.is_success rc -> Ok ()
  | rc -> Error (sqlite_error error db operation rc)
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) -> Error (error ~operation ~detail)
let prior_sqlite_error db =
  try
    let rc = Sqlite3.errcode db in
    if Sqlite3.Rc.is_success rc || rc = Sqlite3.Rc.ROW then None else Some rc
  with
  | Sqlite3.Error _ | Sqlite3.SqliteError _ -> None
let statement ~error ~on_cleanup db ~operation sql f =
  match Sqlite3.prepare db sql with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) -> Error (error ~operation ~detail)
  | stmt ->
      let prior_rc = ref None in
      Fun.protect ~finally:(fun () ->
        match Sqlite3.finalize stmt with
        | rc when Sqlite3.Rc.is_success rc -> ()
        | rc ->
            (* SQLite's sqlite3_finalize returns the same error code as the
               most recent failed step on the statement. Suppress the duplicate
               cleanup warning when the body already reported that code. *)
            (match !prior_rc with
             | Some prev when prev = rc -> ()
             | Some _ | None ->
                 on_cleanup ~operation:("finalize " ^ operation) ~detail:(Sqlite3.Rc.to_string rc))
        | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
            on_cleanup ~operation:("finalize " ^ operation) ~detail)
        (fun () ->
          match f stmt with
          | Ok _ as ok -> ok
          | Error _ as err ->
              prior_rc := prior_sqlite_error db;
              err
          | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
              prior_rc := prior_sqlite_error db;
              Error (error ~operation ~detail))
let bind_as ~error ~operation db stmt values =
  let rec loop index = function
    | [] -> Ok ()
    | value::rest ->
        let rc=Sqlite3.bind stmt index value in
        if Sqlite3.Rc.is_success rc then loop (index+1) rest
        else Error (sqlite_error error db operation rc) in
  loop 1 values
let bind ~error db stmt values = bind_as ~error ~operation:"bind" db stmt values
(* A read opens through Sqlite_file.open_reader with the
   journal the store's writer sets (#36195). *)
let with_database ?(open_writer = fun path -> Sqlite3.db_open path) ~label ~before_open ~error ~on_cleanup ~close ~journal ~create ~path f =
  Eio_guard.run_in_systhread ~label (fun () ->
    match before_open () with
    | Error error -> Error error
    | Ok () ->
    let opened =
      if create then Ok (open_writer path)
      else Sqlite_file.open_reader (Sqlite_file.Owned journal) path
        |> Result.map_error (fun detail -> error ~operation:"open reader" ~detail) in
    match opened with
    | Error failure -> Error failure
    | Ok db ->
    Fun.protect ~finally:(fun () ->
      (match close db with
       | true -> ()
       | false -> on_cleanup ~operation:"close" ~detail:"SQLite close failed"
       | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
           on_cleanup ~operation:"close" ~detail);
      ignore (Sys.opaque_identity db)) (fun () ->
        if create then Unix.chmod path 0o600;
        try f db with (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
          Error (error ~operation:"SQLite" ~detail)))
let commit ~error ~unconfirmed ~show_error ~commit db =
  match commit db with
  | rc when Sqlite3.Rc.is_success rc -> Ok ()
  | rc -> Error (unconfirmed (show_error (sqlite_error error db "commit" rc)))
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) -> Error (unconfirmed detail)
let scalar ~error ~on_cleanup db sql =
  statement ~error ~on_cleanup db ~operation:"scalar" sql (fun stmt ->
    match step stmt with
    | Row ->
        let value = Sqlite3.column stmt 0 in
        Result.map (fun () -> value) (done_ ~error db stmt ~operation:"scalar end")
    | Done -> Error (sqlite_error error db "scalar" Sqlite3.Rc.DONE)
    | Failed rc -> Error (sqlite_error error db "scalar" rc))

let companions_absent path =
  let rec check = function
    | [] -> Ok true
    | suffix :: rest ->
      (match Unix.lstat (path ^ suffix) with
       | _ -> Ok false
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check rest
       | exception Unix.Unix_error (code, fn, arg) ->
         Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)))
  in
  check
    [ Common.sqlite_journal_suffix
    ; Common.sqlite_wal_suffix
    ; Common.sqlite_shm_suffix
    ]
;;

module type Store_error = sig
  type t

  val sqlite : operation:string -> detail:string -> t
end

module Statements (E : Store_error) = struct
  open Result.Syntax

  let error = E.sqlite
  let failure db operation rc = sqlite_error error db operation rc
  let exec db operation sql = exec ~error db ~operation sql

  let with_statement db operation sql f =
    statement ~error ~on_cleanup:(fun ~operation:_ ~detail:_ -> ()) db ~operation sql f
  ;;

  let bind db operation stmt values = bind_as ~error ~operation db stmt values

  let table_exists db table_name =
    with_statement
      db
      "check_table"
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1 LIMIT 1"
      (fun stmt ->
         let* () = bind db "bind_table_name" stmt [ Sqlite3.Data.TEXT table_name ] in
         match step stmt with
         | Row -> Ok true
         | Done -> Ok false
         | Failed rc -> Error (failure db "check_table" rc))
  ;;

  let int64_pragma db name =
    let operation = "read_" ^ name in
    with_statement db operation ("PRAGMA " ^ name) (fun stmt ->
      match step stmt with
      | Row -> Ok (Sqlite3.column_int64 stmt 0)
      | Done -> Error (failure db operation Sqlite3.Rc.DONE)
      | Failed rc -> Error (failure db operation rc))
  ;;
end
