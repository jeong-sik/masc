(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalWatch Require Import SignalWatchLaws.

Print Assumptions each_difference_is_told_once.
Print Assumptions the_next_look_tells_the_rest.
Print Assumptions an_unanswered_signal_says_the_same.
Print Assumptions a_turn_changes_no_news.
Print Assumptions masc_knows_what_the_bridge_keeps.
Print Assumptions masc_catches_up.
Print Assumptions when_a_battery_is_low.
