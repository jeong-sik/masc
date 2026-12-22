(** Nearest ranks on a measured population. The adapter supplies a nonnegative
    machine count. The proofs below bound intermediate arithmetic and direct
    both selected positions through a nonempty, ordered partition. *)

From Stdlib Require Import List PeanoNat Lia.
Import ListNotations.

Inductive percentile := P50 | P90 | P95 | P99.
Definition ten := 10.
Definition scale := ten * ten.
Definition half := 5 * ten.
Definition percent (p : percentile) : nat :=
  match p with
  | P50 => half
  | P90 => Init.Nat.sub scale ten
  | P95 => Init.Nat.sub scale 5
  | P99 => Init.Nat.sub scale 1
  end.

Theorem percent_values :
  percent P50 = 50 /\ percent P90 = 90 /\ percent P95 = 95 /\ percent P99 = 99.
Proof. repeat split. Qed.

(** Every public rule supplies its own bounded offset. The extracted
    function cannot receive an arbitrary integer as a rounding bias. *)
Inductive rule := Rounded | Nearest_rank | Linear | Strict_coverage.
Definition bias p method :=
  match method with
  | Rounded => half
  | Nearest_rank => Init.Nat.sub (percent p) 1
  | Linear => 0
  | Strict_coverage => percent p
  end.

Lemma bias_bound p method : bias p method < 100.
Proof. destruct method, p; compute; lia. Qed.

Definition position (p : percentile) (last : nat) (method : rule) : nat :=
  Init.Nat.div last scale * percent p +
  Init.Nat.div (Init.Nat.modulo last scale * percent p + bias p method) scale.

(** Nearest position on the closed interval of sample indices, ties up. *)
Definition rounded p last := position p last Rounded.
Definition rank (p : percentile) (population : nat) : option nat :=
  match population with
  | O => None
  | S last => Some (rounded p last)
  end.

(** The empirical CDF uses the first sample covering p percent of the
    population. Its zero-based index is floor((p * n - 1) / 100). *)
Definition coverage p last := position p last Nearest_rank.
Definition nearest_rank (p : percentile) (population : nat) : option nat :=
  match population with
  | O => None
  | S last => Some (coverage p last)
  end.

(** Streaming chooses the first observation whose cumulative fraction
    strictly exceeds the requested percentile. At a boundary this chooses
    the next observation, for example the upper middle of an even sample. *)
Definition strict_coverage p last := position p last Strict_coverage.

(** Linear interpolation uses the adjacent samples bracketing the exact
    position on [0, n-1]. The weight of the upper sample is in hundredths. *)
Definition fraction p last :=
  Init.Nat.modulo (Init.Nat.modulo last scale * percent p) scale.
Definition linear_lower p last := position p last Linear.
Definition linear_rank (p : percentile) (population : nat) : option (nat * nat) :=
  match population with
  | O => None
  | S last => Some (linear_lower p last, fraction p last)
  end.

Lemma hundred_division n :
  n = 100 * (n / 100) + n mod 100 /\ n mod 100 < 100.
Proof.
  split.
  - apply Nat.div_mod. discriminate.
  - apply Nat.mod_upper_bound. discriminate.
Qed.

Theorem position_spec p last method :
  100 * position p last method <= last * percent p + bias p method <
  100 * position p last method + 100.
Proof.
  pose proof (hundred_division last).
  pose proof (hundred_division (last mod 100 * percent p + bias p method)).
  unfold position. fold PeanoNat.Nat.div PeanoNat.Nat.modulo. change scale with 100.
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

Theorem position_bound p last method :
  position p last method <= last.
Proof.
  pose proof (position_spec p last method). pose proof (bias_bound p method).
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

Theorem position_fits_machine p last method bound :
  100 * 100 <= bound -> S last <= bound ->
  last / 100 * percent p <= bound /\
  last mod 100 * percent p + bias p method <= bound /\
  position p last method <= bound.
Proof.
  pose proof (position_bound p last method). pose proof (bias_bound p method).
  pose proof (hundred_division last).
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

Theorem coverage_bracket p last :
  100 * coverage p last < S last * percent p <= 100 * S (coverage p last).
Proof.
  unfold coverage. pose proof (position_spec p last Nearest_rank). cbn [bias] in *.
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

Theorem coverage_in_range p last : coverage p last <= last.
Proof.
  apply position_bound.
Qed.

Theorem nearest_rank_spec p n r :
  nearest_rank p n = Some r <->
    r < n /\ 100 * r < n * percent p <= 100 * S r.
Proof.
  destruct n as [|last].
  - cbn [nearest_rank]. split. discriminate. lia.
  - cbn [nearest_rank]. pose proof (coverage_bracket p last).
    pose proof (coverage_in_range p last).
    split.
    + intro Hpos. injection Hpos. lia.
    + intros. f_equal. lia.
Qed.

Theorem nearest_rank_empty p n : nearest_rank p n = None <-> n = 0.
Proof. destruct n; cbn [nearest_rank]; split; congruence. Qed.

Theorem coverage_ordered last :
  coverage P50 last <= coverage P90 last /\
  coverage P90 last <= coverage P95 last /\
  coverage P95 last <= coverage P99 last.
Proof.
  pose proof (coverage_bracket P50 last). pose proof (coverage_bracket P90 last).
  pose proof (coverage_bracket P95 last). pose proof (coverage_bracket P99 last).
  unfold percent, scale, half, ten in *. lia.
Qed.

Theorem strict_coverage_spec p last :
  strict_coverage p last <= last /\
  100 * strict_coverage p last <= S last * percent p < 100 * S (strict_coverage p last).
Proof.
  unfold strict_coverage. split. apply position_bound.
  pose proof (position_spec p last Strict_coverage). cbn [bias] in *.
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

Theorem strict_median_before_tail p last :
  strict_coverage P50 last <= strict_coverage p last.
Proof.
  pose proof (strict_coverage_spec P50 last).
  pose proof (strict_coverage_spec p last).
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

Theorem linear_position p last :
  last * percent p = 100 * position p last Linear + fraction p last /\
  fraction p last < 100.
Proof.
  pose proof (hundred_division last).
  pose proof (hundred_division (last mod 100 * percent p)).
  unfold position, fraction. cbn [bias]. fold PeanoNat.Nat.div PeanoNat.Nat.modulo.
  change scale with 100. rewrite Nat.add_0_r.
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

Theorem linear_rank_spec p n r w :
  linear_rank p n = Some (r, w) <->
    r < n /\ w < 100 /\ (n - 1) * percent p = 100 * r + w.
Proof.
  destruct n as [|last].
  - cbn [linear_rank]. split. discriminate. lia.
  - cbn [linear_rank]. unfold linear_lower. rewrite Nat.sub_1_r. cbn [Nat.pred].
    pose proof (position_bound p last Linear).
    pose proof (linear_position p last).
    split.
    + intro Hpos. injection Hpos. lia.
    + intros. f_equal. f_equal; lia.
Qed.

Theorem linear_upper_in_range p n r w :
  linear_rank p n = Some (r, w) -> 0 < w -> S r < n.
Proof.
  rewrite linear_rank_spec. destruct p; unfold percent, scale, half, ten; lia.
Qed.

Theorem nearest p last :
  100 * rounded p last <= last * percent p + 50 <
  100 * rounded p last + 100.
Proof. exact (position_spec p last Rounded). Qed.

Theorem ties_up p last k :
  last * percent p = 100 * k + 50 -> rounded p last = S k.
Proof. pose proof (nearest p last). lia. Qed.

Theorem rounded_in_range p last : rounded p last <= last.
Proof. apply position_bound. Qed.

Theorem rank_none p n : rank p n = None <-> n = 0.
Proof. destruct n; cbn [rank]; split; congruence. Qed.

Theorem rank_spec p n r :
  rank p n = Some r <->
    r < n /\ 100 * r <= (n - 1) * percent p + 50 < 100 * r + 100.
Proof.
  destruct n as [|last].
  - cbn [rank]. split. discriminate. lia.
  - cbn [rank]. rewrite Nat.sub_1_r. cbn [Nat.pred].
    pose proof (rounded_in_range p last).
    pose proof (nearest p last).
    split.
    + intro Hrank. injection Hrank. lia.
    + intros. f_equal. lia.
Qed.

Theorem ordered_ranks last :
  rounded P50 last <= rounded P95 last /\ rounded P95 last <= rounded P99 last.
Proof.
  pose proof (nearest P50 last).
  pose proof (nearest P95 last).
  pose proof (nearest P99 last).
  unfold percent, scale, half, ten in *. lia.
Qed.

(** Both two-position selectors can take any public percentile as the
    second argument and the median as the first, including equal indices. *)
Theorem median_precedes_tail p last :
  rounded P50 last <= rounded p last /\ coverage P50 last <= coverage p last.
Proof.
  pose proof (nearest P50 last). pose proof (nearest p last).
  pose proof (coverage_bracket P50 last). pose proof (coverage_bracket p last).
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

(** Only the remainder is multiplied before division. This establishes
    the machine precondition even at the largest representable population. *)
Theorem fits_machine p last bound :
  100 * 100 <= bound -> S last <= bound ->
  last / 100 * percent p <= bound /\
  last mod 100 * percent p + 50 <= bound /\
  rounded p last <= bound.
Proof. exact (position_fits_machine p last Rounded bound). Qed.

(** In a common binary unit let the exact numerator of a weighted
    interpolation be [scale*q + r + tail/d]. The float adapter supplies
    whether the discarded fraction is nonzero and whether q is odd.
    No discarded bits are needed for a decision away from the midpoint. *)
Definition round_up (r : nat) (discarded odd : bool) : bool :=
  if Init.Nat.ltb half r then true
  else if Init.Nat.ltb r half then false
  else orb discarded odd.

Theorem nearest_even r d tail q discarded odd :
  r < 100 -> tail < d ->
  (discarded = true <-> 0 < tail) ->
  (odd = true <-> Nat.Odd q) ->
  (round_up r discarded odd = true <->
   100 * d < 2 * (r * d + tail) \/
   (100 * d = 2 * (r * d + tail) /\ Nat.Odd q)).
Proof.
  intros Hr Htail Hsticky Hodd. rewrite <- Hodd.
  unfold round_up. fold PeanoNat.Nat.ltb. change half with 50.
  destruct (50 <? r) eqn:Hgt.
  - apply Nat.ltb_lt in Hgt. split; [left; nia | reflexivity].
  - apply Nat.ltb_ge in Hgt. destruct (r <? 50) eqn:Hlt.
    + apply Nat.ltb_lt in Hlt. split; [discriminate | intros [H | [H _]]; nia].
    + apply Nat.ltb_ge in Hlt. assert (r = 50) by lia. subst r.
      rewrite Bool.orb_true_iff, Hsticky.
      destruct tail as [|tail].
      * replace (2 * (50 * d + 0)) with (100 * d) by lia. intuition lia.
      * split; [intros; left; lia | intros; left; lia].
Qed.

(** Comparing a scaled numerator to a boundary divisible by the scaling
    factor is exact even if its fractional part is omitted. *)
Theorem scaled_boundary n d tail factor cutoff :
  0 < factor -> tail < d ->
  (cutoff <= n <-> factor * cutoff * d <= factor * (n * d + tail)).
Proof.
  intros Hfactor Htail.
  replace (factor * cutoff * d) with (factor * (cutoff * d)) by nia.
  split.
  - intros. apply Nat.mul_le_mono_l. nia.
  - intro H. destruct (Nat.le_gt_cases cutoff n) as [Hle | Hgt]; [exact Hle |].
    assert (n*d + tail < cutoff*d) by nia.
    nia.
Qed.

Inductive targets := Lower | Upper | Split.
Definition route (first second cut : nat) : targets :=
  if Init.Nat.ltb second cut then Lower
  else if Init.Nat.ltb first cut then Split
  else Upper.

Theorem route_bounds start first second cut stop :
  start <= first -> first <= second -> second < stop ->
  start < cut -> cut < stop ->
  match route first second cut with
  | Lower => start <= first /\ second < cut
  | Upper => cut <= first /\ second < stop
  | Split => start <= first < cut /\ cut <= second < stop
  end.
Proof.
  unfold route; fold PeanoNat.Nat.ltb. destruct (second <? cut) eqn:S.
  - apply Nat.ltb_lt in S. lia.
  - apply Nat.ltb_ge in S. destruct (first <? cut) eqn:F.
    + apply Nat.ltb_lt in F. lia.
    + apply Nat.ltb_ge in F. lia.
Qed.

Theorem route_offset first second cut offset :
  route (offset + first) (offset + second) (offset + cut) =
  route first second cut.
Proof.
  assert (forall n, (offset + n <? offset + cut) = (n <? cut)) as E.
  { intro n. destruct (n <? cut) eqn:B.
    - apply Nat.ltb_lt in B. apply Nat.ltb_lt. lia.
    - apply Nat.ltb_ge in B. apply Nat.ltb_ge. lia. }
  unfold route; fold PeanoNat.Nat.ltb. rewrite !E. reflexivity.
Qed.

(** [left] and [right] are the two halves in sorted order. The mutable
    partition and its correspondence to these lists are OCaml obligations. *)
Theorem positions_preserved {A : Type} (left right : list A) first second :
  first <= second ->
  match route first second (length left) with
  | Lower => (nth_error left first, nth_error left second)
  | Upper => (nth_error right (first - length left), nth_error right (second - length left))
  | Split => (nth_error left first, nth_error right (second - length left))
  end =
  (nth_error (left ++ right) first, nth_error (left ++ right) second).
Proof.
  intro ordered. unfold route; fold PeanoNat.Nat.ltb.
  destruct (second <? length left) eqn:S.
  - apply Nat.ltb_lt in S. rewrite !nth_error_app1 by lia. reflexivity.
  - apply Nat.ltb_ge in S. destruct (first <? length left) eqn:F.
    + apply Nat.ltb_lt in F.
      rewrite nth_error_app1 by lia. rewrite nth_error_app2 by lia. reflexivity.
    + apply Nat.ltb_ge in F. rewrite !nth_error_app2 by lia. reflexivity.
Qed.

Theorem subranges_decrease start cut stop :
  start < cut -> cut < stop ->
  cut - start < stop - start /\ stop - cut < stop - start.
Proof. lia. Qed.

(** The three empirical cutoffs stay ordered even when ranks coincide. *)
Theorem observed_cutoffs last :
  coverage P50 last <= coverage P95 last /\
  coverage P95 last <= coverage P99 last /\
  coverage P99 last <= last.
Proof.
  pose proof (coverage_ordered last).
  pose proof (coverage_in_range P99 last).
  lia.
Qed.

Inductive triple_targets := All_lower | All_upper | Pair_lower | Pair_upper.

Definition route_three (i j k cut : nat) : triple_targets :=
  match route i k cut with
  | Lower => All_lower
  | Upper => All_upper
  | Split => if Init.Nat.ltb j cut then Pair_lower else Pair_upper
  end.

Theorem route_three_bounds start i j k cut stop :
  start <= i -> i <= j -> j <= k -> k < stop ->
  start < cut -> cut < stop ->
  match route_three i j k cut with
  | All_lower => start <= i /\ k < cut
  | All_upper => cut <= i /\ k < stop
  | Pair_lower => start <= i /\ j < cut /\ cut <= k < stop
  | Pair_upper => start <= i < cut /\ cut <= j /\ k < stop
  end.
Proof.
  intros Hi Hij Hjk Hk Hstart Hstop.
  pose proof (route_bounds start i k cut stop Hi (Nat.le_trans _ _ _ Hij Hjk)
                Hk Hstart Hstop).
  unfold route_three. destruct (route i k cut); try assumption.
  fold PeanoNat.Nat.ltb. destruct (j <? cut) eqn:J.
  - apply Nat.ltb_lt in J. lia.
  - apply Nat.ltb_ge in J. lia.
Qed.

Theorem three_positions_preserved {A : Type} (left right : list A) i j k :
  i <= j -> j <= k ->
  let cut := length left in
  let lower := nth_error left in
  let upper := fun n => nth_error right (n - cut) in
  let both := nth_error (left ++ right) in
  match route_three i j k cut with
  | All_lower => (lower i, lower j, lower k)
  | All_upper => (upper i, upper j, upper k)
  | Pair_lower => (lower i, lower j, upper k)
  | Pair_upper => (lower i, upper j, upper k)
  end = (both i, both j, both k).
Proof.
  intros Hij Hjk. cbv zeta. unfold route_three, route; fold PeanoNat.Nat.ltb.
  destruct (k <? length left) eqn:K.
  - apply Nat.ltb_lt in K. rewrite !nth_error_app1 by lia. reflexivity.
  - apply Nat.ltb_ge in K. destruct (i <? length left) eqn:I.
    + apply Nat.ltb_lt in I. destruct (j <? length left) eqn:J.
      * apply Nat.ltb_lt in J.
        rewrite !nth_error_app1 by lia. rewrite nth_error_app2 by lia. reflexivity.
      * apply Nat.ltb_ge in J.
        rewrite nth_error_app1 by lia. rewrite !nth_error_app2 by lia. reflexivity.
    + apply Nat.ltb_ge in I. rewrite !nth_error_app2 by lia. reflexivity.
Qed.

(** Algorithm R after the reservoir has filled. For observation [S n], the
    caller draws once from [0,n]. The accepted draw is also the slot to
    replace. The proof counts equiprobable branches. It does not assume
    that every random number generator is uniform. *)
Definition replaces (capacity draw : nat) : bool := Init.Nat.ltb draw capacity.

Theorem replaces_iff capacity draw :
  replaces capacity draw = true <-> draw < capacity.
Proof. apply Nat.ltb_lt. Qed.

Lemma keep_interval (keep : nat -> bool) start count :
  (forall i, start <= i < start + count -> keep i = true) ->
  filter keep (seq start count) = seq start count.
Proof.
  revert start. induction count as [|count IH]; intros start all.
  - reflexivity.
  - cbn [seq filter]. rewrite (all start) by lia. f_equal.
    apply IH. intros. apply all. lia.
Qed.

Theorem replacement_count capacity size :
  capacity <= size ->
  length (filter (replaces capacity) (seq 0 size)) = capacity.
Proof.
  intro fits. induction size as [|size IH].
  - assert (capacity = 0) by lia. subst. reflexivity.
  - destruct (Nat.eq_dec capacity (S size)) as [full|more].
    + subst. rewrite keep_interval. apply length_seq.
      intros. apply replaces_iff. lia.
    + rewrite seq_S, filter_app, length_app. rewrite IH by lia.
      cbn [filter Nat.add]. assert (replaces capacity size = false).
      { apply Nat.ltb_ge. lia. }
      rewrite H. cbn. lia.
Qed.

Definition survives capacity slot draw :=
  negb (andb (replaces capacity draw) (Nat.eqb draw slot)).

Theorem surviving_count capacity slot n :
  slot < capacity -> capacity <= n ->
  length (filter (survives capacity slot) (seq 0 (S n))) = n.
Proof.
  intros in_range full.
  assert (other : forall draw, draw <> slot -> survives capacity slot draw = true).
  { intros draw distinct. unfold survives. apply Nat.eqb_neq in distinct.
    rewrite distinct, Bool.andb_false_r. reflexivity. }
  replace (S n) with (slot + S (n - slot)) by lia.
  rewrite seq_app, filter_app.
  rewrite (keep_interval _ 0 slot) by (intros; apply other; lia).
  cbn [seq filter Nat.add]. unfold survives at 1.
  rewrite (proj2 (replaces_iff capacity slot) in_range), Nat.eqb_refl.
  cbn [andb negb]. rewrite keep_interval by (intros; apply other; lia).
  rewrite length_app, !length_seq. lia.
Qed.

(** If each old observation occurs in [capacity/n] of all histories, its
    chance of surviving one more draw equals the inclusion probability
    for the newcomer. Denominators n and n+1 are cleared here. *)
Theorem equal_inclusion capacity slot n :
  slot < capacity -> capacity <= n ->
  capacity * length (filter (survives capacity slot) (seq 0 (S n))) =
  n * length (filter (replaces capacity) (seq 0 (S n))).
Proof.
  intros. rewrite surviving_count, replacement_count by lia. apply Nat.mul_comm.
Qed.
