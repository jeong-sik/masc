open Result.Syntax
module Index = Keeper_chat_store_provenance_index
module Identity = Keeper_chat_delivery_identity
module Role = Keeper_chat_types.Role
module Data = Sqlite3.Data

let schema_version = 1L

type transcript_end =
  { device : int
  ; inode : int
  ; end_offset : int
  ; row_count : int
  ; prefix_sha256 : string
  }

type t =
  { db : Sqlite3.db
  ; statements : (string, Sqlite3.stmt) Hashtbl.t
  ; mutable read_failed : bool
  ; mutable closed : bool
  }

(* The state column of a stored value, one label per constructor. *)
let inputs_state = function
  | Index.Tools_without_input_binding -> "tools_without_input_binding"
  | Index.Bound_inputs _ -> "bound_inputs"
  | Index.Conflicting_input_bindings -> "conflicting_input_bindings"
;;

let user_row_state = function
  | Index.Indexed_user_row _ -> "row"
  | Index.Poisoned_user_row _ -> "poisoned"
  | Index.Duplicate_user_row -> "duplicate"
;;

let tools_without_input_binding = inputs_state Index.Tools_without_input_binding
let bound_inputs = inputs_state (Index.Bound_inputs [])
let conflicting_input_bindings = inputs_state Index.Conflicting_input_bindings

let indexed_user_row =
  user_row_state
    (Index.Indexed_user_row { delivery = Index.No_accepted_delivery; content_sha256 = "" })
;;

let poisoned_user_row = user_row_state (Index.Poisoned_user_row "")
let duplicate_user_row = user_row_state Index.Duplicate_user_row

(* Every table is keyed as the lookups ask, and every value has one shape
   per constructor, which the CHECK says. The end has one row. *)
let schema =
  [ "CREATE TABLE transcript_end (singleton INTEGER PRIMARY KEY CHECK (singleton = 0), \
     device INTEGER NOT NULL, inode INTEGER NOT NULL, \
     end_offset INTEGER NOT NULL CHECK (end_offset >= 0), \
     row_count INTEGER NOT NULL CHECK (row_count >= 0), \
     prefix_sha256 TEXT NOT NULL CHECK (length(prefix_sha256) = 64)) STRICT"
  ; "CREATE TABLE valid_provenance (provenance TEXT PRIMARY KEY, row_id TEXT, role TEXT, \
     CHECK ((row_id IS NULL) = (role IS NULL))) STRICT, WITHOUT ROWID"
  ; "CREATE TABLE poisoned_delivery_keys (delivery_key TEXT PRIMARY KEY, \
     detail TEXT NOT NULL) STRICT, WITHOUT ROWID"
  ; "CREATE TABLE tool_ordinals (delivery_key TEXT NOT NULL, ordinal INTEGER NOT NULL, \
     transcript_slot TEXT, row_id TEXT, PRIMARY KEY (delivery_key, ordinal), \
     CHECK ((transcript_slot IS NULL) = (row_id IS NULL))) STRICT, WITHOUT ROWID"
  ; "CREATE TABLE executions (execution_id TEXT PRIMARY KEY, delivery_key TEXT, \
     ordinal INTEGER, CHECK ((delivery_key IS NULL) = (ordinal IS NULL))) STRICT, \
     WITHOUT ROWID"
  ; Printf.sprintf
      "CREATE TABLE autonomous_inputs (delivery_key TEXT PRIMARY KEY, \
       state TEXT NOT NULL CHECK (state IN ('%s', '%s', '%s')), inputs TEXT, \
       CHECK ((state = '%s') = (inputs IS NOT NULL))) STRICT, WITHOUT ROWID"
      tools_without_input_binding
      bound_inputs
      conflicting_input_bindings
      bound_inputs
  ; Printf.sprintf
      "CREATE TABLE user_rows (row_id TEXT PRIMARY KEY, \
       state TEXT NOT NULL CHECK (state IN ('%s', '%s', '%s')), \
       accepted_for TEXT, content_sha256 TEXT, detail TEXT, \
       CHECK ((state = '%s' AND content_sha256 IS NOT NULL AND detail IS NULL) \
       OR (state = '%s' AND accepted_for IS NULL AND content_sha256 IS NULL \
       AND detail IS NOT NULL) \
       OR (state = '%s' AND accepted_for IS NULL AND content_sha256 IS NULL \
       AND detail IS NULL))) STRICT, WITHOUT ROWID"
      indexed_user_row
      poisoned_user_row
      duplicate_user_row
      indexed_user_row
      poisoned_user_row
      duplicate_user_row
  ]
;;

let tables =
  [ "transcript_end"
  ; "valid_provenance"
  ; "poisoned_delivery_keys"
  ; "tool_ordinals"
  ; "executions"
  ; "autonomous_inputs"
  ; "user_rows"
  ]
;;

let sqlite_error db operation rc =
  Printf.sprintf
    "keeper chat index: %s: %s (%s)"
    operation
    (Sqlite3.Rc.to_string rc)
    (Sqlite3.errmsg db)
;;

let exec t ~operation sql =
  match Sqlite3.exec t.db sql with
  | exception Sqlite3.Error detail ->
    Error (Printf.sprintf "keeper chat index: %s: %s" operation detail)
  | rc -> if Sqlite3.Rc.is_success rc then Ok () else Error (sqlite_error t.db operation rc)
;;

let statement t ~operation sql =
  match Hashtbl.find_opt t.statements sql with
  | Some stmt -> Ok stmt
  | None ->
    (match Sqlite3.prepare t.db sql with
     | stmt ->
       Hashtbl.replace t.statements sql stmt;
       Ok stmt
     | exception Sqlite3.Error detail ->
       Error (Printf.sprintf "keeper chat index: %s: %s" operation detail))
;;

(* The rows [sql] answers with [params] bound, each as its columns. *)
let query t ~operation sql params =
  let* stmt = statement t ~operation sql in
  let reset () =
    ignore (Sqlite3.reset stmt : Sqlite3.Rc.t);
    ignore (Sqlite3.clear_bindings stmt : Sqlite3.Rc.t)
  in
  let rows () =
    let bound = Sqlite3.bind_values stmt params in
    if not (Sqlite3.Rc.is_success bound)
    then Error (sqlite_error t.db operation bound)
    else (
      let rec step rows =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.ROW
        then step (Sqlite3.row_data stmt :: rows)
        else if rc = Sqlite3.Rc.DONE
        then Ok (List.rev rows)
        else Error (sqlite_error t.db operation rc)
      in
      step [])
  in
  reset ();
  let answer =
    match rows () with
    | answer -> answer
    | exception Sqlite3.Error detail ->
      Error (Printf.sprintf "keeper chat index: %s: %s" operation detail)
  in
  reset ();
  answer
;;

let run t ~operation sql params =
  query t ~operation sql params |> Result.map (fun (_ : Data.t array list) -> ())
;;

let close t =
  if not t.closed
  then (
    t.closed <- true;
    Hashtbl.iter (fun _sql stmt -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) t.statements;
    Hashtbl.reset t.statements;
    ignore (Sqlite3.db_close t.db : bool))
;;

let in_transaction t f =
  let rollback () = ignore (exec t ~operation:"roll back" "ROLLBACK" : (unit, string) result) in
  let* () = exec t ~operation:"begin" "BEGIN IMMEDIATE" in
  match f () with
  | Ok () ->
    (match exec t ~operation:"commit" "COMMIT" with
     | Ok () -> Ok ()
     | Error _ as failed ->
       rollback ();
       failed)
  | Error _ as failed ->
    rollback ();
    failed
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    rollback ();
    Printexc.raise_with_backtrace exn backtrace
;;

(* Keys are the canonical JSON of their identity: two keys are the same text
   exactly when their [_equal] function says they are equal. *)
let json_text json = Yojson.Safe.to_string json
let delivery_key_text key = json_text (Identity.delivery_key_to_yojson key)

let provenance_text provenance =
  json_text (`Assoc (Identity.delivery_provenance_fields provenance))
;;

let of_json_text decode text =
  match Yojson.Safe.from_string text with
  | json -> decode json
  | exception Yojson.Json_error detail -> Error detail
;;

let delivery_key_of_text = of_json_text Identity.delivery_key_of_yojson
let slot_text slot = json_text (Identity.transcript_slot_to_yojson slot)
let slot_of_text = of_json_text Identity.transcript_slot_of_yojson

let inputs_of_text text =
  let* slot = slot_of_text text in
  match slot with
  | Identity.Autonomous_input_binding inputs -> Ok inputs
  | Identity.Accepted_user | Tool_call _ | Tool_delivery _ | Terminal_result | Settled_failure
  | Approval_request | Approval_resolution | Approval_replay | Approval_replay_correction
  | Approval_continuation -> Error "a stored input binding is another transcript slot"
;;

let text value = Data.TEXT value
let integer value = Data.INT (Int64.of_int value)

(* What a column holds, read as the one kind this file writes there. *)
let optional_text = function
  | Data.NULL -> Ok None
  | Data.TEXT value -> Ok (Some value)
  | Data.NONE | Data.INT _ | Data.FLOAT _ | Data.BLOB _ -> Error "a column is not text"
;;

let optional_integer = function
  | Data.NULL -> Ok None
  | Data.INT value -> Ok (Some (Int64.to_int value))
  | Data.NONE | Data.TEXT _ | Data.FLOAT _ | Data.BLOB _ -> Error "a column is not an integer"
;;

let required read column =
  let* value = read column in
  match value with
  | Some value -> Ok value
  | None -> Error "a column is null"
;;

let shape_error table detail =
  Error (Printf.sprintf "keeper chat index: a row of %s cannot be read: %s" table detail)
;;

let table t ~name ~key ~value ~decode : ('key, 'value) Index.table =
  let failed detail =
    t.read_failed <- true;
    Error detail
  in
  let select =
    Printf.sprintf
      "SELECT %s FROM %s WHERE %s"
      (String.concat ", " (List.map fst value))
      name
      (String.concat
         " AND "
         (List.mapi (fun i (column, _) -> Printf.sprintf "%s = ?%d" column (i + 1)) key))
  in
  let upsert =
    let columns = List.map fst key @ List.map fst value in
    Printf.sprintf
      "INSERT OR REPLACE INTO %s (%s) VALUES (%s)"
      name
      (String.concat ", " columns)
      (String.concat ", " (List.mapi (fun i (_ : string) -> Printf.sprintf "?%d" (i + 1)) columns))
  in
  let key_data k = List.map (fun (_, encode) -> encode k) key in
  let decode columns =
    if Array.length columns <> List.length value
    then shape_error name "a row with another number of columns"
    else
      match decode columns with
      | Ok _ as decoded -> decoded
      | Error detail -> shape_error name detail
  in
  { find =
      (fun k ->
        match query t ~operation:("find in " ^ name) select (key_data k) with
        | Error detail -> failed detail
        | Ok [] -> Ok None
        | Ok [ columns ] ->
          (match decode columns with
           | Ok found -> Ok (Some found)
           | Error detail -> failed detail)
        | Ok (_ :: _ :: _) -> failed ("keeper chat index: two rows of " ^ name ^ " for one key"))
  ; replace =
      (fun k v ->
        run
          t
          ~operation:("replace in " ^ name)
          upsert
          (key_data k @ List.map (fun (_, encode) -> encode v) value))
  }
;;

let both_or_neither ~both ~neither first second =
  match first, second with
  | Some first, Some second -> both first second
  | None, None -> Ok neither
  | Some _, None | None, Some _ -> Error "one of two columns that go together is null"
;;

let valid t =
  table
    t
    ~name:"valid_provenance"
    ~key:[ "provenance", (fun provenance -> text (provenance_text provenance)) ]
    ~value:
      [ ( "row_id"
        , function
          | Index.Unique_provenance { row_id; _ } -> text row_id
          | Index.Duplicate_provenance -> Data.NULL )
      ; ( "role"
        , function
          | Index.Unique_provenance { role; _ } -> text (Role.to_label role)
          | Index.Duplicate_provenance -> Data.NULL )
      ]
    ~decode:(fun columns ->
      let* row_id = optional_text columns.(0) in
      let* role = optional_text columns.(1) in
      both_or_neither
        row_id
        role
        ~neither:Index.Duplicate_provenance
        ~both:(fun row_id label ->
          match Role.of_label label with
          | Some role -> Ok (Index.Unique_provenance { row_id; role })
          | None -> Error ("an unknown role " ^ label)))
;;

let poisoned_delivery_keys t =
  table
    t
    ~name:"poisoned_delivery_keys"
    ~key:[ "delivery_key", (fun key -> text (delivery_key_text key)) ]
    ~value:[ "detail", text ]
    ~decode:(fun columns -> required optional_text columns.(0))
;;

let tool_ordinals t =
  table
    t
    ~name:"tool_ordinals"
    ~key:
      [ "delivery_key", (fun (key, _ordinal) -> text (delivery_key_text key))
      ; "ordinal", (fun (_key, ordinal) -> integer ordinal)
      ]
    ~value:
      [ ( "transcript_slot"
        , function
          | Index.Unique_tool_ordinal (slot, _) -> text (slot_text slot)
          | Index.Duplicate_tool_ordinal -> Data.NULL )
      ; ( "row_id"
        , function
          | Index.Unique_tool_ordinal (_, row_id) -> text row_id
          | Index.Duplicate_tool_ordinal -> Data.NULL )
      ]
    ~decode:(fun columns ->
      let* slot = optional_text columns.(0) in
      let* row_id = optional_text columns.(1) in
      both_or_neither
        slot
        row_id
        ~neither:Index.Duplicate_tool_ordinal
        ~both:(fun slot row_id ->
          let* slot = slot_of_text slot in
          Ok (Index.Unique_tool_ordinal (slot, row_id))))
;;

let executions t =
  table
    t
    ~name:"executions"
    ~key:[ "execution_id", (fun id -> text (Ids.Execution_id.to_string id)) ]
    ~value:
      [ ( "delivery_key"
        , function
          | Index.Unique_execution { delivery_key; _ } -> text (delivery_key_text delivery_key)
          | Index.Reused_execution -> Data.NULL )
      ; ( "ordinal"
        , function
          | Index.Unique_execution { ordinal; _ } -> integer ordinal
          | Index.Reused_execution -> Data.NULL )
      ]
    ~decode:(fun columns ->
      let* key = optional_text columns.(0) in
      let* ordinal = optional_integer columns.(1) in
      both_or_neither
        key
        ordinal
        ~neither:Index.Reused_execution
        ~both:(fun key ordinal ->
          let* delivery_key = delivery_key_of_text key in
          Ok (Index.Unique_execution { delivery_key; ordinal })))
;;

let autonomous_inputs t =
  table
    t
    ~name:"autonomous_inputs"
    ~key:[ "delivery_key", (fun key -> text (delivery_key_text key)) ]
    ~value:
      [ "state", (fun inputs -> text (inputs_state inputs))
      ; ( "inputs"
        , function
          | Index.Bound_inputs inputs ->
            text (slot_text (Identity.Autonomous_input_binding inputs))
          | Index.Tools_without_input_binding | Index.Conflicting_input_bindings -> Data.NULL )
      ]
    ~decode:(fun columns ->
      let* state = required optional_text columns.(0) in
      let* inputs = optional_text columns.(1) in
      match inputs with
      | None when String.equal state tools_without_input_binding ->
        Ok Index.Tools_without_input_binding
      | None when String.equal state conflicting_input_bindings ->
        Ok Index.Conflicting_input_bindings
      | Some inputs when String.equal state bound_inputs ->
        let* inputs = inputs_of_text inputs in
        Ok (Index.Bound_inputs inputs)
      | None | Some _ -> Error ("an unknown state " ^ state))
;;

let user_rows t =
  table
    t
    ~name:"user_rows"
    ~key:[ "row_id", text ]
    ~value:
      [ "state", (fun row -> text (user_row_state row))
      ; ( "accepted_for"
        , function
          | Index.Indexed_user_row { delivery = Index.Accepted_for key; _ } ->
            text (delivery_key_text key)
          | Index.Indexed_user_row { delivery = Index.No_accepted_delivery; _ }
          | Index.Poisoned_user_row _ | Index.Duplicate_user_row -> Data.NULL )
      ; ( "content_sha256"
        , function
          | Index.Indexed_user_row { content_sha256; _ } -> text content_sha256
          | Index.Poisoned_user_row _ | Index.Duplicate_user_row -> Data.NULL )
      ; ( "detail"
        , function
          | Index.Poisoned_user_row detail -> text detail
          | Index.Indexed_user_row _ | Index.Duplicate_user_row -> Data.NULL )
      ]
    ~decode:(fun columns ->
      let* state = required optional_text columns.(0) in
      let* accepted_for = optional_text columns.(1) in
      let* content_sha256 = optional_text columns.(2) in
      let* detail = optional_text columns.(3) in
      match accepted_for, content_sha256, detail with
      | None, Some content_sha256, None when String.equal state indexed_user_row ->
        Ok (Index.Indexed_user_row { delivery = Index.No_accepted_delivery; content_sha256 })
      | Some key, Some content_sha256, None when String.equal state indexed_user_row ->
        let* key = delivery_key_of_text key in
        Ok (Index.Indexed_user_row { delivery = Index.Accepted_for key; content_sha256 })
      | None, None, Some detail when String.equal state poisoned_user_row ->
        Ok (Index.Poisoned_user_row detail)
      | None, None, None when String.equal state duplicate_user_row -> Ok Index.Duplicate_user_row
      | (None | Some _), (None | Some _), (None | Some _) ->
        Error ("an unknown state or shape " ^ state))
;;

let index t =
  Index.provenance_index_of_tables
    ~valid:(valid t)
    ~poisoned_delivery_keys:(poisoned_delivery_keys t)
    ~tool_ordinals:(tool_ordinals t)
    ~executions:(executions t)
    ~autonomous_inputs:(autonomous_inputs t)
    ~user_rows:(user_rows t)
;;

let read_failed t = t.read_failed

let read_end t =
  let* rows =
    query
      t
      ~operation:"read the transcript end"
      "SELECT device, inode, end_offset, row_count, prefix_sha256 FROM transcript_end \
       WHERE singleton = 0"
      []
  in
  match rows with
  | [] -> Ok None
  | [ [| device; inode; end_offset; row_count; prefix_sha256 |] ] ->
    let read =
      let* device = required optional_integer device in
      let* inode = required optional_integer inode in
      let* end_offset = required optional_integer end_offset in
      let* row_count = required optional_integer row_count in
      let* prefix_sha256 = required optional_text prefix_sha256 in
      Ok (Some { device; inode; end_offset; row_count; prefix_sha256 })
    in
    Result.map_error (fun detail -> "keeper chat index: the transcript end: " ^ detail) read
  | [ (_ : Data.t array) ] -> shape_error "transcript_end" "another number of columns"
  | _ :: _ :: _ -> Error "keeper chat index: two transcript ends"
;;

let write_end t { device; inode; end_offset; row_count; prefix_sha256 } =
  run
    t
    ~operation:"write the transcript end"
    "INSERT OR REPLACE INTO transcript_end \
     (singleton, device, inode, end_offset, row_count, prefix_sha256) \
     VALUES (0, ?1, ?2, ?3, ?4, ?5)"
    [ integer device; integer inode; integer end_offset; integer row_count; text prefix_sha256 ]
;;

let clear t =
  List.fold_left
    (fun cleared table ->
      let* () = cleared in
      exec t ~operation:("clear " ^ table) ("DELETE FROM " ^ table))
    (Ok ())
    tables
;;

let fold t ~from_start scanned transcript_end =
  in_transaction t (fun () ->
    let* () = if from_start then clear t else Ok () in
    let* () = Index.add_scanned_provenances (index t) scanned in
    write_end t transcript_end)
;;

let forget t = in_transaction t (fun () -> clear t)

let single_int t ~operation sql =
  let* rows = query t ~operation sql [] in
  let no_single_number () =
    Error (Printf.sprintf "keeper chat index: %s: no single number" operation)
  in
  match rows with
  | [ [| value |] ] ->
    (match value with
     | Data.INT value -> Ok value
     | Data.NONE | Data.NULL | Data.TEXT _ | Data.FLOAT _ | Data.BLOB _ -> no_single_number ())
  | [] | [ (_ : Data.t array) ] | _ :: _ :: _ -> no_single_number ()
;;

let create_schema t =
  in_transaction t (fun () ->
    let* () =
      List.fold_left
        (fun created sql ->
          let* () = created in
          exec t ~operation:"create the schema" sql)
        (Ok ())
        schema
    in
    exec
      t
      ~operation:"set the schema version"
      (Printf.sprintf "PRAGMA user_version=%Ld" schema_version))
;;

(* A file this build cannot use as its index: another schema version, a
   database with tables of something else, or bytes SQLite cannot open. *)
let check_schema t =
  let* version = single_int t ~operation:"read the schema version" "PRAGMA user_version" in
  let* tables =
    single_int
      t
      ~operation:"count tables"
      "SELECT COUNT(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'"
  in
  if Int64.equal version schema_version
  then Ok ()
  else if Int64.equal version 0L && Int64.equal tables 0L
  then create_schema t
  else
    Error
      (Printf.sprintf
         "keeper chat index: schema version %Ld with %Ld tables, not version %Ld"
         version
         tables
         schema_version)
;;

let configure t =
  let* () = exec t ~operation:"set the busy timeout" "PRAGMA busy_timeout=5000" in
  let* () =
    Sqlite_file.set_journal t.db Sqlite_file.Wal
    |> Result.map_error (fun error ->
      "keeper chat index: " ^ Sqlite_file.journal_error_to_string error)
  in
  (* Losing the last commit leaves the index behind the transcript, which the
     next update reads past: the index is derived from the transcript. *)
  exec t ~operation:"set synchronous" "PRAGMA synchronous=NORMAL"
;;

let open_checked path =
  match Sqlite3.db_open path with
  | exception Sqlite3.Error detail -> Error ("keeper chat index: open: " ^ detail)
  | db ->
    let t = { db; statements = Hashtbl.create 32; read_failed = false; closed = false } in
    (match
       (let* () = configure t in
        check_schema t)
     with
     | Ok () -> Ok t
     | Error _ as failed ->
       close t;
       failed
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       close t;
       Printexc.raise_with_backtrace exn backtrace)
;;

let remove path =
  let unlink path =
    match Unix.unlink path with
    | () -> Ok ()
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
    | exception Unix.Unix_error (error, _, _) ->
      Error
        (Printf.sprintf "keeper chat index: remove %s: %s" path (Unix.error_message error))
  in
  let* () = unlink (path ^ "-wal") in
  let* () = unlink (path ^ "-shm") in
  unlink path
;;

let make_directory dir =
  match Unix.mkdir dir 0o700 with
  | () -> Ok ()
  | exception Unix.Unix_error (Unix.EEXIST, _, _) -> Ok ()
  | exception Unix.Unix_error (error, _, _) ->
    Error (Printf.sprintf "keeper chat index: mkdir %s: %s" dir (Unix.error_message error))
;;

type opened =
  { sidecar : t
  ; remade : string option
  }

let open_index path =
  let* () = make_directory (Filename.dirname path) in
  match open_checked path with
  | Ok sidecar -> Ok { sidecar; remade = None }
  | Error reason ->
    let* () = remove path in
    let* sidecar = open_checked path in
    Ok { sidecar; remade = Some reason }
;;
