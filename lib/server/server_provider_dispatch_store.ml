module Account = Llm_provider.Provider_config.Admission_account
module Digest = Agent_core_sha256

open Result.Syntax

type id = string
let id_of_string = Random_id.parse_uuid_v7
let id_to_string id = id

type settlement_key = string
let settlement_key_of_string s =
  match Digest.of_hex s with
  | Ok (_ : Digest.t) -> Ok s
  | Error _ -> Error "Expected 32 bytes as lowercase hex"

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

module Sql = Sqlite_statement.Make (struct
    type t = error

    let sqlite ~operation ~detail = Store_unavailable (operation ^ ": " ^ detail)
  end)

let text s = Sqlite3.Data.TEXT s

(* A query that always gives a row. *)
let one db ~operation sql values row =
  let* found = Sql.first db ~operation sql values row in
  Option.to_result found ~none:(Store_unavailable (operation ^ ": the query gave no row"))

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
  let path = Filename.concat root Masc_entry.(name Provider_dispatch) in
  let witness = Filename.concat root Masc_entry.(name Provider_dispatch_witness) in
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
    let* () = Sql.run db ~operation:"attach the witness" "ATTACH DATABASE ? AS witness" [text witness] in
    let* () =
      if not writer then Ok () else begin
        let* () = Sqlite_file.set_journal db Delete
          |> Result.map_error (fun e -> Store_unavailable (Sqlite_file.journal_error_to_string e)) in
        let* () = one db ~operation:"set the witness journal" "PRAGMA witness.journal_mode=DELETE" [] (fun stmt ->
          if String.equal (Sqlite3.column_text stmt 0) "delete" then Ok ()
          else unavailable "Dispatch witness must use the rollback journal") in
        Sql.exec db ~operation:"set durability"
          "PRAGMA main.synchronous=EXTRA; PRAGMA witness.synchronous=EXTRA"
      end
    in
    (* Nothing, including a [Send_once], reaches the caller before COMMIT. *)
    Sql.transaction db (if writer then Write else Read) (fun () -> f db)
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
  one db ~operation:"read the authority" {|SELECT a.authority_id, a.authority_id = w.authority_id AND a.revision = w.revision
           FROM main.authority a JOIN witness.head w USING (singleton) WHERE singleton=1|} [] (fun stmt ->
    if Sqlite3.column_int stmt 1 <> 1 then unavailable "Dispatch ledger and commit witness disagree"
    else id_of_string (Sqlite3.column_text stmt 0) |> Result.map_error (fun e -> Store_unavailable e))

let provision ~root =
  with_db ~root ~create:true ~write:true (fun db ->
    let* empty = one db ~operation:"look for earlier tables" {|SELECT NOT EXISTS(SELECT 1 FROM main.sqlite_schema)
                             AND NOT EXISTS(SELECT 1 FROM witness.sqlite_schema)|} []
      (fun stmt -> Ok (Sqlite3.column_int stmt 0 = 1)) in
    if not empty then read_identity db else
      let id = Random_id.uuid_v7 () in
      let* () = Sql.exec db ~operation:"create the ledger" schema in
      let values = [text id; text (Random_id.uuid_v7 ())] in
      let* () = Sql.run db ~operation:"name the authority" "INSERT INTO main.authority(singleton,authority_id,revision) VALUES(1,?,?)" values in
      let* () = Sql.run db ~operation:"name the authority" "INSERT INTO witness.head(singleton,authority_id,revision) VALUES(1,?,?)" values in
      Ok id)

let record_change db =
  (* Each request owns a fresh connection. A replay, rejected claim or no-op
     delegation leaves total_changes() at zero. Mutations advance a unique
     revision under the same multi-database rollback-journal transaction. *)
  let* changed = one db ~operation:"count changes" "SELECT total_changes() <> 0" [] (fun stmt -> Ok (Sqlite3.column_int stmt 0 = 1)) in
  if not changed then Ok () else
    let revision = [text (Random_id.uuid_v7 ())] in
    let* () = Sql.run db ~operation:"advance the revision" "UPDATE main.authority SET revision=? WHERE singleton=1" revision in
    if Sqlite3.changes db <> 1 then unavailable "Dispatch ledger revision missing" else
      let* () = Sql.run db ~operation:"advance the revision" "UPDATE witness.head SET revision=? WHERE singleton=1" revision in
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
    if not permitted then Sql.run db ~operation:"withdraw a delegation" "DELETE FROM delegations WHERE account=? AND service_id=?" pair
    else match capacity account with
      | Some limit when limit > 0 ->
          Sql.run db ~operation:"delegate an account" "INSERT INTO delegations(account,service_id) VALUES(?,?) ON CONFLICT DO NOTHING" pair
      | None | Some _ -> Error Unknown_account)

let authorize_new db sender account =
  match sender with
  | Operator _ -> Ok ()
  | Service id ->
      one db ~operation:"look for a delegation" "SELECT EXISTS(SELECT 1 FROM delegations WHERE account=? AND service_id=?)"
        [text (Account.to_string account); text (Authz_types.Service_id.to_string id)]
        (fun stmt -> if Sqlite3.column_int stmt 0 = 1 then Ok () else Error Not_delegated)

type stored = { owner : string; key_sha256 : Digest.t; receipt : receipt }

let persisted_digest s =
  Digest.of_hex s
  |> Result.map_error (fun (_ : Digest.hex_error) -> Store_unavailable "Invalid stored SHA-256")

let find db call_id =
  Sql.first db ~operation:"read a call"
    "SELECT owner,account,request_sha256,key_sha256,terminal_sha256 FROM calls WHERE call_id=?"
    [text call_id] (fun stmt ->
          let owner = Sqlite3.column_text stmt 0 in
          let* account = Account.of_string (Sqlite3.column_text stmt 1)
            |> Result.map_error (fun e -> Store_unavailable e) in
          let* request_sha256 = persisted_digest (Sqlite3.column_text stmt 2) in
          let* key_sha256 = persisted_digest (Sqlite3.column_text stmt 3) in
          let* state = match Sqlite3.column stmt 4 with
            | Sqlite3.Data.NULL -> Ok Outstanding
            | Sqlite3.Data.TEXT s -> Result.map (fun digest -> Confirmed digest) (persisted_digest s)
            | Sqlite3.Data.NONE | INT _ | FLOAT _ | BLOB _ -> unavailable "Invalid stored dispatch outcome" in
          Ok { owner; key_sha256; receipt = { call_id; account; request_sha256; state } })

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
            let* active = one db ~operation:"count outstanding calls"
              "SELECT count(*) FROM calls WHERE account=? AND terminal_sha256 IS NULL"
              [account] (fun stmt -> Ok (Sqlite3.column_int64 stmt 0)) in
            if active >= Int64.of_int limit then Ok At_capacity else
              let* () = Sql.run db ~operation:"record a call"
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
    Sql.rows db ~operation:"read outstanding calls"
      "SELECT call_id,owner,request_sha256 FROM calls WHERE account=? AND terminal_sha256 IS NULL ORDER BY call_id"
      [text (Account.to_string account)] (fun stmt ->
        let* id = id_of_string (Sqlite3.column_text stmt 0) |> Result.map_error (fun s -> Store_unavailable s) in
        let* input = persisted_digest (Sqlite3.column_text stmt 2) in
        Ok { id; owner = Sqlite3.column_text stmt 1; input }))

let settle ~root ~authority ~sender ~call_id ~key ~terminal =
  pinned ~root ~authority ~write:true (fun db ->
    let* row = owned db ~owner:(owner_of sender) ~call_id in
    if not (Digest.equal (key_commitment key) row.key_sha256) then Error Invalid_settlement_key
    else match row.receipt.state with
    | Confirmed previous ->
        if Digest.equal previous terminal then Ok row.receipt else Error Conflicting_terminal
    | Outstanding ->
        let* () = Sql.run db ~operation:"settle a call" "UPDATE calls SET terminal_sha256=? WHERE call_id=? AND terminal_sha256 IS NULL"
          [text (Digest.to_hex terminal); text call_id] in
        if Sqlite3.changes db = 1 then Ok { row.receipt with state = Confirmed terminal }
        else unavailable "Dispatch settlement was not stored")
