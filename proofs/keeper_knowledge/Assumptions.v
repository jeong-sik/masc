(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascKeeperKnowledge Require Import KeeperKnowledgeLaws.
From MascKeeperKnowledge Require Composition.

Print Assumptions apply_preserves.
Print Assumptions empty_inv.
Print Assumptions valid_inv.
Print Assumptions run_preserves.
Print Assumptions answer_preserves.
Print Assumptions answer_all_or_nothing.
Print Assumptions untouched.
Print Assumptions named_usable.
Print Assumptions only_shown_changes.
Print Assumptions final_stays.
Print Assumptions run_final_stays.
Print Assumptions writes_open.
Print Assumptions writes_within_question.
Print Assumptions evidence_from_question.
Print Assumptions core_step.
Print Assumptions answer_core_kept.
Print Assumptions retract_not_full.
Print Assumptions no_cycle.
Print Assumptions merge_targets_open.
Print Assumptions two_actors_write_nothing.
Print Assumptions recall_admits.
Print Assumptions actor_items_stay_private.
Print Assumptions recall_core.
Print Assumptions core_bound.
Print Assumptions recall_bounded.
Print Assumptions recall_no_repeat.
Print Assumptions recall_skips_ended.
Print Assumptions reopen_restores.
Print Assumptions recall_ignores_unrelated.
Print Assumptions answer_noninterference.
Print Assumptions shared_turn_unchanged.
Print Assumptions answer_needs_part.

Print Assumptions Composition.goal_in_effect.
Print Assumptions Composition.goal_reopened.
Print Assumptions Composition.task_verdict.
Print Assumptions Composition.operator_cancel.
Print Assumptions Composition.closed_answer.
Print Assumptions Composition.goal_answer.
Print Assumptions Composition.approved_answer.
Print Assumptions Composition.cancelled_answer.
Print Assumptions Composition.agent_cancel.
