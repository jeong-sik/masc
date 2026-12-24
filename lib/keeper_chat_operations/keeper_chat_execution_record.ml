module Operation = Keeper_chat_operation
module Rows = Keeper_chat_operation_stored_row
open Keeper_chat_operation_statement
open Result.Syntax
module Reducer = Keeper_chat_operation_reducer
module Id = Operation.Operation_id
module Semantic = Keeper_semantic_execution
module Receipt_wait_state = Keeper_receipt_wait_state

let semantic_is_running = function
  | Semantic.Running | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _ -> true
  | Semantic.Preparing | Semantic.Ready | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Recovering _ | Semantic.Settled _ -> false

(* A direct record a restart interrupted, with no native call and no
   checkpoint or Gate approval that another reader of the outstanding records
   keeps alive. [Some] names its operation. *)
let interrupted_without_references (execution : Semantic.t) =
  match execution.phase, execution.native_call with
  | Semantic.Recovering {origin = Semantic.Interrupted_execution; _}, Keeper_native_call.No_native_call ->
    if List.is_empty (Semantic.checkpoint_references execution)
       && List.is_empty (Semantic.gate_approval_ids execution)
    then Keeper_execution_scope_id.direct_operation_id execution.id
    else None
  | Semantic.Recovering {origin = Semantic.Interrupted_execution; _},
    (Keeper_native_call.Active _ | Keeper_native_call.Terminal_unacknowledged _)
  | (Semantic.Preparing | Semantic.Ready | Semantic.Running | Semantic.Preparing_checkpoint _
    | Semantic.Preparation_wait _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _
    | Semantic.Suspended _ | Semantic.Settled _
    | Semantic.Recovering {origin = (Semantic.Unconfirmed_sources | Semantic.Confirmed_undispatched | Semantic.Input_restart _
        | Semantic.Checkpointed _ | Semantic.Official_checkpointed _ | Semantic.Runtime_retry _
        | Semantic.Gate_wait _ | Semantic.Gate_binding _ | Semantic.Input_wait _); _}),
    (Keeper_native_call.No_native_call | Keeper_native_call.Active _
    | Keeper_native_call.Terminal_unacknowledged _) -> None
;;

(* No action resumes [Interrupted_execution], and an operation that ended never
   runs again. Such a record of an ended operation holds no work back, while it
   keeps its input and the fact that its effect is unknown. *)
let unresumable_interruption (operation : Operation.t) (execution : Semantic.t) =
  match interrupted_without_references execution, operation.state with
  | Some operation_id, (Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _) ->
    Id.equal operation_id operation.operation_id
  | Some _, (Operation.Queued | Operation.Running _)
  | None, (Operation.Queued | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _
          | Operation.Cancelled _) -> false
;;

(* The unsettled records that still hold work back. *)
let outstanding_semantic_rows db =
  let* executions = Keeper_chat_operation_store.semantic_rows db ~active_only:true in
  List.fold_left (fun result (execution : Semantic.t) ->
    let* kept = result in
    match interrupted_without_references execution with
    | None -> Ok (execution :: kept)
    | Some operation_id ->
      let* operation = Keeper_chat_operation_store.get_with_db db operation_id in
      (match operation with
       | None -> Error (Keeper_chat_operation_store.Unknown_operation operation_id)
       | Some operation ->
         Ok (if unresumable_interruption operation execution then kept else execution :: kept)))
    (Ok []) executions
  |> Result.map List.rev
;;

let input_wait_state = function
  | Some {Semantic.phase=Semantic.Recovering {origin=Semantic.Input_wait waiting;_};_} -> Some waiting
  | Some {Semantic.phase=(Semantic.Preparing | Semantic.Ready | Semantic.Running
      | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _ | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Settled _
      | Semantic.Recovering {origin=(Semantic.Unconfirmed_sources | Semantic.Confirmed_undispatched | Semantic.Input_restart _
          | Semantic.Checkpointed _ | Semantic.Official_checkpointed _ | Semantic.Interrupted_execution
          | Semantic.Runtime_retry _ | Semantic.Gate_wait _ | Semantic.Gate_binding _);_});_}
  | None -> None

let gate_state = function
  | Some {Semantic.phase=Semantic.Recovering {origin=Semantic.Gate_wait state; _}; _} -> Some state
  | Some {Semantic.phase=(Semantic.Preparing | Semantic.Ready | Semantic.Running
      | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _ | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Settled _
      | Semantic.Recovering {origin=(Semantic.Runtime_retry _ | Semantic.Checkpointed _ | Semantic.Official_checkpointed _
          | Semantic.Unconfirmed_sources | Semantic.Confirmed_undispatched | Semantic.Input_restart _ | Semantic.Interrupted_execution | Semantic.Gate_binding _ | Semantic.Input_wait _); _}); _}
  | None -> None

let semantic_canonical execution = Keeper_chat_operation_store.canonical_json "semantic execution" (Semantic.to_json execution)

let update_semantic store ~expected next =
  let db = store.Keeper_chat_operation_store.db in
  let* expected_bytes = semantic_canonical expected in
  let* bytes = semantic_canonical next in
  with_statement db ~operation:"CAS semantic execution"
    "UPDATE semantic_executions SET revision = ?, phase = ?, record_json = ? WHERE scope_key = ? AND revision = ? AND record_json = ?"
    (fun stmt ->
      let* () = bind_int64 db stmt ~operation:"bind next revision" 1 next.revision in
      let* () = bind_text db stmt ~operation:"bind next phase" 2 (Semantic.phase_name next.phase) in
      let* () = bind_text db stmt ~operation:"bind next execution record" 3 bytes in
      let* () = bind_text db stmt ~operation:"bind expected identity" 4 (Rows.scope_key expected.id) in
      let* () = bind_int64 db stmt ~operation:"bind expected revision" 5 expected.revision in
      let* () = bind_text db stmt ~operation:"bind expected exact record" 6 expected_bytes in
      let* () = expect_done db stmt ~operation:"CAS semantic execution" in
      if Sqlite3.changes db = 1 then (Keeper_chat_operation_store.record_dropped store ~before:expected ~after:next; Ok ())
      else Error (Keeper_chat_operation_store.Integrity_error "semantic CAS did not update its exact record"))
;;

let semantic_error_to_store_error = function
  | Semantic.Native_call_unsettled -> Keeper_chat_operation_store.Native_call_unsettled
  | (Semantic.Invalid_record _ | Semantic.Invalid_transition _ | Semantic.Revision_exhausted) as error ->
    Keeper_chat_operation_store.Integrity_error (Semantic.error_to_string error)
;;

(* A queued operation whose wait just ended becomes claimable now, so it
   queues behind input that arrived while it waited. A repeated request that
   leaves it in the same readiness keeps its position (#52408). *)
let reorder_after_release_with_db db operation ~before ~after =
  if Receipt_wait_state.release_at_tail ~before ~after
  then
    let* sequence = Keeper_chat_operation_store.next_sequence db in
    let* moved = Reducer.apply operation (Reducer.Move_queued {sequence})
      |> Result.map_error (Keeper_chat_operation_store.reducer_error operation.Operation.operation_id) in
    let* () = with_statement db ~operation:"move released operation"
      "UPDATE operations SET sequence = ? WHERE operation_id = ? AND state = 'queued'"
      (fun statement ->
        let* () = bind_int64 db statement ~operation:"bind released sequence" 1 sequence in
        let* () = bind_text db statement ~operation:"bind released operation" 2 (Id.to_string operation.operation_id) in
        let* () = expect_done db statement ~operation:"move released operation" in
        if Sqlite3.changes db = 1 then Ok () else Error (Keeper_chat_operation_store.Not_queued operation.operation_id)) in
    Ok moved
  else Ok operation
;;

let consume_wait store ~now expected =
  let* next = Semantic.consume_due_wait ~now expected
    |> Result.map_error semantic_error_to_store_error in
  update_semantic store ~expected next
;;

(* The scope index is ordered by identity. Preserve the previous order
   of simultaneous releases, and consume the timer and take its new
   place in the same transaction as the claim or priority change. *)
let place_due_waits store ~now ~moving_last due =
  let* rows = List.fold_left (fun result (operation_id, execution) ->
    let* rows = result in
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    match operation.state with
    | Operation.Queued -> Ok ((operation, execution) :: rows)
    | Running _ | Succeeded _ | Failed _ | Cancelled _ -> Ok rows) (Ok []) due in
  let compare ((a : Operation.t), _) ((b : Operation.t), _) =
    Int64.compare a.sequence b.sequence in
  List.fold_left (fun result (operation, expected) ->
    let* () = result in
    let* () = match expected with
      | None -> Ok () (* The revalidation already advanced the revision. *)
      | Some previous -> consume_wait store ~now previous in
    if Option.fold ~none:false ~some:(Id.equal operation.Operation.operation_id) moving_last
    then Ok () (* The explicit move assigns this row its position. *)
    else
      let* _moved = reorder_after_release_with_db store.Keeper_chat_operation_store.db operation
          ~before:Receipt_wait_state.Join_tail ~after:Receipt_wait_state.In_place in
      Ok ()) (Ok ()) (List.sort compare rows)
;;

type semantic_error =
  | Semantic_store_error of Keeper_chat_operation_store.error
  | Admission_conflict of Keeper_execution_scope_id.t
  | Sources_owned of Keeper_execution_scope_id.t list
  | Invalid_execution of Semantic.error

type semantic_admission = Semantic_created of Semantic.t | Semantic_existing of Semantic.t

let semantic_error_to_string = function
  | Semantic_store_error error -> Keeper_chat_operation_store.error_to_string error
  | Admission_conflict id -> "semantic admission conflict: " ^ Rows.scope_key id
  | Sources_owned ids -> "selected sources already belong to: " ^ String.concat ", " (List.map Rows.scope_key ids)
  | Invalid_execution error -> Semantic.error_to_string error
;;
let semantic_store_result result = Result.map_error (fun error -> Semantic_store_error error) result

let semantic_get store id =
  let* () = Keeper_chat_operation_store.ensure_open store |> semantic_store_result in
  Keeper_chat_operation_store.semantic_get_with_db store.Keeper_chat_operation_store.db id |> semantic_store_result
;;
let semantic_outstanding store =
  let* () = Keeper_chat_operation_store.ensure_open store |> semantic_store_result in
  Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true |> semantic_store_result
;;
let with_semantic_transaction store f =
  let* () = Keeper_chat_operation_store.ensure_open store |> semantic_store_result in
  Keeper_chat_operation_store.in_transaction store ~begin_operation:"begin semantic operation transaction"
    ~store_error:(fun error -> Semantic_store_error error) f
;;
let insert_semantic db execution =
  let* bytes = semantic_canonical execution in
  with_statement db ~operation:"persist semantic admission"
    "INSERT INTO semantic_executions(scope_key, revision, phase, record_json) VALUES (?, ?, ?, ?)"
    (fun stmt ->
      let* () = bind_text db stmt ~operation:"bind execution identity" 1 (Rows.scope_key execution.id) in
      let* () = bind_int64 db stmt ~operation:"bind execution revision" 2 execution.revision in
      let* () = bind_text db stmt ~operation:"bind execution phase" 3 (Semantic.phase_name execution.phase) in
      let* () = bind_text db stmt ~operation:"bind initialized frame and membership" 4 bytes in
      expect_done db stmt ~operation:"persist semantic admission")
;;
(* Every semantic write that can stop naming a reference is this CAS: an
   insert names only new references, and no row is deleted. *)
let same_source (left : Semantic.source_member) (right : Semantic.source_member) =
  left.post_id = right.post_id && left.admitted_revision = right.admitted_revision
  && Agent_core_sha256.equal left.source_sha256 right.source_sha256
;;
let semantic_prepare store ~id ~input ~sources ~now =
  let* candidate = Semantic.create ~id ~input ~sources ~now |> Result.map_error (fun error -> Invalid_execution error) in
  with_semantic_transaction store (fun () ->
    let* existing = Keeper_chat_operation_store.semantic_get_with_db store.Keeper_chat_operation_store.db id |> semantic_store_result in
    match existing with
    | Some current when Semantic.same_admission current candidate -> Ok (Semantic_existing current)
    | Some _ -> Error (Admission_conflict id)
    | None ->
        let* outstanding = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true |> semantic_store_result in
        let owners = List.filter (fun (execution : Semantic.t) ->
          List.exists (fun selected -> List.exists (same_source selected)
            (execution.sources @ execution.current_sources)) sources) outstanding in
        if owners <> [] then Error (Sources_owned (List.map (fun (execution : Semantic.t) -> execution.id) owners))
        else
          let* () = insert_semantic store.Keeper_chat_operation_store.db candidate |> semantic_store_result in
          Ok (Semantic_created candidate))
;;

let direct_execution_with_db db (operation : Operation.t) =
  let* execution = Keeper_chat_operation_store.semantic_get_with_db db (Keeper_execution_scope_id.direct_operation operation.operation_id) in
  match execution with
  | None -> Ok None
  | Some execution ->
    let* () = if String.equal execution.Semantic.input_sha256 operation.execution_digest
      then Ok () else Error (Keeper_chat_operation_store.Integrity_error "direct continuation operation digest changed") in
    let* () = match operation.input, execution.Semantic.input with
      | Some input, Some saved when String.equal execution.input_sha256 operation.execution_digest ->
        let* input = Keeper_chat_operation_store.canonical_json "operation continuation input" input in
        let* saved = Keeper_chat_operation_store.canonical_json "semantic continuation input" saved in
        if String.equal input saved then Ok ()
        else Error (Keeper_chat_operation_store.Integrity_error "direct continuation input differs from operation")
      | None, None when Operation.is_terminal operation.state && Semantic.is_terminal execution -> Ok ()
      | None, Some _ when unresumable_interruption operation execution -> Ok ()
      | (Some _ | None), (Some _ | None) ->
        Error (Keeper_chat_operation_store.Integrity_error "direct continuation input binding is not current") in
    Ok (Some execution)
;;

(* A requeued continuation already used its turn on the slot. It keeps its
   identity and frozen input but takes a fresh queue position, so input
   submitted while it ran is claimed first (#52408). *)
let requeue_continuation_with_db db operation =
  let* requeued = Reducer.apply operation Reducer.Requeue_continuation
    |> Result.map_error (Keeper_chat_operation_store.reducer_error operation.Operation.operation_id) in
  let* sequence = Keeper_chat_operation_store.next_sequence db in
  let* moved = Reducer.apply requeued (Reducer.Move_queued {sequence})
    |> Result.map_error (Keeper_chat_operation_store.reducer_error operation.operation_id) in
  let* () = with_statement db ~operation:"requeue checkpointed direct operation"
    "UPDATE operations SET state = 'queued', started_at = NULL, sequence = ? WHERE operation_id = ? AND state = 'running'"
    (fun statement ->
      let* () = bind_int64 db statement ~operation:"bind continuation sequence" 1 sequence in
      let* () = bind_text db statement ~operation:"bind continuation operation" 2 (Id.to_string operation.operation_id) in
      let* () = expect_done db statement ~operation:"requeue checkpointed direct operation" in
      if Sqlite3.changes db = 1 then Ok () else Error (Keeper_chat_operation_store.Not_running operation.operation_id)) in
  Ok moved
;;

let reorder_released_execution_with_db store ~now operation ~expected next =
  let before = Receipt_wait_state.placement ~now expected in
  let after = Receipt_wait_state.placement ~now next in
  let* () = match after with
    | Join_tail -> consume_wait store ~now next
    | Blocked | In_place -> Ok () in
  reorder_after_release_with_db store.Keeper_chat_operation_store.db operation ~before ~after
;;

let semantic_transition ~now action execution =
  Semantic.apply ~now action execution |> Result.map_error semantic_error_to_store_error
;;

let confirm_semantic_transition store expected result =
  match result with
  | Ok _ -> result
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) ->
    (match !expected with
     | None -> Error error
     | Some (next, value) ->
       match Keeper_chat_operation_store.semantic_get_with_db store.Keeper_chat_operation_store.db next.Semantic.id with
       | Ok (Some observed) when Semantic.to_json observed = Semantic.to_json next -> Ok value
       | Ok (Some _) | Ok None | Error _ -> Error error)
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
      | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) -> result
