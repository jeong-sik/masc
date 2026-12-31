(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascTrpgScenes Require Import TrpgSceneLaws.
From MascTrpgScenes Require Composition.

Print Assumptions every_choice_can_be_rolled.
Print Assumptions a_scene_offers_different_choices.
Print Assumptions a_campaign_opens_with_what_it_needs.
Print Assumptions a_scene_is_drawn_once.
Print Assumptions a_picture_is_waited_for_until_it_comes.
Print Assumptions Composition.a_scene_can_be_told_with_two_abilities.
Print Assumptions Composition.a_designed_campaign_can_be_told.
