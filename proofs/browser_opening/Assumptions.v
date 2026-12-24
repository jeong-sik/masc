(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascBrowserOpening Require Import BrowserOpeningLaws.

Print Assumptions only_what_a_caller_opened_is_stopped.
Print Assumptions a_name_has_one_controller.
Print Assumptions what_is_shared_is_what_was_asked_for.
Print Assumptions nothing_starts_beside_a_failure.
Print Assumptions a_new_space_uses_what_the_operator_started.
Print Assumptions an_open_space_is_found_again.
Print Assumptions one_call_comes_to_an_end.
Print Assumptions a_callers_ended_space_hides_nobody.
Print Assumptions no_worker_is_asked_by_guess.
