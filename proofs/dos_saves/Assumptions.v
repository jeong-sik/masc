(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascDosSaves Require Import DosSaveLaws.
From MascDosSaves Require Composition.

Print Assumptions a_save_goes_only_with_its_own_game_or_with_consent.
Print Assumptions a_game_that_asked_nothing_loses_no_save.
Print Assumptions what_is_asked_about_is_what_goes.
Print Assumptions nobody_is_asked_in_vain.
Print Assumptions going_on_from_the_autosave_leaves_the_other_save_alone.
Print Assumptions a_restart_brings_back_only_the_game_that_was_running.
Print Assumptions an_ejected_game_does_not_come_back.
Print Assumptions a_saved_game_comes_back.
Print Assumptions a_refused_eject_changes_nothing.
Print Assumptions the_machines_own_files_are_not_the_callers.

Print Assumptions Composition.a_call_told_nothing_left_the_game_and_its_files.
Print Assumptions Composition.a_lost_mark_is_told.
Print Assumptions Composition.who_may_have_moved_the_machine_holds_it.
Print Assumptions Composition.a_save_goes_only_in_its_players_turn.
