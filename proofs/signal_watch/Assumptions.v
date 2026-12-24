(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalWatch Require Import SignalWatchLaws.

Print Assumptions each_difference_is_told_once.
Print Assumptions the_next_look_tells_the_rest.
Print Assumptions a_turn_changes_no_news.
Print Assumptions masc_knows_what_the_bridge_keeps.
Print Assumptions masc_catches_up.
Print Assumptions no_second_warning_without_a_recovery.
Print Assumptions a_battery_that_runs_low_is_told.
Print Assumptions a_missed_warning_comes_again.
