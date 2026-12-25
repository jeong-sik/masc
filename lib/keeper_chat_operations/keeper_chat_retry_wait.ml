module Operation = Keeper_chat_operation
open Result.Syntax
module Semantic = Keeper_semantic_execution
module Receipt_wait_state = Keeper_receipt_wait_state
module Scope_set = Set.Make (Keeper_execution_scope_id)

let pending_retry = function
  | Some { Semantic.phase = Semantic.Recovering { origin = Semantic.Runtime_retry continuation; _ }; _ } -> Some continuation
  | Some { Semantic.phase = (Semantic.Preparing | Semantic.Ready | Semantic.Running | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _
      | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Settled _
      | Semantic.Recovering {origin = (Semantic.Checkpointed _ | Semantic.Official_checkpointed _ | Semantic.Unconfirmed_sources
          | Semantic.Confirmed_undispatched | Semantic.Input_restart _ | Semantic.Interrupted_execution | Semantic.Gate_wait _ | Semantic.Gate_binding _ | Semantic.Input_wait _); _}); _ }
  | None -> None
;;

let pending_input_restart = function
  | Some { Semantic.phase = Semantic.Recovering { origin = Semantic.Input_restart restart; _ }; _ } -> Some restart
  | Some { Semantic.phase = (Semantic.Preparing | Semantic.Ready | Semantic.Running | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _
      | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Settled _
      | Semantic.Recovering {origin = (Semantic.Checkpointed _ | Semantic.Official_checkpointed _ | Semantic.Unconfirmed_sources
          | Semantic.Confirmed_undispatched | Semantic.Interrupted_execution | Semantic.Runtime_retry _ | Semantic.Gate_wait _ | Semantic.Gate_binding _ | Semantic.Input_wait _); _}); _ }
  | None -> None
;;

let direct_runtime_retry store ~operation_id =
  let* () = if Atomic.exchange Keeper_chat_operation_store.next_runtime_retry_read_fault false
    then Error (Keeper_chat_operation_store.Store_unavailable "injected direct runtime retry read failure") else Ok () in
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (pending_retry execution)
;;

let direct_input_restart store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (pending_input_restart execution)

let defer_direct_runtime_retry store ~now ~operation_id ~execution_digest ~continuation =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let read_existing () =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
    match operation.state, pending_retry execution with
    | Operation.Queued, Some existing when Agent_core_sha256.equal operation.execution_digest execution_digest
        && Semantic.equal_runtime_retry existing continuation -> Ok operation
    | (Operation.Queued | Operation.Running _ | Operation.Succeeded _
       | Operation.Failed _ | Operation.Cancelled _), (Some _ | None) ->
      Error (Keeper_chat_operation_store.Integrity_error "direct continuation commit is not confirmed") in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (Agent_core_sha256.equal operation.execution_digest execution_digest)
    then Error (Keeper_chat_operation_store.Invalid_input "direct continuation execution digest changed")
    else match operation.state with
    | Operation.Queued -> read_existing ()
    | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* current = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* execution = match current with
        | Some execution -> Ok execution
        | None ->
          (match operation.input with
           | None -> Error (Keeper_chat_operation_store.Integrity_error "running direct operation has no input")
           | Some input ->
             let* created = Semantic.create ~id:(Keeper_execution_scope_id.direct_operation operation_id)
                 ~input ~sources:[] ~now
               |> Result.map_error (fun error -> Keeper_chat_operation_store.Invalid_input (Semantic.error_to_string error)) in
             let* ready = Keeper_chat_execution_record.semantic_transition ~now Semantic.Confirm_sources created in
             Keeper_chat_execution_record.semantic_transition ~now Semantic.Begin_execution ready) in
      let* suspended = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Suspend_runtime_retry continuation) execution in
      let* () = match current with
        | None -> Keeper_chat_execution_record.insert_semantic store.Keeper_chat_operation_store.db suspended
        | Some current -> Keeper_chat_execution_record.update_semantic store ~expected:current suspended in
      Keeper_chat_execution_record.requeue_continuation_with_db store.Keeper_chat_operation_store.db operation) in
  match result with
  | Ok _ -> read_existing ()
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) ->
    (match read_existing () with Ok operation -> Ok operation | Error _ -> Error error)
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
      | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) as error -> error
;;

(* Observe all witnesses at one cutoff. A sequence of independent
   updates would place simultaneous releases in callback order and
   could release a timer before its witness extends the wait. *)
let update_direct_runtime_retry_waits store ~now updates =
  let* () = Keeper_chat_operation_store.ensure_open store in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* changed, released = List.fold_left (fun result (operation_id, observed, replacement) ->
      let* changed, released = result in
      let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
      match operation.state with
      | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ ->
        Ok (changed, released)
      | Operation.Queued ->
        let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
        match execution, pending_retry execution with
        | Some expected, Some retry when retry = observed ->
          let* next = Keeper_chat_execution_record.semantic_transition ~now
            (Semantic.Update_runtime_retry_wait {observed; replacement}) expected in
          let* () = Keeper_chat_execution_record.update_semantic store ~expected next in
          let released =
            if Receipt_wait_state.release_at_tail
                 ~before:(Receipt_wait_state.placement ~now expected)
                 ~after:(Receipt_wait_state.placement ~now next)
            then Scope_set.add expected.id released else released in
          Ok (operation_id :: changed, released)
        | Some _, Some _ | Some _, None | None, Some _ | None, None -> Ok (changed, released))
      (Ok ([], Scope_set.empty)) updates in
    let* () = if Scope_set.is_empty released then Ok ()
      else Keeper_chat_operation_queue.blocked_queued_scopes ~released store ~now ~release_due:true |> Result.map ignore in
    Ok (List.rev changed))
;;

let update_direct_runtime_retry_wait store ~now ~operation_id ~observed ~replacement =
  update_direct_runtime_retry_waits store ~now [operation_id, observed, replacement]
  |> Result.map (fun ids -> not (List.is_empty ids))
;;

(* A chat turn that stalled before it saved any tool result has nothing to
   resume from. It returns to the queue holding only its admitted input, a run
   count and the earliest time the next run may start. This is the function
   [defer_direct_runtime_retry] is not: that one keeps a checkpoint and asks the
   failed step again, this one keeps no progress and starts over. *)
let defer_direct_input_restart store ~now ~operation_id ~execution_digest ~restart =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let read_existing () =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
    match operation.state, pending_input_restart execution with
    | Operation.Queued, Some existing when Agent_core_sha256.equal operation.execution_digest execution_digest
        && Semantic.equal_input_restart existing restart -> Ok operation
    | (Operation.Queued | Operation.Running _ | Operation.Succeeded _
       | Operation.Failed _ | Operation.Cancelled _), (Some _ | None) ->
      Error (Keeper_chat_operation_store.Integrity_error "direct input restart commit is not confirmed") in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (Agent_core_sha256.equal operation.execution_digest execution_digest)
    then Error (Keeper_chat_operation_store.Invalid_input "direct input restart execution digest changed")
    else match operation.state with
    | Operation.Queued -> read_existing ()
    | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* current = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* execution = match current with
        | Some execution -> Ok execution
        | None ->
          (match operation.input with
           | None -> Error (Keeper_chat_operation_store.Integrity_error "running direct operation has no input")
           | Some input ->
             let* created = Semantic.create ~id:(Keeper_execution_scope_id.direct_operation operation_id)
                 ~input ~sources:[] ~now
               |> Result.map_error (fun error -> Keeper_chat_operation_store.Invalid_input (Semantic.error_to_string error)) in
             let* ready = Keeper_chat_execution_record.semantic_transition ~now Semantic.Confirm_sources created in
             Keeper_chat_execution_record.semantic_transition ~now Semantic.Begin_execution ready) in
      let* suspended = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Suspend_input_restart restart) execution in
      let* () = match current with
        | None -> Keeper_chat_execution_record.insert_semantic store.Keeper_chat_operation_store.db suspended
        | Some current -> Keeper_chat_execution_record.update_semantic store ~expected:current suspended in
      Keeper_chat_execution_record.requeue_continuation_with_db store.Keeper_chat_operation_store.db operation) in
  match result with
  | Ok _ -> read_existing ()
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) ->
    (match read_existing () with Ok operation -> Ok operation | Error _ -> Error error)
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
      | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) as error -> error
;;

(* The claimed operation takes up its restart: the execution leaves
   [Recovering] for [Running] and the turn that follows starts from the
   admitted input. [None] means the operation carries no restart, which is
   every operation that was not deferred by [defer_direct_input_restart]. *)
let begin_direct_input_restart store ~now ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let begun = ref None in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    match operation.state with
    | Operation.Queued | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      match execution with
      | None -> Ok None
      | Some expected ->
        (match pending_input_restart execution with
         | None -> Ok None
         | Some restart ->
           let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Resume_input_restart restart) expected in
           let* outstanding = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
           if List.exists (fun (entry : Semantic.t) -> Keeper_chat_execution_record.semantic_is_running entry.phase
               && not (Keeper_execution_scope_id.equal entry.id expected.id)) outstanding
           then Error (Keeper_chat_operation_store.Integrity_error "another semantic execution owns the running slot")
           else begin
             begun := Some (next, restart);
             let* () = Keeper_chat_execution_record.update_semantic store ~expected next in
             Ok (Some restart)
           end)) in
  match result with
  | Ok _ as ok -> ok
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) ->
    (match !begun with
     | None -> Error error
     | Some (expected, restart) ->
       (match Keeper_chat_operation_store.semantic_get_with_db store.Keeper_chat_operation_store.db expected.id with
        | Ok (Some observed) when Semantic.to_json observed = Semantic.to_json expected -> Ok (Some restart)
        | Ok _ | Error _ -> Error error))
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
      | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) as error -> error
;;

let resume_direct_runtime_retry store ~now ~operation_id ~observed =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let expected_next = ref None in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    match operation.state with
    | Operation.Queued | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      match execution with
      | None -> Error (Keeper_chat_operation_store.Integrity_error "direct operation has no durable continuation")
      | Some expected ->
        let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Resume_runtime_retry observed) expected in
        let* outstanding = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
        if List.exists (fun (entry : Semantic.t) -> Keeper_chat_execution_record.semantic_is_running entry.phase
            && not (Keeper_execution_scope_id.equal entry.id expected.id)) outstanding
        then Error (Keeper_chat_operation_store.Integrity_error "another semantic execution owns the running slot")
        else (expected_next := Some next; Keeper_chat_execution_record.update_semantic store ~expected next)) in
  match result with
  | Ok () -> Ok ()
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) ->
    (match !expected_next with
     | None -> Error error
     | Some expected ->
       (match Keeper_chat_operation_store.semantic_get_with_db store.Keeper_chat_operation_store.db expected.id with
        | Ok (Some observed) when Semantic.to_json observed = Semantic.to_json expected -> Ok ()
        | Ok _ | Error _ -> Error error))
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
      | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) as error -> error
;;
