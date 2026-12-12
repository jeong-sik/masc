(** Keeper turn log and the Librarian's reader. A point is a unit
    boundary. A later Opened witnesses the head without consuming it.
    That witness is valid until the next Reset. *)
From Coq Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Definition witness := option (bool * nat).
Definition replacement (same_trace : bool) point (opening : witness) through :=
  negb same_trace || (through <? point) ||
  match opening with
  | Some (same,baseline) => negb same || (through <? baseline)
  | None => false
  end.

Definition named_below same_trace point opening through :=
  if replacement same_trace point opening through then 0 else point.

Definition split_at reset start baseline through :=
  if reset : bool then through else Nat.max start (Nat.min baseline through).

Theorem same_history trace point opening n :
  replacement trace point opening n = false <->
  trace = true /\ point <= n /\
  match opening with Some (same,b) => same = true /\ b <= n | None => True end.
Proof.
  unfold replacement. destruct opening as [[same b]|];
    rewrite !orb_false_iff, !negb_false_iff, !Nat.ltb_ge; tauto.
Qed.

Theorem unseen_shrink p b n :
  p <= n < b ->
  replacement true p None n = false /\
  replacement true p (Some (true,b)) n = true /\
  named_below true p (Some (true,b)) n = 0.
Proof.
  intro L. assert (E : replacement true p (Some (true,b)) n = true).
  { rewrite <- not_false_iff_true, same_history. lia. }
  unfold named_below. rewrite E, same_history. intuition lia.
Qed.

Theorem reset_discards_opening same point b n :
  point <= n ->
  named_below true point None n = point /\
  (same = false \/ n < b -> replacement true point (Some (same,b)) n = true).
Proof.
  intro H. split.
  - unfold named_below. rewrite (proj2 (same_history true point None n) (conj eq_refl (conj H I))).
    reflexivity.
  - rewrite <- not_false_iff_true, same_history. intuition (congruence || lia).
Qed.

Theorem protect_new_head t p o n :
  replacement t p o n = true -> named_below t p o n = 0.
Proof. intro E. unfold named_below. now rewrite E. Qed.

Theorem writable_prefix t p o n :
  named_below t p o n <= n.
Proof.
  unfold named_below. destruct (replacement t p o n) eqn:E; [lia|].
  apply same_history in E. lia.
Qed.

Theorem named_stable t p o n :
  replacement t p o n = false ->
  named_below t p o n = p /\ t = true /\ p <= n.
Proof. intro H. unfold named_below. rewrite H. apply same_history in H. tauto. Qed.

Theorem no_second_gap n :
  replacement true 0 None n = false.
Proof. rewrite same_history. auto with arith. Qed.

Theorem split_bounds reset p b n :
  p <= n -> p <= split_at reset p b n <= n.
Proof. intro H. unfold split_at. destruct reset; lia. Qed.

Theorem reset_owns_nothing p b n :
  split_at true p b n = n.
Proof. reflexivity. Qed.

(** Each index of the unit is in exactly one slice. The messages
    closed at admission stop strictly before the baseline. Open messages
    at admission can belong to the admitted turn if the save closes them. *)
Theorem own_exact reset p b n i :
  p <= i < n ->
  (split_at reset p b n <= i <-> reset = false /\ b <= i).
Proof. intro I. unfold split_at. destruct reset; intuition (discriminate || lia). Qed.

Theorem closed_before_excluded reset p b n i :
  i < b -> ~(split_at reset p b n <= i < n).
Proof. intros H. unfold split_at. destruct reset; lia. Qed.

Theorem held_included p b n i :
  p <= b -> b <= i < n -> split_at false p b n <= i.
Proof. unfold split_at. lia. Qed.

Theorem partition_exact reset p b n i :
  p <= n ->
  ((p <= i < n) <-> (p <= i < split_at reset p b n) \/ (split_at reset p b n <= i < n)) /\
  ~ (p <= i < split_at reset p b n /\ split_at reset p b n <= i < n).
Proof. intro H. pose proof (split_bounds reset b H). lia. Qed.

Theorem monotone_no_reset same point b n :
  replacement same point (Some (true,b)) n = false ->
  b <= n /\ point <= split_at false point b n <= n.
Proof. rewrite same_history. unfold split_at. lia. Qed.
