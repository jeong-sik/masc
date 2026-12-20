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
