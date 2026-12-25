module Operation = Keeper_chat_operation
module Laws = Keeper_chat_operation_reducer_laws

type command =
  | Start of { started_at : float }
  | Requeue_continuation
  | Edit_queued of
      { input : Yojson.Safe.t
      ; execution_digest : Agent_core_sha256.t
      }
  | Move_queued of { sequence : int64 }
  | Cancel_queued of { completed_at : float }
  | Succeed_running of
      { completed_at : float
      ; outcome_ref : string
      }
  | Fail_running of
      { completed_at : float
      ; failure : Operation.failure
      }

type error =
  | Not_queued
  | Not_running
  | Invalid_input of string

let error_to_string = function
  | Not_queued -> "operation is not queued"
  | Not_running -> "operation is not running"
  | Invalid_input detail -> detail
;;

let state_to_laws = function
  | Operation.Queued -> Laws.St_queued
  | Operation.Running _ -> Laws.St_running
  | Operation.Succeeded _ -> Laws.St_succeeded
  | Operation.Failed _ -> Laws.St_failed
  | Operation.Cancelled _ -> Laws.St_cancelled
;;

let batch_role_of_operation (operation : Operation.t) =
  match operation.batch_membership with
  | None -> Laws.classify_batch_role false false
  | Some member ->
    let is_leader =
      Operation.Operation_id.equal member.execution_id operation.operation_id
    in
    Laws.classify_batch_role true is_leader
;;

let command_to_laws = function
  | Start { started_at } ->
    Laws.Cmd_start
      (Result.is_ok (Operation.validate_timestamp ~field:"started_at" started_at))
  | Requeue_continuation -> Laws.Cmd_requeue_continuation
  | Edit_queued { input = _; execution_digest = _ } ->
    (* The proven decision asks if the digest is well formed. A digest is. *)
    Laws.Cmd_edit_queued true
  | Move_queued { sequence } ->
    Laws.Cmd_move_queued (Int64.compare sequence 0L >= 0)
  | Cancel_queued { completed_at } ->
    Laws.Cmd_cancel_queued
      (Result.is_ok (Operation.validate_timestamp ~field:"completed_at" completed_at))
  | Succeed_running { completed_at; outcome_ref } ->
    Laws.Cmd_succeed_running
      ( Result.is_ok (Operation.validate_timestamp ~field:"completed_at" completed_at)
      , Result.is_ok (Operation.validate_nonblank ~field:"outcome_ref" outcome_ref) )
  | Fail_running { completed_at; failure } ->
    Laws.Cmd_fail_running
      ( Result.is_ok (Operation.validate_timestamp ~field:"completed_at" completed_at)
      , Result.is_ok (Operation.validate_nonblank ~field:"failure.detail" failure.detail) )
;;

let error_of_laws = function
  | Laws.Err_not_queued -> Not_queued
  | Laws.Err_not_running -> Not_running
  | Laws.Err_batch_member_forbidden ->
    Invalid_input "message belongs to a shared execution; operate on batch_execution_id"
  | Laws.Err_batch_leader_edit_frozen ->
    Invalid_input "shared execution input is already frozen"
  | Laws.Err_invalid_started_at ->
    Invalid_input "started_at must be a finite non-negative timestamp"
  | Laws.Err_invalid_execution_digest ->
    Invalid_input "execution_digest must be lowercase SHA-256 hex"
  | Laws.Err_invalid_sequence ->
    Invalid_input "sequence must be non-negative"
  | Laws.Err_invalid_completed_at ->
    Invalid_input "completed_at must be a finite non-negative timestamp"
  | Laws.Err_blank_outcome_ref ->
    Invalid_input "outcome_ref must not be blank"
  | Laws.Err_blank_failure_detail ->
    Invalid_input "failure.detail must not be blank"
;;

let apply_input_policy policy current_input replacement =
  match policy with
  | Laws.Input_preserve -> current_input
  | Laws.Input_replace -> replacement
  | Laws.Input_scrub -> None
;;

let apply (operation : Operation.t) command =
  let role = batch_role_of_operation operation in
  let st = state_to_laws operation.state in
  let laws_cmd = command_to_laws command in
  match Laws.decide_command role st laws_cmd with
  | Laws.Outcome_err err -> Error (error_of_laws err)
  | Laws.Outcome_ok eff ->
    let policy = Laws.effect_input_policy eff in
    let next =
      match eff, command with
      | Laws.Eff_start, Start { started_at } ->
        let input = apply_input_policy policy operation.input None in
        { operation with input; state = Operation.Running { started_at } }
      | Laws.Eff_requeue_continuation, Requeue_continuation ->
        let input = apply_input_policy policy operation.input None in
        { operation with input; state = Operation.Queued }
      | Laws.Eff_edit_queued, Edit_queued { input = new_input; execution_digest } ->
        let input = apply_input_policy policy operation.input (Some new_input) in
        { operation with input; execution_digest }
      | Laws.Eff_move_queued, Move_queued { sequence } ->
        let input = apply_input_policy policy operation.input None in
        { operation with input; sequence }
      | Laws.Eff_cancel_queued, Cancel_queued { completed_at } ->
        let input = apply_input_policy policy operation.input None in
        { operation with input; state = Operation.Cancelled { completed_at } }
      | Laws.Eff_succeed_running, Succeed_running { completed_at; outcome_ref } ->
        let input = apply_input_policy policy operation.input None in
        { operation with input; state = Operation.Succeeded { completed_at; outcome_ref } }
      | Laws.Eff_fail_running, Fail_running { completed_at; failure } ->
        let input = apply_input_policy policy operation.input None in
        { operation with input; state = Operation.Failed { completed_at; failure } }
      | ( ( Laws.Eff_start
          | Laws.Eff_requeue_continuation
          | Laws.Eff_edit_queued
          | Laws.Eff_move_queued
          | Laws.Eff_cancel_queued
          | Laws.Eff_succeed_running
          | Laws.Eff_fail_running )
        , ( Start _
          | Requeue_continuation
          | Edit_queued _
          | Move_queued _
          | Cancel_queued _
          | Succeed_running _
          | Fail_running _ ) ) ->
        (* Unreachable by Rocq theorems [queued_commands_exact_outcome_iff] and
           [running_commands_and_validation_precedence_iff]: every effect is
           emitted exclusively for its matching command constructor. *)
        assert false
    in
    assert (state_to_laws next.state = Laws.effect_next_state eff);
    Ok next
;;
