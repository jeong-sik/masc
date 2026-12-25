module Operation = Keeper_chat_operation
module Rows = Keeper_chat_operation_stored_row
open Result.Syntax
module Semantic = Keeper_semantic_execution

let native_call_of_execution = function
  | None -> Keeper_native_call.No_native_call
  | Some (execution : Semantic.t) -> execution.native_call

let direct_native_call store ~operation_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
  let* execution = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
  Ok (native_call_of_execution execution)

let apply_direct_native_call_with_db store ~now ~operation_id ~execution_digest change =
    let* operation = Keeper_chat_operation_store.operation_or_unknown store.Keeper_chat_operation_store.db operation_id in
    let* () = if Agent_core_sha256.equal operation.execution_digest execution_digest then Ok ()
      else Error (Keeper_chat_operation_store.Invalid_input "native call operation digest changed") in
    match operation.state with
    | Operation.Queued | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> Error (Keeper_chat_operation_store.Not_running operation_id)
    | Operation.Running _ ->
      let* current = Keeper_chat_execution_record.direct_execution_with_db store.Keeper_chat_operation_store.db operation in
      let* execution = match current, change with
        | Some execution, _ -> Ok execution
        | None, Keeper_native_call.Bind _ ->
          let* input = Rows.required_option "native operation input" operation.input in
          let* created = Semantic.create ~id:(Keeper_execution_scope_id.direct_operation operation_id)
              ~input ~sources:[] ~now
            |> Result.map_error (fun error -> Keeper_chat_operation_store.Invalid_input (Semantic.error_to_string error)) in
          let* ready = Keeper_chat_execution_record.semantic_transition ~now Semantic.Confirm_sources created in
          Keeper_chat_execution_record.semantic_transition ~now Semantic.Begin_execution ready
        | None, (Keeper_native_call.Checkpoint _ | Keeper_native_call.Terminal _) ->
          Error (Keeper_chat_operation_store.Invalid_input "native call has no owning execution") in
      (* A stale callback rejects that request; it does not establish that the
         authoritative row is damaged. Owner fences only storage failures. *)
      let* replacement = Keeper_native_call.transition execution.native_call change
        |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail) in
      let* next = Semantic.update_native_call ~now ~expected:execution.native_call ~replacement execution
        |> Result.map_error (function
          | Semantic.Invalid_transition detail -> Keeper_chat_operation_store.Invalid_input detail
          | Semantic.Native_call_unsettled -> Keeper_chat_operation_store.Native_call_unsettled
          | (Semantic.Invalid_record _ | Semantic.Revision_exhausted) as error ->
            Keeper_chat_operation_store.Integrity_error (Semantic.error_to_string error)) in
      let* () = match current with
        | None -> Keeper_chat_execution_record.insert_semantic store.Keeper_chat_operation_store.db next
        | Some expected when Semantic.to_json expected = Semantic.to_json next -> Ok ()
        | Some expected -> Keeper_chat_execution_record.update_semantic store ~expected next in
      Ok next

let update_direct_native_call store ~now ~operation_id ~execution_digest change =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let expected_commit = ref None in
  let result = Keeper_chat_operation_store.with_transaction store (fun () ->
    let* next = apply_direct_native_call_with_db store ~now ~operation_id ~execution_digest change in
    expected_commit := Some (next, ()); Ok ()) in
  Keeper_chat_execution_record.confirm_semantic_transition store expected_commit result

let update_direct_input_checkpoint ?(allow_turn_reset = false) store ~now ~operation_id ~execution_digest
    ~call_id ~observed ~observed_input ~checkpoint =
  let* () = Keeper_chat_operation_store.ensure_open store in
  (* Unlike the legacy native-only update, an uncertain commit stays Error.
     Semantic readback alone cannot certify the input-owner relation. The
     caller must reread both authorities before reconciling; its old input CAS
     cannot replay an installed transition, and no files are released. *)
  let* () = Keeper_chat_input_checkpoint.check_input_predecessor ~allow_turn_reset ~observed:observed_input ~checkpoint in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* previous = Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id:checkpoint.Keeper_checkpoint_ref.trace_id in
    if not (Keeper_chat_input_checkpoint.input_predecessor_matches observed_input previous) then
      Ok (Keeper_chat_input_checkpoint.Input_checkpoint_source_changed previous)
    else
      let* _next = apply_direct_native_call_with_db store ~now ~operation_id ~execution_digest
        (Keeper_native_call.Checkpoint {call_id; observed; checkpoint}) in
      let previous = match previous with Keeper_chat_operation_store.Input_observed ref -> Some ref
        | Keeper_chat_operation_store.Input_unobserved | Keeper_chat_operation_store.Prior_input_unavailable -> None in
      let* () = Keeper_chat_input_checkpoint.install_input_checkpoint_with_db store ~previous checkpoint in
      Ok Keeper_chat_input_checkpoint.Input_checkpoint_updated)

let bind_direct_input_checkpoint store ~now ~operation_id ~execution_digest
    ~observed ~call ~observed_input ~checkpoint =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* () = Keeper_chat_input_checkpoint.check_input_predecessor ~allow_turn_reset:false ~observed:observed_input ~checkpoint in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* previous = Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id:checkpoint.Keeper_checkpoint_ref.trace_id in
    if not (Keeper_chat_input_checkpoint.input_predecessor_matches observed_input previous) then
      Ok (Keeper_chat_input_checkpoint.Input_checkpoint_source_changed previous)
    else
      let* _next = apply_direct_native_call_with_db store ~now ~operation_id ~execution_digest
        (Keeper_native_call.Bind {observed;call}) in
      let previous = match previous with Keeper_chat_operation_store.Input_observed reference -> Some reference
        | Keeper_chat_operation_store.Input_unobserved | Keeper_chat_operation_store.Prior_input_unavailable -> None in
      let* () = Keeper_chat_input_checkpoint.install_input_checkpoint_with_db store ~previous checkpoint in
      Ok Keeper_chat_input_checkpoint.Input_checkpoint_updated)
