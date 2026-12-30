open Keeper_chat_sqlite.Transaction
module Operation = Keeper_chat_operation
module Rows = Keeper_chat_operation_stored_row
module Schema = Keeper_chat_operation_schema
open Keeper_chat_operation_statement
open Result.Syntax
module Reducer = Keeper_chat_operation_reducer
module Id = Operation.Operation_id
module Semantic = Keeper_semantic_execution
module Transaction = Keeper_chat_sqlite.Transaction

type t =
  { db : Sqlite3.db
  ; path : string
  (* [close] used to test this and then set it. Two closers could both see
     [false] and both call [Sqlite3.db_close] on the same handle. As an
     [Atomic] the test and the set are one step, so exactly one caller
     reaches the close. *)
  ; closed : bool Atomic.t
  (* References the semantic writes of the open transaction stopped naming.
     The transaction checks them against every owning execution before it
     commits, and empties this either way. *)
  ; dropped : Keeper_checkpoint_ref.t list Atomic.t
  (* References committed transactions released, until
     [take_released_checkpoints] hands them to the caller that removes the
     files. *)
  ; released : Keeper_checkpoint_ref.t list Atomic.t
  }

type error = Keeper_chat_sqlite.Store_error.t =
  | Invalid_input of string
  | Unknown_operation of Id.t
  | Not_queued of Id.t
  | Not_running of Id.t
  | Idempotency_conflict of Id.t
  | Store_unavailable of string
  | Integrity_error of string
  | Native_call_unsettled

let error_to_string = Keeper_chat_sqlite.Store_error.to_string

type inventory =
  { queued_count : int
  ; oldest_queued_created_at : float option
  ; running_operation_id : Id.t option
  ; terminal_count : int
  ; interrupted_count : int
  }

let database_file = Common.chat_operation_store_basename

let path_for_keeper ~keepers_runtime_dir ~keeper_name =
  Filename.concat (Filename.concat keepers_runtime_dir keeper_name) database_file
;;

type input_history = Keeper_chat_operation_schema.input_history =
  | Fresh_input_history
  | Prior_input_history_unavailable

type input_checkpoint_observation =
  | Input_unobserved
  | Input_observed of Keeper_checkpoint_ref.t
  | Prior_input_unavailable

let next_batch_read_fault = Atomic.make false
let next_inventory_read_fault = Atomic.make false
let next_recovery_commit_fault = Atomic.make None
let next_runtime_retry_read_fault = Atomic.make false
let next_preparation_retry_read_fault = Atomic.make false

let path store = store.path

let close_db db =
  let closed = Sqlite3.db_close db in
  closed
;;

let ensure_open store =
  if Atomic.get store.closed
  then Error (Store_unavailable "database handle is closed")
  else Ok ()
;;

let canonical_json field value =
  Operation.canonical_json_string value
  |> Result.map_error (fun detail -> Invalid_input (field ^ ": " ^ detail))
;;

let get_with_db db operation_id =
  with_statement
    db
    ~operation:"lookup operation"
    ("SELECT " ^ Rows.operation_columns ^ " FROM operations WHERE operation_id = ?")
    (fun stmt ->
       let* () = bind_text db stmt ~operation:"bind operation id" 1 (Id.to_string operation_id) in
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.DONE
       then Ok None
       else if rc = Sqlite3.Rc.ROW
       then
         let* operation = Rows.operation stmt in
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.DONE
         then Ok (Some operation)
         else Error (Store_unavailable (Sqlite_file.failure db "complete operation lookup" rc))
       else Error (Store_unavailable (Sqlite_file.failure db "lookup operation" rc)))
;;

let batch_execution_with_db db operation_id =
  with_statement db ~operation:"read batch membership"
    "SELECT execution_id, admitted_digest FROM operation_batch_members WHERE operation_id = ?" (fun stmt ->
      let* () = bind_text db stmt ~operation:"bind member id" 1 (Id.to_string operation_id) in
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.DONE then Ok None
      else if rc = Sqlite3.Rc.ROW then
        Rows.batch_membership stmt |> Result.map Option.some
      else Error (Store_unavailable (Sqlite_file.failure db "read batch membership" rc)))
;;
let project_batch_with_db db (operation : Operation.t) =
  let* batch_membership = batch_execution_with_db db operation.operation_id in
  match batch_membership with
  | None -> Ok operation
  | Some { Operation.execution_id; _ } ->
    let* leader = get_with_db db execution_id in
    (match leader with
     | None -> Error (Integrity_error "batch execution owner is missing")
     | Some leader ->
       let* () = if Operation.is_terminal operation.state && operation.state <> leader.state
         then Error (Integrity_error "batch member terminal fact disagrees with execution") else Ok () in
       Ok { operation with batch_membership; state = leader.state;
         input = if Operation.is_terminal leader.state then None else operation.input })
;;
let get store operation_id =
  let* () = ensure_open store in
  let* operation = get_with_db store.db operation_id in
  match operation with None -> Ok None
  | Some operation -> project_batch_with_db store.db operation |> Result.map Option.some
;;

(* A requeue moves only the execution of a batch, so the other members keep
   earlier sequences than it has. *)
let list_failed store =
  let* () = ensure_open store in
  with_statement store.db ~operation:"read durable failed operations"
    ("SELECT " ^ Rows.operation_columns ^ " FROM operations \
      LEFT JOIN operation_batch_members AS member ON member.operation_id = operations.operation_id \
      LEFT JOIN operations AS leader ON leader.operation_id = member.execution_id \
      WHERE operations.state = 'failed' \
      ORDER BY COALESCE(leader.sequence, operations.sequence), member.position")
    (fun stmt ->
      let rec read acc =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
        else if rc = Sqlite3.Rc.ROW then
          let* operation = Rows.operation stmt in
          read (operation :: acc)
        else Error (Store_unavailable (Sqlite_file.failure store.db "read durable failed operations" rc)) in
      read [])
;;

type id_prefix_match =
  | No_counted_operation
  | One_counted_operation of Id.t
  | Several_counted_operations

(* Ids that begin with [prefix] sit next to each other in key order, starting
   at the first id not below [prefix]. The read starts there and ends at the
   first id that does not begin with it, which marks the end of that key
   range.

   A row whose stored source or id cannot be read is passed over. The caller
   asked which rows [counted] accepts, not whether the rows in that range are
   intact, and an [Integrity_error] from here would let any text that begins a
   damaged row's id fail the read for every caller. [get] reports the integrity
   of the row it is asked for and [inspect_durable_records] that of every row. *)
let operations_beginning_with store ~prefix ~counted =
  let* () = ensure_open store in
  let operation = "read operations by id beginning" in
  let prefix = Id.to_string prefix in
  let counted_id ~stored_id ~stored_source =
    match Rows.json_of_stored "source_json" stored_source with
    | Error (Integrity_error (_ : string)) -> Ok None
    | Error
        (( Invalid_input _ | Unknown_operation _ | Not_queued _ | Not_running _
         | Idempotency_conflict _ | Store_unavailable _ | Native_call_unsettled ) as
         error) -> Error error
    | Ok source ->
      if not (counted ~source)
      then Ok None
      else (
        match Id.of_string stored_id with
        | Ok operation_id -> Ok (Some operation_id)
        | Error (_ : string) -> Ok None)
  in
  with_statement store.db ~operation
    "SELECT operation_id, source_json FROM operations WHERE operation_id >= ? ORDER BY operation_id"
    (fun stmt ->
      let* () = bind_text store.db stmt ~operation:"bind operation id beginning" 1 prefix in
      let rec read found =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE then Ok found
        else if rc = Sqlite3.Rc.ROW then
          let stored_id = Sqlite3.column_text stmt 0 in
          if not (String.starts_with ~prefix stored_id) then Ok found
          else
            let* counted_id =
              counted_id ~stored_id ~stored_source:(Sqlite3.column_text stmt 1)
            in
            match counted_id with
            | None -> read found
            | Some operation_id ->
              (match found with
               | No_counted_operation -> read (One_counted_operation operation_id)
               | One_counted_operation _ | Several_counted_operations ->
                 Ok Several_counted_operations)
        else Error (Store_unavailable (Sqlite_file.failure store.db operation rc))
      in
      read No_counted_operation)
;;
let batch_operations store ~operation_id =
  let* () = ensure_open store in
  let* () =
    if Atomic.get next_batch_read_fault && Atomic.exchange next_batch_read_fault false
    then Error (Store_unavailable "injected batch read failure")
    else Ok ()
  in
  let* execution_id = batch_execution_with_db store.db operation_id in
  match execution_id with
  | None -> let* operation = get store operation_id in
      (match operation with Some operation -> Ok [operation] | None -> Error (Unknown_operation operation_id))
  | Some { Operation.execution_id; _ } ->
    let* ids = with_statement store.db ~operation:"read ordered batch"
      "SELECT operation_id, admitted_input_json, admitted_digest FROM operation_batch_members WHERE execution_id = ? ORDER BY position" (fun stmt ->
        let* () = bind_text store.db stmt ~operation:"bind execution id" 1 (Id.to_string execution_id) in
        let rec read acc =
          let rc = Sqlite3.step stmt in
          if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
          else if rc = Sqlite3.Rc.ROW then
            let* member = Rows.batch_member stmt in
            read (member :: acc)
          else Error (Store_unavailable (Sqlite_file.failure store.db "read ordered batch" rc)) in read []) in
    List.fold_left (fun result (id, original_input, digest) -> let* acc = result in
      let* operation = get store id in match operation with
      | Some operation ->
        if Option.is_none original_input && not (Operation.is_terminal operation.state)
        then Error (Integrity_error "active batch lost original input")
        else Ok ({operation with input=original_input; execution_digest=digest} :: acc)
      | None -> Error (Integrity_error "batch member is missing")) (Ok []) ids |> Result.map List.rev
;;

let optional_text db ~operation sql =
  with_statement db ~operation sql (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.DONE
    then Ok None
    else if rc = Sqlite3.Rc.ROW
    then
      let value = Sqlite3.column_text stmt 0 in
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.DONE
      then Ok (Some value)
      else Error (Store_unavailable (Sqlite_file.failure db (operation ^ " completion") rc))
    else Error (Store_unavailable (Sqlite_file.failure db operation rc)))
;;

let queued_inventory db =
  let operation = "count queued operations" in
  with_statement
    db
    ~operation
    "SELECT COUNT(*), MIN(created_at) FROM operations WHERE state = 'queued' AND NOT EXISTS (SELECT 1 FROM operation_batch_members b WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id)"
    (fun stmt ->
       let rc = Sqlite3.step stmt in
       if rc <> Sqlite3.Rc.ROW
       then Error (Store_unavailable (Sqlite_file.failure db operation rc))
       else
         let count = Sqlite3.column_int64 stmt 0 in
         let oldest = Rows.float_option stmt 1 in
         let rc = Sqlite3.step stmt in
         if rc <> Sqlite3.Rc.DONE
         then Error (Store_unavailable (Sqlite_file.failure db (operation ^ " completion") rc))
         else
           match Int64.equal count 0L, oldest with
           | true, None | false, Some _ -> Ok (count, oldest)
           | true, Some _ | false, None ->
             Error (Integrity_error "queued operation count and oldest creation disagree"))
;;

let running_id db =
  let* value =
    optional_text
      db
      ~operation:"read running operation"
      "SELECT operation_id FROM operations WHERE state = 'running'"
  in
  match value with
  | None -> Ok None
  | Some value ->
    Id.of_string value
    |> Result.map Option.some
    |> Result.map_error (fun detail -> Integrity_error detail)
;;

let running_operation_id store =
  let* () = ensure_open store in
  running_id store.db
;;

let inventory store =
  let* () = ensure_open store in
  let* () =
    if Atomic.get next_inventory_read_fault && Atomic.exchange next_inventory_read_fault false
    then Error (Store_unavailable "injected operation inventory failure")
    else Ok ()
  in
  let* queued, oldest_queued_created_at = queued_inventory store.db in
  let* running_operation_id = running_id store.db in
  let* terminal =
    single_int64
      store.db
      ~operation:"count terminal operations"
      "SELECT COUNT(*) FROM operations WHERE state IN ('succeeded', 'failed', 'cancelled')"
  in
  let* interrupted =
    single_int64
      store.db
      ~operation:"count interrupted operations"
      "SELECT COUNT(*) FROM operations WHERE state = 'failed' AND failure_kind = 'Interrupted_by_restart'"
  in
  if Int64.compare queued (Int64.of_int max_int) > 0
     || Int64.compare terminal (Int64.of_int max_int) > 0
     || Int64.compare interrupted (Int64.of_int max_int) > 0
  then Error (Integrity_error "operation inventory count exceeds OCaml int")
  else
    Ok
      { queued_count = Int64.to_int queued
      ; oldest_queued_created_at
      ; running_operation_id
      ; terminal_count = Int64.to_int terminal
      ; interrupted_count = Int64.to_int interrupted
      }
;;

(* The Owner writes this file and inspections read it with this journal. *)
let sqlite_journal = Sqlite_file.Delete

(* The journal mode decides how inspections open this
   file (#36195). *)
let configure db =
  (* Boot opens several stores at once; a sibling writer holding the lock for
     a moment must be waited out. Without this, the first concurrent commit
     returns SQLITE_BUSY and the Owner fences chat for the rest of the
     process (install smoke, 2026-09-14). Same contract as
     keeper_tool_call_index and tool_metrics_store. *)
  let* () = exec db ~operation:"set busy timeout" "PRAGMA busy_timeout=5000" in
  match Sqlite_file.set_journal db sqlite_journal with
  | Error error -> Error (Store_unavailable (Sqlite_file.journal_error_to_string error))
  | Ok () ->
    (* DELETE-mode commit unlinks its rollback journal. EXTRA also syncs that
       directory; FULL alone may lose the last commit after power loss.
       See https://www.sqlite.org/pragma.html#pragma_synchronous. *)
    let* () = exec db ~operation:"set EXTRA synchronous" "PRAGMA synchronous=EXTRA" in
    let* () = exec db ~operation:"enable foreign keys" "PRAGMA foreign_keys=ON" in
    let* synchronous = single_int64 db ~operation:"read synchronous mode" "PRAGMA synchronous" in
    if not (Int64.equal synchronous 3L)
    then Error (Store_unavailable "SQLite synchronous mode is not EXTRA")
    else
      let* foreign_keys = single_int64 db ~operation:"read foreign keys" "PRAGMA foreign_keys" in
      if Int64.equal foreign_keys 1L
      then Ok ()
      else Error (Store_unavailable "SQLite foreign_keys is not enabled")
;;

let open_or_create ~path =
  let open Schema in
  let db = Sqlite3.db_open path in
  let fail error =
    (* See open failure contract: preserve the typed store error; close is best-effort. *)
    ignore (close_db db : bool);
    Error error
  in
  let initialize_or_validate () =
    (* Reject unknown/corrupt contracts before changing journaling pragmas. *)
    let* () = validate_open_candidate db in
    let* () = configure db in
    Transaction.with_immediate db ~begin_operation:"begin operation schema transaction"
      ~error:(fun detail -> Store_unavailable detail) (fun () ->
      (* Recheck after acquiring the writer lock; another opener may already
         have initialized the candidate observed above. *)
      let* () = validate_open_candidate db in
      let* count = single_int64 db ~operation:"read locked schema" "SELECT COUNT(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'" in
      let* () = if count = 0L then initialize_schema db else validate_schema db in
      validate_schema db)
  in
  match initialize_or_validate () with
  | Ok () -> Ok { db; path; closed = Atomic.make false; dropped = Atomic.make []; released = Atomic.make [] }
  | Error error -> fail error
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (try ignore (close_db db : bool) with Sqlite3.Error _ | Sqlite3.SqliteError _ -> ());
    Printexc.raise_with_backtrace exn backtrace
;;

let open_existing ~path =
  match Sqlite3.db_open ~mode:`NO_CREATE path with
  | exception Sqlite3.Error detail -> Error (Store_unavailable detail)
  | db ->
    let result =
      let* () = Schema.validate_saved_state db in
      let* () = configure db in
      Ok { db; path; closed = Atomic.make false; dropped = Atomic.make []; released = Atomic.make [] }
    in
    (match result with
     | Ok _ -> result
     | Error error ->
       (* Failed candidates never become the Owner's active handle. *)
       (* See open failure contract: preserve the typed store error; close is best-effort. *)
       ignore (close_db db : bool);
       Error error)
;;

(* Whether this handle still names a live database. [close] is idempotent and
   every command is guarded by [ensure_open], so a closed handle cannot corrupt
   anything -- but a caller that holds one and knows why it was closed can say
   so instead of letting "database handle is closed" stand for the cause. *)
let is_open store = not (Atomic.get store.closed)

let close store =
  if Atomic.compare_and_set store.closed false true
  then
    if close_db store.db
    then Ok ()
    else Error (Store_unavailable "failed to close SQLite database")
  else Ok ()
;;

let semantic_get_with_db db id =
  with_statement db ~operation:"lookup semantic execution"
    ("SELECT " ^ Rows.semantic_columns ^ " FROM semantic_executions WHERE scope_key = ?")
    (fun stmt ->
      let* () = bind_text db stmt ~operation:"bind semantic identity" 1 (Rows.scope_key id) in
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.DONE then Ok None
      else if rc = Sqlite3.Rc.ROW then
          let* current = Rows.semantic stmt in
          let* () = expect_done db stmt ~operation:"complete semantic lookup" in
          Ok (Some current)
      else Error (Store_unavailable (Sqlite_file.failure db "lookup semantic execution" rc)))
;;

let read_semantic_rows db ~operation ~where ~keep =
  with_statement db ~operation
    ("SELECT " ^ Rows.semantic_columns ^ " FROM semantic_executions" ^ where
     ^ " ORDER BY scope_key")
    (fun stmt ->
      let rec loop acc =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
        else if rc = Sqlite3.Rc.ROW then
            let* execution = Rows.semantic stmt in
            loop (if keep execution then execution :: acc else acc)
        else Error (Store_unavailable (Sqlite_file.failure db operation rc))
      in loop [])
;;

let semantic_rows db ~active_only =
  (* Settled rows are never deleted, so a read of the open ones leaves them
     out in SQL instead of decoding them all. Both the phase column and the
     record must say settled: the column is not authority before validation,
     and a damaged one must not hide an outstanding operation. A row where
     the two disagree, or whose record is not JSON, still reaches the decoder,
     which names it. *)
  let where =
    if active_only
    then
      " WHERE phase <> 'settled' OR CASE WHEN json_valid(record_json) THEN json_extract(record_json, '$.phase.kind') END IS NOT 'settled'"
    else ""
  in
  read_semantic_rows db ~operation:"read semantic executions" ~where
    ~keep:(fun execution -> not (active_only && Semantic.is_terminal execution))
;;

let input_checkpoint_with_db db ~trace_id =
  with_statement db ~operation:"read current input checkpoint"
    ("SELECT " ^ Rows.input_checkpoint_columns ^ " FROM input_checkpoints WHERE trace_id = ?") (fun stmt ->
      let* () = bind_text db stmt ~operation:"bind input checkpoint trace" 1
        (Keeper_id.Trace_id.to_string trace_id) in
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.DONE then Ok None
      else if rc = Sqlite3.Rc.ROW then
        let* reference = Rows.input_checkpoint stmt in
        let* () = expect_done db stmt ~operation:"finish input checkpoint lookup" in
        Ok (Some reference)
      else Error (Store_unavailable (Sqlite_file.failure db "read input checkpoint" rc)))

let input_observation_with_db db ~trace_id =
  let* reference = input_checkpoint_with_db db ~trace_id in
  let* history = Schema.read_input_history db in
  match reference, history with
  | Some reference, (Fresh_input_history | Prior_input_history_unavailable) -> Ok (Input_observed reference)
  | None, Fresh_input_history -> Ok Input_unobserved
  | None, Prior_input_history_unavailable -> Ok Prior_input_unavailable

let input_checkpoint_rows db =
  with_statement db ~operation:"inspect input checkpoints"
    ("SELECT " ^ Rows.input_checkpoint_columns ^ " FROM input_checkpoints ORDER BY trace_id") (fun stmt ->
      let rec read acc =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
        else if rc = Sqlite3.Rc.ROW then
          let* reference = Rows.input_checkpoint stmt in read (reference::acc)
        else Error (Store_unavailable (Sqlite_file.failure db "inspect input checkpoints" rc))
      in read [])

(* The executions that own checkpoint references, for a commit's release:
   the nonterminal ones, as the startup sweep's inspection selects. *)
let owning_semantic_rows db = semantic_rows db ~active_only:true
;;

(* [update_semantic] records the references one write stopped naming. *)
let record_dropped store ~before ~after =
  let named = List.map (fun (reference : Keeper_checkpoint_ref.t) -> reference.sha256)
      (Semantic.checkpoint_references after) in
  match List.filter (fun (reference : Keeper_checkpoint_ref.t) ->
      not (List.exists (Agent_core_sha256.equal reference.sha256) named)) (Semantic.checkpoint_references before) with
  | [] -> ()
  | dropped -> Atomic.set store.dropped (Atomic.get store.dropped @ dropped)
;;

(* The files the open transaction releases: each dropped reference whose
   sha256 no execution owning references still names after all its writes,
   once per file. A retained file is named by its sha256, and the startup
   sweep keys liveness the same way over the same selection. The sweep reads
   every keeper's store and this reads one: the hashed bytes carry the
   checkpoint's session id, which is the keeper's trace id, so another
   keeper's executions cannot name the same sha256. The agent name in the
   bytes does not separate keepers; it names the runtime. *)
let released_by_transaction store =
  let* history = Schema.read_input_history store.db in
  let dropped = Atomic.exchange store.dropped [] in
  match history, dropped with
  | Prior_input_history_unavailable, _ -> Ok []
  | Fresh_input_history, [] -> Ok []
  | Fresh_input_history, dropped ->
    let* rows = owning_semantic_rows store.db in
    let* input_checkpoints = input_checkpoint_rows store.db in
    let live = input_checkpoints @ List.concat_map Semantic.checkpoint_references rows
      |> List.map (fun (reference : Keeper_checkpoint_ref.t) -> reference.sha256) in
    let same_file (left : Keeper_checkpoint_ref.t) (right : Keeper_checkpoint_ref.t) =
      Agent_core_sha256.equal left.sha256 right.sha256 in
    Ok (List.fold_left (fun released (retained : Keeper_checkpoint_ref.t) ->
        if List.exists (Agent_core_sha256.equal retained.sha256) live
           || List.exists (same_file retained) released
        then released else retained :: released) [] dropped |> List.rev)
;;

(* Run [f] as one transaction. Only a COMMIT that returned success publishes
   what the transaction released; a failed or uncertain commit releases
   nothing, and the startup sweep removes what it left. *)
let in_transaction store ~begin_operation ~store_error f =
  let* value, released =
    Transaction.with_immediate store.db ~begin_operation
      ~error:(fun detail -> store_error (Store_unavailable detail)) (fun () ->
        Atomic.set store.dropped [];
        Fun.protect ~finally:(fun () -> Atomic.set store.dropped []) (fun () ->
          let* value = f () in
          let* released = released_by_transaction store |> Result.map_error store_error in
          Ok (value, released)))
  in
  Atomic.set store.released (Atomic.get store.released @ released);
  Ok value
;;

let with_transaction store f =
  let* () = ensure_open store in
  in_transaction store ~begin_operation:"begin operation transaction" ~store_error:Fun.id f
;;

type released_checkpoint = Keeper_checkpoint_ref.t
let take_released_checkpoints store = Atomic.exchange store.released []
let released_reference (released : released_checkpoint) = released
let released_session_dir ~session_root (released : released_checkpoint) =
  Filename.concat session_root (Keeper_id.Trace_id.to_string released.trace_id)


let next_sequence db =
  let* sequence =
    single_int64 db ~operation:"read next operation sequence" "SELECT next_sequence FROM metadata WHERE singleton = 1"
  in
  if Int64.equal sequence Int64.max_int
  then Error (Store_unavailable "operation sequence exhausted")
  else
    let next = Int64.succ sequence in
    let* () =
      with_statement
        db
        ~operation:"advance operation sequence"
        "UPDATE metadata SET next_sequence = ? WHERE singleton = 1 AND next_sequence = ?"
        (fun stmt ->
           let* () = bind_int64 db stmt ~operation:"bind next sequence" 1 next in
           let* () = bind_int64 db stmt ~operation:"bind current sequence" 2 sequence in
           let* () = expect_done db stmt ~operation:"advance operation sequence" in
           if Sqlite3.changes db = 1
           then Ok ()
           else Error (Integrity_error "operation sequence update lost sole-writer authority"))
    in
    Ok sequence
;;

let reducer_error operation_id = function
  | Reducer.Not_queued -> Not_queued operation_id
  | Reducer.Not_running -> Not_running operation_id
  | Reducer.Invalid_input detail -> Invalid_input detail
;;

let operation_or_unknown db operation_id =
  let* operation = get_with_db db operation_id in
  match operation with
  | Some operation ->
    let* batch_membership = batch_execution_with_db db operation_id in
    Ok { operation with batch_membership }
  | None -> Error (Unknown_operation operation_id)
;;

let readback_exact store expected original_error =
  match get store expected.Operation.operation_id with
  | Ok (Some observed) when observed = expected -> Ok observed
  | Ok _ | Error _ -> Error original_error
;;

let persist_and_readback store persist =
  (* Settlement can depend on a native receipt read under BEGIN IMMEDIATE.
     Keep that exact prediction for readback if COMMIT loses its reply. *)
  let attempted = ref None in
  let transaction = with_transaction store (fun () ->
    let* expected = persist () in
    attempted := Some expected;
    Ok expected) in
  match transaction with
  | Ok expected ->
    (match get store expected.Operation.operation_id with
     | Ok (Some observed) when observed = expected -> Ok observed
     | Ok _ -> Error (Integrity_error "committed operation does not match reducer transition")
     | Error _ as error -> error)
  | Error error ->
    (match error with
     | Store_unavailable _ ->
       (match !attempted with
        | Some expected -> readback_exact store expected error
        | None -> Error error)
     | ( Invalid_input _
       | Unknown_operation _
       | Not_queued _
       | Not_running _
       | Idempotency_conflict _
       | Integrity_error _
       | Native_call_unsettled ) -> Error error)
;;

type 'source delivery_scope =
  { current_input : 'source
  ; read_source : Yojson.Safe.t -> ('source, string) result
  ; hears_failure : input:'source -> failed:'source -> bool
  }

type delivery_notices =
  { replies : Operation.t list
  ; unreadable_sources : int
  }

(* Ask for failed deliveries first. If none belongs to this conversation,
   the state index answers the query without reading successful operations.
   Keep the first cursor open while reading subsequent deliveries so the two
   reads share one SQLite snapshot. A batch settles as its head. *)
let undelivered_replies store ~scope =
  let* () = ensure_open store in
  let db = store.db in
  let operation = "read the undelivered replies" in
  let failure = "state = 'failed' AND failure_kind = ? AND outcome_ref IS NOT NULL" in
  let read condition order f =
    with_statement db ~operation
      ("SELECT " ^ Rows.operation_columns ^ " FROM operations WHERE " ^ condition
       ^ " AND NOT EXISTS (SELECT 1 FROM operation_batch_members b \
          WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id) \
          ORDER BY " ^ order)
      (fun stmt ->
        let* () =
          bind_text db stmt ~operation:"bind the delivery failure kind" 1
            (Operation.failure_kind_to_string Operation.Delivery_failed)
        in
        f stmt)
  in
  let unreadable = Hashtbl.create 4 in
  let finish pending =
    let replies = List.rev_map (fun (row, _, _) -> row) pending in
    Ok { replies; unreadable_sources = Hashtbl.length unreadable }
  in
  let rec next stmt =
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.DONE then Ok None
    else if rc = Sqlite3.Rc.ROW then
      let* row = Rows.operation stmt in
      match scope.read_source row.source with
      | Error _ ->
        (* A failure can be seen on both cursors. Count its source once. *)
        Hashtbl.replace unreadable row.sequence ();
        next stmt
      | Ok source ->
        (match row.state with
         | Operation.Succeeded { completed_at; _ } | Operation.Failed { completed_at; _ } ->
           Ok (Some (row, source, completed_at))
         | Operation.Queued | Operation.Running _ | Operation.Cancelled _ ->
           Error (Integrity_error "a settled delivery is not terminal"))
    else Error (Store_unavailable (Sqlite_file.failure db operation rc))
  in
  let belongs failed = scope.hears_failure ~input:scope.current_input ~failed in
  let rec earliest stmt =
    let* candidate = next stmt in
    match candidate with
    | Some (_, source, _) when not (belongs source) -> earliest stmt
    | None | Some _ -> Ok candidate
  in
  (* A fresh DM can hear about several threads. A reply in one of those
     threads only covers that thread. Apply the rule to the actual input
     of each later operation, in settlement order even after a requeue. *)
  let retire (row : Operation.t) input pending =
    let heard (_, failed, _) = scope.hears_failure ~input ~failed in
    if not (List.exists heard pending) then Ok pending
    else
      let* execution =
        semantic_get_with_db db (Keeper_execution_scope_id.direct_operation row.operation_id)
      in
      (* Resuming a checkpoint does not supply a new input. Without a saved
         execution the operation ran once, after earlier deliveries settled. *)
      let keep ((_, _, at) as notice) =
        not (heard notice)
        || Option.fold ~none:false ~some:(fun (run : Semantic.t) -> run.created_at < at) execution
      in
      Ok (List.filter keep pending)
  in
  read failure "completed_at, sequence" (fun failures ->
    let* first = earliest failures in
    match first with
    | None -> finish []
    | Some ((row, _, since) as notice) ->
      (* Once the last notice clears, use the failures cursor to decide
         whether any later input still matters. Both cursors only move
         forward. The successes after the final notice need no decoding. *)
      let rec more_failures_after at sequence =
        let* later = earliest failures in
        match later with
        | None -> Ok false
        | Some (candidate, _, ended) ->
          if ended > at || (Float.equal ended at && Int64.compare candidate.sequence sequence > 0)
          then Ok true
          else more_failures_after at sequence
      in
      read ("(state = 'succeeded' OR (" ^ failure ^ ")) AND (completed_at, sequence) > (?, ?)")
        "completed_at, sequence" (fun stmt ->
          let* () = bind_float db stmt ~operation:"bind the first failed delivery" 2 since in
          let* () = bind_int64 db stmt ~operation:"bind the delivery sequence" 3 row.sequence in
          let rec unsaid pending =
            let* delivery = next stmt in
            match delivery with
            | None -> finish pending
            | Some ((row, input, at) as settled) ->
              let* remaining = retire row input pending in
              match row.state with
              | Operation.Failed _ when belongs input -> unsaid (settled :: remaining)
              | Operation.Succeeded _ | Operation.Failed _ ->
                (match pending, remaining with
                 | _ :: _, [] ->
                   let* more = more_failures_after at row.sequence in
                   if more then unsaid [] else finish []
                 | [], _ | _ :: _, _ :: _ -> unsaid remaining)
              | Operation.Queued | Operation.Running _ | Operation.Cancelled _ ->
                Error (Integrity_error "a settled delivery is not terminal")
          in
          unsaid [ notice ]))
;;

module For_testing = struct
  type commit_fault = Transaction.commit_fault =
    | Fail_before_commit
    | Fail_after_commit

  let fail_next_commit = Transaction.fail_next_commit
  let fail_next_recovery_commit fault = Atomic.set next_recovery_commit_fault (Some fault)
  let fail_next_batch_read () = Atomic.set next_batch_read_fault true
  let fail_next_inventory_read () = Atomic.set next_inventory_read_fault true
  let clear_commit_fault () =
    Transaction.clear_commit_fault ();
    Atomic.set next_recovery_commit_fault None;
    Atomic.set next_batch_read_fault false;
    Atomic.set next_inventory_read_fault false
  ;;
  let fail_next_runtime_retry_read () = Atomic.set next_runtime_retry_read_fault true
  let clear_runtime_retry_read_fault () = Atomic.set next_runtime_retry_read_fault false
  let fail_next_preparation_retry_read () = Atomic.set next_preparation_retry_read_fault true
  let clear_preparation_retry_read_fault () = Atomic.set next_preparation_retry_read_fault false
  let database_file = database_file
  let database_application_id = Schema.application_id
  let owning_semantic_executions store =
    let* () = ensure_open store in
    owning_semantic_rows store.db
end
