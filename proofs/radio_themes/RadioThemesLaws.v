(** The recordings that a radio station made for itself: the opening of a
    programme, the signal of a channel, and what lies under a quiet floor.

    Somebody listens to them until a voice is ready. These rules say where in
    the recording that voice may take over, which recording belongs to what
    is on the air, and which of several backgrounds comes next. *)

From Stdlib Require Import List Bool PeanoNat Lia.
Import ListNotations.

(** ---- Where a voice may take over ---- *)

(** An opening has a point from which a voice fits, a signal has a beat, and a
    background can stop anywhere. Lengths are counted from the first sound of
    the recording. *)
Inductive way_out :=
| From_point (point : nat)
| On_beat (beat : nat)
| Anywhere.

(** The first beat that is not over yet. *)
Definition next_beat (beat elapsed : nat) : nat :=
  beat * ((elapsed + (beat - 1)) / beat).

(** The recording has played for [elapsed] and stops by itself at [stops]. *)
Definition leaves (way : way_out) (elapsed stops : nat) : nat :=
  Nat.max elapsed
    (Nat.min stops
       match way with
       | From_point point => point
       | On_beat beat => next_beat beat elapsed
       | Anywhere => 0
       end).

Theorem a_voice_waits_no_longer_than_the_recording :
  forall way elapsed stops,
  elapsed <= leaves way elapsed stops /\
  leaves way elapsed stops <= Nat.max elapsed stops.
Proof.
  intros way elapsed stops. unfold leaves.
  destruct way as [point|beat|]; cbv beta iota; lia.
Qed.

Lemma next_beat_is_not_over :
  forall beat elapsed, 0 < beat -> elapsed <= next_beat beat elapsed.
Proof.
  intros beat elapsed Hbeat. unfold next_beat.
  pose proof (Nat.div_mod_eq (elapsed + (beat - 1)) beat) as Heq.
  assert (Hz : beat <> 0) by lia.
  pose proof (Nat.mod_upper_bound (elapsed + (beat - 1)) beat Hz) as Hrest.
  remember (beat * ((elapsed + (beat - 1)) / beat)) as reached eqn:Hreached.
  remember ((elapsed + (beat - 1)) mod beat) as over eqn:Hover.
  clear Hreached Hover. lia.
Qed.

Lemma next_beat_is_the_first :
  forall beat elapsed count,
  elapsed <= beat * count -> next_beat beat elapsed <= beat * count.
Proof.
  intros beat elapsed count Hcount. unfold next_beat.
  destruct (Nat.eq_dec beat 0) as [->|Hbeat];
    [exact (Nat.le_0_l (0 * count))|].
  apply Nat.mul_le_mono_l.
  destruct (Nat.le_gt_cases ((elapsed + (beat - 1)) / beat) count)
    as [Hle|Hgt]; [exact Hle|].
  exfalso.
  pose proof (Nat.div_mod_eq (elapsed + (beat - 1)) beat) as Heq.
  pose proof (Nat.mul_le_mono_l _ _ beat Hgt) as Hmore.
  rewrite Nat.mul_succ_r in Hmore.
  remember (beat * ((elapsed + (beat - 1)) / beat)) as reached eqn:Hreached.
  remember ((elapsed + (beat - 1)) mod beat) as over eqn:Hover.
  remember (beat * count) as wanted eqn:Hwanted.
  clear Hreached Hover Hwanted Hgt. lia.
Qed.

Theorem a_voice_enters_a_signal_on_a_beat :
  forall beat elapsed stops,
  0 < beat ->
  leaves (On_beat beat) elapsed stops = Nat.max elapsed stops \/
  exists count, leaves (On_beat beat) elapsed stops = beat * count.
Proof.
  intros beat elapsed stops Hbeat.
  pose proof (next_beat_is_not_over beat elapsed Hbeat) as Hnow.
  unfold leaves. cbv beta iota.
  destruct (Nat.le_gt_cases stops (next_beat beat elapsed)) as [Hstops|Hstops].
  - left. lia.
  - right. exists ((elapsed + (beat - 1)) / beat).
    transitivity (next_beat beat elapsed); [lia|reflexivity].
Qed.

Theorem no_beat_is_missed :
  forall beat elapsed stops count,
  elapsed <= beat * count ->
  leaves (On_beat beat) elapsed stops <= beat * count.
Proof.
  intros beat elapsed stops count Hcount.
  pose proof (next_beat_is_the_first beat elapsed count Hcount) as Hfirst.
  unfold leaves. cbv beta iota. lia.
Qed.

Theorem nobody_talks_over_an_opening :
  forall point elapsed stops,
  Nat.min stops point <= leaves (From_point point) elapsed stops /\
  leaves (From_point point) elapsed stops <= Nat.max elapsed point.
Proof.
  intros point elapsed stops. unfold leaves. cbv beta iota. lia.
Qed.

Theorem a_background_never_keeps_anybody_waiting :
  forall elapsed stops, leaves Anywhere elapsed stops = elapsed.
Proof.
  intros elapsed stops. unfold leaves. cbv beta iota. lia.
Qed.

(** ---- Which recording belongs to what is on the air ---- *)

Inductive use (slot : Type) :=
| Opens (programme : slot)
| Signs
| Fills.

Arguments Opens {slot} programme.
Arguments Signs {slot}.
Arguments Fills {slot}.

(** A programme has its own opening. The signal is for the time when nobody
    has a programme. *)
Definition announces {slot : Type} (same : slot -> slot -> bool)
    (on_air : option slot) (made_for : use slot) : bool :=
  match on_air with
  | Some programme =>
    match made_for with
    | Opens own => same own programme
    | Signs => false
    | Fills => false
    end
  | None =>
    match made_for with
    | Opens _ => false
    | Signs => true
    | Fills => false
    end
  end.

Theorem a_programme_gets_no_opening_but_its_own :
  forall (slot : Type) (same : slot -> slot -> bool) programme made_for,
  announces same (Some programme) made_for = true ->
  exists own, made_for = Opens own /\ same own programme = true.
Proof.
  intros slot same programme made_for Hannounces.
  destruct made_for as [own| |]; cbn [announces] in Hannounces.
  - exists own. split; [reflexivity|exact Hannounces].
  - discriminate Hannounces.
  - discriminate Hannounces.
Qed.

Theorem without_a_programme_there_is_only_the_signal :
  forall (slot : Type) (same : slot -> slot -> bool) made_for,
  announces same None made_for = true <-> made_for = Signs.
Proof.
  intros slot same made_for.
  destruct made_for as [own| |]; cbn [announces]; split; intros Hthis.
  - discriminate Hthis.
  - discriminate Hthis.
  - reflexivity.
  - reflexivity.
  - discriminate Hthis.
  - discriminate Hthis.
Qed.

(** ---- Which background comes next ---- *)

(** What comes after the one that was heard last. *)
Fixpoint following {name : Type} (same : name -> name -> bool) (heard : name)
    (names : list name) : list name :=
  match names with
  | [] => []
  | one :: later => if same one heard then later else following same heard later
  end.

(** The next one that is [ready]. After the last of them it starts again from
    the beginning. *)
Definition next_in_turn {name : Type} (same : name -> name -> bool)
    (ready : name -> bool) (last_heard : option name) (names : list name)
    : option name :=
  match last_heard with
  | Some heard => find ready (following same heard names ++ names)
  | None => find ready names
  end.

Section Turns.
  Variable name : Type.
  Variable same : name -> name -> bool.

  Lemma following_is_among_them :
    forall heard names one,
    In one (following same heard names) -> In one names.
  Proof.
    intros heard names one. induction names as [|top later IH].
    - intros Hin. exact Hin.
    - cbn [following]. destruct (same top heard); intros Hin; right.
      + exact Hin.
      + exact (IH Hin).
  Qed.

  Theorem the_next_one_is_ready :
    forall ready last_heard names one,
    next_in_turn same ready last_heard names = Some one ->
    In one names /\ ready one = true.
  Proof.
    intros ready last_heard names one Hnext. unfold next_in_turn in Hnext.
    destruct last_heard as [heard|]; cbv beta iota in Hnext;
      apply find_some in Hnext; destruct Hnext as [Hin Hready];
      split; try exact Hready.
    - apply in_app_or in Hin. destruct Hin as [Hin|Hin].
      + exact (following_is_among_them heard names one Hin).
      + exact Hin.
    - exact Hin.
  Qed.

  Theorem it_is_quiet_only_when_none_is_ready :
    forall ready last_heard names,
    next_in_turn same ready last_heard names = None ->
    forall one, In one names -> ready one = false.
  Proof.
    intros ready last_heard names Hnone one Hin. unfold next_in_turn in Hnone.
    destruct last_heard as [heard|]; cbv beta iota in Hnone.
    - apply (find_none _ _ Hnone). apply in_or_app. right. exact Hin.
    - exact (find_none _ _ Hnone one Hin).
  Qed.

  Hypothesis same_means_equal :
    forall one other, same one other = true <-> one = other.

  Lemma the_later_ones_are_split_off :
    forall heard names,
    In heard names ->
    exists front, names = front ++ heard :: following same heard names /\
      ~ In heard front.
  Proof.
    intros heard names. induction names as [|top later IH]; intros Hin.
    - destruct Hin.
    - cbn [following]. destruct (same top heard) eqn:Hsame.
      + apply same_means_equal in Hsame. subst top.
        exists []. split; [reflexivity|]. intros Hnothing. exact Hnothing.
      + assert (Hother : top <> heard).
        { intros Hequal. apply same_means_equal in Hequal.
          rewrite Hsame in Hequal. discriminate Hequal. }
        destruct Hin as [Htop|Hlater]; [contradiction|].
        destruct (IH Hlater) as [front [Hsplit Hfront]].
        exists (top :: front). split.
        * cbn [app]. rewrite <- Hsplit. reflexivity.
        * intros [Htop|Hsome]; [exact (Hother Htop)|].
          exact (Hfront Hsome).
  Qed.

  Lemma none_in_front_of_the_found_one :
    forall ready front (one : name) back,
    find ready (front ++ one :: back) = Some one -> ~ In one front ->
    forall other, In other front -> ready other = false.
  Proof.
    intros ready front one back. induction front as [|top front IH].
    - intros _ _ other Hin. destruct Hin.
    - cbn [app find].
      destruct (ready top) eqn:Hready; intros Hfound Hnot other Hin.
      + injection Hfound as Hequal. exfalso. apply Hnot. left. exact Hequal.
      + destruct Hin as [Htop|Hin]; [rewrite <- Htop; exact Hready|].
        apply IH; [exact Hfound| |exact Hin].
        intros Hlater. apply Hnot. right. exact Hlater.
  Qed.

  (** The same background is heard twice in a row only when it is alone. *)
  Theorem another_one_comes_first :
    forall ready heard names,
    NoDup names ->
    next_in_turn same ready (Some heard) names = Some heard ->
    forall one, In one names -> ready one = true -> one = heard.
  Proof.
    intros ready heard names Honce Hnext one Hin Hready.
    destruct (the_next_one_is_ready ready (Some heard) names heard Hnext)
      as [Hheard _].
    destruct (the_later_ones_are_split_off heard names Hheard)
      as [front [Hsplit Hfront]].
    unfold next_in_turn in Hnext. cbv beta iota in Hnext.
    remember (following same heard names) as back eqn:Hback. clear Hback.
    assert (Hagain : ~ In heard (front ++ back)).
    { rewrite Hsplit in Honce. exact (NoDup_remove_2 _ _ _ Honce). }
    assert (Hnot : ~ In heard (back ++ front)).
    { intros Hsome. apply Hagain. apply in_or_app.
      apply in_app_or in Hsome. destruct Hsome as [Hsome|Hsome].
      - right. exact Hsome.
      - left. exact Hsome. }
    assert (Hfound :
      find ready ((back ++ front) ++ heard :: back) = Some heard).
    { rewrite <- app_assoc. rewrite <- Hsplit. exact Hnext. }
    pose proof (none_in_front_of_the_found_one ready (back ++ front) heard back
                  Hfound Hnot) as Hnone.
    rewrite Hsplit in Hin. apply in_app_or in Hin.
    destruct Hin as [Hin|[Hin|Hin]].
    - assert (Hno : ready one = false)
        by (apply Hnone; apply in_or_app; right; exact Hin).
      rewrite Hno in Hready. discriminate Hready.
    - symmetry. exact Hin.
    - assert (Hno : ready one = false)
        by (apply Hnone; apply in_or_app; left; exact Hin).
      rewrite Hno in Hready. discriminate Hready.
  Qed.
End Turns.
