
type failure_kind =
| Fk_interrupted_by_restart
| Fk_turn_cancelled
| Fk_turn_exception
| Fk_store_unavailable
| Fk_no_queued_operation
| Fk_invalid_input
| Fk_turn_invariant
| Fk_delivery_failed

(** val all_failure_kinds : failure_kind list **)

let all_failure_kinds =
  Fk_interrupted_by_restart :: (Fk_turn_cancelled :: (Fk_turn_exception :: (Fk_store_unavailable :: (Fk_no_queued_operation :: (Fk_invalid_input :: (Fk_turn_invariant :: (Fk_delivery_failed :: [])))))))

type op_state =
| St_queued
| St_running
| St_succeeded
| St_failed
| St_cancelled

(** val is_terminal : op_state -> bool **)

let is_terminal = function
| St_queued -> false
| St_running -> false
| St_succeeded -> true
| St_failed -> true
| St_cancelled -> true

type batch_role =
| Role_standalone
| Role_batch_leader
| Role_batch_member

(** val classify_batch_role : bool -> bool -> batch_role **)

let classify_batch_role has_membership is_leader =
  if has_membership
  then if is_leader then Role_batch_leader else Role_batch_member
  else Role_standalone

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

(** val effect_next_state : reducer_effect -> op_state **)

let effect_next_state = function
| Eff_start -> St_running
| Eff_requeue_continuation -> St_queued
| Eff_edit_queued -> St_queued
| Eff_move_queued -> St_queued
| Eff_cancel_queued -> St_cancelled
| Eff_succeed_running -> St_succeeded
| Eff_fail_running -> St_failed

(** val effect_input_policy : reducer_effect -> input_policy **)

let effect_input_policy = function
| Eff_start -> Input_preserve
| Eff_requeue_continuation -> Input_preserve
| Eff_edit_queued -> Input_replace
| Eff_move_queued -> Input_preserve
| Eff_cancel_queued -> Input_scrub
| Eff_succeed_running -> Input_scrub
| Eff_fail_running -> Input_scrub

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

(** val decide_command :
    batch_role -> op_state -> reducer_cmd -> reducer_outcome **)

let decide_command role st cmd =
  let decide_standalone = fun s c ->
    match c with
    | Cmd_start started_at_valid ->
      (match s with
       | St_queued ->
         if started_at_valid
         then Outcome_ok Eff_start
         else Outcome_err Err_invalid_started_at
       | St_running -> Outcome_err Err_not_queued
       | St_succeeded -> Outcome_err Err_not_queued
       | St_failed -> Outcome_err Err_not_queued
       | St_cancelled -> Outcome_err Err_not_queued)
    | Cmd_requeue_continuation ->
      (match s with
       | St_queued -> Outcome_err Err_not_running
       | St_running -> Outcome_ok Eff_requeue_continuation
       | St_succeeded -> Outcome_err Err_not_running
       | St_failed -> Outcome_err Err_not_running
       | St_cancelled -> Outcome_err Err_not_running)
    | Cmd_edit_queued digest_len_ok ->
      (match s with
       | St_queued ->
         if digest_len_ok
         then Outcome_ok Eff_edit_queued
         else Outcome_err Err_invalid_execution_digest
       | St_running -> Outcome_err Err_not_queued
       | St_succeeded -> Outcome_err Err_not_queued
       | St_failed -> Outcome_err Err_not_queued
       | St_cancelled -> Outcome_err Err_not_queued)
    | Cmd_move_queued sequence_nonneg ->
      (match s with
       | St_queued ->
         if sequence_nonneg
         then Outcome_ok Eff_move_queued
         else Outcome_err Err_invalid_sequence
       | St_running -> Outcome_err Err_not_queued
       | St_succeeded -> Outcome_err Err_not_queued
       | St_failed -> Outcome_err Err_not_queued
       | St_cancelled -> Outcome_err Err_not_queued)
    | Cmd_cancel_queued completed_at_valid ->
      (match s with
       | St_queued ->
         if completed_at_valid
         then Outcome_ok Eff_cancel_queued
         else Outcome_err Err_invalid_completed_at
       | St_running -> Outcome_err Err_not_queued
       | St_succeeded -> Outcome_err Err_not_queued
       | St_failed -> Outcome_err Err_not_queued
       | St_cancelled -> Outcome_err Err_not_queued)
    | Cmd_succeed_running (completed_at_valid, outcome_ref_nonblank) ->
      (match s with
       | St_queued -> Outcome_err Err_not_running
       | St_running ->
         if completed_at_valid
         then if outcome_ref_nonblank
              then Outcome_ok Eff_succeed_running
              else Outcome_err Err_blank_outcome_ref
         else Outcome_err Err_invalid_completed_at
       | St_succeeded -> Outcome_err Err_not_running
       | St_failed -> Outcome_err Err_not_running
       | St_cancelled -> Outcome_err Err_not_running)
    | Cmd_fail_running (completed_at_valid, failure_detail_nonblank) ->
      (match s with
       | St_queued -> Outcome_err Err_not_running
       | St_running ->
         if completed_at_valid
         then if failure_detail_nonblank
              then Outcome_ok Eff_fail_running
              else Outcome_err Err_blank_failure_detail
         else Outcome_err Err_invalid_completed_at
       | St_succeeded -> Outcome_err Err_not_running
       | St_failed -> Outcome_err Err_not_running
       | St_cancelled -> Outcome_err Err_not_running)
  in
  (match role with
   | Role_standalone -> decide_standalone st cmd
   | Role_batch_leader ->
     (match cmd with
      | Cmd_start _ -> decide_standalone st cmd
      | Cmd_requeue_continuation -> decide_standalone st cmd
      | Cmd_edit_queued _ -> Outcome_err Err_batch_leader_edit_frozen
      | Cmd_move_queued _ -> decide_standalone st cmd
      | Cmd_cancel_queued _ -> decide_standalone st cmd
      | Cmd_succeed_running (_, _) -> decide_standalone st cmd
      | Cmd_fail_running (_, _) -> decide_standalone st cmd)
   | Role_batch_member -> Outcome_err Err_batch_member_forbidden)

module InputRelease =
 struct
  (** val anchored :
      ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 option -> bool **)

  let anchored same local prior = function
  | Some ref -> (&&) local (same ref prior)
  | None -> true

  (** val writable :
      ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 option -> 'a1 option -> bool **)

  let writable same local prior branch = function
  | Some ref ->
    (&&) (anchored same local prior branch) ((||) local (same ref prior))
  | None -> false

  (** val consume :
      ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool -> bool -> bool ->
      bool -> bool **)

  let consume same recorded installed direct idle waiting aligned =
    match recorded with
    | Some pinned ->
      (&&) ((&&) ((&&) ((&&) direct idle) waiting) aligned)
        (same pinned installed)
    | None -> false
 end
