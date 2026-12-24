(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalPulses Require Import SignalPulseLaws.

Print Assumptions a_minute_matches_as_cron_reads_it.
Print Assumptions the_named_minutes_ring.
Print Assumptions each_minute_rings_once.
Print Assumptions the_next_ring_is_the_first_place_ahead.
Print Assumptions each_place_rings_once_and_not_early.
Print Assumptions a_wait_ends_at_the_next_ring.
