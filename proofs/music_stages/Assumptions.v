(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascMusicStages Require Import MusicStagesLaws.

Print Assumptions the_tables_are_roots_of_two.
Print Assumptions half_blocks_is.
Print Assumptions a_longer_time_takes_longer.
Print Assumptions no_rise_or_fall_is_instant.
Print Assumptions each_stage_has_its_length.
Print Assumptions stages_go_forward.
Print Assumptions a_note_is_over_when_it_has_faded.
Print Assumptions the_numbers_fit.
