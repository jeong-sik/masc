(** Cross-suite composition of radio recording selection with the radio
    clock deadline check and the shadow-comparison replay gate. *)

From Stdlib Require Import List.
From MascRadioClock Require RadioClockLaws.
From MascShadowComparison Require ShadowComparisonLaws.
From MascRadioRecording Require RadioRecordingLaws.
Module RClock := RadioClockLaws.
Module SComp := ShadowComparisonLaws.
Module RRec := RadioRecordingLaws.

(** When the radio clock starts a song whose length is the duration of the
    winning recording candidate, that candidate is playable, non-excluded,
    has positive duration, and finishes by the clock deadline. *)
Theorem verified_recording_clock_song_fits :
  forall th r cs v served w,
    RRec.select_winner th r cs = Some v ->
    (forall c, In c cs -> RRec.decide_candidate th r c = RRec.EV_accepted v ->
       RClock.w_song w = Some (RRec.cf_duration_s c)) ->
    RClock.clock served w = RClock.A_song ->
    exists c,
      In c cs /\
      RRec.decide_candidate th r c = RRec.EV_accepted v /\
      RRec.cf_excluded c = false /\
      RRec.cf_playable c = true /\
      0 < RRec.cf_duration_s c /\
      RRec.cf_duration_s c <= RClock.w_left w.
Proof.
  intros th r cs v served w Hsel Hsong Hclk.
  destruct (RRec.select_winner_sound th r cs v Hsel) as [c [Hin Hdec]].
  destruct (RRec.accepted_is_playable_nonexcluded_and_measured th r c v Hdec)
    as [Hex [Hpl [Hpos _]]].
  destruct (RClock.station_filler_ends_by_the_deadline served w) as [_ [Hfit _]].
  destruct (Hfit Hclk) as [n [Hws Hle]].
  rewrite (Hsong c Hin Hdec) in Hws.
  injection Hws as Hn. subst n.
  exists c. repeat split; assumption.
Qed.

Section Shadow.
  Context {Reason : Type}.
  Variable same : option RRec.accepted_verdict -> option RRec.accepted_verdict -> bool.
  Hypothesis equality : forall x y, same x y = true <-> x = y.
  Variable th : RRec.thresholds.
  Variable r : RRec.reference_facts.
  Variable cs : list RRec.candidate_facts.
  Variable recorded observed : option RRec.accepted_verdict.
  Variable explain : unit -> list Reason.

  Let comparison := SComp.assess same (RRec.select_winner th r cs) recorded observed explain.

  (** A shadow-comparison report over recording selection is accepted iff the
      recorded verdict equals a fresh replay of [select_winner] and either
      agrees with the observed verdict or carries a nonempty explanation. *)
  Theorem recording_shadow_accepted_iff :
    SComp.accepted comparison = true <->
    RRec.select_winner th r cs = recorded /\ (recorded = observed \/ explain tt <> nil).
  Proof.
    unfold comparison. apply SComp.accepted_iff. exact equality.
  Qed.

  (** Any accepted shadow verdict selecting [Some v] is witnessed by a
      playable, non-excluded, measured candidate in [cs]. *)
  Theorem recording_shadow_accepted_sound :
    forall v,
      SComp.accepted comparison = true ->
      recorded = Some v ->
      exists c,
        In c cs /\
        RRec.decide_candidate th r c = RRec.EV_accepted v /\
        RRec.cf_excluded c = false /\
        RRec.cf_playable c = true /\
        0 < RRec.cf_duration_s c.
  Proof.
    intros v Hacc Hrec.
    rewrite recording_shadow_accepted_iff in Hacc.
    destruct Hacc as [Hsel _].
    rewrite Hrec in Hsel.
    destruct (RRec.select_winner_sound th r cs v Hsel) as [c [Hin Hdec]].
    destruct (RRec.accepted_is_playable_nonexcluded_and_measured th r c v Hdec)
      as [Hex [Hpl [Hpos _]]].
    exists c. repeat split; assumption.
  Qed.
End Shadow.
