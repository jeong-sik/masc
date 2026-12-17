(** The same image comparison drives writer recovery and memory health.
    An unrelated image may leave an independent journal intact, but its
    fact count must never be used as the journal's closing stock. *)
From Stdlib Require Import Bool Arith Lia.
From MascMemoryBalance Require MemoryBalanceLaws.
From MascWriterRecovery Require WriterRecoveryLaws.
Module H := MemoryBalanceLaws.Hour.
Module R := WriterRecoveryLaws.

Section Comparison.
Context {D : Type} (same : D -> D -> bool)
  (equal : forall a b, same a b = true <-> a = b).

Definition observation basis (named observed : R.image D) :=
  match R.recover same basis named observed with
  | R.Reuse => H.Exact
  | R.Replay => H.Preceding
  | R.Conflict => H.Different (fst observed)
  | R.Invalid_revision => H.Invalid
  end.

Theorem anchored_iff opening basis named observed :
  H.choose opening (fst named) (observation basis named observed) = H.Snapshot <->
  named = observed.
Proof.
  rewrite H.snapshot_iff, <- (R.current_iff same equal basis).
  unfold observation. destruct (R.recover _ _ _ _); intuition discriminate.
Qed.

Theorem append_iff opening basis n after p before :
  H.choose opening n (observation basis (n, after) (p, before)) = H.Apply_tail <->
  after <> before /\ basis = Some before /\ n = S p.
Proof.
  rewrite H.apply_iff, <- (R.replay_iff same equal basis n after p before).
  unfold observation. destruct (R.recover _ _ _ _); intuition discriminate.
Qed.

Theorem bad_base opening basis n after p before :
  p < n -> basis <> Some before ->
  H.choose opening n (observation basis (n, after) (p, before)) = H.Uncertain.
Proof.
  intros older other. unfold observation.
  destruct (R.recover _ _ _ _) eqn:C.
  - apply (R.current_iff same equal) in C. inversion C. lia.
  - apply (R.replay_iff same equal) in C. tauto.
  - now apply H.earlier_conflict.
  - reflexivity.
Qed.
End Comparison.

Theorem revision_only_mutant :
  let unrelated := observation Nat.eqb (Some 10) (4, 11) (4, 9) in
  H.choose false 4 unrelated = H.Uncertain /\
  H.choose true 4 unrelated = H.From_zero.
Proof. split; reflexivity. Qed.

Section Publication.
Context {D : Type} (same : D -> D -> bool)
  (equal : forall a b, same a b = true <-> a = b).

Definition checked_count (named : R.image D) (made : option (R.image D)) (count : nat) :=
  match made with
  | Some next => if R.matches same named next then Some count else None
  | None => None
  end.

Theorem checked_iff named made count n :
  checked_count named made count = Some n <-> made = Some named /\ count = n.
Proof.
  unfold checked_count. destruct made as [next|]; [|intuition discriminate].
  destruct (R.matches _ _ _) eqn:E.
  - apply (R.matches_iff same equal) in E. intuition congruence.
  - split; [discriminate|]. intros [A _]. injection A as A. subst.
    rewrite (proj2 (R.matches_iff same equal _ _) eq_refl) in E. discriminate.
Qed.

(** If publication succeeded, writer recovery would open this very
    image. Observation never performs or promises that publication. *)
Theorem replay_consistent cap before row basis named observed made count n :
  R.recover same basis named observed = R.Replay ->
  (MemoryBalanceLaws.Pending.confirm cap before row (checked_count named made count) = Some n <->
   R.open_image same basis named observed made true = Some named /\
   count = n /\ MemoryBalanceLaws.transition cap before row n).
Proof.
  intros C. rewrite MemoryBalanceLaws.Pending.confirmed_iff, checked_iff.
  rewrite (R.publication_required same equal basis named observed made true C). tauto.
Qed.
End Publication.
