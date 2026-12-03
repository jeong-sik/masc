(* The authorization key never leaves the worker until it has terminal evidence.
   A prepared row alone has no recovery action that could send a generation. *)
module Sqlite3 = Masc_sqlite3.Sqlite3

type call = { id : string; request : string; key : string }
type scope = { origin : string; authority : string; account : string }

let schema = {|
  CREATE TABLE IF NOT EXISTS dispatch_calls (
    id TEXT PRIMARY KEY NOT NULL, origin TEXT NOT NULL, authority TEXT NOT NULL,
    account TEXT NOT NULL, request TEXT NOT NULL, key TEXT NOT NULL,
    terminal TEXT, evidence BLOB, CHECK ((terminal IS NULL) = (evidence IS NULL))
  ) STRICT;
  CREATE INDEX IF NOT EXISTS dispatch_terminals
    ON dispatch_calls(origin,authority,account) WHERE terminal IS NOT NULL;
|}

let with_db dir f =
  Eio_guard.run_in_systhread ~label:"provider-dispatch-journal" @@ fun () ->
  try
    let private_stat kind stat =
      stat.Unix.st_kind = kind && stat.st_uid = Unix.geteuid () && stat.st_perm land 0o077 = 0 in
    if not (private_stat Unix.S_DIR (Unix.lstat dir)) then
      Error "Dispatch worker directory must be private to its owner"
    else begin
      let file = Filename.concat dir "generation-dispatch.sqlite3" in
      (match Unix.openfile file [Unix.O_CREAT; O_EXCL; O_CLOEXEC; O_WRONLY] 0o600 with
       | fd -> Unix.close fd
       | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      let stat = Unix.lstat file in
      if not (private_stat Unix.S_REG stat) || stat.st_nlink <> 1 then
        Error "Dispatch worker database must be an owner-private regular file"
      else
        let db = Sqlite3.db_open ~mode:`NO_CREATE file in
        Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) @@ fun () ->
        Sqlite3.busy_timeout db 5000;
        match Sqlite_file.set_journal db Delete with
        | Error _ -> Error "Dispatch worker journal mode unavailable"
        | Ok () ->
          Sqlite3.Rc.check (Sqlite3.exec db "PRAGMA synchronous=EXTRA");
          Sqlite3.Rc.check (Sqlite3.exec db schema);
          f db
    end
  with
  | Unix.Unix_error _ | Sqlite3.Error _ | Sqlite3.SqliteError _ | Sqlite3.InternalError _ ->
    Error "Dispatch worker journal unavailable"
;;

let statement db sql values f =
  let stmt = Sqlite3.prepare db sql in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) @@ fun () ->
  Sqlite3.Rc.check (Sqlite3.bind_values stmt values);
  f stmt
;;
let text s = Sqlite3.Data.TEXT s
let update db sql values =
  statement db sql values (fun stmt ->
    if Sqlite3.step stmt = Sqlite3.Rc.DONE then Ok (Sqlite3.changes db)
    else Error "Dispatch worker journal update failed")
;;
let prepare ~dir scope ~request =
  let call = { id = Random_id.uuid_v7 (); request; key = Random_id.hex ~bytes:32 } in
  with_db dir (fun db ->
    update db "INSERT INTO dispatch_calls(id,origin,authority,account,request,key) VALUES(?,?,?,?,?,?)"
      (List.map text [call.id;scope.origin;scope.authority;scope.account;request;call.key])
    |> Result.map (fun _ -> call))
;;
let record_terminal ~dir call ~digest ~evidence =
  with_db dir (fun db ->
    let open Result.Syntax in
    let* changed = update db
      "UPDATE dispatch_calls SET terminal=?, evidence=? WHERE id=? AND key=? AND (terminal IS NULL OR terminal=?)"
      [text digest;Sqlite3.Data.BLOB evidence;text call.id;text call.key;text digest] in
    if changed = 1 then Ok () else Error "Dispatch worker terminal has no matching intent")
;;
let forget ~dir call =
  with_db dir (fun db ->
    update db "DELETE FROM dispatch_calls WHERE id=? AND key=?" [text call.id;text call.key]
    |> Result.map ignore)
;;
let pending ~dir scope =
  with_db dir (fun db ->
    statement db
      "SELECT id,request,key,terminal,evidence FROM dispatch_calls WHERE origin=? AND authority=? AND account=? AND terminal IS NOT NULL ORDER BY id"
      (List.map text [scope.origin;scope.authority;scope.account]) (fun stmt ->
        let rec read acc =
          let rc = Sqlite3.step stmt in
          if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
          else if rc = Sqlite3.Rc.ROW then
            let col = Sqlite3.column_text stmt in
            let terminal = col 3 in
            (match Sqlite3.column stmt 4 with
             | BLOB evidence when Agent_core_sha256.(to_hex (digest_string evidence)) = terminal ->
               read (({id=col 0;request=col 1;key=col 2}, terminal) :: acc)
             | BLOB _ | NONE | NULL | INT _ | FLOAT _ | TEXT _ ->
               Error "Dispatch worker terminal evidence does not match its digest")
          else Error "Dispatch worker journal read failed"
        in read []))
;;
