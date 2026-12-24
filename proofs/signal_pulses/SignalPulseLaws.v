(** When the signal bridge rings for a schedule (add-on OCaml RFC #60623,
    layer 6). A schedule is a cron expression, a fixed interval, or both.

    The bridge looks at its clocks again and again. It counts the minutes of
    the wall clock since 1970, so the hour that a clock shows twice in autumn
    is two hours. For an interval it reads a clock that never goes back.

    [cron_run] and [interval_run] put the steps of a whole run together. They
    are here for the proofs. *)

From Stdlib Require Import Arith Bool Lia List Setoid Sorted.
Import ListNotations.

(* -- Which minutes a cron expression names. -- *)

Record schedule := Schedule {
  minutes : list nat;
  hours : list nat;
  days_of_month : list nat;
  months : list nat;
  days_of_week : list nat;
  every_day_of_month : bool;
  every_day_of_week : bool
}.

Record clock := Clock {
  minute : nat;
  hour : nat;
  day_of_month : nat;
  month : nat;
  day_of_week : nat
}.

Definition holds (field : list nat) (value : nat) : bool := existsb (Nat.eqb value) field.

(** With both day fields restricted, either one is enough. *)
Definition matches (s : schedule) (c : clock) : bool :=
  holds (minutes s) (minute c) && holds (hours s) (hour c) && holds (months s) (month c) &&
  (if every_day_of_month s || every_day_of_week s
   then holds (days_of_month s) (day_of_month c) && holds (days_of_week s) (day_of_week c)
   else holds (days_of_month s) (day_of_month c) || holds (days_of_week s) (day_of_week c)).

Lemma holds_iff field value : holds field value = true <-> In value field.
Proof.
  unfold holds. rewrite existsb_exists. split.
  - intros [other [I E]]. apply Nat.eqb_eq in E. subst other. exact I.
  - intros I. exists value. split; [exact I|apply Nat.eqb_refl].
Qed.

Theorem a_minute_matches_as_cron_reads_it s c :
  matches s c = true <->
  In (minute c) (minutes s) /\ In (hour c) (hours s) /\ In (month c) (months s) /\
  ((In (day_of_month c) (days_of_month s) /\ In (day_of_week c) (days_of_week s)) \/
   (every_day_of_month s = false /\ every_day_of_week s = false /\
    (In (day_of_month c) (days_of_month s) \/ In (day_of_week c) (days_of_week s)))).
Proof.
  unfold matches.
  destruct (every_day_of_month s), (every_day_of_week s); cbn [orb];
    rewrite ?andb_true_iff, ?orb_true_iff, ?holds_iff; intuition congruence.
Qed.

(* -- One ring for each of those minutes. -- *)

(** [last] is the minute that rang last, [now] the minute the clock shows and
    [due] whether the schedule names it. *)
Definition cron_step (last : option nat) (now : nat) (due : bool) : bool * option nat :=
  match due, last with
  | false, _ => (false, last)
  | true, None => (true, Some now)
  | true, Some rung => if now =? rung then (false, last) else (true, Some now)
  end.

Fixpoint cron_run (due : nat -> bool) (last : option nat) (readings : list nat) : list nat :=
  match readings with
  | [] => []
  | now :: rest =>
    let (rings, last) := cron_step last now (due now) in
    if rings then now :: cron_run due last rest else cron_run due last rest
  end.

Lemma rung_or_last due m readings : forall last,
  In m (cron_run due last readings) \/ last = Some m <->
  (In m readings /\ due m = true) \/ last = Some m.
Proof.
  induction readings as [|now rest IH]; intros last.
  - cbn. tauto.
  - cbn [cron_run]. unfold cron_step.
    assert (E : Some now = Some m <-> now = m) by (split; congruence).
    destruct (due now) eqn:D.
    + assert (T : now = m -> due m = true) by (intros <-; exact D).
      pose proof (IH (Some now)) as R. rewrite E in R.
      destruct last as [rung|].
      * destruct (Nat.eqb_spec now rung) as [Same|Other].
        -- subst rung. cbn [In]. pose proof (IH (Some now)) as K. rewrite E in K |- *. tauto.
        -- cbn [In]. tauto.
      * cbn [In]. tauto.
    + assert (T : now = m -> due m = true -> False) by (intros <- K; congruence).
      cbn [In]. pose proof (IH last) as K. tauto.
Qed.

(** Every minute that the bridge saw and the schedule names rings, and no
    other. *)
Theorem the_named_minutes_ring due readings m :
  In m (cron_run due None readings) <-> In m readings /\ due m = true.
Proof.
  pose proof (rung_or_last due m readings None) as K.
  assert (N : None = Some m <-> False) by (split; [discriminate|tauto]).
  rewrite N in K. tauto.
Qed.

Lemma rings_ascend due readings : forall last,
  StronglySorted le readings ->
  (forall rung, last = Some rung -> Forall (le rung) readings) ->
  StronglySorted lt (cron_run due last readings) /\
  (forall rung, last = Some rung -> Forall (lt rung) (cron_run due last readings)).
Proof.
  induction readings as [|now rest IH]; intros last S B.
  - cbn. split; [constructor|intros rung _; constructor].
  - apply StronglySorted_inv in S. destruct S as [S F].
    assert (B' : forall rung, last = Some rung -> Forall (le rung) rest).
    { intros rung E. exact (Forall_inv_tail (B rung E)). }
    assert (N : StronglySorted lt (cron_run due (Some now) rest) /\
                Forall (lt now) (cron_run due (Some now) rest)).
    { destruct (IH (Some now) S) as [A C].
      - intros rung E. injection E as E. subst rung. exact F.
      - split; [exact A|exact (C now eq_refl)]. }
    destruct N as [A C].
    cbn [cron_run]. unfold cron_step. destruct (due now).
    + destruct last as [rung|].
      * destruct (Nat.eqb_spec now rung) as [Same|Other]; cbn beta iota zeta.
        -- exact (IH (Some rung) S B').
        -- split; [constructor; assumption|].
           intros other E. injection E as E. subst other.
           assert (L : rung < now).
           { pose proof (Forall_inv (B rung eq_refl)) as L. cbn beta in L. lia. }
           constructor; [exact L|].
           eapply Forall_impl; [|exact C]. intros later K. cbn beta in K. lia.
      * cbn beta iota zeta. split; [constructor; assumption|intros other E; discriminate E].
    + exact (IH last S B').
Qed.

(** While the clock does not go back, each of those minutes rings once. *)
Theorem each_minute_rings_once due readings :
  StronglySorted le readings -> StronglySorted lt (cron_run due None readings).
Proof.
  intros S. refine (proj1 (rings_ascend due readings None S _)). intros rung E. discriminate E.
Qed.

(* -- An interval. Its places are a first one and every [every] after it. -- *)

Definition interval_due (due now : nat) : bool := due <=? now.

(** The place after [due] that is still ahead at [now]. *)
Definition next_due (every due now : nat) : nat := due + every * ((now - due) / every + 1).

Lemma first_place_ahead every due now q r :
  0 < every -> now - due = every * q + r -> r < every ->
  now < due + every * (q + 1) /\
  forall n, 1 <= n -> now < due + every * n -> due + every * (q + 1) <= due + every * n.
Proof.
  intros P D R. split.
  - rewrite Nat.mul_add_distr_l, Nat.mul_1_r. lia.
  - intros n N L.
    assert (Z : 0 < every * n) by (apply Nat.mul_pos_pos; lia).
    assert (Q : every * q < every * n) by lia.
    assert (K : q < n) by (apply (proj2 (Nat.mul_lt_mono_pos_l every q n P)); exact Q).
    assert (M : every * (q + 1) <= every * n) by (apply Nat.mul_le_mono_l; lia).
    lia.
Qed.

(** After a ring the next one is ahead. It is the first place that was not
    missed, so a long delivery or a sleeping computer brings no burst. *)
Theorem the_next_ring_is_the_first_place_ahead every due now :
  0 < every ->
  now < next_due every due now /\
  (exists n, 1 <= n /\ next_due every due now = due + every * n) /\
  (forall n, 1 <= n -> now < due + every * n -> next_due every due now <= due + every * n).
Proof.
  intros P. unfold next_due.
  assert (NE : every <> 0) by lia.
  destruct (first_place_ahead every due now _ _ P (Nat.div_mod (now - due) every NE)
              (Nat.mod_upper_bound (now - due) every NE)) as [A F].
  split; [exact A|]. split; [|exact F].
  exists ((now - due) / every + 1). split; [lia|reflexivity].
Qed.

(** Each round reads the clock twice: before the ring, and once it was
    delivered. The run is the list of the places that rang. *)
Fixpoint interval_run (every due : nat) (rounds : list (nat * nat)) : list nat :=
  match rounds with
  | [] => []
  | (now, delivered) :: rest =>
    if interval_due due now then due :: interval_run every (next_due every due delivered) rest
    else interval_run every due rest
  end.

Theorem each_place_rings_once_and_not_early every rounds :
  0 < every ->
  forall due,
  StronglySorted lt (interval_run every due rounds) /\
  Forall (fun place => exists n, place = due + every * n) (interval_run every due rounds) /\
  Forall (fun place => exists now delivered, In (now, delivered) rounds /\ place <= now)
    (interval_run every due rounds).
Proof.
  intros P. induction rounds as [|[now delivered] rest IH]; intros due.
  - cbn. split; [constructor|]. split; constructor.
  - cbn [interval_run]. unfold interval_due. destruct (due <=? now) eqn:E.
    + apply Nat.leb_le in E.
      destruct (the_next_ring_is_the_first_place_ahead every due delivered P) as [_ [[k [K N]] _]].
      destruct (IH (next_due every due delivered)) as [A [B C]].
      rewrite N in *.
      assert (0 < every * k) by (apply Nat.mul_pos_pos; lia).
      split; [|split].
      * constructor; [exact A|].
        eapply Forall_impl; [|exact B]. intros place [n F]. pose proof (Nat.le_0_l (every * n)). lia.
      * constructor; [exists 0; lia|].
        eapply Forall_impl; [|exact B]. intros place [n F]. exists (k + n).
        rewrite Nat.mul_add_distr_l. lia.
      * constructor; [exists now, delivered; split; [left; reflexivity|exact E]|].
        eapply Forall_impl; [|exact C]. intros place [n [d [I L]]].
        exists n, d. split; [right; exact I|exact L].
    + destruct (IH due) as [A [B C]].
      split; [exact A|]. split; [exact B|].
      eapply Forall_impl; [|exact C]. intros place [n [d [I L]]].
      exists n, d. split; [right; exact I|exact L].
Qed.

(* -- How long the bridge sleeps before it looks again. -- *)

Definition wait_for (shortest longest : nat) (due : option nat) (now : nat) : nat :=
  match due with
  | None => longest
  | Some due => Nat.max shortest (Nat.min longest (due - now))
  end.

Theorem a_wait_ends_at_the_next_ring shortest longest due now :
  shortest <= longest ->
  shortest <= wait_for shortest longest due now <= longest /\
  (forall place, due = Some place -> now + shortest <= place ->
   now + wait_for shortest longest due now <= place).
Proof.
  intros B. destruct due as [next|]; cbn [wait_for].
  - split; [lia|]. intros place E L. injection E as E. subst place. lia.
  - split; [lia|]. intros place E. discriminate E.
Qed.
