open Result.Syntax

(* The extended code distinguishes failing syscalls that share IOERR. *)
let sqlite_error db operation rc =
  Printf.sprintf "%s: rc=%s extended_rc=%d detail=%s"
    operation (Sqlite3.Rc.to_string rc) (Sqlite3.extended_errcode_int db) (Sqlite3.errmsg db)

let exec_with_error db ~operation ~error sql =
  let rc = Sqlite3.exec db sql in
  if Sqlite3.Rc.is_success rc then Ok () else Error (error (sqlite_error db operation rc))

let exec db ~operation sql =
  exec_with_error db ~operation ~error:(fun detail -> Store_error.Store_unavailable detail) sql

type commit_fault = Fail_before_commit | Fail_after_commit
let next_commit_fault : commit_fault option Atomic.t = Atomic.make None
let fail_next_commit fault = Atomic.set next_commit_fault (Some fault)
let clear_commit_fault () = Atomic.set next_commit_fault None

let commit db ~error =
  let commit_sql () = exec_with_error db ~operation:"commit operation transaction" ~error "COMMIT" in
  match Atomic.exchange next_commit_fault None with
  | None -> commit_sql ()
  | Some Fail_before_commit -> Error (error "injected failure before operation commit")
  | Some Fail_after_commit ->
    let* () = commit_sql () in
    Error (error "injected uncertain operation commit")

let with_immediate db ~begin_operation ~error write =
  let* () = exec_with_error db ~operation:begin_operation ~error "BEGIN IMMEDIATE" in
  let write_and_commit () =
    let* value = write () in
    let* () = commit db ~error in
    Ok value
  in
  let rollback () = ignore (Sqlite3.exec db "ROLLBACK" : Sqlite3.Rc.t) in
  match write_and_commit () with
  | Ok _ as committed -> committed
  | Error _ as failure -> rollback (); failure
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (try rollback () with Sqlite3.Error _ | Sqlite3.SqliteError _ -> ());
    Printexc.raise_with_backtrace exn backtrace
