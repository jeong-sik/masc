(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalFlow Require Import SignalFlowLaws.

Print Assumptions a_flood_is_held_back.
Print Assumptions a_quiet_source_is_heard.
Print Assumptions a_wait_stays_in_its_bounds.
Print Assumptions the_waits_double.
