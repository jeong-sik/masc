(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascPatchbayLoop Require Import PatchbayLoopLaws.
From MascPatchbayLoop Require Composition.

Print Assumptions a_filtered_cable_hears_no_turn.
Print Assumptions a_module_end_passes_only_its_own_pointer.
Print Assumptions only_a_group_hears_all_idle.
Print Assumptions carry_starts_no_turn_and_a_module_reads_no_wake.
Print Assumptions follows_exactly.
Print Assumptions a_turn_end_asks_no_fusion.
Print Assumptions only_the_actor_of_a_turn_end_is_left_out.
Print Assumptions continues_exactly.
Print Assumptions reached_from_sound.
Print Assumptions reached_from_complete.
Print Assumptions no_delivery_leads_back_no_loop.
Print Assumptions withholding_breaks_every_loop_through_a_turn.
Print Assumptions hold_iff.
Print Assumptions Composition.Routing.same_source.
Print Assumptions Composition.Routing.one_address.
Print Assumptions Composition.Routing.edge_iff.
Print Assumptions Composition.Routing.group_wake.
Print Assumptions Composition.Routing.no_carry.
Print Assumptions Composition.Routing.withheld_iff.
Print Assumptions Composition.Routing.delivered_cannot_return.
Print Assumptions Composition.Routing.self_wake.
Print Assumptions Composition.Routing.duplicate_control.
Print Assumptions Recipients.allowed_iff.
Print Assumptions Recipients.targets_iff.
Print Assumptions Recipients.short.
Print Assumptions Composition.Routing.live_targets_iff.
Print Assumptions Composition.Routing.group_authority.
Print Assumptions Composition.Routing.mixed_control.
Print Assumptions walk_hearing_iff.
Print Assumptions walk_input_iff.
Print Assumptions walk_end_iff.
Print Assumptions Recipients.surveyed.
Print Assumptions Recipients.held_iff.
Print Assumptions Recipients.wait_iff.
Print Assumptions Recipients.retained.
Print Assumptions Recipients.filled.
Print Assumptions Recipients.replacement_iff.
Print Assumptions Recipients.insufficient_iff.
Print Assumptions Recipients.recoverable_iff.
Print Assumptions Recipients.assigned_iff.
Print Assumptions Source.retry_sticks.
Print Assumptions Source.preserves_retry.
Print Assumptions Source.first_retry.
Print Assumptions Source.final_iff.
Print Assumptions Source.empty.
Print Assumptions Cable.hearing_iff.
Print Assumptions Cable.pass_iff.
Print Assumptions Cable.waiting_iff.
Print Assumptions Cable.shut_is_final.
Print Assumptions Composition.Listening.possible_iff.
Print Assumptions Composition.Listening.retained.
Print Assumptions Composition.Listening.task_or_verdict.
Print Assumptions Composition.Listening.shut.
Print Assumptions Recipients.enough_iff.
Print Assumptions Cable.keep_possible.
Print Assumptions Cable.reject_impossible.
Print Assumptions Composition.Listening.insufficient.
