(** A closed round supplies the ending to the campaign log. A round
    without a decision may continue. Stops and broken campaigns are
    separate requests and never originate in this decision. *)
From Stdlib Require Import List Bool BinInt PeanoNat Lia.
From MascTrpgRules Require TrpgRulesLaws.
From MascTrpgScenes Require TrpgSceneLaws.
From MascTrpgCampaigns Require TrpgCampaignsLaws.
Import ListNotations.
Module R := TrpgRulesLaws.
Module S := TrpgSceneLaws.
Module C := TrpgCampaignsLaws.

Definition round_request (answer : option R.decision) : C.request :=
  match answer with
  | Some R.PartyDown => C.Finish C.PartyDown
  | Some R.GoalMet => C.Finish C.GoalMet
  | Some R.GoalMissed => C.Finish C.GoalMissed
  | None => C.Play
  end.

Definition round_step n rs seats goal danger :=
  C.step (C.Playing n) (round_request (R.decided rs seats goal danger)).

Lemma no_survivors seats :
    forallb negb seats = true <-> C.count seats = 0.
Proof.
  unfold C.count. induction seats as [|[|] rest IH]; simpl; intuition discriminate.
Qed.

(** The exact set of endings that a round can write, including simultaneous
    track crossings. An empty table differs from one with everyone down. *)
Theorem ending_of_round n rs seats goal danger ending :
  round_step n rs seats goal danger = Some (C.Over n ending) <->
    (seats <> [] /\ C.count seats = 0 /\ ending = C.PartyDown) \/
    ((seats = [] \/ 0 < C.count seats) /\
      (((R.goal_track rs <= goal)%Z /\ ending = C.GoalMet) \/
       ((goal < R.goal_track rs)%Z /\ (R.danger_track rs <= danger)%Z /\
          ending = C.GoalMissed))).
Proof.
  unfold round_step, R.decided, R.by_tracks.
  destruct seats as [|seat rest].
  - destruct (Z.leb_spec (R.goal_track rs) goal),
        (Z.leb_spec (R.danger_track rs) danger);
      cbn [round_request C.step C.count filter length]; intuition (congruence || lia).
  - pose proof (no_survivors (seat :: rest)) as H.
    destruct (forallb negb (seat :: rest)) eqn:Hdown.
    + cbn [round_request C.step]. intuition (congruence || lia).
    + assert (0 < C.count (seat :: rest)) by (intuition lia).
      destruct (Z.leb_spec (R.goal_track rs) goal),
        (Z.leb_spec (R.danger_track rs) danger);
        cbn [round_request C.step]; intuition (congruence || lia).
Qed.

(** Even if the round filled the goal track, a party with nobody left
    standing earns just its earlier successful checks. *)
Theorem fallen_party_scores_only_checks n rs seats goal danger points rolls ending :
  seats <> [] -> C.count seats = 0 ->
  round_step n rs seats goal danger = Some (C.Over n ending) ->
  C.score points (C.Tally rolls seats ending) = C.success points * C.count rolls.
Proof.
  intros Hparty Hdown Hend. apply ending_of_round in Hend.
  assert (ending = C.PartyDown) by (intuition (congruence || lia)).
  subst ending. unfold C.score, C.score_counts. cbn [C.met C.result C.standing C.rolls].
  rewrite Hdown. lia.
Qed.

(** A designer's proposal opens the campaign that it was made for and no later
    one, whatever happens in between: a number never comes back. *)
Theorem a_proposal_opens_one_campaign said now one kept within opened requests said_later kept_later within_later :
  S.opens_from said (C.next_number now) one kept within = None ->
  C.step now C.Open = Some opened -> In one said_later ->
  S.for_campaign one = C.number opened /\
  S.opens_from said_later (C.next_number (fold_left C.next requests opened)) one kept_later within_later =
    Some S.For_another_campaign.
Proof.
  intros F O I. destruct (S.a_campaign_opens_only_from_its_own_proposal _ _ _ _ _ F) as [_ [N _]].
  apply C.open_takes_the_next_number in O. subst opened. split; [exact N |].
  pose proof (C.numbers_never_fall requests (C.Playing (C.next_number now))) as L. cbn [C.number] in L.
  unfold S.opens_from. fold (C.next_number now).
  replace (existsb (S.same_proposal one) said_later) with true;
    [| symmetry; apply existsb_exists; exists one; split; [exact I | apply S.same_proposal_is_equal; reflexivity]].
  replace (Nat.eqb _ _) with false; [reflexivity |]. symmetry. apply Nat.eqb_neq. rewrite N.
  unfold C.next_number at 2. lia.
Qed.

Example the_next_campaign_needs_another_proposal :
  let one := S.Proposal 1 1 in
  S.opens_from [one] (C.next_number C.Empty) one true true = None /\
  S.opens_from [one] (C.next_number (C.Over 1 C.GoalMet)) one true true = Some S.For_another_campaign.
Proof. split; reflexivity. Qed.
