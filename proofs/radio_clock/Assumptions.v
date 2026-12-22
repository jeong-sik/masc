(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascRadioClock Require Import RadioClockLaws.

Print Assumptions timed_clip_only_when_due.
Print Assumptions station_starts_only_when_live.
Print Assumptions conversation_keeps_the_floor.
Print Assumptions ambience_delays_nothing.
Print Assumptions only_ambience_is_cut.
Print Assumptions ambience_prevents_silence.
Print Assumptions fillers_keep_their_order.
Print Assumptions due_clip_is_kept.
Print Assumptions running_turn_holds_nothing.
Print Assumptions request_holds_station_fillers.
Print Assumptions station_filler_ends_by_the_deadline.
Print Assumptions no_occurrence_airs_twice.
Print Assumptions timed_start_names_its_occurrence.
Print Assumptions continuation_goes_first.
Print Assumptions bug_notice_filler.
Print Assumptions bug_swap.
Print Assumptions bug_fill_over_panel.
Print Assumptions bug_reading_gap.
Print Assumptions bug_turn_lock.
Print Assumptions bug_reclaim.
Print Assumptions bug_forgotten_occurrence.
Print Assumptions bug_split_introduction.

Print Assumptions reasons_complete.
Print Assumptions reasons_distinct.
Print Assumptions explanations_iff.
Print Assumptions explanations_distinct.
Print Assumptions cut_requires_music.
Print Assumptions report_requires_window.
Print Assumptions timed_wait_requires_a_held_turn.
Print Assumptions station_audio_requires_a_held_turn.
Print Assumptions paid_due_is_not_free.
Print Assumptions crosses_minute_iff.
Print Assumptions untimed_free_row_requires_overrun.
Print Assumptions material_mismatch_iff.
Print Assumptions material_compatible_iff.
