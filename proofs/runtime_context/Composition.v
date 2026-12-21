(** A demotion can move a different runtime to the front. The mapping
    below resolves each candidate against its own declarations and
    capabilities, even for repeated ids in a lane. *)
From Stdlib Require Import List Arith Lia Sorting.Permutation.
From MascRuntimeStanding Require RuntimeStandingLaws.
From MascRuntimeContext Require RuntimeContextLaws.
Import ListNotations.
Module C := RuntimeContextLaws.
Module R := RuntimeStandingLaws.

Section Lane.
Context {A : Type}.
Variable classify : A -> R.demotion.
Variables binding provider model capacity : A -> option nat.
Variable limit : option nat.

Definition resolved x :=
  C.effective (C.declared (binding x) (provider x) (model x)) (capacity x).

Definition for_turn x :=
  option_map (fun result => C.requested (fst result) limit) (resolved x).

Theorem budgets_travel_with_candidates xs :
  Permutation (map (fun x => (x, for_turn x)) xs)
              (map (fun x => (x, for_turn x)) (R.CandidateOrder.order classify xs)).
Proof.
  apply Permutation_map, R.CandidateOrder.keeps_every_occurrence.
Qed.

Theorem first_candidate_ceiling xs x rest asked granted cap :
  R.CandidateOrder.order classify xs = x :: rest ->
  for_turn x = Some (asked, granted) ->
  capacity x = Some cap -> 0 < cap ->
  In x xs /\ granted <= cap.
Proof.
  intros Order Window Cap P. split.
  - pose proof (R.CandidateOrder.keeps_every_occurrence classify xs) as M.
    rewrite Order in M. apply (Permutation_in _ (Permutation_sym M)). now left.
  - unfold for_turn, resolved in Window. rewrite Cap in Window.
    destruct (C.effective _ (Some cap)) as [[n origin]|] eqn:E; [|discriminate].
    cbn [option_map fst] in Window. injection Window as W.
    pose proof (C.capability_ceiling _ _ _ _ P E) as [_ Bound].
    pose proof (C.request_cannot_expand n limit) as B.
    rewrite W in B. cbn in B. lia.
Qed.

(** With a resting primary and a ready alternate the primary can have
    any window. Only the alternate's binding and cap enter the result. *)
Theorem resting_primary primary alternate n c :
  classify primary = R.Told_to_rest ->
  classify alternate = R.Not_demoted ->
  binding alternate = Some n -> capacity alternate = Some c ->
  0 < n -> 0 < c ->
  option_map for_turn (hd_error (R.CandidateOrder.order classify [primary; alternate])) =
    Some (Some (C.requested (Nat.min n c) limit)).
Proof.
  intros Primary Ready D Cap N P.
  unfold R.CandidateOrder.order.
  cbn [R.CandidateOrder.collect]. rewrite Primary.
  cbn [R.CandidateOrder.collect]. rewrite Ready.
  change (Some (for_turn alternate) = Some (Some (C.requested (Nat.min n c) limit))).
  unfold for_turn, resolved. rewrite D, Cap, C.binding_wins.
  unfold C.effective, C.positive.
  now rewrite (proj2 (Nat.ltb_lt _ _) N), (proj2 (Nat.ltb_lt _ _) P).
Qed.

End Lane.
