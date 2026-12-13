(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascPatchbayWake Require Import PatchbayWakeLaws.

Print Assumptions all_enumerations_complete_and_nodup.
Print Assumptions decide_deliver_iff.
Print Assumptions decide_coalesce_iff.
Print Assumptions decide_block_announce_iff.
Print Assumptions decide_block_quiet_iff.
Print Assumptions turn_bearing_carry_never_coalesces_or_announces.
Print Assumptions turnless_never_coalesces_and_reads_only_the_hold.
Print Assumptions hold_update_of_laws.
Print Assumptions pending_after_laws.
Print Assumptions progress_of_skips_only_same_content.
Print Assumptions step_state_laws.
Print Assumptions empty_loop_delivers_at_most_once.
Print Assumptions empty_loop_announces_stall_at_most_once.
Print Assumptions stall_announcement_is_not_missed.
Print Assumptions progress_reopens_the_cable.
Print Assumptions progress_rounds_deliver_every_round.
Print Assumptions pending_iff_unstarted_delivered_wake.
Print Assumptions coalesce_waits_on_an_unstarted_delivered_wake.
Print Assumptions decisions_depend_only_on_value_equality.
Print Assumptions bug_event_id_compare_delivers_every_empty_round.
Print Assumptions bug_announce_every_block_repeats_stall.
Print Assumptions steer_step.
Print Assumptions steer_trace.
Print Assumptions Selection.outranks_iff.
Print Assumptions Selection.active_iff.
Print Assumptions Selection.stable.
Print Assumptions Selection.promote.
Print Assumptions Selection.winner_max.
Print Assumptions Selection.first_maximum.
Print Assumptions Selection.contributions.
Print Assumptions Selection.visits.
Print Assumptions Selection.visits_subset.
Print Assumptions Delivery.bound_iff.
Print Assumptions Delivery.carried_iff.
Print Assumptions Delivery.scheduled_iff.
Print Assumptions Delivery.steer_bound.
Print Assumptions Delivery.accepted_active.
Print Assumptions Delivery.plan_replays.
Print Assumptions Delivery.stable_tick.
Print Assumptions Occurrence.window_iff.
Print Assumptions Occurrence.selected_in_window.
Print Assumptions Cue.attached_iff.
Print Assumptions Cue.foreign_detached.
Print Assumptions Cue.system_conflict.
Print Assumptions Cue.current_iff.
Print Assumptions Cue.notice_iff.
Print Assumptions Cue.arrival_changed.
Print Assumptions Cue.visible_origin.
Print Assumptions Issuance.original_iff.
Print Assumptions Issuance.steering_handoff.
