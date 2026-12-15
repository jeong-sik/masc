(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. The order
    hypotheses on [time_lt] are premises of the section theorems, not axioms. *)

From MascRuntimeStanding Require Import RuntimeStandingLaws.
From MascRuntimeStanding Require Composition.

Print Assumptions screen_state_is_the_dispatchers_class.
Print Assumptions recorder_walks_its_own_mark_in_place.
Print Assumptions a_peer_walk_reads_marks_like_every_mark_demotes.
Print Assumptions rate_rest_is_the_read_then_the_path_rest.
Print Assumptions cell_is_its_definition.
Print Assumptions the_next_change_is_ahead.
Print Assumptions standing_holds_until_the_next_change.
Print Assumptions an_account_fact_blocks_every_runtime.
Print Assumptions an_unseen_runtime_is_unverified.
Print Assumptions a_scope_rest_defers_an_unseen_runtime.
Print Assumptions an_account_without_runtimes_has_no_standing.
Print Assumptions account_state_aggregates_its_runtimes.
Print Assumptions standing_enumerations_complete_and_nodup.
Print Assumptions Publication.success_projection.
Print Assumptions Publication.extend_eligible.
Print Assumptions Publication.all_starts.
Print Assumptions Publication.retain_same_time.
Print Assumptions Publication.older_stays_cleared.
Print Assumptions Composition.Return.provider_result.
Print Assumptions Composition.Return.input_preserves_even_when_done.
Print Assumptions Composition.Return.boundary_of_run.
Print Assumptions Composition.Return.delayed_write.
Print Assumptions Composition.Return.failure_before_answer.
Print Assumptions Composition.Return.publication_order.
Print Assumptions Composition.Return.late_failure_preserves_views.
Print Assumptions Composition.Return.answered_then_failed.
Print Assumptions Composition.Return.input_cannot_clear_a_failure.
Print Assumptions Waits.add_subset.
Print Assumptions Waits.add_ordered.
Print Assumptions Waits.active_ordered.
Print Assumptions Waits.clear_ordered.
Print Assumptions Waits.covers.
Print Assumptions Waits.add_exact.
Print Assumptions Waits.clear_exact.
Print Assumptions Waits.active_iff.
Print Assumptions Waits.heard_after_clear.
Print Assumptions Waits.head_latest.
Print Assumptions Composition.Return.read_cannot_revive.
Print Assumptions Composition.Return.expired_provider_and_delayed_floor.
Print Assumptions Composition.Return.late_rate_limit.
Print Assumptions Composition.Return.step_ordered.
Print Assumptions Composition.Return.run_ordered.
Print Assumptions Composition.Return.wait_projection.
Print Assumptions Composition.Return.overlapping_deadlines.
Print Assumptions Waits.mixed_wait.
Print Assumptions Composition.Return.mixed_deadlines.
Print Assumptions Composition.Scope.remember_later.
Print Assumptions Composition.Scope.delayed_refusal.
Print Assumptions Composition.Scope.answer_and_refusal.
Print Assumptions Composition.Scope.two_stores.
Print Assumptions Publication.release_keeps_clock.
Print Assumptions Publication.release_elapsed.
Print Assumptions Publication.release_extends.
Print Assumptions Composition.Finalize.release_inside_wait.
Print Assumptions Composition.Finalize.release_at_deadline.
Print Assumptions Composition.Finalize.between_deadlines.
Print Assumptions Publication.floor_pending.
Print Assumptions Publication.floor_ended.
Print Assumptions Composition.Finalize.retry_pending_iff.
Print Assumptions Composition.Finalize.answer_releases_floor.
Print Assumptions Exact.hold_iff.
Print Assumptions Exact.later_hold.
Print Assumptions Exact.callable_iff.
Print Assumptions Exact.only_soft_rest.
Print Assumptions Composition.Finalize.exact_after_advance.
Print Assumptions Composition.Finalize.exact_between_deadlines.
Print Assumptions Composition.Visit.projection.
Print Assumptions Composition.Visit.refused_then_interrupted.
Print Assumptions Composition.Visit.answered_then_interrupted.
