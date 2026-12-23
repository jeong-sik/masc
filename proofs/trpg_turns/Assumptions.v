(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascTrpgTurns Require Import TrpgTurnLaws.
From MascTrpgTurns Require Composition.

Print Assumptions your_turn_takes_your_declaration.
Print Assumptions the_fallen_are_not_waited_for.
Print Assumptions whoever_is_waited_for_can_act.
Print Assumptions a_campaign_always_waits_for_somebody.
Print Assumptions what_is_written_is_read_back.
Print Assumptions a_round_is_counted_once.
Print Assumptions a_decided_end_is_the_only_end.
Print Assumptions every_table_goes_on_until_its_end.
Print Assumptions Composition.whoever_has_no_hit_points_is_down.
Print Assumptions Composition.a_round_is_counted_fairly.
Print Assumptions Composition.a_campaign_goes_on_until_its_end.
Print Assumptions Composition.whatever_a_scene_offers_can_be_rolled.
