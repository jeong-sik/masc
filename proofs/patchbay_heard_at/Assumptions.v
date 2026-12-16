(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascPatchbayHeardAt Require Import PatchbayHeardAtLaws.

Print Assumptions goal_wildcard_only_from_specific_goal.
Print Assumptions board_wildcard_only_from_sub_board.
Print Assumptions groups_only_from_keeper_close_or_approval.
Print Assumptions keeper_groups_only_from_tasks_or_verifier_with_keeper.
Print Assumptions keeper_alone_exactly_from_a_groups_check_with_keeper.
Print Assumptions specific_goal_and_sub_board_always_expand_to_wildcard.
Print Assumptions keeper_source_expands_groups_exactly_on_close_or_approval.
Print Assumptions tasks_and_verifier_expand_keeper_groups_exactly_with_keeper.
Print Assumptions heard_enumerations_complete_and_nodup.
Print Assumptions Roster.member_iff.
Print Assumptions Roster.once.
Print Assumptions Roster.first_row.
