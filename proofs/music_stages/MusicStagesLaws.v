(** How long a note takes to rise and to fall.

    A note does not start and stop like a switch. It waits, rises, holds, sinks to
    a level and stays there until its key is let go of, and then it fades. Its
    volume and its tone do so each at their own pace. The font gives every time as
    a power of two, 1200 steps to an octave. The rules turn it into blocks, the 64
    frames for which the arithmetic keeps one level, and say all of it at once
    when the note begins.

    How loud a level is, and what happens inside a block, is arithmetic.

    Design: docs/rfc/RFC-music-plays-through-a-player-of-our-own.md §4. *)

From Stdlib Require Import BinNat BinInt Nnat Bool List Lia.
Import ListNotations.
Open Scope N_scope.

(** ---- Powers of two in whole numbers ---- *)

(** 2^(i/12) for the semitones of an octave, in parts of 2^15. *)
Definition semitones : list N :=
  [32768; 34716; 36780; 38967; 41285; 43740; 46340; 49096; 52015; 55108;
   58385; 61857].

(** 2^(i/1200) for the hundredths of a semitone, in parts of 2^14. *)
Definition hundredths : list N :=
  [16384; 16393; 16402; 16412; 16421; 16431; 16440; 16450; 16459; 16469;
   16478; 16488; 16497; 16507; 16517; 16526; 16536; 16545; 16555; 16564;
   16574; 16583; 16593; 16603; 16612; 16622; 16631; 16641; 16651; 16660;
   16670; 16680; 16689; 16699; 16708; 16718; 16728; 16737; 16747; 16757;
   16766; 16776; 16786; 16796; 16805; 16815; 16825; 16834; 16844; 16854;
   16864; 16873; 16883; 16893; 16903; 16912; 16922; 16932; 16942; 16951;
   16961; 16971; 16981; 16991; 17001; 17010; 17020; 17030; 17040; 17050;
   17060; 17069; 17079; 17089; 17099; 17109; 17119; 17129; 17139; 17148;
   17158; 17168; 17178; 17188; 17198; 17208; 17218; 17228; 17238; 17248;
   17258; 17268; 17278; 17288; 17298; 17308; 17318; 17328; 17338; 17348].

Fixpoint entry (l : list N) (i : N) : N :=
  match l with
  | [] => 0
  | x :: rest => if i =? 0 then x else entry rest (i - 1)
  end.

(** 2^(i/1200) for a step inside an octave, in parts of 2^19. *)
Definition inside (i : N) : N :=
  entry semitones (i / 100) * entry hundredths (i mod 100) / 2 ^ 10.

(** The shortest and the longest time (8.1.2 of the format): 1 ms and 100 s. *)
Definition shortest : Z := (-12000)%Z.
Definition longest : Z := 8000%Z.

(** Steps above the shortest time. *)
Definition steps (time : Z) : N :=
  Z.to_N (Z.min (Z.max time shortest) longest - shortest).

Definition octave : N := 1200.
Definition block : N := 64.

(** Rates below this can be asked for. *)
Definition most_rate : N := 2 ^ 18.

(** Twice the number of blocks in a time, so that it can be rounded either way.
    The rate is taken in two halves, since a whole number has 31 bits in a
    browser. *)
Definition half_blocks (rate : N) (time : Z) : N :=
  let part := inside (steps time mod octave) in
  (part * (rate / 256) + part * (rate mod 256) / 256)
    / 2 ^ (26 - steps time / octave).

Definition whole (rate : N) (time : Z) : N := half_blocks rate time / 2.
Definition nearest (rate : N) (time : Z) : N := (half_blocks rate time + 1) / 2.

(** ---- What the font says and what it comes to ---- *)

(** Times, the level that a held note sinks to in thousandths it loses, and how
    much shorter hold and decay get from key to key. *)
Record shape := {
  delay : Z;
  attack : Z;
  hold : Z;
  decay : Z;
  loses : Z;
  release : Z;
  hold_by_key : Z;
  decay_by_key : Z
}.

(** In blocks. [falls] is how long the sound would sink from full to nothing, and
    [sinks] how long it does, until it has lost [lost] thousandths. *)
Record lengths := {
  waits : N;
  rises : N;
  holds : N;
  falls : N;
  lost : N;
  sinks : N;
  fades : N
}.

Definition thousand : N := 1000.

(** The key from which hold and decay are counted. *)
Definition middle : Z := 60%Z.

(** A rise and a fade take one block more than fit, a hold and a decay the
    nearest number: so FluidSynth sounds. *)
Definition fade (rate : N) (time : Z) : N := whole rate time + 1.

Definition lengths_of (rate key : N) (s : shape) : lengths :=
  let below := (middle - Z.of_N key)%Z in
  let falls := N.max 1 (nearest rate (decay s + decay_by_key s * below)) in
  let lost := N.min thousand (Z.to_N (loses s)) in
  {| waits := whole rate (delay s);
     rises := whole rate (attack s) + 1;
     holds := nearest rate (hold s + hold_by_key s * below);
     falls := falls;
     lost := lost;
     sinks := (falls * lost + (thousand - 1)) / thousand;
     fades := fade rate (release s) |}.

(** Without 16 ms at the end the volume would click. *)
Definition shortest_fade : Z := (-7200)%Z.

Definition volume_lengths (rate key : N) (s : shape) : lengths :=
  lengths_of rate key
    {| delay := delay s; attack := attack s; hold := hold s; decay := decay s;
       loses := loses s; release := Z.max (release s) shortest_fade;
       hold_by_key := hold_by_key s; decay_by_key := decay_by_key s |}.

(** A note that another of its class cuts fades in 0.3 s. *)
Definition cut_time : Z := (-2000)%Z.
Definition cut_blocks (rate : N) : N := fade rate cut_time.

(** ---- What the lengths mean ---- *)

Inductive stage := Waits | Rises | Holds | Sinks | Stays | Fades | Over.

Definition held_stage (l : lengths) (t : N) : stage :=
  if t <? waits l then Waits
  else if t <? waits l + rises l then Rises
  else if t <? waits l + rises l + holds l then Holds
  else if t <? waits l + rises l + holds l + sinks l then Sinks
  else Stays.

(** The stage in block [t], if the key was let go of at block [at_]. *)
Definition stage_at (l : lengths) (let_go : option N) (t : N) : stage :=
  match let_go with
  | None => held_stage l t
  | Some at_ =>
      if t <? at_ then held_stage l t
      else if t <? at_ + fades l then Fades
      else Over
  end.

Definition order (s : stage) : N :=
  match s with
  | Waits => 0 | Rises => 1 | Holds => 2 | Sinks => 3 | Stays => 4 | Fades => 5
  | Over => 6
  end.

(** ---- The tables ---- *)

Definition upto (n : N) : list N := map N.of_nat (seq 0 (N.to_nat n)).

Lemma for_all_below : forall (f : N -> bool) n,
  forallb f (upto n) = true -> forall i, i < n -> f i = true.
Proof.
  intros f n H i Hi. rewrite forallb_forall in H. apply H. unfold upto.
  apply in_map_iff. exists (N.to_nat i). split; [apply N2Nat.id |].
  apply in_seq. lia.
Qed.

(** [x] parts of 2^[scale] are 2^([i] / [k]), rounded down. *)
Definition is_root (k i scale x : N) : Prop :=
  x ^ k <= 2 ^ (scale * k + i) < (x + 1) ^ k.

(** A 1200th power has 17,000 binary digits, too many to look at a hundred of them. So
    powers are bounded from above and from below, in parts of 2^48. *)
Definition one : N := 2 ^ 48.

Definition times_up (a b : N) : N := (a * b + (one - 1)) / one.
Definition times_down (a b : N) : N := a * b / one.

Fixpoint raise (times : N -> N -> N) (a : N) (k : positive) : N :=
  match k with
  | xH => a
  | xO k => let half := raise times a k in times half half
  | xI k => let half := raise times a k in times a (times half half)
  end.

(** [a] parts of [one] are no less, or no more, than [x] parts of [d]. *)
Definition above (a x d : N) : Prop := x * one <= a * d.
Definition below (a x d : N) : Prop := a * d <= x * one.

Lemma one_is : one <> 0.
Proof. discriminate. Qed.

Lemma times_above : forall a b x y d e,
  above a x d -> above b y e -> above (times_up a b) (x * y) (d * e).
Proof.
  intros a b x y d e Ha Hb. unfold above in *.
  assert (H : a * b <= times_up a b * one).
  { unfold times_up. pose proof (N.div_mod (a * b + (one - 1)) one one_is) as E.
    pose proof (N.mod_lt (a * b + (one - 1)) one one_is) as L.
    pose proof one_is. nia. }
  apply (N.mul_le_mono_pos_r _ _ one); [reflexivity |].
  apply N.le_trans with ((a * d) * (b * e)).
  - replace (x * y * one * one) with ((x * one) * (y * one)) by lia.
    apply N.mul_le_mono; assumption.
  - replace (a * d * (b * e)) with (a * b * (d * e)) by lia.
    replace (times_up a b * (d * e) * one) with (times_up a b * one * (d * e)) by lia.
    apply N.mul_le_mono_r. exact H.
Qed.

Lemma times_below : forall a b x y d e,
  below a x d -> below b y e -> below (times_down a b) (x * y) (d * e).
Proof.
  intros a b x y d e Ha Hb. unfold below in *.
  assert (H : times_down a b * one <= a * b).
  { unfold times_down. rewrite N.mul_comm. apply N.Div0.mul_div_le. }
  apply (N.mul_le_mono_pos_r _ _ one); [reflexivity |].
  apply N.le_trans with ((a * d) * (b * e)).
  - replace (a * d * (b * e)) with (a * b * (d * e)) by lia.
    replace (times_down a b * (d * e) * one)
      with (times_down a b * one * (d * e)) by lia.
    apply N.mul_le_mono_r. exact H.
  - replace (x * y * one * one) with ((x * one) * (y * one)) by lia.
    apply N.mul_le_mono; assumption.
Qed.

Lemma raised : forall times (rel : N -> N -> N -> Prop),
  (forall a b x y d e, rel a x d -> rel b y e -> rel (times a b) (x * y) (d * e)) ->
  forall a x d k, rel a x d -> rel (raise times a k) (x ^ Npos k) (d ^ Npos k).
Proof.
  intros times rel Htimes a x d k H. induction k as [k IH | k IH |]; cbn [raise].
  - replace (Npos k~1) with (1 + (Npos k + Npos k)) by lia.
    rewrite !N.pow_add_r, !N.pow_1_r. apply Htimes; [exact H |].
    apply Htimes; exact IH.
  - replace (Npos k~0) with (Npos k + Npos k) by lia.
    rewrite !N.pow_add_r. apply Htimes; exact IH.
  - rewrite !N.pow_1_r. exact H.
Qed.

(** [i] is the entry, [k] the root and 2^[scale] the unit of the table. *)
Definition looks_like_a_root (k : positive) (i scale x : N) : bool :=
  let unit := one / 2 ^ scale in
  (raise times_up (x * unit) k <=? one * 2 ^ i)
  && (one * 2 ^ i <? raise times_down ((x + 1) * unit) k).

Lemma a_root_that_looks_like_one : forall k i scale x,
  scale <= 48 -> looks_like_a_root k i scale x = true ->
  is_root (Npos k) i scale x.
Proof.
  intros k i scale x Hs H. unfold looks_like_a_root in H. cbv zeta in H.
  apply andb_prop in H as [H1 H2]. apply N.leb_le in H1. apply N.ltb_lt in H2.
  assert (Hunit : one / 2 ^ scale * 2 ^ scale = one).
  { unfold one. replace (2 ^ 48) with (2 ^ (48 - scale) * 2 ^ scale)
      by (rewrite <- N.pow_add_r; f_equal; lia).
    rewrite N.div_mul by (apply N.pow_nonzero; discriminate). reflexivity. }
  set (unit := one / 2 ^ scale) in *.
  assert (Hd : (2 ^ scale) ^ Npos k = 2 ^ (scale * Npos k))
    by (symmetry; apply N.pow_mul_r).
  assert (Hpos : 0 < 2 ^ (scale * Npos k))
    by (apply N.neq_0_lt_0, N.pow_nonzero; discriminate).
  assert (Hone : 0 < one) by reflexivity.
  unfold is_root. rewrite N.pow_add_r. split.
  - assert (A : above (raise times_up (x * unit) k) (x ^ Npos k)
                  ((2 ^ scale) ^ Npos k)).
    { apply (raised times_up above times_above). unfold above.
      rewrite <- N.mul_assoc, Hunit. apply N.le_refl. }
    unfold above in A. rewrite Hd in A.
    apply (N.mul_le_mono_pos_r _ _ one Hone).
    apply N.le_trans with (1 := A).
    replace (2 ^ (scale * Npos k) * 2 ^ i * one)
      with (one * 2 ^ i * 2 ^ (scale * Npos k)) by lia.
    apply N.mul_le_mono_r. exact H1.
  - assert (B : below (raise times_down ((x + 1) * unit) k) ((x + 1) ^ Npos k)
                  ((2 ^ scale) ^ Npos k)).
    { apply (raised times_down below times_below). unfold below.
      rewrite <- N.mul_assoc, Hunit. apply N.le_refl. }
    unfold below in B. rewrite Hd in B.
    apply (N.mul_lt_mono_pos_r one _ _ Hone).
    apply N.lt_le_trans with (2 := B).
    replace (2 ^ (scale * Npos k) * 2 ^ i * one)
      with (one * 2 ^ i * 2 ^ (scale * Npos k)) by lia.
    apply N.mul_lt_mono_pos_r; [exact Hpos | exact H2].
Qed.

(** The tables hold what they say: roots of two, rounded down. *)
Theorem the_tables_are_roots_of_two :
  (forall i, i < 12 -> is_root 12 i 15 (entry semitones i)) /\
  (forall i, i < 100 -> is_root 1200 i 14 (entry hundredths i)).
Proof.
  split; intros i Hi; apply a_root_that_looks_like_one; try discriminate.
  - apply (for_all_below (fun i => looks_like_a_root 12 i 15 (entry semitones i)) 12);
      [vm_compute; reflexivity | exact Hi].
  - apply (for_all_below (fun i => looks_like_a_root 1200 i 14 (entry hundredths i))
             100); [vm_compute; reflexivity | exact Hi].
Qed.

(** 2^(t/1200) for any number of steps, in parts of 2^19. *)
Definition power (t : N) : N := inside (t mod octave) * 2 ^ (t / octave).

Definition most_steps : N := 20000.

Lemma steps_small : forall time, steps time <= most_steps.
Proof. intros time. unfold steps, most_steps, longest, shortest. lia. Qed.

Lemma steps_grow : forall a b, (a <= b)%Z -> steps a <= steps b.
Proof. intros a b H. unfold steps, longest, shortest. lia. Qed.

Lemma power_grows_by_one : forall t, t < most_steps -> power t <= power (t + 1).
Proof.
  intros t H. apply N.leb_le.
  apply (for_all_below (fun t => power t <=? power (t + 1)) most_steps); [| exact H].
  vm_compute. reflexivity.
Qed.

Lemma power_grows : forall a b, a <= b -> b <= most_steps -> power a <= power b.
Proof.
  intros a b Hab. replace b with (a + (b - a)) by lia.
  generalize (b - a) as d. clear Hab b. intros d.
  induction d as [| d IH] using N.peano_ind; intros H.
  - rewrite N.add_0_r. apply N.le_refl.
  - apply N.le_trans with (power (a + d)); [apply IH; lia |].
    replace (a + N.succ d) with (a + d + 1) by lia.
    apply power_grows_by_one. lia.
Qed.

Lemma inside_small : forall i, i < octave -> 2 ^ 19 <= inside i < 2 ^ 20.
Proof.
  intros i H.
  assert (E : ((2 ^ 19 <=? inside i) && (inside i <? 2 ^ 20)) = true).
  { apply (for_all_below
             (fun i => (2 ^ 19 <=? inside i) && (inside i <? 2 ^ 20)) octave);
      [vm_compute; reflexivity | exact H]. }
  apply andb_prop in E as [E1 E2]. split; [apply N.leb_le | apply N.ltb_lt]; assumption.
Qed.

(** ---- A time in blocks ---- *)

Lemma rate_in_halves : forall part rate,
  part * (rate / 256) + part * (rate mod 256) / 256 = part * rate / 256.
Proof.
  intros part rate.
  rewrite <- (N.div_add_l (part * (rate / 256)) 256) by discriminate.
  f_equal. pose proof (N.div_mod rate 256 ltac:(discriminate)) as E.
  rewrite E at 3. lia.
Qed.

(** Twice the blocks of a time are rate / 64 * 2 of its seconds, rounded down
    once. *)
Theorem half_blocks_is : forall rate time,
  half_blocks rate time = power (steps time) * rate / 2 ^ 34.
Proof.
  intros rate time. unfold half_blocks. cbv zeta. rewrite rate_in_halves.
  set (t := steps time). unfold power.
  assert (Ho : t / octave <= 16).
  { pose proof (steps_small time) as H. fold t in H.
    change 16 with (most_steps / octave). apply N.Div0.div_le_mono. exact H. }
  set (o := t / octave) in *. set (part := inside (t mod octave)).
  rewrite N.Div0.div_div.
  replace (256 * 2 ^ (26 - o)) with (2 ^ (34 - o))
    by (change 256 with (2 ^ 8); rewrite <- N.pow_add_r; f_equal; lia).
  replace (part * 2 ^ o * rate) with (part * rate * 2 ^ o) by lia.
  replace (2 ^ 34) with (2 ^ (34 - o) * 2 ^ o)
    by (rewrite <- N.pow_add_r; f_equal; lia).
  rewrite N.Div0.div_mul_cancel_r by (apply N.pow_nonzero; discriminate). reflexivity.
Qed.

(** A longer time never takes fewer blocks. *)
Theorem a_longer_time_takes_longer : forall rate a b,
  (a <= b)%Z ->
  whole rate a <= whole rate b /\ nearest rate a <= nearest rate b.
Proof.
  intros rate a b H.
  assert (G : half_blocks rate a <= half_blocks rate b).
  { rewrite !half_blocks_is. apply N.Div0.div_le_mono. apply N.mul_le_mono_r.
    apply power_grows; [apply steps_grow; exact H | apply steps_small]. }
  unfold whole, nearest. split; apply N.Div0.div_le_mono; lia.
Qed.

Lemma half_blocks_small : forall rate time,
  rate < most_rate -> half_blocks rate time < 2 ^ 20.
Proof.
  intros rate time H. rewrite half_blocks_is.
  apply N.Div0.div_lt_upper_bound.
  assert (Hp : power (steps time) <= power most_steps)
    by (apply power_grows; [apply steps_small | apply N.le_refl]).
  assert (E : power most_steps < 2 ^ 36) by (vm_compute; reflexivity).
  apply N.lt_le_trans with (2 ^ 36 * 2 ^ 18); [| vm_compute; discriminate].
  apply N.mul_lt_mono; [lia | exact H].
Qed.

Lemma whole_small : forall rate time, rate < most_rate -> whole rate time < 2 ^ 19.
Proof.
  intros rate time H. apply (half_blocks_small rate time) in H. unfold whole.
  apply N.Div0.div_lt_upper_bound. exact H.
Qed.

Lemma nearest_small : forall rate time,
  rate < most_rate -> nearest rate time <= 2 ^ 19.
Proof.
  intros rate time H. apply (half_blocks_small rate time) in H. unfold nearest.
  apply N.lt_succ_r. apply N.Div0.div_lt_upper_bound.
  change (2 * N.succ (2 ^ 19)) with (2 ^ 20 + 2). lia.
Qed.

(** ---- What is promised ---- *)

(** Whatever the font says, a rise and a fall take a block at least, and a note
    whose key was let go of is over after [fades]. *)
Theorem no_rise_or_fall_is_instant : forall rate key s,
  let l := lengths_of rate key s in
  1 <= rises l /\ 1 <= falls l /\ 1 <= fades l /\ lost l <= thousand /\
  sinks l <= falls l.
Proof.
  intros rate key s. cbv zeta. unfold lengths_of, fade. cbv zeta.
  cbn [rises falls fades lost sinks].
  set (f := N.max 1 _). set (k := N.min thousand _).
  assert (Hf : 1 <= f) by apply N.le_max_l.
  assert (Hk : k <= thousand) by apply N.le_min_l.
  repeat split; try lia; try exact Hf; try exact Hk.
  apply N.lt_succ_r. apply N.Div0.div_lt_upper_bound. unfold thousand in *. nia.
Qed.

Lemma held_goes_forward : forall l t u,
  t <= u -> order (held_stage l t) <= order (held_stage l u).
Proof.
  intros l t u H. unfold held_stage.
  repeat match goal with
         | |- context [?a <? ?b] => destruct (N.ltb_spec a b)
         end; cbn [order]; lia.
Qed.

Lemma held_is_early : forall l t, order (held_stage l t) <= 4.
Proof.
  intros l t. unfold held_stage.
  repeat match goal with
         | |- context [?a <? ?b] => destruct (N.ltb_spec a b)
         end; cbn [order]; lia.
Qed.

(** The stages only go forward, whenever the key is let go of. *)
Theorem stages_go_forward : forall l let_go t u,
  t <= u -> order (stage_at l let_go t) <= order (stage_at l let_go u).
Proof.
  intros l [at_ |] t u H; [| apply held_goes_forward; exact H].
  unfold stage_at. pose proof (held_is_early l t) as He.
  destruct (N.ltb_spec t at_), (N.ltb_spec u at_).
  - apply held_goes_forward. exact H.
  - destruct (u <? at_ + fades l); cbn [order]; lia.
  - lia.
  - destruct (N.ltb_spec t (at_ + fades l)), (N.ltb_spec u (at_ + fades l));
      cbn [order]; lia.
Qed.

(** From whichever stage the key is let go of, the note is over [fades] later, and
    not before. While it is held it is never over. *)
Theorem a_note_is_over_when_it_has_faded : forall l at_ t,
  (stage_at l (Some at_) t = Over <-> at_ + fades l <= t) /\
  stage_at l None t <> Over.
Proof.
  intros l at_ t.
  assert (Hheld : held_stage l t <> Over).
  { intros E. pose proof (held_is_early l t) as H. rewrite E in H.
    cbn [order] in H. lia. }
  split; [| exact Hheld]. unfold stage_at.
  destruct (N.ltb_spec t at_).
  - split; [intros E; contradiction (Hheld E) | lia].
  - destruct (N.ltb_spec t (at_ + fades l)); split; intros E;
      try discriminate; try reflexivity; lia.
Qed.

(** Every stage has its own length: a stage begins where the one before ends. *)
Theorem each_stage_has_its_length : forall l t,
  held_stage l t =
    if t <? waits l then Waits
    else if t - waits l <? rises l then Rises
    else if t - waits l - rises l <? holds l then Holds
    else if t - waits l - rises l - holds l <? sinks l then Sinks
    else Stays.
Proof.
  intros l t. unfold held_stage.
  repeat match goal with
         | |- context [?a <? ?b] => destruct (N.ltb_spec a b)
         end; try reflexivity; lia.
Qed.

(** Every number on the way fits into the 31 bits of a browser, and so do the
    frames of a fade. *)
Theorem the_numbers_fit : forall rate key time s,
  rate < most_rate ->
  let part := inside (steps time mod octave) in
  let l := lengths_of rate key s in
  part * (rate / 256) + part * (rate mod 256) / 256 < 2 ^ 30 /\
  part * (rate mod 256) < 2 ^ 30 /\
  whole rate time < 2 ^ 19 /\ nearest rate time <= 2 ^ 19 /\
  waits l + rises l + holds l + sinks l < 2 ^ 22 /\
  falls l * lost l + (thousand - 1) < 2 ^ 30 /\
  fades l * block < 2 ^ 26.
Proof.
  intros rate key time s H. cbv zeta.
  assert (Hin : steps time mod octave < octave) by (apply N.mod_lt; discriminate).
  apply inside_small in Hin. destruct Hin as [_ Hin].
  set (part := inside _) in *.
  assert (Hm : rate mod 256 < 256) by (apply N.mod_lt; discriminate).
  split; [| split; [| split; [| split; [| split; [| split]]]]].
  - rewrite rate_in_halves. apply N.Div0.div_lt_upper_bound.
    apply N.lt_le_trans with (2 ^ 20 * 2 ^ 18); [| vm_compute; discriminate].
    apply N.mul_lt_mono; assumption.
  - apply N.lt_le_trans with (2 ^ 20 * 256); [| vm_compute; discriminate].
    apply N.mul_lt_mono; assumption.
  - apply whole_small. exact H.
  - apply nearest_small. exact H.
  - destruct (no_rise_or_fall_is_instant rate key s) as (_ & _ & _ & _ & Hs).
    unfold lengths_of in *. cbv zeta in *.
    cbn [waits rises holds falls sinks lost] in *.
    pose proof (whole_small rate (delay s) H).
    pose proof (whole_small rate (attack s) H).
    pose proof (nearest_small rate
                  (hold s + hold_by_key s * (middle - Z.of_N key)) H).
    pose proof (nearest_small rate
                  (decay s + decay_by_key s * (middle - Z.of_N key)) H).
    change (2 ^ 19) with 524288 in *. change (2 ^ 22) with 4194304. lia.
  - destruct (no_rise_or_fall_is_instant rate key s) as (_ & _ & _ & Hl & _).
    assert (Hf : falls (lengths_of rate key s) <= 2 ^ 19).
    { unfold lengths_of. cbv zeta. cbn [falls]. apply N.max_lub;
        [vm_compute; discriminate | apply nearest_small; exact H]. }
    apply N.le_lt_trans with (2 ^ 19 * thousand + (thousand - 1));
      [| vm_compute; reflexivity].
    apply N.add_le_mono_r. apply N.mul_le_mono; assumption.
  - unfold lengths_of, fade. cbv zeta. cbn [fades].
    pose proof (whole_small rate (release s) H). unfold block.
    change (2 ^ 19) with 524288 in *. change (2 ^ 26) with 67108864. lia.
Qed.
