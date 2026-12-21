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

Section Prompt.
Context {A : Type}.
Variable classify : A -> R.demotion.
Variable size : A -> nat.
Variable limit : option nat.

Definition grant x := snd (C.requested (size x) limit).
Definition admitted first rest spare :=
  filter (fun x => C.admits_spare (size (C.lowest size first rest)) (Some (size x))) spare.
Definition dispatch first rest spare :=
  R.CandidateOrder.order classify ((first :: rest) ++ admitted first rest spare).

(** The binding that set the prompt budget really occurs in the walk. *)
Theorem witness_preserved first rest spare :
  In (C.lowest grant first rest) (dispatch first rest spare).
Proof.
  unfold dispatch.
  apply (Permutation_in _ (R.CandidateOrder.keeps_every_occurrence _ _)).
  apply in_or_app. left. apply C.lowest_is_present.
Qed.

(** After filtering spare candidates and reordering for availability, the
    very same prompt still fits every known candidate's declared window.
    [size] is defined on the candidates with a resolved context. *)
Theorem fits_every_candidate first rest spare x :
  In x (dispatch first rest spare) ->
  grant (C.lowest grant first rest) <= grant x.
Proof.
  unfold dispatch. intros Present.
  apply (Permutation_in _ (Permutation_sym
    (R.CandidateOrder.keeps_every_occurrence classify _))) in Present.
  apply in_app_or in Present. destruct Present as [Own | Extra].
  - now apply C.lowest_is_bound.
  - unfold admitted in Extra. apply filter_In in Extra as [_ Accept].
    cbn [C.admits_spare] in Accept. apply Nat.leb_le in Accept.
    eapply Nat.le_trans.
    + exact (C.lowest_is_bound grant rest first _
        (C.lowest_is_present size rest first)).
    + unfold grant. now apply C.request_monotone.
Qed.

Theorem budget_unchanged first rest spare head tail :
  dispatch first rest spare = head :: tail ->
  grant (C.lowest grant head tail) = grant (C.lowest grant first rest).
Proof.
  intros Order. apply Nat.le_antisymm.
  - apply C.lowest_is_bound. rewrite <- Order. apply witness_preserved.
  - apply (fits_every_candidate first rest spare).
    rewrite Order. apply C.lowest_is_present.
Qed.

End Prompt.
