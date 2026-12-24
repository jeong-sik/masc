(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascMsxPlay Require Import MsxPlayLaws.
From MascMsxPlay Require Composition.

Print Assumptions all_the_keys_go_in_or_none.
Print Assumptions no_key_stays_down.
Print Assumptions in_turn_is_one_by_one_and_together_is_together.
Print Assumptions the_machine_moves_by_what_was_asked.
Print Assumptions changing_disks_loses_nothing_that_was_written.
Print Assumptions a_disk_change_leaves_a_way_back.
Print Assumptions the_board_hears_of_a_new_game_only.

Print Assumptions Composition.an_msx_save_changes_only_by_its_owner.
Print Assumptions Composition.a_dos_save_changes_only_by_its_owner.
Print Assumptions Composition.the_way_back_from_a_disk_change_stays.
Print Assumptions Composition.a_look_at_the_list_frees_no_pad.
Print Assumptions Composition.the_board_names_the_game_on_the_screen.
