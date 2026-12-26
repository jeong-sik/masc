module Operation = Keeper_chat_operation
open Result.Syntax
module Semantic = Keeper_semantic_execution

type preparation_wait_observation =
  { revision : int64; execution_digest : string; waiting : Semantic.preparation_wait }

let direct_preparation_wait store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (match execution with
    | Some {Semantic.phase=Semantic.Preparation_wait waiting;revision;_} ->
      Some {revision;execution_digest=operation.execution_digest;waiting}
    | Some {Semantic.phase=Semantic.Preparing | Semantic.Ready | Semantic.Running
            | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _
            | Semantic.Resuming_gate _ | Semantic.Recovering _
            | Semantic.Suspended _ | Semantic.Settled _; _}
    | None -> None)
;;

let wait_direct_preparation store ~now ~operation_id ~execution_digest ~observed ~detail =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let read_confirmed () =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* waiting = direct_preparation_wait store ~operation_id in
    match operation.state, waiting with
    | Operation.Queued, Some waiting
        when String.equal execution_digest waiting.execution_digest
          && Semantic.equal_gate_checkpoint observed waiting.waiting.checkpoint
          && String.equal detail waiting.waiting.detail -> Ok operation
    | (Operation.Queued | Operation.Running _ | Operation.Succeeded _
       | Operation.Failed _ | Operation.Cancelled _), None
    | (Operation.Running _ | Operation.Succeeded _ | Operation.Failed _
       | Operation.Cancelled _), Some _
    | Operation.Queued, Some _ ->
      Error (Keeper_chat_operation_store.Integrity_error "preparation wait commit is not confirmed") in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (String.equal operation.execution_digest execution_digest)
    then Error (Keeper_chat_operation_store.Invalid_input "preparation wait execution digest changed")
    else match operation.state with
    | Operation.Queued -> read_confirmed ()
    | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* expected = Option.to_result ~none:(Keeper_chat_operation_store.Integrity_error "preparation wait has no admitted checkpoint") execution in
      let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Wait_preparation {observed;detail}) expected in
      let* () = Keeper_chat_execution_record.update_semantic store ~expected next in
      Keeper_chat_execution_record.requeue_continuation_with_db store.Keeper_chat_operation_store.db operation) in
  match result with
  | Ok _ -> read_confirmed ()
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) ->
    (match read_confirmed () with
     | Ok operation -> Ok operation
     | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
              | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Store_unavailable _ | Keeper_chat_operation_store.Integrity_error _
              | Keeper_chat_operation_store.Native_call_unsettled) -> Error error)
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
           | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) as error -> error
;;

(* [Preparing_checkpoint] is a positive durable exclusion of client entry:
   the adapter must commit [Enter_official_checkpoint] before it proceeds. *)
let block_preparing_with_db store ~now ~detail operation execution =
  match operation.Operation.state, execution with
  | Operation.Running _, Some ({Semantic.phase=Semantic.Preparing_checkpoint observed;_} as expected) ->
    let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Wait_preparation {observed=Semantic.Official_client observed;detail}) expected in
    let* () = Keeper_chat_execution_record.update_semantic store ~expected next in
    Keeper_chat_execution_record.requeue_continuation_with_db store.Keeper_chat_operation_store.db operation |> Result.map Option.some
  | (Operation.Queued | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _), _
  | Operation.Running _,
    (None
    | Some {Semantic.phase=Semantic.Preparing | Semantic.Ready | Semantic.Running
            | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _
            | Semantic.Recovering _ | Semantic.Preparation_wait _
            | Semantic.Suspended _ | Semantic.Settled _; _}) -> Ok None
;;

let block_preparing_operations store ~now =
  let* () = Keeper_chat_operation_store.ensure_open store in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
    List.fold_left (fun result (execution : Semantic.t) ->
      let* () = result in
      match execution.phase, Keeper_execution_scope_id.direct_operation_id execution.id with
      | Semantic.Preparing_checkpoint _, Some operation_id ->
        let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
        let* _ = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
        block_preparing_with_db store ~now ~detail:"official checkpoint preparation interrupted before dispatch admission"
          operation (Some execution) |> Result.map (fun _ -> ())
      | (Semantic.Preparing | Semantic.Ready | Semantic.Running
         | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _
         | Semantic.Recovering _ | Semantic.Preparation_wait _
         | Semantic.Suspended _ | Semantic.Settled _), _
      | Semantic.Preparing_checkpoint _, None -> Ok ()) (Ok ()) executions)
;;

(* Both phases it leaves say that no client was entered: [Ready] for a claimed
   request, [Preparing_checkpoint] for a resumed client checkpoint. A native
   call that ended before this client is let go of in the same transaction: a
   restart must not go on from it once the client runs, because only the client
   records what it does. *)
let enter_direct_preparation store ~now ~operation_id ~execution_digest =
  let* () = Keeper_chat_operation_store.ensure_open store in
  (* An uncertain admission write is never reconciled into client entry. *)
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (String.equal operation.execution_digest execution_digest)
    then Error (Keeper_chat_operation_store.Invalid_input "preparation dispatch execution digest changed")
    else match operation.state with
    | Operation.Running _ ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      (match execution with
       | Some ({Semantic.phase=Semantic.Preparing_checkpoint _;_} as expected) ->
         let* next = Keeper_chat_execution_record.semantic_transition ~now Semantic.Enter_official_checkpoint expected in
         Keeper_chat_execution_record.update_semantic store ~expected next
       | Some ({Semantic.phase=Semantic.Ready;_} as expected) ->
         let* next = Keeper_chat_execution_record.semantic_transition ~now Semantic.Begin_execution expected in
         Keeper_chat_execution_record.update_semantic store ~expected next
       | Some {Semantic.phase=Semantic.Running | Semantic.Resuming_runtime_retry _
               | Semantic.Resuming_gate _;_} ->
         Keeper_chat_native_call.apply_direct_native_call_with_db store ~now ~operation_id
           ~execution_digest Keeper_native_call.Release
         |> Result.map (fun (_ : Semantic.t) -> ())
       | None -> Error (Keeper_chat_operation_store.Integrity_error "running direct operation has no execution record")
       | Some {Semantic.phase=Semantic.Preparing | Semantic.Recovering _ | Semantic.Preparation_wait _
               | Semantic.Suspended _ | Semantic.Settled _; _} ->
         Error (Keeper_chat_operation_store.Invalid_input "official preparation no longer owns dispatch admission"))
    | Operation.Queued | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ ->
      Error (Keeper_chat_operation_store.Not_running operation_id))
;;

let retry_direct_preparation store ~now ~operation_id ~expected_revision ~execution_digest =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let expected_commit = ref None in
  let read_confirmed () =
    match !expected_commit with
    | None -> Error (Keeper_chat_operation_store.Integrity_error "preparation retry has no expected transition")
    | Some (operation, next) ->
      let* () = if Atomic.exchange Keeper_chat_operation_store.next_preparation_retry_read_fault false
        then Error (Keeper_chat_operation_store.Store_unavailable "injected preparation retry confirmation read failure") else Ok () in
      let* current = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db current in
      (match execution with
       | Some execution when Operation.to_json current = Operation.to_json operation
           && Semantic.to_json execution = Semantic.to_json next -> Ok current
       | Some _ | None -> Error (Keeper_chat_operation_store.Integrity_error "preparation retry commit is not confirmed")) in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (String.equal operation.execution_digest execution_digest)
    then Error (Keeper_chat_operation_store.Invalid_input "preparation retry execution digest changed")
    else match operation.state with
    | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_queued operation_id)
    | Operation.Queued ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      match execution with
      | Some ({Semantic.phase=Semantic.Preparation_wait waiting;revision;_} as expected)
          when Int64.equal revision expected_revision ->
        let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Retry_preparation waiting) expected in
        let* () = Keeper_chat_execution_record.update_semantic store ~expected next in
        let* operation = Keeper_chat_execution_record.reorder_released_execution_with_db store ~now operation ~expected next in
        expected_commit := Some (operation, next);
        Ok operation
      | Some {Semantic.phase=Semantic.Preparing | Semantic.Ready | Semantic.Running
              | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _
              | Semantic.Resuming_gate _ | Semantic.Recovering _ | Semantic.Preparation_wait _
              | Semantic.Suspended _ | Semantic.Settled _; _}
      | None -> Error (Keeper_chat_operation_store.Invalid_input "preparation retry revision or state changed")) in
  match result with
  | Ok _ -> read_confirmed ()
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) ->
    (match read_confirmed () with Ok operation -> Ok operation | Error _ -> Error error)
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
      | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) as error -> error
;;
