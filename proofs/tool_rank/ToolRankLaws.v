(** Nearest ranks on a measured population. The adapter supplies a nonnegative
    machine count. The proofs below bound intermediate arithmetic and direct
    both selected positions through a nonempty, ordered partition. *)

From Stdlib Require Import List PeanoNat Lia.
Import ListNotations.

Inductive percentile := P50 | P95 | P99.
Definition ten := 10.
Definition scale := ten * ten.
Definition half := 5 * ten.
Definition percent (p : percentile) : nat :=
  match p with
  | P50 => half
  | P95 => Init.Nat.sub scale 5
  | P99 => Init.Nat.sub scale 1
  end.

Theorem percent_values :
  percent P50 = 50 /\ percent P95 = 95 /\ percent P99 = 99.
Proof. repeat split. Qed.

Definition rounded (p : percentile) (last : nat) : nat :=
  Init.Nat.div last scale * percent p +
  Init.Nat.div (Init.Nat.modulo last scale * percent p + half) scale.

Definition rank (p : percentile) (population : nat) : option nat :=
  match population with
  | O => None
  | S last => Some (rounded p last)
  end.

Lemma hundred_division n :
  n = 100 * (n / 100) + n mod 100 /\ n mod 100 < 100.
Proof.
  split.
  - apply Nat.div_mod. discriminate.
  - apply Nat.mod_upper_bound. discriminate.
Qed.

Theorem nearest p last :
  100 * rounded p last <= last * percent p + 50 <
  100 * rounded p last + 100.
Proof.
  pose proof (hundred_division last).
  pose proof (hundred_division (last mod 100 * percent p + 50)).
  unfold rounded. fold PeanoNat.Nat.div PeanoNat.Nat.modulo. change scale with 100. change half with 50.
  destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

Theorem ties_up p last k :
  last * percent p = 100 * k + 50 -> rounded p last = S k.
Proof. pose proof (nearest p last). lia. Qed.

Theorem rounded_in_range p last : rounded p last <= last.
Proof.
  pose proof (nearest p last). destruct p; unfold percent, scale, half, ten in *; lia.
Qed.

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

(** Only the remainder is multiplied before division. This establishes
    the machine precondition even at the largest representable population. *)
Theorem fits_machine p last bound :
  100 * 100 <= bound -> S last <= bound ->
  last / 100 * percent p <= bound /\
  last mod 100 * percent p + 50 <= bound /\
  rounded p last <= bound.
Proof.
  pose proof (hundred_division last).
  pose proof (rounded_in_range p last).
  destruct p; unfold percent, scale, half, ten in *; lia.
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
