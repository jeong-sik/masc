module Operation = Keeper_chat_operation
module Rows = Keeper_chat_operation_stored_row
open Keeper_chat_operation_statement
open Result.Syntax
module Reducer = Keeper_chat_operation_reducer
module Id = Operation.Operation_id
module Semantic = Keeper_semantic_execution
module Receipt_wait_state = Keeper_receipt_wait_state
module Scope_set = Set.Make (Keeper_execution_scope_id)

type admission =
  | Accepted of Operation.t
  | Existing of Operation.t

let insert_queued db operation =
  let* source_json = Keeper_chat_operation_store.canonical_json "source" operation.Operation.source in
  let* input = Rows.required_option "queued input" operation.input in
  let* input_json = Keeper_chat_operation_store.canonical_json "input" input in
  with_statement
    db
    ~operation:"insert queued operation"
    "INSERT INTO operations(operation_id, admission_digest, execution_digest, sequence, source_json, input_json, state, created_at, started_at, completed_at, outcome_ref, failure_kind, failure_detail) VALUES (?, ?, ?, ?, ?, ?, 'queued', ?, NULL, NULL, NULL, NULL, NULL)"
    (fun stmt ->
       let* () = bind_text db stmt ~operation:"bind operation id" 1 (Id.to_string operation.operation_id) in
       let* () = bind_text db stmt ~operation:"bind admission digest" 2 operation.admission_digest in
       let* () = bind_text db stmt ~operation:"bind execution digest" 3 operation.execution_digest in
       let* () = bind_int64 db stmt ~operation:"bind operation sequence" 4 operation.sequence in
       let* () = bind_text db stmt ~operation:"bind operation source" 5 source_json in
       let* () = bind_text db stmt ~operation:"bind operation input" 6 input_json in
       let* () = bind_float db stmt ~operation:"bind operation creation" 7 operation.created_at in
       expect_done db stmt ~operation:"insert queued operation")
;;

let same_admission expected observed =
  Id.equal expected.Operation.operation_id observed.Operation.operation_id
  && String.equal expected.admission_digest observed.admission_digest
;;

type batch_plan = { members : Id.t list; input : Yojson.Safe.t }
type batch_selector = Operation.t -> Operation.t list -> (batch_plan option, string) result

(* Whether the operation already has its own execution, settled or not. *)
let has_execution_with_db db (operation : Operation.t) =
  Keeper_chat_operation_store.semantic_get_with_db db
    (Keeper_execution_scope_id.direct_operation operation.operation_id)
  |> Result.map Option.is_some
;;

let prioritize_admission db select (incoming : Operation.t) =
  let* queued = with_statement db ~operation:"read admission queue"
    ("SELECT " ^ Rows.operation_columns ^ " FROM operations WHERE state = 'queued' AND NOT EXISTS (SELECT 1 FROM operation_batch_members b WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id) ORDER BY sequence")
    (fun stmt ->
      let rec read rows =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE then Ok (List.rev rows)
        else if rc = Sqlite3.Rc.ROW then let* row = Rows.operation stmt in read (row :: rows)
        else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure db "read admission queue" rc)) in
      read []) in
  let rec fresh rows = function
    | [] -> Ok (List.rev rows)
    | (row : Operation.t) :: rest ->
      let* binding = Keeper_chat_operation_store.batch_execution_with_db db row.operation_id in
      let* scoped = has_execution_with_db db row in
      fresh (if Option.is_some binding || scoped then rows else row :: rows) rest in
  let* candidates = fresh [] queued in
  let* plan = select incoming candidates |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail) in
  let members = match plan with None -> [incoming.operation_id] | Some plan -> plan.members in
  let selected = List.filter (fun (row : Operation.t) -> List.exists (Id.equal row.operation_id) members) candidates in
  let* () = if List.exists (Id.equal incoming.operation_id) members
      && List.map (fun (row : Operation.t) -> row.operation_id) selected = members
    then Ok () else Error (Keeper_chat_operation_store.Invalid_input "interactive cohort must include the new request in existing queue order") in
  (* Keep the compatible cohort's accepted order, moving outsiders behind it.
     Insertion and every queue position commit together; a replay does neither. *)
  let rec move = function
    | [] -> Ok ()
    | (row : Operation.t) :: rest when List.exists (Id.equal row.operation_id) members -> move rest
    | row :: rest ->
      let* sequence = Keeper_chat_operation_store.next_sequence db in
      let* () = with_statement db ~operation:"prioritize admitted cohort"
        "UPDATE operations SET sequence = ? WHERE operation_id = ? AND state = 'queued'"
        (fun stmt ->
          let* () = bind_int64 db stmt ~operation:"bind sequence" 1 sequence in
          let* () = bind_text db stmt ~operation:"bind operation" 2 (Id.to_string row.operation_id) in
          let* () = expect_done db stmt ~operation:"prioritize admitted cohort" in
          if Sqlite3.changes db = 1 then Ok () else Error (Keeper_chat_operation_store.Not_queued row.operation_id)) in
      move rest in
  move queued

let submit ?priority store ~now ~operation_id ~source ~input =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* () =
    Operation.validate_timestamp ~field:"created_at" now
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail)
  in
  let* admission_digest =
    Operation.admission_digest ~source ~input
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail)
  in
  let* execution_digest =
    Operation.execution_digest input
    |> Result.map Agent_core_sha256.to_hex
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail)
  in
  let* source_json = Keeper_chat_operation_store.canonical_json "source" source in
  let* source = Rows.json_of_stored "source" source_json in
  let* input_json = Keeper_chat_operation_store.canonical_json "input" input in
  let* input = Rows.json_of_stored "input" input_json in
  let inserted = ref None in
  let transaction =
    Keeper_chat_operation_store.with_transaction store (fun () ->
      let* existing = Keeper_chat_operation_store.get_with_db store.Keeper_chat_operation_store.db operation_id in
      match existing with
      | Some operation when String.equal operation.admission_digest admission_digest ->
        let* operation = Keeper_chat_operation_store.project_batch_with_db store.Keeper_chat_operation_store.db operation in
        Ok (Existing operation)
      | Some _ -> Error (Keeper_chat_operation_store.Idempotency_conflict operation_id)
      | None ->
        let* sequence = Keeper_chat_operation_store.next_sequence store.Keeper_chat_operation_store.db in
        let operation =
          { Operation.operation_id
          ; batch_membership = None
          ; admission_digest
          ; execution_digest
          ; sequence
          ; source
          ; input = Some input
          ; state = Queued
          ; created_at = now
          }
        in
        let* () = insert_queued store.Keeper_chat_operation_store.db operation in
        let* () = match priority with None -> Ok () | Some select -> prioritize_admission store.Keeper_chat_operation_store.db select operation in
        inserted := Some operation;
        Ok (Accepted operation))
  in
  match transaction with
  | Ok _ as result -> result
  | Error commit_error ->
    (match commit_error with
     | Keeper_chat_operation_store.Store_unavailable _ ->
       (match !inserted with
        | None -> Error commit_error
        | Some expected ->
          (match Keeper_chat_operation_store.get_with_db store.Keeper_chat_operation_store.db operation_id with
           | Ok (Some observed) when same_admission expected observed ->
             Ok (Accepted observed)
           | Ok _ | Error _ -> Error commit_error))
     | ( Keeper_chat_operation_store.Invalid_input _
       | Keeper_chat_operation_store.Unknown_operation _
       | Keeper_chat_operation_store.Not_queued _
       | Keeper_chat_operation_store.Not_running _
       | Keeper_chat_operation_store.Idempotency_conflict _
       | Keeper_chat_operation_store.Integrity_error _
       | Keeper_chat_operation_store.Native_call_unsettled ) -> Error commit_error)
;;

let blocked_scopes_of ?moving_last ?(released=Scope_set.empty) store ~now ~release_due executions =
  let blocked, due = List.fold_left (fun (blocked, due) (execution : Semantic.t) ->
    match Receipt_wait_state.placement ~now execution with
    | Blocked -> execution.id :: blocked, due
    | In_place when not (Scope_set.mem execution.id released) -> blocked, due
    | (In_place | Join_tail) as place ->
      let pending = if place = Join_tail then Some execution else None in
      match Keeper_execution_scope_id.direct_operation_id execution.id with
      | None -> blocked, due
      | Some id -> blocked, (id, pending) :: due) ([], []) executions in
  let* () = if release_due then Keeper_chat_execution_record.place_due_waits store ~now ~moving_last due else Ok () in
  Ok (Scope_set.of_list blocked)
;;

let blocked_queued_scopes ?moving_last ?released store ~now ~release_due =
  let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
  blocked_scopes_of ?moving_last ?released store ~now ~release_due executions
;;

(* The queued operation whose execution is still open. A restart leaves one:
   it puts the operation back in the queue and keeps its execution, with the
   native call if that is open. The store holds one open execution at a time
   ([semantic_single_running]), so no other operation can open its own before
   this one has run. *)
let interrupted_operation store executions =
  let open_direct (execution : Semantic.t) =
    if Keeper_chat_execution_record.semantic_is_running execution.phase
    then Keeper_execution_scope_id.direct_operation_id execution.id
    else None in
  match List.find_map open_direct executions with
  | None -> Ok None
  | Some operation_id ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    (match operation.state with
     | Operation.Queued -> Ok (Some operation)
     | Running _ | Succeeded _ | Failed _ | Cancelled _ -> Ok None)
;;

let operation_cut_off store =
  let* running = Keeper_chat_operation_store.running_operation_id store in
  match running with
  | Some _ -> Ok running
  | None ->
    let* executions =
      Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
    let+ interrupted = interrupted_operation store executions in
    Option.map (fun (operation : Operation.t) -> operation.operation_id) interrupted
;;

let claimable_queued_with_db ~may_start store ~now ~release_due =
  let db = store.Keeper_chat_operation_store.db in
  let* executions = Keeper_chat_operation_store.semantic_rows db ~active_only:true in
  let* blocked = blocked_scopes_of store ~now ~release_due executions in
  let* interrupted = interrupted_operation store executions in
  let claimable (operation : Operation.t) =
    not (Scope_set.mem (Keeper_execution_scope_id.direct_operation operation.operation_id) blocked)
    && may_start operation in
  match interrupted with
  | Some operation -> Ok (if claimable operation then Some operation else None)
  | None -> with_statement db ~operation:"read claimable original operations"
    ("SELECT " ^ Rows.operation_columns ^ " FROM operations WHERE state = 'queued' AND NOT EXISTS (SELECT 1 FROM operation_batch_members b WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id) ORDER BY sequence")
    (fun statement ->
      let rec read () =
        let rc = Sqlite3.step statement in
        if rc = Sqlite3.Rc.DONE then Ok None
        else if rc = Sqlite3.Rc.ROW then
          let* operation = Rows.operation statement in
          if claimable operation then Ok (Some operation) else read ()
        else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure db "read claimable original operations" rc)) in
      read ())

let has_claimable_queued ?(may_start=fun _ -> true) store ~now =
  let* () = Keeper_chat_operation_store.ensure_open store in
  claimable_queued_with_db ~may_start store ~now ~release_due:false |> Result.map Option.is_some

(* The wake scheduled at defer time rides the process's pool switch and dies
   with it, and the Owner never polls: after a restart, a persisted future
   [not_before] would sit until an unrelated mailbox event unless the owner
   re-arms a wake for it. Several retries can be cooling at once (a cooling op
   is Queued, so another op can claim, defer, and cool behind it); the owner
   re-arms the earliest after start and after every drain wake, so each wake
   chains to the next. *)
let next_runtime_retry_wake store ~now =
  let* () = Keeper_chat_operation_store.ensure_open store in
  Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true
  |> Result.map (fun executions ->
    List.fold_left
      (fun earliest (execution : Semantic.t) ->
        match execution.phase with
        | Semantic.Recovering { origin; _ } ->
          (match origin with
           | Semantic.Runtime_retry retry ->
             (match retry.Semantic.not_before with
              | Some not_before when not_before > now ->
                (match earliest with
                 | Some current when current <= not_before -> earliest
                 | Some _ | None -> Some not_before)
              | Some _ | None -> earliest)
           | Semantic.Input_restart restart ->
             if restart.Semantic.earliest_start > now
             then (match earliest with
               | Some current when current <= restart.Semantic.earliest_start -> earliest
               | Some _ | None -> Some restart.Semantic.earliest_start)
             else earliest
           | Semantic.Unconfirmed_sources | Semantic.Confirmed_undispatched
           | Semantic.Checkpointed _ | Semantic.Official_checkpointed _ | Semantic.Interrupted_execution
           | Semantic.Gate_wait _ | Semantic.Gate_binding _ | Semantic.Input_wait _ -> earliest)
        | Semantic.Preparing | Semantic.Ready | Semantic.Running
        | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _
        | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Settled _ -> earliest)
      None
      executions)


let freeze_batch_with_db db ~may_start ~select (head : Operation.t) =
  let* scoped = has_execution_with_db db head in
  let* existing = Keeper_chat_operation_store.batch_execution_with_db db head.operation_id in
  if Option.is_some existing || scoped then Ok { head with batch_membership = existing }
  else
    let* queued = with_statement db ~operation:"read batch candidates"
      ("SELECT " ^ Rows.operation_columns ^ " FROM operations WHERE state = 'queued' AND NOT EXISTS (SELECT 1 FROM operation_batch_members b WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id) ORDER BY sequence")
      (fun stmt ->
        let rec read acc =
          let rc = Sqlite3.step stmt in
          if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
          else if rc = Sqlite3.Rc.ROW then let* operation = Rows.operation stmt in
              read (operation :: acc)
          else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure db "read batch candidates" rc)) in read []) in
    (* A continuation remains a queued turn in FIFO order even though it
       cannot join a fresh batch. Filtering it out before selection would let
       a later fresh message cross that turn and join the head's execution. *)
    let rec from_head = function
      | [] -> Ok []
      | (operation : Operation.t) :: rest as queued ->
        if Id.equal operation.operation_id head.operation_id
        then fresh_prefix [] queued
        else from_head rest
    and fresh_prefix acc = function
      | [] -> Ok (List.rev acc)
      | (operation : Operation.t) :: rest ->
        let* scoped = has_execution_with_db db operation in
        if scoped || not (may_start operation) then Ok (List.rev acc)
        else
          let* binding = Keeper_chat_operation_store.batch_execution_with_db db operation.operation_id in
          if Option.is_some binding then Ok (List.rev acc)
          else fresh_prefix (operation :: acc) rest
    in
    let* candidates = from_head queued in
    let* plan = select head candidates |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail) in
    match plan with
    | None -> Ok head
    | Some plan ->
      let selected = List.filter (fun (operation : Operation.t) ->
        List.exists (Id.equal operation.operation_id) plan.members) candidates in
      let member_is_candidate member (candidate : Operation.t) =
        Id.equal member candidate.operation_id
      in
      let* () = match selected with
        | first :: _ :: _ when Id.equal first.operation_id head.operation_id
            && List.map (fun (operation : Operation.t) -> operation.operation_id) selected = plan.members
            && List_util.is_prefix ~equal:member_is_candidate plan.members candidates -> Ok ()
        | _ -> Error (Keeper_chat_operation_store.Invalid_input "batch must contain its head and contiguous fresh members in queue order") in
      let* input_json = Keeper_chat_operation_store.canonical_json "batch input" plan.input in
      let* input = Rows.json_of_stored "batch input" input_json in
      let* execution_digest = Operation.execution_digest input
        |> Result.map Agent_core_sha256.to_hex
        |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail) in
      let* () = List.fold_left (fun result (position, (operation : Operation.t)) ->
        let* () = result in
        with_statement db ~operation:"freeze batch member"
          "INSERT INTO operation_batch_members(operation_id, execution_id, position, admitted_digest, admitted_input_json) VALUES (?, ?, ?, ?, ?)" (fun stmt ->
            let* () = bind_text db stmt ~operation:"bind member" 1 (Id.to_string operation.operation_id) in
            let* () = bind_text db stmt ~operation:"bind batch owner" 2 (Id.to_string head.operation_id) in
            let* () = bind_int64 db stmt ~operation:"bind position" 3 (Int64.of_int position) in
            let* () = bind_text db stmt ~operation:"bind frozen digest" 4 operation.execution_digest in
            let* input = Rows.required_option "batch member input" operation.input in
            let* original = Keeper_chat_operation_store.canonical_json "batch member input" input in
            let* () = bind_text db stmt ~operation:"bind frozen original" 5 original in
            expect_done db stmt ~operation:"freeze batch member")) (Ok ()) (List.mapi (fun i operation -> i, operation) selected) in
      let* () = with_statement db ~operation:"freeze batch input"
        "UPDATE operations SET input_json = ?, execution_digest = ? WHERE operation_id = ? AND state = 'queued'" (fun stmt ->
          let* () = bind_text db stmt ~operation:"bind batch input" 1 input_json in
          let* () = bind_text db stmt ~operation:"bind batch digest" 2 execution_digest in
          let* () = bind_text db stmt ~operation:"bind batch owner" 3 (Id.to_string head.operation_id) in
          expect_done db stmt ~operation:"freeze batch input") in
      Ok { head with input = Some input; execution_digest; batch_membership = Some { Operation.execution_id = head.operation_id; input_digest = head.execution_digest } }
;;

let claim_next ?(may_start=fun _ -> true) ?batch store ~now =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* () =
    Operation.validate_timestamp ~field:"started_at" now
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail)
  in
  let result = ref None in
  let transaction =
    Keeper_chat_operation_store.with_transaction store (fun () ->
      let* running =
        single_int64 store.Keeper_chat_operation_store.db ~operation:"count running operation" "SELECT COUNT(*) FROM operations WHERE state = 'running'"
      in
      if Int64.compare running 0L > 0
      then Ok ()
      else
        let* current = claimable_queued_with_db ~may_start store ~now ~release_due:true in
        match current with
        | None -> Ok ()
        | Some current ->
               let* current = match batch with
                 | None -> Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db current.operation_id
                 | Some select -> freeze_batch_with_db store.Keeper_chat_operation_store.db ~may_start ~select current in
               let* expected =
                 Reducer.apply current (Start { started_at = now })
                 |> Result.map_error (Keeper_chat_operation_store.reducer_error current.operation_id)
               in
               let* () =
                 with_statement
                   store.Keeper_chat_operation_store.db
                   ~operation:"mark operation running"
                   "UPDATE operations SET state = 'running', started_at = ? WHERE operation_id = ? AND state = 'queued'"
                   (fun update ->
                      let* () = bind_float store.Keeper_chat_operation_store.db update ~operation:"bind start time" 1 now in
                      let* () = bind_text store.Keeper_chat_operation_store.db update ~operation:"bind claimed id" 2 (Id.to_string current.operation_id) in
                      let* () = expect_done store.Keeper_chat_operation_store.db update ~operation:"mark operation running" in
                      if Sqlite3.changes store.Keeper_chat_operation_store.db = 1
                      then Ok ()
                      else Error (Keeper_chat_operation_store.Integrity_error "queued FIFO head changed under sole writer"))
               in
               result := Some expected;
               Ok ())
  in
  match transaction with
  | Ok () ->
    (match !result with
     | None -> Ok None
     | Some expected ->
       let* observed = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db expected.operation_id in
       if observed = expected
       then Ok (Some observed)
       else Error (Keeper_chat_operation_store.Integrity_error "running operation read-back mismatch"))
  | Error error ->
    (match error, !result with
     | Keeper_chat_operation_store.Store_unavailable _, Some expected ->
       (match Keeper_chat_operation_store.readback_exact store expected error with
        | Ok operation -> Ok (Some operation)
        | Error _ as error -> error)
     | Keeper_chat_operation_store.Store_unavailable _, None -> Error error
     | ( Keeper_chat_operation_store.Invalid_input _
       | Keeper_chat_operation_store.Unknown_operation _
       | Keeper_chat_operation_store.Not_queued _
       | Keeper_chat_operation_store.Not_running _
       | Keeper_chat_operation_store.Idempotency_conflict _
       | Keeper_chat_operation_store.Integrity_error _
       | Keeper_chat_operation_store.Native_call_unsettled ),
       _ -> Error error)
;;

let list_queued store ~after_sequence ~limit =
  let* () = Keeper_chat_operation_store.ensure_open store in
  if limit < 1 || limit > 1_000
  then Error (Keeper_chat_operation_store.Invalid_input "limit must be in 1..1000")
  else
    let* () =
      match after_sequence with
      | None -> Ok ()
      | Some value when Int64.compare value 0L >= 0 -> Ok ()
      | Some _ -> Error (Keeper_chat_operation_store.Invalid_input "after_sequence must be non-negative")
    in
    let sql =
      match after_sequence with
      | None ->
        Printf.sprintf
          "SELECT %s FROM operations WHERE state = 'queued' AND NOT EXISTS (SELECT 1 FROM operation_batch_members b WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id) ORDER BY sequence LIMIT %d"
          Rows.operation_columns
          limit
      | Some _ ->
        Printf.sprintf
          "SELECT %s FROM operations WHERE state = 'queued' AND NOT EXISTS (SELECT 1 FROM operation_batch_members b WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id) AND sequence > ? ORDER BY sequence LIMIT %d"
          Rows.operation_columns
          limit
    in
    with_statement store.Keeper_chat_operation_store.db ~operation:"list queued operations" sql (fun stmt ->
      let* () =
        match after_sequence with
        | None -> Ok ()
        | Some value -> bind_int64 store.Keeper_chat_operation_store.db stmt ~operation:"bind queued cursor" 1 value
      in
      let rec loop operations =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.DONE
        then Ok (List.rev operations)
        else if rc = Sqlite3.Rc.ROW
        then
          let* operation = Rows.operation stmt in
          let* operation = Keeper_chat_operation_store.project_batch_with_db store.Keeper_chat_operation_store.db operation in
          loop (operation :: operations)
        else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure store.Keeper_chat_operation_store.db "list queued operations" rc))
      in
      loop [])
;;

let edit_queued store ~operation_id ~input =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* execution_digest =
    Operation.execution_digest input
    |> Result.map Agent_core_sha256.to_hex
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail)
  in
  let* input_json = Keeper_chat_operation_store.canonical_json "input" input in
  let* input = Rows.json_of_stored "input" input_json in
  let* expected =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    Reducer.apply operation (Edit_queued { input; execution_digest })
    |> Result.map_error (Keeper_chat_operation_store.reducer_error operation_id)
  in
  Keeper_chat_operation_store.persist_and_readback store (fun () ->
    let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
    if List.exists (fun (execution : Semantic.t) ->
        Keeper_execution_scope_id.equal execution.id (Keeper_execution_scope_id.direct_operation operation_id)) executions
    then Error (Keeper_chat_operation_store.Invalid_input "direct continuation input is already admitted")
    else with_statement
      store.Keeper_chat_operation_store.db
      ~operation:"edit queued operation"
      "UPDATE operations SET input_json = ?, execution_digest = ? WHERE operation_id = ? AND state = 'queued'"
      (fun stmt ->
         let* () = bind_text store.Keeper_chat_operation_store.db stmt ~operation:"bind edited input" 1 input_json in
         let* () = bind_text store.Keeper_chat_operation_store.db stmt ~operation:"bind edited digest" 2 execution_digest in
         let* () = bind_text store.Keeper_chat_operation_store.db stmt ~operation:"bind edited operation" 3 (Id.to_string operation_id) in
         let* () = expect_done store.Keeper_chat_operation_store.db stmt ~operation:"edit queued operation" in
         if Sqlite3.changes store.Keeper_chat_operation_store.db = 1 then Ok expected else Error (Keeper_chat_operation_store.Not_queued operation_id)))
;;

let move_queued_to_end store ~now ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let expected = ref None in
  let transaction =
    Keeper_chat_operation_store.with_transaction store (fun () ->
      let* _ = blocked_queued_scopes ~moving_last:operation_id store ~now ~release_due:true in
      let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
      let* () =
        match operation.state with
        | Operation.Queued -> Ok ()
        | Running _ | Succeeded _ | Failed _ | Cancelled _ ->
          Error (Keeper_chat_operation_store.Not_queued operation_id)
      in
        let* sequence = Keeper_chat_operation_store.next_sequence store.Keeper_chat_operation_store.db in
        let* moved =
          Reducer.apply operation (Move_queued { sequence })
          |> Result.map_error (Keeper_chat_operation_store.reducer_error operation_id)
        in
        let* () =
          with_statement
            store.Keeper_chat_operation_store.db
            ~operation:"move queued operation"
            "UPDATE operations SET sequence = ? WHERE operation_id = ? AND state = 'queued'"
            (fun stmt ->
               let* () = bind_int64 store.Keeper_chat_operation_store.db stmt ~operation:"bind moved sequence" 1 sequence in
               let* () = bind_text store.Keeper_chat_operation_store.db stmt ~operation:"bind moved operation" 2 (Id.to_string operation_id) in
               let* () = expect_done store.Keeper_chat_operation_store.db stmt ~operation:"move queued operation" in
               if Sqlite3.changes store.Keeper_chat_operation_store.db = 1 then Ok () else Error (Keeper_chat_operation_store.Not_queued operation_id))
        in
        expected := Some moved;
        Ok ())
  in
  match transaction with
  | Ok () ->
    (match !expected with
     | Some expected ->
       Keeper_chat_operation_store.readback_exact store expected (Keeper_chat_operation_store.Integrity_error "move read-back failed")
     | None -> Error (Keeper_chat_operation_store.Integrity_error "move committed without an expected operation"))
  | Error error ->
    (match error, !expected with
     | Keeper_chat_operation_store.Store_unavailable _, Some expected -> Keeper_chat_operation_store.readback_exact store expected error
     | Keeper_chat_operation_store.Store_unavailable _, None -> Error error
     | ( Keeper_chat_operation_store.Invalid_input _
       | Keeper_chat_operation_store.Unknown_operation _
       | Keeper_chat_operation_store.Not_queued _
       | Keeper_chat_operation_store.Not_running _
       | Keeper_chat_operation_store.Idempotency_conflict _
       | Keeper_chat_operation_store.Integrity_error _
       | Keeper_chat_operation_store.Native_call_unsettled ),
       _ -> Error error)
;;

let move_queued_to_front store ~now ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* () = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* target = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* target = match target.batch_membership with
      | Some member when not (Id.equal member.execution_id operation_id) -> Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db member.execution_id
      | Some _ | None -> Ok target in
    let operation_id = target.Operation.operation_id in
    let* () = match target.state with
      | Operation.Queued -> Ok ()
      | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _
      | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_queued operation_id) in
    let* blocked = blocked_queued_scopes store ~now ~release_due:true in
    let* () = if Scope_set.mem
        (Keeper_execution_scope_id.direct_operation operation_id) blocked then
      Error (Keeper_chat_operation_store.Invalid_input "message is waiting for input, approval, reconciliation, or provider retry; priority cannot make it runnable")
      else Ok () in
    let* queued = with_statement store.Keeper_chat_operation_store.db ~operation:"read queue order"
      ("SELECT " ^ Rows.operation_columns ^ " FROM operations WHERE state = 'queued' AND NOT EXISTS (SELECT 1 FROM operation_batch_members b WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id) ORDER BY sequence")
      (fun stmt ->
        let rec read rows =
          let rc = Sqlite3.step stmt in
          if rc = Sqlite3.Rc.DONE then Ok (List.rev rows)
          else if rc = Sqlite3.Rc.ROW then
            let* row = Rows.operation stmt in read (row :: rows)
          else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure store.Keeper_chat_operation_store.db "read queue order" rc)) in
        read []) in
    match queued with
    | first :: _ when Id.equal first.operation_id operation_id -> Ok ()
    | _ ->
      (* Sequences remain non-negative and unique. Moving every other queued
         row to fresh positions preserves their order without touching running
         work, input, ownership, or operation identities. *)
      let rec move = function
        | [] -> Ok ()
        | (row : Operation.t) :: rest when Id.equal row.operation_id operation_id -> move rest
        | row :: rest ->
          let* sequence = Keeper_chat_operation_store.next_sequence store.Keeper_chat_operation_store.db in
          let* () = with_statement store.Keeper_chat_operation_store.db ~operation:"prioritize queued operation"
            "UPDATE operations SET sequence = ? WHERE operation_id = ? AND state = 'queued'"
            (fun stmt ->
              let* () = bind_int64 store.Keeper_chat_operation_store.db stmt ~operation:"bind sequence" 1 sequence in
              let* () = bind_text store.Keeper_chat_operation_store.db stmt ~operation:"bind operation" 2 (Id.to_string row.operation_id) in
              let* () = expect_done store.Keeper_chat_operation_store.db stmt ~operation:"move queue position" in
              if Sqlite3.changes store.Keeper_chat_operation_store.db = 1 then Ok () else Error (Keeper_chat_operation_store.Not_queued row.operation_id)) in
          move rest in
      move queued) in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  Keeper_chat_operation_store.project_batch_with_db store.Keeper_chat_operation_store.db operation
;;

let move_queued_priority_cohort_to_front store ~now ~operation_id ~predecessors =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* () = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* target = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* target = match target.batch_membership with
      | Some member when not (Id.equal member.execution_id operation_id) ->
        Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db member.execution_id
      | Some _ | None -> Ok target in
    let operation_id = target.Operation.operation_id in
    let* () = match target.state with
      | Operation.Queued -> Ok ()
      | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _
      | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_queued operation_id) in
    let* blocked = blocked_queued_scopes store ~now ~release_due:true in
    let* () =
      if Scope_set.mem
           (Keeper_execution_scope_id.direct_operation operation_id)
           blocked
      then Error (Keeper_chat_operation_store.Invalid_input
        "message is waiting for input, approval, reconciliation, or provider retry; priority cannot make it runnable")
      else Ok () in
    let* () =
      if List.exists (Id.equal operation_id) predecessors
      then Error (Keeper_chat_operation_store.Invalid_input "priority predecessors include the target operation")
      else Ok () in
    let* queued = with_statement store.Keeper_chat_operation_store.db ~operation:"read queue order"
      ("SELECT " ^ Rows.operation_columns ^ " FROM operations WHERE state = 'queued' AND NOT EXISTS (SELECT 1 FROM operation_batch_members b WHERE b.operation_id = operations.operation_id AND b.execution_id <> b.operation_id) ORDER BY sequence")
      (fun stmt ->
        let rec read rows =
          let rc = Sqlite3.step stmt in
          if rc = Sqlite3.Rc.DONE then Ok (List.rev rows)
          else if rc = Sqlite3.Rc.ROW then
            let* row = Rows.operation stmt in read (row :: rows)
          else Error (Keeper_chat_operation_store.Store_unavailable (Sqlite_file.failure store.Keeper_chat_operation_store.db "read queue order" rc)) in
        read []) in
    let* () =
      if List.exists (fun (row : Operation.t) ->
           Id.equal row.operation_id operation_id) queued
      then Ok ()
      else Error (Keeper_chat_operation_store.Integrity_error "queued priority target is absent from queue order") in
    let rec cohort reversed = function
      | [] -> Ok (List.rev (target :: reversed))
      | predecessor :: rest ->
        (match List.find_opt (fun (row : Operation.t) ->
           Id.equal row.operation_id predecessor) queued with
         | None -> cohort reversed rest
         | Some row when row.source <> target.source ->
           Error (Keeper_chat_operation_store.Invalid_input "priority predecessor has a different source")
         | Some row when Scope_set.mem
             (Keeper_execution_scope_id.direct_operation row.operation_id)
             blocked -> cohort reversed rest
         | Some row when List.exists (fun (held : Operation.t) ->
             Id.equal held.operation_id row.operation_id) reversed ->
           Error (Keeper_chat_operation_store.Invalid_input "priority predecessor appears twice")
         | Some row -> cohort (row :: reversed) rest) in
    let* cohort = cohort [] predecessors in
    let desired = cohort @ List.filter (fun (row : Operation.t) ->
      not (List.exists (fun (member : Operation.t) ->
        Id.equal member.operation_id row.operation_id) cohort)) queued in
    let same_order = List.for_all2 (fun (left : Operation.t) (right : Operation.t) ->
      Id.equal left.operation_id right.operation_id) queued desired in
    if same_order then Ok () else
    let rec move = function
      | [] -> Ok ()
      | (row : Operation.t) :: rest ->
        let* sequence = Keeper_chat_operation_store.next_sequence store.Keeper_chat_operation_store.db in
        let* () = with_statement store.Keeper_chat_operation_store.db ~operation:"prioritize queued cohort"
          "UPDATE operations SET sequence = ? WHERE operation_id = ? AND state = 'queued'"
          (fun stmt ->
            let* () = bind_int64 store.Keeper_chat_operation_store.db stmt ~operation:"bind sequence" 1 sequence in
            let* () = bind_text store.Keeper_chat_operation_store.db stmt ~operation:"bind operation" 2
              (Id.to_string row.operation_id) in
            let* () = expect_done store.Keeper_chat_operation_store.db stmt ~operation:"move queue position" in
            if Sqlite3.changes store.Keeper_chat_operation_store.db = 1 then Ok ()
            else Error (Keeper_chat_operation_store.Not_queued row.operation_id)) in
        move rest in
    move desired) in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  Keeper_chat_operation_store.project_batch_with_db store.Keeper_chat_operation_store.db operation
;;
