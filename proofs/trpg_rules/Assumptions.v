(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascTrpgRules Require Import TrpgRulesLaws.

Print Assumptions modifier_is_defined.
Print Assumptions success_never_falls.
Print Assumptions a_seat_sits_standing.
Print Assumptions a_scene_never_heals.
Print Assumptions scenes_never_heal.
Print Assumptions a_dealt_score_is_a_score.
Print Assumptions a_roll_stays_on_its_dice.
Print Assumptions order_moves_only_the_item.
Print Assumptions every_round_moves_a_track.
Print Assumptions the_end_comes_in_time.
Print Assumptions a_shared_success_counts_once.
Print Assumptions a_met_goal_leaves_someone_standing.
Print Assumptions no_party_is_never_down.
Print Assumptions sound_keeps_every_assumption.
Print Assumptions without_covers_a_score_has_no_modifier.
Print Assumptions without_steady_a_higher_score_fails.
Print Assumptions without_hp_named_a_seat_has_no_hit_points.
Print Assumptions without_floor_stands_a_seat_sits_down_fallen.
Print Assumptions without_scene_wounds_a_fallen_seat_stands.
Print Assumptions without_deal_reaches_a_dealt_score_is_no_score.
Print Assumptions without_gains_reach_a_success_moves_no_track.
Print Assumptions without_dangers_reach_a_failure_moves_no_track.
Print Assumptions without_tracks_reach_a_round_held_back_moves_no_track.
