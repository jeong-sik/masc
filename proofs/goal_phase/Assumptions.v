(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascGoalPhase Require Import GoalPhaseLaws.

Print Assumptions already_is_current_phase.
Print Assumptions move_to_changes_phase.
Print Assumptions moves_goal_iff_move_to.
Print Assumptions completed_entry_unique.
Print Assumptions accepts_task_iff.
Print Assumptions awaiting_entry_from_unsuspended.
Print Assumptions no_public_action_enters_completed.
Print Assumptions no_public_action_forges_proof.
Print Assumptions two_step_completion_gate_trace.
Print Assumptions suspend_resume_roundtrip.
Print Assumptions dropped_refuses_request_complete.
Print Assumptions criterion_changed_invariants.
Print Assumptions all_enumerations_complete_and_nodup.
