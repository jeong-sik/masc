(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascChatOperationReducer Require Import ChatOperationReducerLaws.
From MascChatOperationReducer Require Composition.

Print Assumptions all_enumerations_complete_and_nodup.
Print Assumptions is_terminal_characterization_iff.
Print Assumptions classify_batch_role_characterization_iff.
Print Assumptions batch_member_universal_refusal_iff.
Print Assumptions batch_leader_edit_frozen_precedence_iff.
Print Assumptions terminal_states_absorb_all_commands_iff.
Print Assumptions effect_next_state_and_terminal_input_scrubbing_iff.
Print Assumptions queued_commands_exact_outcome_iff.
Print Assumptions running_commands_and_validation_precedence_iff.
Print Assumptions error_not_queued_and_not_running_iff.
Print Assumptions symbolic_record_invariants_preserved.
Print Assumptions owner_operation_safety_invariants.
Print Assumptions a_lost_run_is_next.
Print Assumptions bug_start_uses_stale_prepared_input_refuted.
Print Assumptions bug_fifo_inversion_and_double_start_refuted.
Print Assumptions koo_composite_reachability_guards.
Print Assumptions koo_fleet_safety_invariants.
Print Assumptions koo_fleet_cross_keeper_independence.
Print Assumptions Composition.Claim.eligible_iff.
Print Assumptions Composition.Claim.position.
Print Assumptions Composition.Claim.starts.
Print Assumptions Composition.Claim.admitted_freeze.
Print Assumptions Composition.Claim.recover.
Print Assumptions Composition.Claim.any_number_of_restarts.
Print Assumptions Composition.Claim.a_request_that_comes_back_can_be_answered.
Print Assumptions Composition.Claim.nobody_starts_before_the_lost_request.
Print Assumptions Composition.Claim.checkpoint_reclaim.
Print Assumptions Composition.Claim.terminal.
Print Assumptions Composition.Claim.last_release.
Print Assumptions Composition.Claim.queue_only_control.
Print Assumptions Composition.Clock.clearing.
Print Assumptions Composition.Clock.preserves_rows.
Print Assumptions Composition.Clock.stable.
Print Assumptions Composition.Clock.never_moves_twice.
Print Assumptions Composition.Clock.late_scan.
Print Assumptions InputRelease.predecessor.
Print Assumptions InputRelease.consume_iff.
Print Assumptions InputRelease.cannot_follow_promotion.
Print Assumptions Composition.Answer.parked.
Print Assumptions Composition.Answer.journal_iff.
Print Assumptions Composition.Answer.released_iff.
Print Assumptions Composition.Answer.moves_iff.
Print Assumptions Composition.Answer.appends_once.
Print Assumptions Composition.Answer.release_and_queue.
Print Assumptions Composition.Answer.controls.
Print Assumptions Composition.Waits.the_queue_takes_the_same_request.
Print Assumptions Composition.Waits.every_wait_has_exactly_one_outcome.
Print Assumptions Composition.Waits.a_request_goes_on_only_where_it_stopped.
Print Assumptions Composition.Waits.under_the_old_rule_it_waits_for_ever.
