(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascTrpgScreen Require Import TrpgScreenLaws.

Print Assumptions a_frame_is_of_the_log_named_last.
Print Assumptions nothing_is_skipped_while_it_follows.
Print Assumptions the_newest_frame_always_comes.
Print Assumptions a_problem_is_said_once_and_taken_back.
Print Assumptions a_changed_list_is_read_again.
