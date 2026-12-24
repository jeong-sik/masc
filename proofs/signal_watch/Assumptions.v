(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalWatch Require Import SignalWatchLaws.

Print Assumptions each_difference_is_told_once.
Print Assumptions a_run_tells_the_differences_of_its_good_looks.
Print Assumptions no_second_warning_without_a_recovery.
Print Assumptions a_battery_that_runs_low_is_told.
