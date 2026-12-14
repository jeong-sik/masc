(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascPatchbayLoop Require Import PatchbayLoopLaws.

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
