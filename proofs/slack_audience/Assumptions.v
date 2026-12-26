(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSlackAudience Require Import SlackAudienceLaws.

Print Assumptions no_reader_is_hidden_from_the_judge.
Print Assumptions a_full_answer_is_told_as_it_is.
Print Assumptions with_the_owner_means_the_registered_account.
Print Assumptions not_with_the_owner_is_no_guess.
Print Assumptions bug_silence_read_as_no_hides_another_organization.
