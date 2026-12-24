(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascApprovedEffect Require Import ApprovedEffectLaws.
From MascApprovedEffect Require Composition.

Print Assumptions a_call_begins_at_most_once.
Print Assumptions an_unspent_approval_began_nothing.
Print Assumptions a_written_result_is_true.
Print Assumptions a_written_result_stays.
Print Assumptions nothing_begins_from_a_spent_approval_at_rest.
Print Assumptions a_closed_approval_begins_nothing.
Print Assumptions the_keepers_own_call_gets_no_written_result.
Print Assumptions one_turn_is_enough.
Print Assumptions only_an_unused_approval_is_kept.
Print Assumptions an_approval_that_is_done_is_spent.
Print Assumptions a_call_that_stopped_before_its_spend_is_known.
Print Assumptions an_unread_call_is_refused.
Print Assumptions the_rule_before_never_got_past_it.
Print Assumptions Composition.every_approval_is_visited.
Print Assumptions Composition.a_turn_takes_every_row_it_carried.
Print Assumptions Composition.a_row_that_stays_is_good_for_its_call.
Print Assumptions Composition.an_unread_call_kept_every_row_behind_it.
Print Assumptions Composition.an_approval_goes_with_its_work.
