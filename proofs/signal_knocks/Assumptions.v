(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalKnocks Require Import SignalKnockLaws.

Print Assumptions only_the_sequence_rings.
Print Assumptions a_ring_starts_over.
Print Assumptions the_sequence_rings_once.
Print Assumptions another_peer_does_not_disturb.
Print Assumptions a_wrong_start_takes_no_place.
