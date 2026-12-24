(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascMachinePad Require Import MachinePadLaws.

Print Assumptions a_player_who_is_here_keeps_the_pad.
Print Assumptions only_its_player_or_an_absence_gives_the_pad_away.
Print Assumptions not_knowing_frees_nobody.
Print Assumptions a_keeper_that_crashed_keeps_the_pad.
Print Assumptions a_pad_left_behind_is_taken_up.
Print Assumptions a_free_pad_goes_to_whoever_moves_first.
Print Assumptions a_call_that_did_nothing_takes_no_pad.
Print Assumptions nothing_happened_is_true.
Print Assumptions a_doubt_is_told_only_where_there_is_one.
Print Assumptions a_pass_reaches_somebody_at_the_machine.
Print Assumptions a_misspelt_pass_frees_no_pad.
Print Assumptions a_player_who_left_moves_nothing.
Print Assumptions a_late_word_moves_nothing.
Print Assumptions nobody_plays_without_a_name.
Print Assumptions a_key_is_offered_exactly_when_it_would_work.
Print Assumptions what_is_not_shown_would_be_refused.
Print Assumptions your_turn_is_shown_to_the_holder_only.
Print Assumptions no_game_offers_no_key.
