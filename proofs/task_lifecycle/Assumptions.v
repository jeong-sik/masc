(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascTaskLifecycle Require Import TaskLifecycleLaws.

Print Assumptions no_agent_action_enters_done.
Print Assumptions done_only_via_approved_verdict.
Print Assumptions held_by_other_refused_across_all_actions.
Print Assumptions awaiting_unclaimable_by_anyone.
Print Assumptions holder_cancel_always_succeeds.
Print Assumptions done_cannot_be_cancelled.
Print Assumptions started_at_preserved_across_submit_resubmit_and_reject.
Print Assumptions stale_verdict_refused.
Print Assumptions verdict_requires_identity_and_nonblank_rejection_reason.
Print Assumptions two_boundary_completion_trace.
Print Assumptions submit_from_todo_requires_claim.
Print Assumptions focus_after_rejection_exact.
Print Assumptions locate_exact.
Print Assumptions unique_iff.
Print Assumptions unrelated_rows_unchanged.
Print Assumptions commit_exactly_once.
Print Assumptions duplicate_rows_have_no_winner.
Print Assumptions accepted_accounted.
Print Assumptions terminal_is_final.
Print Assumptions cancellation_standing.
Print Assumptions commit_one.
Print Assumptions commit_frame.
Print Assumptions every_task_accounted.
Print Assumptions pending_requires_prior_hold.
Print Assumptions done_requires_live_approval.
Print Assumptions fresh_claim_steps.
Print Assumptions start_owned_exact.
Print Assumptions self_claim_idempotent.
Print Assumptions pending_has_answer_and_retry.
Print Assumptions rejected_can_resubmit.
Print Assumptions pending_and_closed_exclude_active.
Print Assumptions simultaneous_work_and_review.
Print Assumptions allocation_exact.
Print Assumptions allocation_fresh_and_bounded.
Print Assumptions distinct_offsets.
Print Assumptions verdict_outbox_safe.
Print Assumptions VerdictDelivery.current_iff.
Print Assumptions VerdictDelivery.inconsistent_source.
Print Assumptions VerdictDelivery.replaced_submission.
Print Assumptions VerdictDelivery.payload_conflict.
Print Assumptions VerdictDelivery.matches_done_iff.
Print Assumptions VerdictDelivery.only_done.
Print Assumptions VerdictDelivery.approval_is_eligible.
Print Assumptions VerdictConfirmation.confirmed_iff.
Print Assumptions VerdictConfirmation.cannot_reissue.
Print Assumptions VerdictConfirmation.preserves_other_tasks.
Print Assumptions VerdictConfirmation.retry_preserves_source.
Print Assumptions VerdictConfirmation.delayed_confirmation_cannot_retire_replacement.
