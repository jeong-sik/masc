(** The same image comparison drives writer recovery and memory health.
    An unrelated image may leave an independent journal intact, but its
    fact count must never be used as the journal's closing stock. *)
From Coq Require Import Bool Arith Lia.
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
