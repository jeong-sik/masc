(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascMusicNotes Require Import MusicNotesLaws.

Print Assumptions silence_is_a_state.
Print Assumptions every_message_can_be_followed.
Print Assumptions time_can_be_followed.
Print Assumptions a_strike_begins_its_notes_and_ends_its_class.
Print Assumptions a_lifted_key_is_not_held.
Print Assumptions lifting_all_holds_none.
Print Assumptions silencing_a_line_leaves_nothing_on_it.
Print Assumptions every_fade_has_a_limit.
Print Assumptions a_falling_note_falls_on.
Print Assumptions after_the_last_key_it_is_quiet.
Print Assumptions a_moment_is_a_state.
Print Assumptions a_moment_has_the_channels_of_the_song.
Print Assumptions a_jump_can_be_followed.
Print Assumptions after_a_jump_nothing_hangs.
Print Assumptions a_stop_stops_everything.
Print Assumptions a_stop_can_be_followed.
