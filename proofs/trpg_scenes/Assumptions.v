(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascTrpgScenes Require Import TrpgSceneLaws.
From MascTrpgScenes Require Composition.

Print Assumptions every_choice_can_be_rolled.
Print Assumptions a_scene_offers_different_choices.
Print Assumptions a_campaign_opens_with_what_it_needs.
Print Assumptions two_proposals_never_share_a_number.
Print Assumptions a_note_is_on_the_latest_proposal.
Print Assumptions a_campaign_opens_only_from_its_own_proposal.
Print Assumptions the_designer_or_the_game_master_can_go_on.
Print Assumptions a_scene_is_drawn_once.
Print Assumptions a_picture_is_waited_for_until_it_comes.
Print Assumptions Composition.a_scene_can_be_told_with_two_abilities.
Print Assumptions Composition.a_designed_campaign_can_be_told.
