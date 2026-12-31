(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascSignalFollow Require Import SignalFollowLaws.

Print Assumptions the_token_stays_with_its_origin.
Print Assumptions an_https_chain_stays_https.
Print Assumptions nobody_sends_the_bridge_nearer.
Print Assumptions a_server_sends_no_nearer_than_where_it_was_reached.
Print Assumptions a_chain_ends.
Print Assumptions a_move_within_the_origin_keeps_the_token.
Print Assumptions who_comes_in.
