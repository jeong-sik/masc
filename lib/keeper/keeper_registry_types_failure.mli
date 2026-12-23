(** Issue #18901: Cause carried inside [Fiber_unresolved] so the emit
    site is forced to distinguish graceful shutdown races from real
    missed-resolution bugs. *)
type fiber_drop_cause =
  | Graceful_shutdown
  | Cancelled_by_parent
  | Unexpected
(** Why the latest turn failed, or why the fiber ended. A workspace heartbeat
    failure is the separate {!heartbeat_failure} observation. *)
type failure_reason =
    Turn_consecutive_failures of int
  | Provider_runtime_error of { code : string; detail : string;
      runtime_id : string option;
      agent_core_timeout : Keeper_turn_terminal_code.agent_core_timeout option;
      reason : Keeper_meta_contract.runtime_exhaustion_reason option;
      fenced_empty_turn_runtime : string option;
      (** Runtime id of a fenced provider attempt whose cause is the typed
          empty assistant turn
          ([Keeper_internal_error.fenced_cause_empty_no_progress = [Some true]]).
          [Some] only on the fenced-empty-turn construction path
          ([keeper_unified_turn_types.registry_failure_reason_of_internal_error]).
          Lets the status bridge lead with the operator's next action
          without re-parsing [detail]. [None] for every other
          provider/runtime error, including fenced failures whose cause is
          not an empty turn. *)
    }
  | Turn_effect_review of
      { reason : Keeper_terminal_reason.effect_review_reason
      ; code : string
      ; runtime_id : string option
      ; detail : string
      }
  (** A new turn may run while a person checks the previous attempt's effect.
      [code] is the original terminal code. [detail] is for display only. *)
  | Turn_configuration_error of { code : string; field : string option;
      detail : string; }
  | Fiber_unresolved of fiber_drop_cause
  | Exception of string
  | Operator_interrupt

(** Consecutive failed turns across every lane. [count >= 1]; no failure is
    [None] on the entry. [since] is when the streak started, [None] when the
    count was restored from the durable streak at boot. *)
type turn_failure_streak = { count : int; since : float option; }

(** Consecutive failed workspace heartbeats, written by the heartbeat chores
    and cleared when presence recovers. *)
type heartbeat_failure = {
  consecutive : int;
  first_failed_at : float;
  last_failed_at : float;
}

val failure_reason_to_string : failure_reason -> string
