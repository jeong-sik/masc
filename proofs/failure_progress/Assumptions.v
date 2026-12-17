(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascFailureProgress Require Import FailureProgressLaws.
From MascFailureProgress Require Composition.

Print Assumptions mem_spec.
Print Assumptions subset_spec.
Print Assumptions proper_subset_spec.
Print Assumptions unread_iff_the_record_did_not_read.
Print Assumptions first_iff_no_baseline.
Print Assumptions shrunk_iff_proper_subset.
Print Assumptions not_shrinking_names_the_baseline.
Print Assumptions shrunk_respects_sets.
Print Assumptions one_item_never_shrinks.
Print Assumptions baseline_snoc.
Print Assumptions an_empty_record_has_no_baseline.
Print Assumptions a_pass_clears_the_baseline.
Print Assumptions an_uncounted_entry_keeps_the_baseline.
Print Assumptions a_counted_failure_becomes_the_baseline.
Print Assumptions an_uncounted_failure_keeps_the_baseline.
Print Assumptions size_at_least_one.
Print Assumptions size_within.
Print Assumptions size_at_most_named.
Print Assumptions a_proper_subset_is_smaller.
Print Assumptions counted_below_size.
Print Assumptions counted_within_size.
Print Assumptions counted_within_first_failure.
Print Assumptions counted_below_baseline.
Print Assumptions first_failure_within.
Print Assumptions counted_within_definition_steps.
Print Assumptions written_app.
Print Assumptions first_failure_app.
Print Assumptions an_uncounted_failure_of_a_read_record_has_not_shrunk.
Print Assumptions count_with_one_more.
Print Assumptions a_failure_past_the_bound_has_not_shrunk.
Print Assumptions after_the_first_failures_items_none_has_shrunk.
Print Assumptions after_the_definitions_steps_none_has_shrunk.
Print Assumptions Composition.a_pass_ends_the_chain.
Print Assumptions Composition.the_rows_need_no_pass.
Print Assumptions Composition.counted_rejections_within_the_first.
Print Assumptions Composition.FixLoop.fix_loop_bound.
Print Assumptions Composition.FixLoop.group_hears_each_failure.
Print Assumptions Composition.FixLoop.then_stopped.
Print Assumptions Composition.FixLoop.three_rounds.
Print Assumptions Composition.FixLoop.unread_never_stops.
Print Assumptions Composition.FixLoop.walk_bound.
Print Assumptions Composition.FixLoop.repeated_send_takes_one_walk.
