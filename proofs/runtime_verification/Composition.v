(** Reordering a lane for failover can move an unmeasured runtime to the
    front. Keep each candidate's own verification evidence with it. These
    results assume the reader resolves each candidate against its own
    current report. Nothing here certifies a skipped or stale probe. *)
From Stdlib Require Import List Sorting.Permutation.
From MascRuntimeStanding Require RuntimeStandingLaws.
From MascRuntimeVerification Require Import RuntimeVerificationLaws.
Module Order := RuntimeStandingLaws.CandidateOrder.
Import ListNotations.

Section Candidates.
Context {A : Type}.
Variable classify : A -> RuntimeStandingLaws.demotion.
Variables response identified called roundtrip : A -> bool.

Definition passed x :=
  agrees (Answered Passed) (response x) (identified x) (called x) (roundtrip x).

Lemma select_commutes (p q : A -> bool) xs :
  filter p (filter q xs) = filter q (filter p xs).
Proof.
  induction xs as [|x xs IH]; [reflexivity|].
  simpl. destruct (p x) eqn:P, (q x) eqn:Q; simpl; rewrite ?P, ?Q, IH; reflexivity.
Qed.

Theorem verified_order xs :
  filter passed (Order.order classify xs) =
  Order.order classify (filter passed xs).
Proof.
  rewrite !Order.stable_classes, !filter_app.
  now rewrite !(select_commutes passed).
Qed.

Theorem verified_fallback xs x rest :
  Order.order classify (filter passed xs) = x :: rest ->
  In x xs /\ response x = true /\ identified x = true /\
    called x = true /\ roundtrip x = true.
Proof.
  rewrite <- verified_order. intro H.
  assert (M : In x (filter passed (Order.order classify xs))) by (rewrite H; now left).
  apply filter_In in M as [M V]. split.
  - eapply Permutation_in; [apply Permutation_sym, Order.keeps_every_occurrence|exact M].
  - now apply accepted_pass_iff.
Qed.

End Candidates.
