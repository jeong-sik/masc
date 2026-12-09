(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. The order
    hypotheses on [time_lt] are premises of the section theorems, not axioms. *)

From MascRuntimeStanding Require Import RuntimeStandingLaws.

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
