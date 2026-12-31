(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascTrpgCampaigns Require Import TrpgCampaignsLaws.
From MascTrpgCampaigns Require Composition.

Print Assumptions playing_refuses_open.
Print Assumptions empty_and_over_both_open.
Print Assumptions open_takes_the_next_number.
Print Assumptions an_ended_campaign_takes_only_open_or_what_plays_nothing.
Print Assumptions empty_takes_only_open.
Print Assumptions what_plays_nothing_leaves_the_state.
Print Assumptions numbers_never_fall.
Print Assumptions opens_are_fresh.
Print Assumptions a_stop_or_a_break_opens_nothing.
Print Assumptions next_opens_unless_broken.
Print Assumptions the_next_story_is_asked_while_it_can_come.
Print Assumptions meeting_the_goal_scores_most.
Print Assumptions more_successes_and_survivors_never_score_less.
Print Assumptions a_tally_stays_under_its_ceiling.
Print Assumptions Composition.ending_of_round.
Print Assumptions Composition.fallen_party_scores_only_checks.
