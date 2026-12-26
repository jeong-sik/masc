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
Print Assumptions the_projection_preserves_fit.
Print Assumptions the_day_is_a_hard_limit.
Print Assumptions the_answer_window_is_a_hard_limit.
Print Assumptions the_first_deadline_owns_a_tie.
Print Assumptions a_private_question_is_never_offered.
Print Assumptions a_ready_answer_has_the_floor.
Print Assumptions the_host_gets_no_extra_tick.
Print Assumptions a_reading_is_not_held_for_a_listener.
Print Assumptions request_time_is_half_open.
Print Assumptions only_the_waiting_listener_can_reserve.
Print Assumptions an_opening_waits_for_a_listener.
Print Assumptions the_previous_sound_has_ended.
Print Assumptions a_world_keeps_the_booking.

Print Assumptions a_still_picture_leaves_the_microphone_free.
Print Assumptions a_hidden_video_alone_does_not_hold_the_microphone.
Print Assumptions the_stage_holds_only_an_audible_source.
