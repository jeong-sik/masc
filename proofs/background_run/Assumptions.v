(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascBackgroundRun Require Import BackgroundRunLaws.
From MascBackgroundRun Require Composition.

Print Assumptions a_run_tells_one_story.
Print Assumptions what_owes_nothing_was_told.
Print Assumptions a_running_command_is_left_alone.
Print Assumptions every_receipt_is_true.
Print Assumptions one_pass_without_a_fault_is_enough.
Print Assumptions a_run_whose_worker_is_gone_is_told.
Print Assumptions the_worker_first_and_the_files_after.
Print Assumptions the_files_first_can_miss_the_end.
Print Assumptions a_receipt_before_the_end_tells_two_stories.
Print Assumptions an_unconfirmed_end_tells_two_stories.
Print Assumptions a_command_before_its_record_is_called_never_started.

Print Assumptions Composition.a_turn_goes_on_only_with_every_receipt.
Print Assumptions Composition.a_waiting_turn_goes_on.
