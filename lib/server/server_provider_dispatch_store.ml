module Account = Llm_provider.Provider_config.Admission_account
module Digest = Agent_core_sha256

let ( let* ) = Result.bind

type id = string
let id_of_string = Random_id.parse_uuid_v7
let id_to_string id = id

let digest_of_hex s =
  match Digest.consistent_of_hex_opt s with
  | Some digest when String.equal s (Digest.to_hex digest) -> Some digest
  | Some _ | None -> None

type settlement_key = string
let settlement_key_of_string s =
  match digest_of_hex s with
  | Some _ -> Ok s
  | None -> Error "Expected 32 bytes as lowercase hex"

let key_commitment key = Digest.digest_string key

type binding = {
  call_id : id;
  account : Account.t;
  request_sha256 : Digest.t;
  key_sha256 : Digest.t;
}
type state = Outstanding | Confirmed of Digest.t
type receipt = { call_id : id; account : Account.t; request_sha256 : Digest.t; state : state }
type admission = Send_once of receipt | Existing of receipt | At_capacity
type sender = Operator of Authz_types.User_id.t | Service of Authz_types.Service_id.t
type error =
  | Wrong_authority
  | Unknown_account
  | Not_delegated
  | Binding_conflict
  | Call_not_found
  | Invalid_settlement_key
  | Conflicting_terminal
  | Store_unavailable of string

let unavailable detail = Error (Store_unavailable detail)
let sql_error db rc =
  unavailable (Sqlite3.Rc.to_string rc ^ ": " ^ Sqlite3.errmsg db)

let exec db sql =
  let rc = Sqlite3.exec db sql in
  if Sqlite3.Rc.is_success rc then Ok () else sql_error db rc

let statement db sql values read =
  let stmt = Sqlite3.prepare db sql in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) @@ fun () ->
  let rec bind n = function
    | [] -> read stmt
    | value :: rest ->
        let rc = Sqlite3.bind stmt n value in
        if Sqlite3.Rc.is_success rc then bind (n + 1) rest else sql_error db rc
  in
  bind 1 values

let text s = Sqlite3.Data.TEXT s

let write db sql values =
  statement db sql values (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.DONE then Ok () else sql_error db rc)

let one db sql values row =
  statement db sql values (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW then row stmt else sql_error db rc)

let transaction db ~write f =
  let* () = exec db (if write then "BEGIN IMMEDIATE" else "BEGIN") in
  (* Closing the connection rolls back a failed or interrupted transaction.
     Nothing, including a [Send_once], reaches the caller before COMMIT. *)
  let* value = f db in
  let* () = exec db "COMMIT" in
  Ok value

let prepare_file ~create path =
  if create then begin
    match Unix.openfile path [Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC] 0o600 with
    | fd -> Unix.close fd
    | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end;
  let stat = Unix.lstat path in
  if stat.st_kind = Unix.S_REG && stat.st_uid = Unix.geteuid ()
     && stat.st_nlink = 1 && stat.st_perm land 0o077 = 0 then Ok ()
  else unavailable "Expected an owner-private dispatch authority file"

let with_db ~root ~create ~write:writer f =
  let path = Filename.concat root "provider-dispatch.sqlite3" in
  let witness = Filename.concat root "provider-dispatch-witness.sqlite3" in
  try
    let* () = prepare_file ~create path in
    let* () = prepare_file ~create witness in
    let* db =
      if writer then Ok (Sqlite3.db_open ~mode:`NO_CREATE path)
      else Sqlite_file.open_reader (Owned Delete) path |> Result.map_error (fun e -> Store_unavailable e)
    in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) @@ fun () ->
    (* Lock acquisition can start while attaching the second database. *)
    if writer then Sqlite3.busy_timeout db 5000;
    let* () = write db "ATTACH DATABASE ? AS witness" [text witness] in
    let* () =
      if not writer then Ok () else begin
        let* () = Sqlite_file.set_journal db Delete
          |> Result.map_error (fun e -> Store_unavailable (Sqlite_file.journal_error_to_string e)) in
        let* () = one db "PRAGMA witness.journal_mode=DELETE" [] (fun stmt ->
          if String.equal (Sqlite3.column_text stmt 0) "delete" then Ok ()
          else unavailable "Dispatch witness must use the rollback journal") in
        let* () = exec db "PRAGMA main.synchronous=EXTRA" in
        exec db "PRAGMA witness.synchronous=EXTRA"
      end
    in
    transaction db ~write:writer f
  with
  | Sqlite3.Error e | Sqlite3.SqliteError e | Sqlite3.DataTypeError e
  | Sqlite3.InternalError e | Sys_error e -> unavailable e
  | Unix.Unix_error (e, operation, _) -> unavailable (operation ^ ": " ^ Unix.error_message e)

let schema = {|
  CREATE TABLE authority (
    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
    authority_id TEXT NOT NULL,
    revision TEXT NOT NULL
  ) STRICT;
  CREATE TABLE witness.head (
    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
    authority_id TEXT NOT NULL,
    revision TEXT NOT NULL
  ) STRICT;
  CREATE TABLE delegations (
    account TEXT NOT NULL,
    service_id TEXT NOT NULL,
    PRIMARY KEY (account,service_id)
  ) STRICT;
  CREATE TABLE calls (
    call_id TEXT PRIMARY KEY NOT NULL,
    owner TEXT NOT NULL,
    account TEXT NOT NULL,
    request_sha256 TEXT NOT NULL CHECK (length(request_sha256) = 64 AND request_sha256 NOT GLOB '*[^0-9a-f]*'),
    key_sha256 TEXT NOT NULL CHECK (length(key_sha256) = 64 AND key_sha256 NOT GLOB '*[^0-9a-f]*'),
    terminal_sha256 TEXT CHECK (length(terminal_sha256) = 64 AND terminal_sha256 NOT GLOB '*[^0-9a-f]*')
  ) STRICT;
  CREATE INDEX outstanding_by_account ON calls(account,call_id) WHERE terminal_sha256 IS NULL;
|}

let read_identity db =
  one db {|SELECT a.authority_id, a.authority_id = w.authority_id AND a.revision = w.revision
           FROM main.authority a JOIN witness.head w USING (singleton) WHERE singleton=1|} [] (fun stmt ->
    if Sqlite3.column_int stmt 1 <> 1 then unavailable "Dispatch ledger and commit witness disagree"
    else id_of_string (Sqlite3.column_text stmt 0) |> Result.map_error (fun e -> Store_unavailable e))

let provision ~root =
  with_db ~root ~create:true ~write:true (fun db ->
    let* empty = one db {|SELECT NOT EXISTS(SELECT 1 FROM main.sqlite_schema)
                             AND NOT EXISTS(SELECT 1 FROM witness.sqlite_schema)|} []
      (fun stmt -> Ok (Sqlite3.column_int stmt 0 = 1)) in
    if not empty then read_identity db else
      let id = Random_id.uuid_v7 () in
      let* () = exec db schema in
      let values = [text id; text (Random_id.uuid_v7 ())] in
      let* () = write db "INSERT INTO main.authority(singleton,authority_id,revision) VALUES(1,?,?)" values in
      let* () = write db "INSERT INTO witness.head(singleton,authority_id,revision) VALUES(1,?,?)" values in
      Ok id)

let record_change db =
  (* Each request owns a fresh connection. A replay, rejected claim or no-op
     delegation leaves total_changes() at zero. Mutations advance a unique
     revision under the same multi-database rollback-journal transaction. *)
  let* changed = one db "SELECT total_changes() <> 0" [] (fun stmt -> Ok (Sqlite3.column_int stmt 0 = 1)) in
  if not changed then Ok () else
    let revision = [text (Random_id.uuid_v7 ())] in
    let* () = write db "UPDATE main.authority SET revision=? WHERE singleton=1" revision in
    if Sqlite3.changes db <> 1 then unavailable "Dispatch ledger revision missing" else
      let* () = write db "UPDATE witness.head SET revision=? WHERE singleton=1" revision in
      if Sqlite3.changes db = 1 then Ok () else unavailable "Dispatch commit witness missing"

let pinned ~root ~authority ~write:writer f =
  with_db ~root ~create:false ~write:writer (fun db ->
    let* actual = read_identity db in
    if not (String.equal actual authority) then Error Wrong_authority else
      let* result = f db in
      let* () = if writer then record_change db else Ok () in
      Ok result)

let owner_of = function
  | Operator id -> "operator:" ^ Authz_types.User_id.to_string id
  | Service id -> "service:" ^ Authz_types.Service_id.to_string id

let set_delegation ~root ~authority ~capacity ~account ~service ~permitted =
  let pair = [text (Account.to_string account); text (Authz_types.Service_id.to_string service)] in
  pinned ~root ~authority ~write:true (fun db ->
    if not permitted then write db "DELETE FROM delegations WHERE account=? AND service_id=?" pair
    else match capacity account with
      | Some limit when limit > 0 ->
          write db "INSERT INTO delegations(account,service_id) VALUES(?,?) ON CONFLICT DO NOTHING" pair
      | None | Some _ -> Error Unknown_account)

let authorize_new db sender account =
  match sender with
  | Operator _ -> Ok ()
  | Service id ->
      one db "SELECT EXISTS(SELECT 1 FROM delegations WHERE account=? AND service_id=?)"
        [text (Account.to_string account); text (Authz_types.Service_id.to_string id)]
        (fun stmt -> if Sqlite3.column_int stmt 0 = 1 then Ok () else Error Not_delegated)

type stored = { owner : string; key_sha256 : Digest.t; receipt : receipt }

let persisted_digest s =
  match digest_of_hex s with Some digest -> Ok digest | None -> unavailable "Invalid stored SHA-256"

let find db call_id =
  statement db
    "SELECT owner,account,request_sha256,key_sha256,terminal_sha256 FROM calls WHERE call_id=?"
    [text call_id] (fun stmt ->
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.DONE then Ok None
      else if rc <> Sqlite3.Rc.ROW then sql_error db rc
      else
          let owner = Sqlite3.column_text stmt 0 in
          let* account = Account.of_string (Sqlite3.column_text stmt 1)
            |> Result.map_error (fun e -> Store_unavailable e) in
          let* request_sha256 = persisted_digest (Sqlite3.column_text stmt 2) in
          let* key_sha256 = persisted_digest (Sqlite3.column_text stmt 3) in
          let* state = match Sqlite3.column stmt 4 with
            | Sqlite3.Data.NULL -> Ok Outstanding
            | Sqlite3.Data.TEXT s -> Result.map (fun digest -> Confirmed digest) (persisted_digest s)
            | Sqlite3.Data.NONE | INT _ | FLOAT _ | BLOB _ -> unavailable "Invalid stored dispatch outcome" in
          Ok (Some { owner; key_sha256; receipt = { call_id; account; request_sha256; state } }))

let claim ~root ~authority ~sender ~capacity (binding : binding) =
  let owner = owner_of sender in
  pinned ~root ~authority ~write:true (fun db ->
    let* previous = find db binding.call_id in
    match previous with
    | Some row when not (String.equal row.owner owner) -> Error Not_delegated
    | Some row ->
        if Account.equal binding.account row.receipt.account
           && Digest.equal binding.request_sha256 row.receipt.request_sha256
           && Digest.equal binding.key_sha256 row.key_sha256
        then Ok (Existing row.receipt)
        else Error Binding_conflict
    | None ->
        let* () = authorize_new db sender binding.account in
        match capacity binding.account with
        | None -> Error Unknown_account
        | Some limit when limit <= 0 -> unavailable "Invalid published concurrency allowance"
        | Some limit ->
            let account = text (Account.to_string binding.account) in
            let* active = one db
              "SELECT count(*) FROM calls WHERE account=? AND terminal_sha256 IS NULL"
              [account] (fun stmt -> Ok (Sqlite3.column_int64 stmt 0)) in
            if active >= Int64.of_int limit then Ok At_capacity else
              let* () = write db
                "INSERT INTO calls(call_id,owner,account,request_sha256,key_sha256) VALUES(?,?,?,?,?)"
                [text binding.call_id; text owner; account; text (Digest.to_hex binding.request_sha256);
                 text (Digest.to_hex binding.key_sha256)] in
              Ok (Send_once { call_id = binding.call_id; account = binding.account;
                              request_sha256 = binding.request_sha256; state = Outstanding }))

let owned db ~owner ~call_id =
  let* found = find db call_id in
  match found with
  | Some row when String.equal owner row.owner -> Ok row
  | Some _ | None -> Error Call_not_found

let inspect ~root ~authority ~sender ~call_id =
  pinned ~root ~authority ~write:false (fun db ->
    Result.map (fun row -> row.receipt) (owned db ~owner:(owner_of sender) ~call_id))

type held = { id : id; owner : string; input : Digest.t }

let outstanding ~root ~authority ~account =
  pinned ~root ~authority ~write:false (fun db ->
    statement db
      "SELECT call_id,owner,request_sha256 FROM calls WHERE account=? AND terminal_sha256 IS NULL ORDER BY call_id"
      [text (Account.to_string account)] (fun stmt ->
        let rec read rows =
          let rc = Sqlite3.step stmt in
          if rc = Sqlite3.Rc.DONE then Ok (List.rev rows)
          else if rc <> Sqlite3.Rc.ROW then sql_error db rc
          else
            let* id = id_of_string (Sqlite3.column_text stmt 0) |> Result.map_error (fun s -> Store_unavailable s) in
            let* input = persisted_digest (Sqlite3.column_text stmt 2) in
            read ({ id; owner = Sqlite3.column_text stmt 1; input } :: rows)
        in
        read []))

let settle ~root ~authority ~sender ~call_id ~key ~terminal =
  pinned ~root ~authority ~write:true (fun db ->
    let* row = owned db ~owner:(owner_of sender) ~call_id in
    if not (Digest.equal (key_commitment key) row.key_sha256) then Error Invalid_settlement_key
    else match row.receipt.state with
    | Confirmed previous ->
        if Digest.equal previous terminal then Ok row.receipt else Error Conflicting_terminal
    | Outstanding ->
        let* () = write db "UPDATE calls SET terminal_sha256=? WHERE call_id=? AND terminal_sha256 IS NULL"
          [text (Digest.to_hex terminal); text call_id] in
        if Sqlite3.changes db = 1 then Ok { row.receipt with state = Confirmed terminal }
        else unavailable "Dispatch settlement was not stored")
