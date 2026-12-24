(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascBrowserOutcome Require Import BrowserOutcomeLaws.
From MascBrowserOutcome Require Composition.

Print Assumptions nothing_done_is_true.
Print Assumptions a_touched_page_is_never_denied.
Print Assumptions a_run_that_never_began_is_safe_to_repeat.
Print Assumptions a_new_tab_is_never_forgotten.
Print Assumptions a_tab_that_was_made_is_never_denied.
Print Assumptions a_step_is_done_only_with_evidence.
Print Assumptions a_stopped_command_tells_the_truth.
Print Assumptions a_task_is_ended_at_most_once.
Print Assumptions no_page_after_the_end.
Print Assumptions a_listed_connection_can_be_worked_in.
Print Assumptions a_connection_stays_until_something_ended_it.
Print Assumptions a_connection_ends_for_the_reason_it_gives.
Print Assumptions a_lost_space_is_met_once.

Print Assumptions Composition.what_is_offered_can_be_worked_in.
Print Assumptions Composition.a_space_in_use_is_never_replaced.
Print Assumptions Composition.a_space_that_ended_opens_again.
Print Assumptions Composition.asking_the_worker_settles_a_space_that_was_found.
Print Assumptions Composition.the_operators_space_is_asked_back.
