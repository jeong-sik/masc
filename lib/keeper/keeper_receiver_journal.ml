module String_set = Set.Make (String)
module Io = Keeper_sqlite_observation_io
open Result.Syntax

type error =
  | Invalid_scope of string
  | Invalid_observation of string
  | Missing_store
  | Corrupt of
      { seq : int
      ; detail : string
      }
  | Conflicting_observation of string
  | Sequence_exhausted
  | Cursor_store_mismatch
  | Cursor_ahead
  | Io_failed of exn
  | Directory_prepare_failed of Keeper_fs_durable_directory.failure
  | Store_unavailable of
      { operation : string
      ; detail : string
      }
  | Commit_unconfirmed of string

type cleanup_failure =
  { operation : string
  ; detail : string
  }

let cleanup_failure_to_string (failure : cleanup_failure) =
  failure.operation ^ ": " ^ failure.detail
;;

type 'a outcome =
  { result : ('a, error) result
  ; cleanup_failure : cleanup_failure list
  }

let failed error = { result = Error error; cleanup_failure = [] }

let problem outcome =
  match outcome.result, outcome.cleanup_failure with
  | Ok _, [] -> None
  | Ok _, (_ :: _ as failures) -> Some (None, failures)
  | Error error, failures -> Some (Some error, failures)
;;

type cursor =
  { store_id : string
  ; after_sequence : int
  }

let cursor ~store_id ~after_sequence : (cursor, error) result =
  if String_util.is_blank store_id
  then Error (Invalid_scope "empty cursor incarnation")
  else (
    match Shared_types.Json_safe_integer.of_json (`Int after_sequence) with
    | Ok after_sequence when after_sequence >= 0 -> Ok { store_id; after_sequence }
    | Ok _ | Error _ -> Error (Invalid_scope "invalid cursor sequence"))
;;

type validation =
  { store_id : string
  ; through_sequence : int
  }

type change_hint =
  { store_id : string
  ; through_sequence : int
  }

type keeper =
  { base_path : string
  ; keeper_name : string
  }

let keeper ~base_path ~keeper_name =
  if String.equal keeper_name ""
  then Error (Invalid_scope "empty Keeper name")
  else (
    match Keeper_registry_types.canonical_base_path_exn base_path with
    | base_path -> Ok { base_path; keeper_name }
    | exception Invalid_argument detail -> Error (Invalid_scope detail))
;;

type 'receiver layout =
  | Store of (string -> 'receiver)
  | Directory of (string -> 'receiver layout)

module type Subject = sig
  type observation
  type receiver

  val label : string
  val directory : string
  val schema : string
  val application_id : int
  val version : int
  val key_column : string
  val key : observation -> string
  val receiver_columns : (string * (receiver -> string)) list
  val layout : receiver layout
  val origin : observation -> string * receiver
  val to_json : observation -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (observation, string) result
  val announce : keeper_name:string -> unit
end

module type S = sig
  type observation
  type receiver

  type record = private
    { seq : int
    ; recorded_at : float
    ; observation : observation
    }

  type commit =
    | Appended of record
    | Replayed of record

  type audits

  val audits : unit -> audits

  type reader
  type publication

  val publication : audits -> keeper -> observation -> publication
  val reader_of_publication : publication -> reader
  val append : publication -> commit outcome
  val publish : (publication, error) result -> commit outcome
  val report : keeper_name:string -> commit outcome -> unit

  val open_reader :
    base_path:string -> keeper_name:string -> receiver -> (reader, error) result

  val receiver : reader -> receiver
  val path : reader -> string

  type snapshot = private
    { validation : validation
    ; records : record list
    ; keeper_name : string
    ; receiver : receiver
    }

  val read : ?after:cursor -> reader -> snapshot outcome
  val next_cursor : snapshot -> cursor
  val read_hint : reader -> change_hint outcome

  type 'state entry =
    { receiver : receiver
    ; state : ('state, error) result
    }

  val discover : base_path:string -> keeper_name:string -> validation entry list outcome
  val discover_hints : base_path:string -> keeper_name:string -> change_hint entry list outcome
  val error_to_string : error -> string

  module For_testing : sig
    val append_with_io :
      commit:(Sqlite3.db -> Sqlite3.Rc.t) ->
      close:(Sqlite3.db -> bool) ->
      publication ->
      commit outcome

    val discover :
      before_read:(string -> unit) ->
      after_read:(string -> unit) ->
      base_path:string ->
      keeper_name:string ->
      validation entry list outcome

    val discover_hints :
      before_read:(string -> unit) ->
      after_read:(string -> unit) ->
      base_path:string ->
      keeper_name:string ->
      change_hint entry list outcome
  end
end

let store_suffix = ".sqlite3"

(* Whole-byte hexadecimal encoding, including punctuation, has one inverse.
   IDs are never trimmed, sanitized or interpreted as filesystem paths. *)
let component value =
  let encoded = Buffer.create (2 * String.length value) in
  String.iter
    (fun c -> Buffer.add_string encoded (Printf.sprintf "%02x" (Char.code c)))
    value;
  Buffer.contents encoded
;;

let decode_component encoded =
  let nibble = function
    | '0' .. '9' as c -> Some (Char.code c - Char.code '0')
    | 'a' .. 'f' as c -> Some (Char.code c - Char.code 'a' + 10)
    | _ -> None
  in
  if encoded = "" || String.length encoded mod 2 <> 0
  then None
  else (
    let bytes = Bytes.create (String.length encoded / 2) in
    let rec loop i =
      if i = Bytes.length bytes
      then Some (Bytes.to_string bytes)
      else (
        match nibble encoded.[2 * i], nibble encoded.[(2 * i) + 1] with
        | Some high, Some low ->
          Bytes.set bytes i (Char.chr ((16 * high) + low));
          loop (i + 1)
        | Some _, None | None, (Some _ | None) -> None)
    in
    loop 0)
;;

let corrupt ?(seq = 0) detail = Error (Corrupt { seq; detail })
let sql_error ~operation ~detail = Store_unavailable { operation; detail }

let integer = function
  | Sqlite3.Data.INT value -> Ok value
  | Sqlite3.Data.NONE
  | Sqlite3.Data.NULL
  | Sqlite3.Data.FLOAT _
  | Sqlite3.Data.TEXT _
  | Sqlite3.Data.BLOB _ -> corrupt "expected integer"
;;

let text = function
  | Sqlite3.Data.TEXT value -> Ok value
  | Sqlite3.Data.NONE
  | Sqlite3.Data.NULL
  | Sqlite3.Data.INT _
  | Sqlite3.Data.FLOAT _
  | Sqlite3.Data.BLOB _ -> corrupt "expected text"
;;

(* The texts of [count] columns from [column] on. *)
let rec texts stmt ~column ~count =
  if count = 0
  then Ok []
  else
    let* value = text (Sqlite3.column stmt column) in
    let* values = texts stmt ~column:(column + 1) ~count:(count - 1) in
    Ok (value :: values)
;;

(* An open database, and the cleanup failures of its use so far. *)
type session =
  { db : Sqlite3.db
  ; cleanup : cleanup_failure list ref
  }

let on_cleanup cleanup ~operation ~detail =
  cleanup := ({ operation; detail } : cleanup_failure) :: !cleanup
;;

let failure session operation rc = Io.failure ~error:sql_error session.db ~operation rc
let exec session operation sql = Io.exec ~error:sql_error session.db ~operation sql

let statement session operation sql f =
  Io.statement
    ~error:sql_error
    ~on_cleanup:(on_cleanup session.cleanup)
    session.db
    ~operation
    sql
    f
;;

let bind session stmt values = Io.bind ~error:sql_error session.db stmt values
let done_ session stmt operation = Io.done_ ~error:sql_error session.db stmt ~operation

let scalar session sql =
  Io.scalar ~error:sql_error ~on_cleanup:(on_cleanup session.cleanup) session.db sql
;;

let scalar_integer session sql = Result.bind (scalar session sql) integer
let scalar_text session sql = Result.bind (scalar session sql) text

(* The writer sets this journal and reads open with it. *)
let sqlite_journal = Sqlite_file.Delete

(* The journal mode decides how reads open this file (#36195). *)
let configure session =
  let* () = exec session "immediate busy refusal" "PRAGMA busy_timeout=0" in
  let* () =
    Sqlite_file.set_journal session.db sqlite_journal
    |> Result.map_error (function
      | Sqlite_file.Journal_pragma_failed detail ->
        sql_error ~operation:"journal mode" ~detail
      | Sqlite_file.Journal_kept _ as refused ->
        Corrupt { seq = 0; detail = Sqlite_file.journal_error_to_string refused })
  in
  let* () = exec session "durable synchronous mode" "PRAGMA synchronous=EXTRA" in
  let* mode = scalar_integer session "PRAGMA synchronous" in
  if mode = 3L then Ok () else corrupt "EXTRA durability unavailable"
;;

let tail_boundary session next =
  let* highest =
    scalar_integer session "SELECT COALESCE(MAX(seq),0) FROM observations"
  in
  if Int64.succ highest = next then Ok () else corrupt "metadata does not follow last row"
;;

type sqlite_io =
  { commit : Sqlite3.db -> Sqlite3.Rc.t
  ; close : Sqlite3.db -> bool
  }

let sqlite_io =
  { commit = (fun db -> Sqlite3.exec db "COMMIT"); close = Sqlite3.db_close }
;;

let protect_io f =
  match f () with
  | outcome -> outcome
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    failed (Store_unavailable { operation = "SQLite"; detail })
  | exception ((Unix.Unix_error _ | Sys_error _) as exn) -> failed (Io_failed exn)
;;

let regular_file ~create path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG; _ } -> Ok ()
  | { Unix.st_kind =
        ( Unix.S_DIR
        | Unix.S_CHR
        | Unix.S_BLK
        | Unix.S_LNK
        | Unix.S_FIFO
        | Unix.S_SOCK )
    ; _
    } -> corrupt "store path is not a regular file"
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    if create then Ok () else Error Missing_store
;;

let max_sequence = 9007199254740991L

let by_name (left_name, left_sql) (right_name, right_sql) =
  match String.compare left_name right_name with
  | 0 -> String.compare left_sql right_sql
  | order -> order
;;

module Make (Subject : Subject) = struct
  type record =
    { seq : int
    ; recorded_at : float
    ; observation : Subject.observation
    }

  type commit =
    | Appended of record
    | Replayed of record

  type scope =
    { keeper : keeper
    ; receiver : Subject.receiver
    }

  type reader =
    { scope : scope
    ; path : string
    }

  (* The incarnation audited at each path. *)
  type audits =
    { mutex : Mutex.t
    ; store_ids : (string, string) Hashtbl.t
    }

  type publication =
    { reader : reader
    ; observation : Subject.observation
    ; audits : audits
    }

  type snapshot =
    { validation : validation
    ; records : record list
    ; keeper_name : string
    ; receiver : Subject.receiver
    }

  type 'state entry =
    { receiver : Subject.receiver
    ; state : ('state, error) result
    }

  let error_to_string = function
    | Invalid_scope detail -> Printf.sprintf "invalid %s scope: %s" Subject.label detail
    | Invalid_observation detail -> Printf.sprintf "invalid %s: %s" Subject.label detail
    | Missing_store -> Subject.label ^ " store is missing"
    | Corrupt { seq; detail } ->
      Printf.sprintf "%s store row %d: %s" Subject.label seq detail
    | Conflicting_observation key ->
      Printf.sprintf "%s observation conflict: %s" Subject.label key
    | Sequence_exhausted -> Subject.label ^ " sequence exceeds JSON safe precision"
    | Cursor_store_mismatch ->
      Subject.label ^ " cursor belongs to a different store incarnation"
    | Cursor_ahead -> Subject.label ^ " cursor is beyond this snapshot"
    | Io_failed exn -> Printf.sprintf "%s I/O: %s" Subject.label (Printexc.to_string exn)
    | Directory_prepare_failed _ -> Subject.label ^ " directory preparation failed"
    | Store_unavailable { operation; detail } -> operation ^ ": " ^ detail
    | Commit_unconfirmed detail ->
      Printf.sprintf "%s commit outcome unconfirmed: %s" Subject.label detail
  ;;

  let systhread_label suffix =
    String.concat "-" (String.split_on_char ' ' Subject.label @ [ suffix ])
  ;;

  let receiver_parts receiver =
    List.map (fun (_, part) -> part receiver) Subject.receiver_columns
  ;;

  (* The metadata columns between the singleton and the next sequence. *)
  let text_columns =
    [ "schema"; "store_id"; "base_path"; "keeper_name" ]
    @ List.map fst Subject.receiver_columns
  ;;

  let metadata_sql =
    Printf.sprintf
      "CREATE TABLE metadata(singleton INTEGER PRIMARY KEY CHECK(singleton=1), %s, next_sequence INTEGER NOT NULL CHECK(next_sequence>0))"
      (text_columns
       |> List.map (fun column -> column ^ " TEXT NOT NULL")
       |> String.concat ", ")
  ;;

  let observations_sql =
    Printf.sprintf
      "CREATE TABLE observations(seq INTEGER PRIMARY KEY CHECK(seq>0), %s TEXT NOT NULL UNIQUE, recorded_at REAL NOT NULL, payload TEXT NOT NULL)"
      Subject.key_column
  ;;

  let immutable_scope_sql =
    Printf.sprintf
      "CREATE TRIGGER immutable_scope BEFORE UPDATE OF %s ON metadata BEGIN SELECT RAISE(ABORT,'immutable scope'); END"
      (String.concat "," ("singleton" :: text_columns))
  ;;

  (* In the order they are created. *)
  let schema_statements =
    [ "metadata", metadata_sql
    ; "observations", observations_sql
    ; ( "immutable_observations"
      , "CREATE TRIGGER immutable_observations BEFORE UPDATE ON observations BEGIN SELECT RAISE(ABORT,'immutable observation'); END"
      )
    ; ( "no_delete_observations"
      , "CREATE TRIGGER no_delete_observations BEFORE DELETE ON observations BEGIN SELECT RAISE(ABORT,'immutable observation'); END"
      )
    ; "immutable_scope", immutable_scope_sql
    ]
  ;;

  let objects = List.sort by_name schema_statements

  let row_columns =
    Printf.sprintf "seq,%s,recorded_at,payload" Subject.key_column
  ;;

  let schema_objects session =
    statement
      session
      "schema"
      "SELECT name,sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY name"
      (fun stmt ->
         let rec loop objects =
           match Io.step stmt with
           | Io.Done -> Ok (List.rev objects)
           | Io.Row ->
             let* name = text (Sqlite3.column stmt 0) in
             let* sql = text (Sqlite3.column stmt 1) in
             loop ((name, sql) :: objects)
           | Io.Failed rc -> Error (failure session "schema" rc)
         in
         loop [])
  ;;

  let identity session =
    let* application_id = scalar_integer session "PRAGMA application_id" in
    let* version = scalar_integer session "PRAGMA user_version" in
    Ok (application_id, version)
  ;;

  let validate_schema session =
    let* identity = identity session in
    let* observed = schema_objects session in
    if identity = (Int64.of_int Subject.application_id, Int64.of_int Subject.version)
       && observed = objects
    then Ok ()
    else corrupt (Printf.sprintf "unknown or damaged %s store schema" Subject.label)
  ;;

  (* Whether the file holds nothing yet. One with objects has to be a store. *)
  let validate_candidate session =
    let* observed = schema_objects session in
    if observed <> []
    then
      let* () = validate_schema session in
      Ok false
    else
      let* identity = identity session in
      if identity = (0L, 0L) then Ok true else corrupt "empty store has foreign identity"
  ;;

  let initialize session (scope : scope) =
    let* () =
      List.fold_left
        (fun result (_, sql) ->
           let* () = result in
           exec session "initialize schema" sql)
        (Ok ())
        schema_statements
    in
    let* () =
      exec
        session
        "identify store"
        (Printf.sprintf "PRAGMA application_id=%d" Subject.application_id)
    in
    let* () =
      exec
        session
        "version store"
        (Printf.sprintf "PRAGMA user_version=%d" Subject.version)
    in
    statement
      session
      "initialize scope"
      (Printf.sprintf
         "INSERT INTO metadata VALUES(1,%s,1)"
         (String.concat "," (List.map (fun _ -> "?") text_columns)))
      (fun stmt ->
         let* () =
           bind
             session
             stmt
             (List.map
                (fun value -> Sqlite3.Data.TEXT value)
                ([ Subject.schema
                 ; Random_id.uuid_v7 ()
                 ; scope.keeper.base_path
                 ; scope.keeper.keeper_name
                 ]
                 @ receiver_parts scope.receiver))
         in
         done_ session stmt "initialize scope")
  ;;

  let metadata session (scope : scope) =
    let expected_scope =
      scope.keeper.base_path :: scope.keeper.keeper_name :: receiver_parts scope.receiver
    in
    let count = List.length text_columns in
    statement
      session
      "scope"
      (Printf.sprintf
         "SELECT singleton,%s,next_sequence FROM metadata"
         (String.concat "," text_columns))
      (fun stmt ->
         match Io.step stmt with
         | Io.Row ->
           let* singleton = integer (Sqlite3.column stmt 0) in
           let* values = texts stmt ~column:1 ~count in
           let* next = integer (Sqlite3.column stmt (1 + count)) in
           let* () = done_ session stmt "scope singleton" in
           (match values with
            | schema :: store_id :: scope
              when singleton = 1L
                   && String.equal schema Subject.schema
                   && (not (String_util.is_blank store_id))
                   && List.equal String.equal scope expected_scope ->
              if next < 1L || next > Int64.succ max_sequence
              then corrupt "invalid next sequence"
              else Ok (store_id, next)
            | _ -> corrupt "store belongs to another receiver scope or has invalid identity")
         | Io.Done -> corrupt "missing store metadata"
         | Io.Failed rc -> Error (failure session "scope" rc))
  ;;

  let decode_row (scope : scope) stmt =
    let* seq64 = integer (Sqlite3.column stmt 0) in
    let* seq =
      let as_int = Int64.to_int seq64 in
      if Int64.equal (Int64.of_int as_int) seq64
      then
        Shared_types.Json_safe_integer.of_json (`Int as_int)
        |> Result.map_error (fun detail -> Corrupt { seq = 0; detail })
      else corrupt "sequence outside the OCaml int range"
    in
    let* key = text (Sqlite3.column stmt 1) in
    let* recorded_at =
      match Sqlite3.column stmt 2 with
      | Sqlite3.Data.FLOAT value when Float.is_finite value -> Ok value
      | Sqlite3.Data.NONE
      | Sqlite3.Data.NULL
      | Sqlite3.Data.INT _
      | Sqlite3.Data.FLOAT _
      | Sqlite3.Data.TEXT _
      | Sqlite3.Data.BLOB _ -> corrupt ~seq "invalid timestamp"
    in
    let* payload = text (Sqlite3.column stmt 3) in
    let* observation =
      match Yojson.Safe.from_string payload with
      | json ->
        Subject.of_json json |> Result.map_error (fun detail -> Corrupt { seq; detail })
      | exception Yojson.Json_error detail -> corrupt ~seq detail
    in
    let keeper_name, receiver = Subject.origin observation in
    if seq <= 0
       || Subject.key observation <> key
       || keeper_name <> scope.keeper.keeper_name
       || receiver_parts receiver <> receiver_parts scope.receiver
    then corrupt ~seq "observation contradicts row key or receiver scope"
    else Ok { seq; recorded_at; observation }
  ;;

  let full_audit session (scope : scope) next =
    let* integrity = scalar_text session "PRAGMA quick_check" in
    let* () = if integrity = "ok" then Ok () else corrupt integrity in
    statement
      session
      "audit history"
      (Printf.sprintf "SELECT %s FROM observations ORDER BY seq" row_columns)
      (fun stmt ->
         let rec loop keys expected records =
           match Io.step stmt with
           | Io.Done ->
             if expected = next
             then Ok (List.rev records)
             else corrupt "metadata does not follow history"
           | Io.Row ->
             let* record = decode_row scope stmt in
             let key = Subject.key record.observation in
             if Int64.of_int record.seq <> expected || String_set.mem key keys
             then
               corrupt ~seq:record.seq "noncontiguous sequence or duplicate observation key"
             else loop (String_set.add key keys) (Int64.succ expected) (record :: records)
           | Io.Failed rc -> Error (failure session "audit history" rc)
         in
         loop String_set.empty 1L [])
  ;;

  (* Runs [body], which ends the open transaction itself, and rolls the
     transaction back when it did not get there. *)
  let or_rollback session body =
    let rollback () =
      match exec session "rollback" "ROLLBACK" with
      | Ok () -> ()
      | Error error ->
        on_cleanup session.cleanup ~operation:"rollback" ~detail:(error_to_string error)
    in
    match body () with
    | Ok _ as result -> result
    | Error _ as result ->
      rollback ();
      result
    | exception exn ->
      rollback ();
      raise exn
  ;;

  let with_database ?(io = sqlite_io) ~create (reader : reader) f =
    protect_io (fun () ->
      let cleanup = ref [] in
      let result =
        Io.with_database
          ~label:(systhread_label "sqlite")
          ~before_open:(fun () -> regular_file ~create reader.path)
          ~error:sql_error
          ~on_cleanup:(on_cleanup cleanup)
          ~close:io.close
          ~journal:sqlite_journal
          ~create
          ~path:reader.path
          (fun db -> f { db; cleanup })
      in
      { result; cleanup_failure = List.rev !cleanup })
  ;;

  let keeper_directory (keeper : keeper) =
    Filename.concat
      (Filename.concat
         (Common.masc_dir_from_base_path ~base_path:keeper.base_path)
         Subject.directory)
      (component keeper.keeper_name)
  ;;

  let reader_for (scope : scope) =
    let path =
      List.fold_left
        (fun directory part -> Filename.concat directory (component part))
        (keeper_directory scope.keeper)
        (receiver_parts scope.receiver)
      ^ store_suffix
    in
    { scope; path }
  ;;

  let open_reader ~base_path ~keeper_name receiver =
    let* keeper = keeper ~base_path ~keeper_name in
    if List.exists (String.equal "") (receiver_parts receiver)
    then Error (Invalid_scope "empty receiver component")
    else Ok (reader_for { keeper; receiver })
  ;;

  let receiver (reader : reader) = reader.scope.receiver
  let path reader = reader.path
  let audits () = { mutex = Mutex.create (); store_ids = Hashtbl.create 2 }

  let publication audits keeper observation =
    let _, receiver = Subject.origin observation in
    { reader = reader_for { keeper; receiver }; observation; audits }
  ;;

  let reader_of_publication (publication : publication) = publication.reader

  let audited audits reader store_id =
    Mutex.protect audits.mutex (fun () ->
      Hashtbl.find_opt audits.store_ids reader.path = Some store_id)
  ;;

  let record_audit audits reader store_id =
    Mutex.protect audits.mutex (fun () ->
      Hashtbl.replace audits.store_ids reader.path store_id)
  ;;

  let stored session (scope : scope) key =
    statement
      session
      "lookup observation key"
      (Printf.sprintf
         "SELECT %s FROM observations WHERE %s=?"
         row_columns
         Subject.key_column)
      (fun stmt ->
         let* () = bind session stmt [ Sqlite3.Data.TEXT key ] in
         match Io.step stmt with
         | Io.Done -> Ok None
         | Io.Row ->
           let* record = decode_row scope stmt in
           let* () = done_ session stmt "observation key uniqueness" in
           Ok (Some record)
         | Io.Failed rc -> Error (failure session "lookup observation key" rc))
  ;;

  let insert session ~next observation =
    let recorded_at = Unix.gettimeofday () in
    let* () =
      if Float.is_finite recorded_at then Ok () else corrupt "invalid local timestamp"
    in
    let* () =
      statement
        session
        "insert observation"
        (Printf.sprintf "INSERT INTO observations(%s) VALUES(?,?,?,?)" row_columns)
        (fun stmt ->
           let* () =
             bind
               session
               stmt
               [ Sqlite3.Data.INT next
               ; Sqlite3.Data.TEXT (Subject.key observation)
               ; Sqlite3.Data.FLOAT recorded_at
               ; Sqlite3.Data.TEXT (Yojson.Safe.to_string (Subject.to_json observation))
               ]
           in
           done_ session stmt "insert observation")
    in
    let* () =
      statement
        session
        "advance sequence"
        "UPDATE metadata SET next_sequence=? WHERE singleton=1"
        (fun stmt ->
           let* () = bind session stmt [ Sqlite3.Data.INT (Int64.succ next) ] in
           done_ session stmt "advance sequence")
    in
    Ok { seq = Int64.to_int next; recorded_at; observation }
  ;;

  let append_in_transaction session io ({ reader; observation; audits } : publication) =
    let* empty = validate_candidate session in
    let* () = if empty then initialize session reader.scope else Ok () in
    let* () = validate_schema session in
    let* store_id, next = metadata session reader.scope in
    let* () =
      if audited audits reader store_id
      then Ok ()
      else full_audit session reader.scope next |> Result.map (fun _ -> ())
    in
    let* () = tail_boundary session next in
    let key = Subject.key observation in
    let* previous = stored session reader.scope key in
    let* commit =
      match previous with
      | Some record when record.observation = observation -> Ok (Replayed record)
      | Some _ -> Error (Conflicting_observation key)
      | None when next > max_sequence -> Error Sequence_exhausted
      | None -> insert session ~next observation |> Result.map (fun record -> Appended record)
    in
    let* () =
      Io.commit
        ~error:sql_error
        ~unconfirmed:(fun detail -> Commit_unconfirmed detail)
        ~show_error:error_to_string
        ~commit:io.commit
        session.db
    in
    record_audit audits reader store_id;
    Ok commit
  ;;

  let append_with_io io (publication : publication) =
    let reader = publication.reader in
    protect_io (fun () ->
      match
        Keeper_fs_durable_directory.ensure
          ~before_prepare:(fun () -> ())
          ~before_directory_fsync:(fun _ -> ())
          ~ownership_root:reader.scope.keeper.base_path
          (Filename.dirname reader.path)
      with
      | Error error -> failed (Directory_prepare_failed error)
      | Ok _ ->
        with_database ~io ~create:true reader (fun session ->
          let* _ = validate_candidate session in
          let* () = configure session in
          let* () = exec session "begin append" "BEGIN IMMEDIATE" in
          or_rollback session (fun () -> append_in_transaction session io publication)))
  ;;

  let append publication = append_with_io sqlite_io publication

  let publish = function
    | Error error -> failed error
    | Ok publication ->
      let outcome = append publication in
      (match outcome.result with
       | Ok (Appended _) ->
         Subject.announce ~keeper_name:publication.reader.scope.keeper.keeper_name
       | Ok (Replayed _) | Error _ -> ());
      outcome
  ;;

  let report ~keeper_name outcome =
    (match outcome.result with
     | Ok _ -> ()
     | Error error ->
       Log.Keeper.warn
         ~keeper_name
         "%s persistence failed: %s"
         Subject.label
         (error_to_string error));
    List.iter
      (fun failure ->
         Log.Keeper.warn
           ~keeper_name
           "%s cleanup failed (primary outcome retained): %s"
           Subject.label
           (cleanup_failure_to_string failure))
      outcome.cleanup_failure
  ;;

  let read ?after reader =
    with_database ~create:false reader (fun session ->
      let* () = exec session "begin read snapshot" "BEGIN" in
      or_rollback session (fun () ->
        let* () = validate_schema session in
        let* store_id, next = metadata session reader.scope in
        let through_sequence = Int64.to_int (Int64.pred next) in
        let* boundary =
          match (after : cursor option) with
          | None -> Ok 0
          | Some cursor when cursor.store_id <> store_id -> Error Cursor_store_mismatch
          | Some cursor when cursor.after_sequence > through_sequence -> Error Cursor_ahead
          | Some cursor -> Ok cursor.after_sequence
        in
        let* all = full_audit session reader.scope next in
        let* () = exec session "end read snapshot" "COMMIT" in
        Ok
          ({ validation = { store_id; through_sequence }
           ; records = List.filter (fun record -> record.seq > boundary) all
           ; keeper_name = reader.scope.keeper.keeper_name
           ; receiver = reader.scope.receiver
           }
           : snapshot)))
  ;;

  let next_cursor (snapshot : snapshot) : cursor =
    { store_id = snapshot.validation.store_id
    ; after_sequence = snapshot.validation.through_sequence
    }
  ;;

  (* This read deliberately does not construct [validation]. A metadata and
     tail hint is not an audit of historical payloads or SQLite page integrity. *)
  let read_hint reader =
    with_database ~create:false reader (fun session ->
      let* () = exec session "begin hint snapshot" "BEGIN" in
      or_rollback session (fun () ->
        let* () = validate_schema session in
        let* store_id, next = metadata session reader.scope in
        let* () = tail_boundary session next in
        let* () = exec session "end hint snapshot" "COMMIT" in
        Ok ({ store_id; through_sequence = Int64.to_int (Int64.pred next) } : change_hint)))
  ;;

  (* The receivers that have a store under [path], in the order of its names. *)
  let rec receivers_under ~directories path layout names =
    match names with
    | [] -> Ok []
    | name :: names ->
      let* here =
        match layout with
        | Store receiver ->
          Ok
            (Option.bind (Filename.chop_suffix_opt ~suffix:store_suffix name) decode_component
             |> Option.map receiver
             |> Option.to_list)
        | Directory layout ->
          (match decode_component name with
           | None -> Ok []
           | Some part ->
             let path = Filename.concat path name in
             let* names = directories ~missing_allowed:false path in
             receivers_under ~directories path (layout part) names)
      in
      let* rest = receivers_under ~directories path layout names in
      Ok (here @ rest)
  ;;

  let discover_with ~observe ~before_read ~after_read ~base_path ~keeper_name =
    protect_io (fun () ->
      let result =
        let* keeper = keeper ~base_path ~keeper_name in
        Eio_guard.run_in_systhread ~label:(systhread_label "discovery") (fun () ->
          let unavailable detail =
            Error (Store_unavailable { operation = "discover directory"; detail })
          in
          let directories ~missing_allowed path =
            match
              Fs_compat.read_owned_directory_if_present
                ~owner_uid:(Unix.geteuid ())
                ~before_read
                ~after_read
                ~ownership_root:keeper.base_path
                path
            with
            | Ok (Some names) -> Ok names
            | Ok None when missing_allowed -> Ok []
            | Ok None -> unavailable "previously enumerated receiver directory is missing"
            | Error error ->
              unavailable (Fs_compat.owned_regular_file_read_error_to_string error)
          in
          let root = keeper_directory keeper in
          let* names = directories ~missing_allowed:true root in
          let* receivers = receivers_under ~directories root Subject.layout names in
          Ok
            (List.map
               (fun receiver ->
                  { receiver; state = observe (reader_for { keeper; receiver }) })
               receivers))
      in
      { result; cleanup_failure = [] })
  ;;

  let state_of_outcome outcome =
    match outcome.result, outcome.cleanup_failure with
    | Ok value, [] -> Ok value
    | Error error, _ -> Error error
    | Ok _, failure :: _ ->
      Error
        (Store_unavailable
           { operation = "discovery cleanup"; detail = cleanup_failure_to_string failure })
  ;;

  let observe_validation reader =
    state_of_outcome (read reader)
    |> Result.map (fun (snapshot : snapshot) -> snapshot.validation)
  ;;

  let observe_hint reader = state_of_outcome (read_hint reader)
  let ignore_directory (_ : string) = ()

  let discover ~base_path ~keeper_name =
    discover_with
      ~observe:observe_validation
      ~before_read:ignore_directory
      ~after_read:ignore_directory
      ~base_path
      ~keeper_name
  ;;

  let discover_hints ~base_path ~keeper_name =
    discover_with
      ~observe:observe_hint
      ~before_read:ignore_directory
      ~after_read:ignore_directory
      ~base_path
      ~keeper_name
  ;;

  module For_testing = struct
    let append_with_io ~commit ~close publication =
      append_with_io { commit; close } publication
    ;;

    let discover ~before_read ~after_read ~base_path ~keeper_name =
      discover_with ~observe:observe_validation ~before_read ~after_read ~base_path ~keeper_name
    ;;

    let discover_hints ~before_read ~after_read ~base_path ~keeper_name =
      discover_with ~observe:observe_hint ~before_read ~after_read ~base_path ~keeper_name
    ;;
  end
end
