
type failure_kind =
| Fk_interrupted_by_restart
| Fk_turn_cancelled
| Fk_turn_exception
| Fk_store_unavailable
| Fk_no_queued_operation
| Fk_invalid_input
| Fk_turn_invariant
| Fk_delivery_failed

val all_failure_kinds : failure_kind list

type op_state =
| St_queued
| St_running
| St_succeeded
| St_failed
| St_cancelled

val is_terminal : op_state -> bool

type batch_role =
| Role_standalone
| Role_batch_leader
| Role_batch_member

val classify_batch_role : bool -> bool -> batch_role

type reducer_cmd =
| Cmd_start of bool
| Cmd_requeue_continuation
| Cmd_edit_queued of bool
| Cmd_move_queued of bool
| Cmd_cancel_queued of bool
| Cmd_succeed_running of bool * bool
| Cmd_fail_running of bool * bool

type input_policy =
| Input_preserve
| Input_replace
| Input_scrub

type reducer_effect =
| Eff_start
| Eff_requeue_continuation
| Eff_edit_queued
| Eff_move_queued
| Eff_cancel_queued
| Eff_succeed_running
| Eff_fail_running

val effect_next_state : reducer_effect -> op_state

val effect_input_policy : reducer_effect -> input_policy

type reducer_error =
| Err_not_queued
| Err_not_running
| Err_batch_member_forbidden
| Err_batch_leader_edit_frozen
| Err_invalid_started_at
| Err_invalid_execution_digest
| Err_invalid_sequence
| Err_invalid_completed_at
| Err_blank_outcome_ref
| Err_blank_failure_detail

type reducer_outcome =
| Outcome_ok of reducer_effect
| Outcome_err of reducer_error

val decide_command : batch_role -> op_state -> reducer_cmd -> reducer_outcome

module InputRelease :
 sig
  val anchored : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 option -> bool

  val writable :
    ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 option -> 'a1 option -> bool

  val consume :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool -> bool -> bool -> bool
    -> bool
 end
