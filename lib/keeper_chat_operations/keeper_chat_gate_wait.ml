module Operation = Keeper_chat_operation
open Result.Syntax
module Semantic = Keeper_semantic_execution

let direct_gate_state store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (Keeper_chat_execution_record.gate_state execution)

let direct_gate_waits store =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
  List.fold_left (fun result (execution : Semantic.t) ->
    let* rows = result in
    match Keeper_execution_scope_id.direct_operation_id execution.id, Keeper_chat_execution_record.gate_state (Some execution) with
    | Some operation_id, Some waiting ->
      let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
      let* _ = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      Ok ((operation_id, waiting) :: rows)
    | None, _ | Some _, None -> Ok rows) (Ok []) executions |> Result.map List.rev

let direct_gate_bindings store =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
  List.fold_left (fun result (execution : Semantic.t) ->
    let* rows = result in
    match Keeper_execution_scope_id.direct_operation_id execution.id with
    | None -> Ok rows
    | Some operation_id ->
      match execution.phase with
      | Semantic.Recovering {origin=Semantic.Gate_binding binding; _} ->
        let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
        let* _ = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
        Ok ((operation_id, binding) :: rows)
      | Semantic.Recovering {origin=(Semantic.Unconfirmed_sources | Semantic.Confirmed_undispatched | Semantic.Input_restart _
          | Semantic.Checkpointed _ | Semantic.Official_checkpointed _ | Semantic.Interrupted_execution | Semantic.Runtime_retry _ | Semantic.Gate_wait _ | Semantic.Input_wait _); _}
      | Semantic.Preparing | Semantic.Ready | Semantic.Running | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _
      | Semantic.Resuming_gate _ | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Settled _ -> Ok rows) (Ok []) executions |> Result.map List.rev

let direct_gate_obligations store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (Option.fold ~none:[] ~some:(fun (execution : Semantic.t) -> execution.gate_obligations) execution)

let direct_gate_told store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  match execution with
  | Some {Semantic.phase=Semantic.Resuming_gate (_, {Semantic.obligation; _}); gate_obligations; _} ->
    Ok (if List.mem obligation gate_obligations then Some obligation else None)
  | Some {Semantic.phase=(Semantic.Recovering {origin=(Semantic.Gate_wait _ | Semantic.Gate_binding _); _}
      | Semantic.Settled _); _}
  | None -> Ok None
  | Some {Semantic.phase=(Semantic.Preparing | Semantic.Ready | Semantic.Running | Semantic.Preparing_checkpoint _
      | Semantic.Resuming_runtime_retry _ | Semantic.Preparation_wait _ | Semantic.Suspended _
      | Semantic.Recovering {origin=(Semantic.Unconfirmed_sources | Semantic.Confirmed_undispatched
          | Semantic.Input_restart _ | Semantic.Checkpointed _ | Semantic.Official_checkpointed _
          | Semantic.Interrupted_execution | Semantic.Runtime_retry _ | Semantic.Input_wait _); _}); gate_obligations; _} ->
    (match gate_obligations with
     | [] -> Ok None
     | [ obligation ] -> Ok (Some obligation)
     | _ :: _ :: _ ->
       Error (Keeper_chat_operation_store.Integrity_error "a request that waits for no approval owes more than one"))

let direct_gate_binding store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  match execution with
  | Some {Semantic.phase=Semantic.Recovering {origin=Semantic.Gate_binding binding; _}; _} -> Ok (Some binding)
  | Some {Semantic.phase=(Semantic.Preparing | Semantic.Ready | Semantic.Running | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _
      | Semantic.Resuming_gate _ | Semantic.Preparation_wait _ | Semantic.Suspended _ | Semantic.Settled _
      | Semantic.Recovering {origin=(Semantic.Runtime_retry _ | Semantic.Gate_wait _ | Semantic.Checkpointed _ | Semantic.Official_checkpointed _
          | Semantic.Unconfirmed_sources | Semantic.Confirmed_undispatched | Semantic.Input_restart _ | Semantic.Interrupted_execution | Semantic.Input_wait _); _}); _}
  | None -> Ok None

let defer_direct_gate store ~now ~operation_id ~execution_digest ~waiting =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let readback () =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* state = direct_gate_state store ~operation_id in
    match operation.state, state with
    | Operation.Queued, Some state when Semantic.equal_gate_wait state.waiting waiting
        && Agent_core_sha256.equal operation.execution_digest execution_digest -> Ok operation
    | (Operation.Queued | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _), _ ->
      Error (Keeper_chat_operation_store.Integrity_error "Gate wait commit is not confirmed") in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (Agent_core_sha256.equal operation.execution_digest execution_digest) then Error (Keeper_chat_operation_store.Invalid_input "Gate wait input digest changed")
    else match operation.state with
    | Operation.Queued -> readback ()
    | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* current = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* execution = match current with
        | Some execution -> Ok execution
        | None ->
          (match operation.input with
           | None -> Error (Keeper_chat_operation_store.Integrity_error "Gate wait has no original input")
           | Some input ->
             let* created = Semantic.create ~id:(Keeper_execution_scope_id.direct_operation operation_id)
                 ~input ~sources:[] ~now |> Result.map_error (fun e -> Keeper_chat_operation_store.Invalid_input (Semantic.error_to_string e)) in
             let* ready = Keeper_chat_execution_record.semantic_transition ~now Semantic.Confirm_sources created in
             Keeper_chat_execution_record.semantic_transition ~now Semantic.Begin_execution ready) in
      let* suspended = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Suspend_gate waiting) execution in
      let* () = match current with None -> Keeper_chat_execution_record.insert_semantic store.Keeper_chat_operation_store.db suspended
        | Some current -> Keeper_chat_execution_record.update_semantic store ~expected:current suspended in
      Keeper_chat_execution_record.requeue_continuation_with_db store.Keeper_chat_operation_store.db operation) in
  match result with
  | Ok _ -> readback ()
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) -> (match readback () with Ok operation -> Ok operation | Error _ -> Error error)
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
      | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) as error -> error

let defer_direct_gate_reconciliation store ~now ~operation_id ~execution_digest ~binding ~diagnostic =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let readback () =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* observed_binding = direct_gate_binding store ~operation_id in
    match operation.state, observed_binding with
    | Operation.Queued, Some observed
        when observed = binding && Agent_core_sha256.equal operation.execution_digest execution_digest -> Ok operation
    | (Operation.Queued | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _), _ ->
      Error (Keeper_chat_operation_store.Integrity_error "Gate wait commit is not confirmed") in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (Agent_core_sha256.equal operation.execution_digest execution_digest) then Error (Keeper_chat_operation_store.Invalid_input "Gate wait input digest changed")
    else match operation.state with
    | Operation.Queued -> readback ()
    | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* current = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* execution = match current with
        | Some execution -> Ok execution
        | None ->
          (match operation.input with
           | None -> Error (Keeper_chat_operation_store.Integrity_error "Gate wait has no original input")
           | Some input ->
             let* created = Semantic.create ~id:(Keeper_execution_scope_id.direct_operation operation_id)
                 ~input ~sources:[] ~now |> Result.map_error (fun e -> Keeper_chat_operation_store.Invalid_input (Semantic.error_to_string e)) in
             let* ready = Keeper_chat_execution_record.semantic_transition ~now Semantic.Confirm_sources created in
             Keeper_chat_execution_record.semantic_transition ~now Semantic.Begin_execution ready) in
      (* This is admission of a caller-supplied binding. Refusing its scope,
         obligations, or diagnostic does not mean the stored execution is corrupt. *)
      let* suspended = Semantic.apply ~now
          (Semantic.Suspend_gate_reconciliation (binding, diagnostic)) execution
        |> Result.map_error (function
          | Semantic.Invalid_transition _ as error -> Keeper_chat_operation_store.Invalid_input (Semantic.error_to_string error)
          | Semantic.Native_call_unsettled -> Keeper_chat_operation_store.Native_call_unsettled
          | (Semantic.Invalid_record _ | Semantic.Revision_exhausted) as error ->
            Keeper_chat_operation_store.Integrity_error (Semantic.error_to_string error)) in
      let* () = match current with None -> Keeper_chat_execution_record.insert_semantic store.Keeper_chat_operation_store.db suspended
        | Some current -> Keeper_chat_execution_record.update_semantic store ~expected:current suspended in
      Keeper_chat_execution_record.requeue_continuation_with_db store.Keeper_chat_operation_store.db operation) in
  match result with
  | Ok _ -> readback ()
  | Error (Keeper_chat_operation_store.Store_unavailable _ as error) -> (match readback () with Ok operation -> Ok operation | Error _ -> Error error)
  | Error (Keeper_chat_operation_store.Invalid_input _ | Keeper_chat_operation_store.Unknown_operation _ | Keeper_chat_operation_store.Not_queued _ | Keeper_chat_operation_store.Not_running _
      | Keeper_chat_operation_store.Idempotency_conflict _ | Keeper_chat_operation_store.Integrity_error _ | Keeper_chat_operation_store.Native_call_unsettled) as error -> error

let resolve_direct_gate store ~now ~operation_id ~resolution =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let expected_commit = ref None in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    match operation.state with
    | Operation.Queued ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      (match execution with
       | None -> Error (Keeper_chat_operation_store.Integrity_error "Gate resolution has no waiting operation")
       | Some expected ->
         let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Resolve_gate resolution) expected in
         let* () = if next == expected then Ok () else Keeper_chat_execution_record.update_semantic store ~expected next in
         let* operation = Keeper_chat_execution_record.reorder_released_execution_with_db store ~now operation ~expected next in
         expected_commit := Some (next, operation);
         Ok operation)
    | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_queued operation_id)) in
  Keeper_chat_execution_record.confirm_semantic_transition store expected_commit result

let resume_direct_gate store ~now ~operation_id ~waiting ~resolution =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let expected_commit = ref None in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    match operation.state with
    | Operation.Running _ ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      (match execution with
       | None -> Error (Keeper_chat_operation_store.Integrity_error "Gate resume has no waiting operation")
       | Some expected ->
         let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Resume_gate (waiting, resolution)) expected in
         let* outstanding = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
         if List.exists (fun (entry : Semantic.t) -> Keeper_chat_execution_record.semantic_is_running entry.phase
             && not (Keeper_execution_scope_id.equal entry.id expected.id)) outstanding
         then Error (Keeper_chat_operation_store.Integrity_error "another execution owns the running slot")
         else (expected_commit := Some (next, ()); Keeper_chat_execution_record.update_semantic store ~expected next))
    | Operation.Queued | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)) in
  Keeper_chat_execution_record.confirm_semantic_transition store expected_commit result

let discharge_direct_gate store ~now ~operation_id ~obligation =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let expected_commit = ref None in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    match operation.state with
    | Operation.Running _ ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      (match execution with
       | None -> Error (Keeper_chat_operation_store.Integrity_error "Gate evidence has no original operation")
       | Some expected ->
         let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Discharge_gate obligation) expected in
         expected_commit := Some (next, ());
         Keeper_chat_execution_record.update_semantic store ~expected next)
    | Operation.Queued | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)) in
  Keeper_chat_execution_record.confirm_semantic_transition store expected_commit result

let reconcile_direct_gate_binding store ~now ~operation_id ~binding ~waiting =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let expected_commit = ref None in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    match operation.state with
    | Operation.Queued ->
      let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      (match execution with
       | None -> Error (Keeper_chat_operation_store.Integrity_error "Gate reconciliation lost its original execution")
       | Some expected ->
         let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Reconcile_gate_binding (binding, waiting)) expected in
         expected_commit := Some (next, ());
         Keeper_chat_execution_record.update_semantic store ~expected next)
    | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ ->
      Error (Keeper_chat_operation_store.Not_queued operation_id)) in
  Keeper_chat_execution_record.confirm_semantic_transition store expected_commit result
