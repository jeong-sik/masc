(** Check the decision on the stored input before using any explanation.
    An accepted comparison constrains the candidate, even when the
    station chose something different. The observation is not a claim
    that the candidate actually aired. *)
From Stdlib Require Import List.
From MascRadioClock Require RadioClockLaws.
From MascShadowComparison Require ShadowComparisonLaws.
Module R := RadioClockLaws.
Module S := ShadowComparisonLaws.

Section Radio.
  Context {Reason : Type}.
  Variable same : R.action -> R.action -> bool.
  Hypothesis equality : forall x y, same x y = true <-> x = y.
  Variable served : nat.
  Variable w : R.world.
  Variable recorded observed : R.action.
  Variable explain : unit -> list Reason.

  Let comparison := S.assess same (R.clock served w) recorded observed explain.

  Theorem accepted_clock_iff :
    S.accepted comparison = true <->
    R.clock served w = recorded /\ (recorded = observed \/ explain tt <> nil).
  Proof. unfold comparison. apply S.accepted_iff. exact equality. Qed.

  Theorem unrepeatable_choice :
    R.clock served w <> recorded ->
    comparison = S.Drift (R.clock served w).
  Proof.
    intro H. unfold comparison. apply S.drift_iff; auto.
  Qed.

  Theorem accepted_timed :
    S.accepted comparison = true -> recorded = R.A_timed ->
    exists n, R.timed_slot served w = Some n /\ served < n.
  Proof.
    rewrite accepted_clock_iff. intros [choice _] E.
    rewrite E in choice.
    destruct (R.timed_start_names_its_occurrence served w choice) as [n slot].
    exists n. split; [exact slot | exact (R.timed_slot_is_new served w n slot)].
  Qed.

  Theorem accepted_fits :
    S.accepted comparison = true ->
    (recorded = R.A_opening -> exists n, R.w_opening w = Some n /\ n <= R.w_left w) /\
    (recorded = R.A_song -> exists n, R.w_song w = Some n /\ n <= R.w_left w) /\
    (recorded = R.A_news -> exists n, R.w_news w = Some n /\ n <= R.w_left w) /\
    (recorded = R.A_report -> exists n, R.w_report w = Some n /\ n <= R.w_left w) /\
    (recorded = R.A_read -> exists n, R.w_part w = Some n /\ n <= R.w_left w).
  Proof.
    rewrite accepted_clock_iff. intros [<- _].
    exact (R.station_filler_ends_by_the_deadline served w).
  Qed.

  Theorem accepted_noninterrupting :
    S.accepted comparison = true ->
    R.w_air w <> R.PL_nothing -> R.w_air w <> R.PL_ambience ->
    R.w_regime w <> R.RG_off -> recorded = R.A_continue.
  Proof.
    rewrite accepted_clock_iff. intros [<- _].
    exact (R.only_ambience_is_cut (R.abstract served w)).
  Qed.
End Radio.

(** The actual station comparison only accounts for an explanation if
    the fresh decision agrees with the stored model choice. The named
    rows describe recorded facts. They cannot prove an unseen cause. *)
Section Station.
  Variable same : R.action -> R.action -> bool.
  Hypothesis equality : forall x y, same x y = true <-> x = y.
  Variable served : nat.
  Variable w : R.world.
  Variable obs : R.observation.
  Variable recorded aired : R.action.
  Let explain := fun _ : unit => R.explanations served w obs aired recorded.
  Let check := S.assess same (R.clock served w) recorded aired explain.

  Theorem accepted_station_iff :
    S.accepted check = true <->
    R.clock served w = recorded /\ (recorded = aired \/
      exists r, R.describes (R.due_of served (R.w_occurrence w)) w obs aired recorded r = true).
  Proof.
    unfold check. rewrite S.accepted_iff by exact equality. unfold explain.
    setoid_rewrite <- R.explanations_iff.
    destruct (R.explanations served w obs aired recorded) as [|r rs].
    - split.
      + intros [E [D|N]]; [auto|contradiction].
      + intros [E [D|[r H]]]; [auto|contradiction].
    - split.
      + intros [E _]. split; [assumption|]. right. exists r. now left.
      + intros [E _]. split; [assumption|]. right. discriminate.
  Qed.

  Theorem exact_explanations r rs :
    check = S.Explained r rs ->
    R.clock served w = recorded /\ recorded <> aired /\ NoDup (r :: rs) /\
    forall row, In row (r :: rs) <->
       R.describes (R.due_of served (R.w_occurrence w)) w obs aired recorded row = true.
  Proof.
    unfold check. rewrite S.explained_iff by exact equality.
    intros [E [D rows]]. unfold explain in rows. rewrite <- rows.
    split; [exact E|]. split; [exact D|]. split.
    - apply R.explanations_distinct.
    - intro row. apply R.explanations_iff.
  Qed.

  Theorem uncovered_difference :
    check = S.Unexplained <->
    R.clock served w = recorded /\ recorded <> aired /\
    forall row, R.describes (R.due_of served (R.w_occurrence w)) w obs aired recorded row <> true.
  Proof.
    unfold check. rewrite S.unexplained_iff by exact equality. unfold explain.
    setoid_rewrite <- R.explanations_iff.
    destruct (R.explanations served w obs aired recorded) as [|r rs].
    - simpl. intuition.
    - split.
      + intros [_ [_ E]]. discriminate.
      + intros [_ [_ E]]. exfalso. apply (E r). now left.
  Qed.
  Let verified := S.validate_match (R.material_mismatch served w obs aired) check.

  Theorem accepted_observation_iff :
    S.accepted verified = true <->
    R.clock served w = recorded /\
      ((recorded = aired /\
        forall expected, R.required_material (R.due_of served (R.w_occurrence w)) aired = Some expected ->
                         R.started obs = expected) \/
       (recorded <> aired /\ exists r,
          R.describes (R.due_of served (R.w_occurrence w)) w obs aired recorded r = true)).
  Proof.
    assert (matched : check = S.Matched <-> R.clock served w = recorded /\ recorded = aired).
    { unfold check. apply S.matched_iff. exact equality. }
    unfold verified. rewrite S.validated_iff, accepted_station_iff, matched, R.material_compatible_iff.
    destruct (same recorded aired) eqn:D.
    - apply equality in D. tauto.
    - assert (recorded <> aired).
      { intro E. assert (same recorded aired = true) by (apply equality; exact E). congruence. }
      tauto.
  Qed.

  Theorem missing_material_rejected expected :
    R.clock served w = recorded -> recorded = aired ->
    R.required_material (R.due_of served (R.w_occurrence w)) aired = Some expected ->
    R.started obs <> expected ->
    verified = S.Unexplained.
  Proof.
    intros C A needed wrong.
    assert (matched : check = S.Matched).
    { unfold check. apply S.matched_iff; [exact equality|]. now split. }
    unfold verified. rewrite matched.
    rewrite (proj2 (R.material_mismatch_iff served w obs aired expected) (conj needed wrong)).
    reflexivity.
  Qed.
End Station.
