open Keeper_chat_operation_statement
open Result.Syntax

let input_predecessor_matches observed = function
  | Keeper_chat_operation_store.Prior_input_unavailable -> false
  | Keeper_chat_operation_store.Input_unobserved -> Option.is_none observed
  | Keeper_chat_operation_store.Input_observed current -> Option.equal Keeper_checkpoint_ref.equal observed (Some current)

type input_checkpoint_update =
  | Input_checkpoint_updated
  | Input_checkpoint_source_changed of Keeper_chat_operation_store.input_checkpoint_observation

let input_checkpoint store ~trace_id =
  let* () = Keeper_chat_operation_store.ensure_open store in
  Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id

let install_input_checkpoint_with_db store ~previous checkpoint =
  let* () = with_statement store.Keeper_chat_operation_store.db ~operation:"install input checkpoint"
    "INSERT INTO input_checkpoints(trace_id, turn_count, sha256) VALUES (?, ?, ?) ON CONFLICT(trace_id) DO UPDATE SET turn_count=excluded.turn_count, sha256=excluded.sha256" (fun stmt ->
      let* () = bind_text store.Keeper_chat_operation_store.db stmt ~operation:"bind input trace" 1
        (Keeper_id.Trace_id.to_string checkpoint.Keeper_checkpoint_ref.trace_id) in
      let* () = bind_int64 store.Keeper_chat_operation_store.db stmt ~operation:"bind input turn" 2
        (Int64.of_int checkpoint.turn_count) in
      let* () = bind_text store.Keeper_chat_operation_store.db stmt ~operation:"bind input digest" 3
        (Agent_core_sha256.to_hex checkpoint.sha256) in
      expect_done store.Keeper_chat_operation_store.db stmt ~operation:"install input checkpoint") in
  match previous with
  | None -> Ok ()
  | Some reference when Keeper_checkpoint_ref.equal reference checkpoint -> Ok ()
  | Some reference ->
    (* This non-yielding append belongs to the serialized write transaction,
       like [record_dropped]. Atomic storage does not grant concurrent writers. *)
    Atomic.set store.Keeper_chat_operation_store.dropped (Atomic.get store.Keeper_chat_operation_store.dropped @ [reference]);
    Ok ()

let check_input_predecessor ~allow_turn_reset ~observed ~checkpoint =
  match observed with
  | Some previous when not (Keeper_id.Trace_id.equal previous.Keeper_checkpoint_ref.trace_id
        checkpoint.Keeper_checkpoint_ref.trace_id) ->
    Error (Keeper_chat_operation_store.Invalid_input "input checkpoint predecessor belongs to another trace")
  | Some previous
    when not allow_turn_reset
         && checkpoint.Keeper_checkpoint_ref.turn_count < previous.Keeper_checkpoint_ref.turn_count ->
    Error (Keeper_chat_operation_store.Invalid_input "input checkpoint turn regressed")
  | Some _ | None -> Ok ()

let update_input_checkpoint ?(allow_turn_reset = false) store ~observed ~checkpoint =
  let* () = Keeper_chat_operation_store.ensure_open store in
  let* () = check_input_predecessor ~allow_turn_reset ~observed ~checkpoint in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* previous = Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id:checkpoint.Keeper_checkpoint_ref.trace_id in
    if not (input_predecessor_matches observed previous) then
      Ok (Input_checkpoint_source_changed previous)
    else
      let previous = match previous with Keeper_chat_operation_store.Input_observed ref -> Some ref
        | Keeper_chat_operation_store.Input_unobserved | Keeper_chat_operation_store.Prior_input_unavailable -> None in
      let* () = install_input_checkpoint_with_db store ~previous checkpoint in
      Ok Input_checkpoint_updated)

(* A settled record never resumes. The native receipt a restart or a stop
   leaves on it records the call and does not hold the clear back, and neither
   does an unresumable interruption of an ended operation. *)
let require_history_clear_quiescence store =
  let* inventory = Keeper_chat_operation_store.inventory store in
  let* outstanding = Keeper_chat_execution_record.outstanding_semantic_rows store.Keeper_chat_operation_store.db in
  if Option.is_some inventory.Keeper_chat_operation_store.running_operation_id || not (List.is_empty outstanding) then
    Error (Keeper_chat_operation_store.Invalid_input "history clear requires every operation and semantic execution to be settled")
  else Ok ()

let history_clear_input_checkpoint store ~trace_id =
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* () = require_history_clear_quiescence store in
    let* observed = Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id in
    match observed with
    | Keeper_chat_operation_store.Input_observed reference -> Ok (Some reference)
    | Keeper_chat_operation_store.Input_unobserved -> Ok None
    | Keeper_chat_operation_store.Prior_input_unavailable -> Error (Keeper_chat_operation_store.Invalid_input
        "prior input history is unavailable; reconcile before clearing history"))

let commit_history_clear_input_checkpoint ?(allow_turn_reset = false) store ~trace_id ~observed ~checkpoint =
  let* () = match checkpoint,observed with
    | None,Some _ -> Error (Keeper_chat_operation_store.Invalid_input "history clear cannot forget an observed input")
    | None,None -> Ok ()
    | Some checkpoint,(Some _ | None) ->
      if not (Keeper_id.Trace_id.equal trace_id checkpoint.Keeper_checkpoint_ref.trace_id)
      then Error (Keeper_chat_operation_store.Invalid_input "history clear checkpoint belongs to another trace")
      else check_input_predecessor ~allow_turn_reset ~observed ~checkpoint in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* () = require_history_clear_quiescence store in
    let* previous = Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id in
    if not (input_predecessor_matches observed previous) then
      Ok (Input_checkpoint_source_changed previous)
    else match checkpoint with
    | None -> Ok Input_checkpoint_updated
    | Some checkpoint ->
      let* () = install_input_checkpoint_with_db store ~previous:observed checkpoint in
      Ok Input_checkpoint_updated)

let register_created_input_checkpoint store ~checkpoint =
  let* () = Keeper_chat_operation_store.ensure_open store in
  Keeper_chat_operation_store.with_transaction store (fun () ->
    let* previous = Keeper_chat_operation_store.input_observation_with_db store.Keeper_chat_operation_store.db ~trace_id:checkpoint.Keeper_checkpoint_ref.trace_id in
    match previous with
    | Keeper_chat_operation_store.Input_observed reference when not (Keeper_checkpoint_ref.equal reference checkpoint) ->
      Ok (Input_checkpoint_source_changed previous)
    | Keeper_chat_operation_store.Input_observed _ -> Ok Input_checkpoint_updated
    | Keeper_chat_operation_store.Input_unobserved | Keeper_chat_operation_store.Prior_input_unavailable ->
      let* () = install_input_checkpoint_with_db store ~previous:None checkpoint in
      Ok Input_checkpoint_updated)
