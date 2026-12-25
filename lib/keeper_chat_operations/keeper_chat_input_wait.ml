module Operation = Keeper_chat_operation
open Result.Syntax
module Semantic = Keeper_semantic_execution

let direct_input_wait store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (Keeper_chat_execution_record.input_wait_state execution)

let defer_direct_input_wait store ~now ~operation_id ~execution_digest ~(waiting:Semantic.input_wait) =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let exact_owner () =
    let* input = Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id:waiting.checkpoint.trace_id in
    match input with
    | Keeper_chat_operation_store.Input_observed reference when Keeper_checkpoint_ref.equal reference waiting.checkpoint -> Ok ()
    | Keeper_chat_operation_store.Input_observed _ | Keeper_chat_operation_store.Input_unobserved | Keeper_chat_operation_store.Prior_input_unavailable ->
      Error (Keeper_chat_operation_store.Invalid_input "input wait no longer names the exact current input owner") in
  let read_existing () =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
    match operation.state,Keeper_chat_execution_record.input_wait_state execution with
    | Operation.Queued,Some expected when Agent_core_sha256.equal operation.execution_digest execution_digest
        && Semantic.equal_input_wait expected waiting -> Ok operation
    | (Operation.Queued | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _),(Some _ | None) ->
      Error (Keeper_chat_operation_store.Invalid_input "input wait does not match the original queued continuation") in
  (* A readback cannot turn an uncertain commit into confirmed acceptance. *)
  let* _ = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* () = exact_owner () in
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (Agent_core_sha256.equal operation.execution_digest execution_digest) then Error (Keeper_chat_operation_store.Invalid_input "input wait execution digest changed")
    else match operation.state with
    | Operation.Queued -> read_existing ()
    | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* current = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* expected = match current with
        | Some execution -> Ok execution
        | None -> Error (Keeper_chat_operation_store.Invalid_input "input wait has no original native execution") in
      let* () = match expected.native_call with
        | Keeper_native_call.Terminal_unacknowledged (call,{Agent_core.Agent.recovery=Agent_core.Agent.Retire;_})
            when Keeper_checkpoint_ref.equal call.checkpoint waiting.checkpoint -> Ok ()
        | Keeper_native_call.Terminal_unacknowledged (_, {Agent_core.Agent.recovery=Agent_core.Agent.Retire;_}) ->
          Error (Keeper_chat_operation_store.Invalid_input "input wait differs from the retired native checkpoint")
        | Keeper_native_call.No_native_call | Keeper_native_call.Active _
        | Keeper_native_call.Terminal_unacknowledged (_, {Agent_core.Agent.recovery=Agent_core.Agent.Operator_repair_required _;_}) ->
          Error Keeper_chat_operation_store.Native_call_unsettled in
      let* suspended = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Suspend_input waiting) expected in
      let* () = Keeper_chat_execution_record.update_semantic store ~expected suspended in
      Keeper_chat_execution_record.requeue_continuation_with_db store.Keeper_chat_operation_store.db operation) in
  read_existing ()
;;

let direct_input_response_intent store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (Option.bind execution (fun (execution : Semantic.t) -> execution.input_response_intent))

let direct_input_branch store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (Option.bind execution (fun (execution : Semantic.t) -> execution.input_branch))

let validate_response_input_with_db store (execution:Semantic.t) (waiting:Semantic.input_wait) destination =
  let* input = Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id:waiting.checkpoint.trace_id in
  let global = match input with
    | Keeper_chat_operation_store.Input_observed reference -> Some reference
    | Keeper_chat_operation_store.Input_unobserved | Keeper_chat_operation_store.Prior_input_unavailable -> None in
  let branch = Option.map (fun (b:Semantic.input_branch) -> b.checkpoint) execution.input_branch in
  if Keeper_chat_operation_reducer_laws.InputRelease.writable Keeper_checkpoint_ref.equal
      (destination = Semantic.Operation_input) waiting.checkpoint branch global
  then Ok ()
  else Error (Keeper_chat_operation_store.Invalid_input "input response destination lost its original input predecessor")

let prepare_direct_input_response store ~now ~operation_id ~execution_digest ~(intent:Semantic.input_response_intent) =
  let* () = Keeper_chat_operation_store.ensure_open store in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (Agent_core_sha256.equal operation.execution_digest execution_digest) then Error (Keeper_chat_operation_store.Invalid_input "input response intent execution digest changed")
    else match operation.state with
    | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ ->
      Error (Keeper_chat_operation_store.Not_queued operation_id)
    | Operation.Queued ->
      let* current = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* expected = match current,Keeper_chat_execution_record.input_wait_state current with
        | Some execution,Some waiting when Semantic.equal_input_wait waiting intent.waiting -> Ok execution
        | (Some _ | None),(Some _ | None) -> Error (Keeper_chat_operation_store.Invalid_input "input response intent lost its original wait") in
      let* () = match expected.native_call with
        | Keeper_native_call.No_native_call -> Ok ()
        | Active _ | Terminal_unacknowledged _ -> Error Keeper_chat_operation_store.Native_call_unsettled in
      let* () = match expected.input_response_intent with
        | Some current when not (Semantic.continues_input_response_intent ~previous:current ~next:intent) ->
          Error (Keeper_chat_operation_store.Invalid_input "original input response intent cannot be replaced")
        | Some _ | None -> Ok () in
      let* () = validate_response_input_with_db store expected intent.waiting intent.destination in
      let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Prepare_input_response intent) expected in
      Keeper_chat_execution_record.update_semantic store ~expected next)
;;

let resolve_direct_input_wait store ~now ~operation_id ~execution_digest
    ~(installed : Semantic.input_response_intent) =
  let observed = installed.waiting and checkpoint = installed.candidate in
  let* () = Keeper_chat_operation_store.ensure_open store in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    if not (Agent_core_sha256.equal operation.execution_digest execution_digest) then Error (Keeper_chat_operation_store.Invalid_input "input response execution digest changed")
    else match operation.state with
    | Operation.Running _ | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ ->
      Error (Keeper_chat_operation_store.Not_queued operation_id)
    | Operation.Queued ->
      let* current = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* expected = match current,Keeper_chat_execution_record.input_wait_state current with
        | Some execution,Some waiting when Semantic.equal_input_wait waiting observed -> Ok execution
        | (Some _ | None),(Some _ | None) -> Error (Keeper_chat_operation_store.Invalid_input "input response no longer owns its original wait") in
      let* () = match expected.native_call with
        | Keeper_native_call.No_native_call -> Ok ()
        | Active _ | Terminal_unacknowledged _ -> Error Keeper_chat_operation_store.Native_call_unsettled in
      (* Never infer the destination from a newer row. The transaction
         consumes the exact intent from the installation receipt. *)
      let destination = installed.destination in
      let* () = validate_response_input_with_db store expected observed destination in
      let* next = Keeper_chat_execution_record.semantic_transition ~now (Semantic.Resolve_input installed) expected in
      let* () = match destination with
        | Semantic.Canonical_input -> Keeper_chat_input_checkpoint.install_input_checkpoint_with_db store ~previous:(Some observed.checkpoint) checkpoint
        | Operation_input -> Ok () in
      let* () = Keeper_chat_execution_record.update_semantic store ~expected next in
      Keeper_chat_execution_record.reorder_released_execution_with_db store ~now operation ~expected next
      |> Result.map (fun _operation -> ()))
;;
