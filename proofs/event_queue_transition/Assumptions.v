(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascEventQueueTransition Require Import EventQueueTransitionLaws.

Print Assumptions replay_none_is_fresh.
Print Assumptions replay_exact_is_already.
Print Assumptions replay_other_is_conflict.
Print Assumptions replay_fresh_only_without_prior.
Print Assumptions replay_already_only_on_exact.
Print Assumptions replay_conflict_only_on_other.
Print Assumptions replay_kind_independent.
Print Assumptions stimuli_accept_only_from_one_match.
Print Assumptions stimuli_mismatch_only_from_one_other.
Print Assumptions stimuli_count_error_only_from_wrong_count.
Print Assumptions stimuli_decide_cases.
Print Assumptions selection_exact_only_from_singleton_equal.
Print Assumptions selection_incarnation_changed_only_from_singleton_other.
Print Assumptions selection_absent_and_ambiguous_only_from_count.
Print Assumptions validate_exact_only_from_equal_entry.
Print Assumptions validate_snapshot_changed_only_from_changed_source.
Print Assumptions validate_incarnation_changed_only_from_fenced_entry.
Print Assumptions validate_absent_and_duplicated_only_from_count.
Print Assumptions transition_enumerations_complete_and_nodup.
Print Assumptions Verdict.observe_exact.
Print Assumptions Verdict.order_independent.
Print Assumptions Verdict.evidence_append.
Print Assumptions Verdict.insert_iff.
Print Assumptions Verdict.resume_iff.
Print Assumptions Verdict.confirm_iff.
Print Assumptions Verdict.conflict_dominates.
Print Assumptions Verdict.settled_never_requeues.
Print Assumptions Verdict.project_then_retire.
Print Assumptions Verdict.left_scan.
Print Assumptions Verdict.interrupted_publication.
Print Assumptions Checkpoint.complete_iff.
Print Assumptions Checkpoint.first_failure.
Print Assumptions Checkpoint.retire_iff.
Print Assumptions Checkpoint.visible_requires_recheck.
Print Assumptions Checkpoint.unconfirmed_writes_keep_log.
Print Assumptions Checkpoint.retirement_after_recheck.
Print Assumptions Coverage.covered_iff.
Print Assumptions Coverage.retire_iff.
Print Assumptions Coverage.replay_blocks_retirement.
Print Assumptions Coverage.mixed_snapshot_is_ready.
Print Assumptions Retained.missing_iff.
Print Assumptions Retained.disagreement_persists.
Print Assumptions Retained.combine_exact.
Print Assumptions Retained.same_entries.
Print Assumptions Retained.day_order.
Print Assumptions Retained.day_grouping.
Print Assumptions Retained.repeated_receipt.
Print Assumptions Retained.import_iff.
