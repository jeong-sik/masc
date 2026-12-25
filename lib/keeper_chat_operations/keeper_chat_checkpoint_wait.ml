module Operation = Keeper_chat_operation
open Result.Syntax
module Semantic = Keeper_semantic_execution
module Receipt_wait_state = Keeper_receipt_wait_state

let pending_checkpoint = function
  | Some { Semantic.phase = Semantic.Preparation_wait {checkpoint;_}; _ } -> Some checkpoint
  | Some { Semantic.phase = Semantic.Suspended checkpoint; _ }
  | Some { Semantic.phase = Semantic.Recovering { origin = Semantic.Checkpointed checkpoint; _ }; _ } -> Some (Semantic.Agent_core checkpoint)
  | Some { Semantic.phase = Semantic.Recovering { origin = Semantic.Official_checkpointed checkpoint; _ }; _ } -> Some (Semantic.Official_client checkpoint)
  | Some { Semantic.phase = (Semantic.Preparing | Semantic.Ready | Semantic.Running
      | Semantic.Preparing_checkpoint _ | Semantic.Resuming_runtime_retry _ | Semantic.Resuming_gate _ | Semantic.Settled _
      | Semantic.Recovering {origin = (Semantic.Unconfirmed_sources | Semantic.Confirmed_undispatched | Semantic.Input_restart _
          | Semantic.Interrupted_execution | Semantic.Runtime_retry _ | Semantic.Gate_wait _ | Semantic.Gate_binding _ | Semantic.Input_wait _); _}); _ }
  | None -> None
;;
let direct_checkpoint store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (pending_checkpoint execution)
;;

let owns_receipt_waits execution = function
  | [] -> true
  | _ :: _ as waits ->
    (match execution with
     | None -> false
     | Some (record : Semantic.t) ->
       List.for_all (fun (wait : Semantic.receipt_obligation) ->
         List.exists (fun (entry : Semantic.receipt_obligation) ->
           String.equal entry.request_id wait.request_id) record.receipt_obligations) waits)

let defer_direct_checkpoint_locked ~receipt_waits store ~now ~operation_id ~execution_digest ~checkpoint =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let read_existing () =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
    match operation.state, pending_checkpoint execution with
    | Operation.Queued, Some existing when Agent_core_sha256.equal operation.execution_digest execution_digest
        && Semantic.equal_gate_checkpoint existing checkpoint
        && owns_receipt_waits execution receipt_waits -> Ok operation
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
      (* The owner record and the end of the turn commit together, so no
         restart or other run falls between them. *)
      let* awaiting = match receipt_waits with
        | [] -> Ok execution
        | _ :: _ ->
          let* executions = Keeper_chat_operation_store.semantic_rows store.Keeper_chat_operation_store.db ~active_only:true in
          let* owners = Keeper_chat_receipts.receipt_owners_of_executions executions in
          let requests = List.map (fun (wait : Semantic.receipt_obligation) ->
            wait.request_id) receipt_waits in
          let owner request_id = Keeper_chat_receipts.receipt_owner owners ~request_id in
          match Receipt_wait_state.first_conflict ~owner ~scope:execution.id requests with
          | Some request_id ->
            Error (Keeper_chat_operation_store.Invalid_input ("receipt request is owned by another execution: " ^ request_id))
          | None ->
            List.fold_left (fun held wait ->
              let* held = held in
              Keeper_chat_execution_record.semantic_transition ~now (Semantic.Await_receipt wait) held)
              (Ok execution) receipt_waits in
      let action = match checkpoint with
        | Semantic.Agent_core checkpoint -> Semantic.Suspend checkpoint
        | Semantic.Official_client checkpoint -> Semantic.Suspend_official_checkpoint checkpoint in
      let* suspended = Keeper_chat_execution_record.semantic_transition ~now action awaiting in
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

let defer_direct_checkpoint ?(receipt_waits = []) store ~now ~operation_id ~execution_digest ~checkpoint =
  let defer () =
    defer_direct_checkpoint_locked ~receipt_waits store ~now ~operation_id ~execution_digest ~checkpoint in
  match receipt_waits with
  | [] -> defer ()
  | _ :: _ -> Keeper_receipt_admission.with_lock ~path:store.Keeper_chat_operation_store.path defer
;;

let resume_direct_checkpoint store ~now ~operation_id ~observed =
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
        let action = match observed with
          | Semantic.Agent_core checkpoint -> Semantic.Resume_checkpoint checkpoint
          | Semantic.Official_client checkpoint -> Semantic.Resume_official_checkpoint checkpoint in
        let* next = Keeper_chat_execution_record.semantic_transition ~now action expected in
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
