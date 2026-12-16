(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascTurnFsm Require Import TurnFsmLaws.

Print Assumptions state_class_partition_and_predicates.
Print Assumptions all_enumerations_complete_and_nodup.
Print Assumptions eqb_refl_and_spec.
Print Assumptions idle_entry_and_exit_iff.
Print Assumptions terminal_closed_and_stutter_iff.
Print Assumptions done_entry_characterization_iff.
Print Assumptions stop_signaled_blocks_all_forward_progress.
Print Assumptions supervisor_requests_stop_iff.
Print Assumptions honor_stop_and_timeout_cancel_iff.
Print Assumptions structured_failure_actions_iff.
Print Assumptions every_action_realizable_and_sound.
Print Assumptions omitted_vs_explicit_ctx_relationship.
Print Assumptions composite_receipt_safety_and_counterexamples.
Print Assumptions universal_bounded_termination_reachability.
Print Assumptions forward_actions_characterization_iff.
Print Assumptions streaming_cancellation_iff.
Print Assumptions ToolBus.boundary.
Print Assumptions ToolBus.correlate_frame.
Print Assumptions Finish.closed.
Print Assumptions Finish.no_close.
Print Assumptions Finish.once.
Print Assumptions Finish.confirmed.
Print Assumptions ToolBus.complete_iff.
Print Assumptions Lane.no_attempt.
Print Assumptions Lane.counted_once.
Print Assumptions Lane.fallback_iff.
Print Assumptions Finish.answer_iff.
Print Assumptions Finish.keeps_error.
Print Assumptions Finish.receipt_failed.
Print Assumptions Finish.success_iff.
Print Assumptions Finish.retirement_iff.
