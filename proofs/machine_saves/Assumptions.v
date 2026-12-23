(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascMachineSaves Require Import MachineSavesLaws.

Print Assumptions nothing_is_deleted_without_its_name.
Print Assumptions nothing_is_restored_without_its_name.
Print Assumptions a_save_goes_where_the_call_said.
Print Assumptions a_word_that_nobody_knows_stops_the_call.
Print Assumptions saving_again_needs_no_room.
Print Assumptions a_new_save_stays_under_the_limit.
Print Assumptions deleting_that_many_makes_room.
Print Assumptions a_caller_can_always_make_room.
Print Assumptions reading_on_shows_every_save_once.
