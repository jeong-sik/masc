(** World Memory curator. A walk can return a validated answer, or one
    word per eligible slot. Slots not called by the lane are Quiet. The
    two cases of a missed deadline and an unusable response are evidence
    for narrowing but neither is evidence for setting a fact aside. *)
From Coq Require Import List Arith Bool Lia.
Import ListNotations.
Set Implicit Arguments.

Inductive wake := Commit | Tick.
Definition combine_wake left right :=
  match left with Tick => Tick | Commit => right end.

Theorem tick_wins a b :
  combine_wake a b = Tick <-> a = Tick \/ b = Tick.
Proof. destruct a,b; cbn; intuition discriminate. Qed.

Inductive word := Sized | Unsized | Unusable | Overdue | Quiet.
Inductive chain := Fresh | Sized_only | Other.

Definition refused w :=
  match w with
  | Sized | Unsized => true
  | Unusable | Overdue | Quiet => false
  end.

Definition has_word w :=
  match w with
  | Sized | Unsized | Unusable | Overdue => true
  | Quiet => false
  end.

Definition size_evidence w :=
  match w with
  | Sized | Quiet => true
  | Unsized | Unusable | Overdue => false
  end.

Theorem refusal_exact w :
  refused w = true <-> w = Sized \/ w = Unsized.
Proof. destruct w; cbn; intuition discriminate. Qed.

Section Slots.
Context {Slot : Type}.
Variable known : Slot -> bool.

Definition free_for_walk slots :=
  filter (fun s => negb (known s)) slots.

(** Do not infer universal refusal from an absent lane. *)
Definition all_refused (slots : list Slot) :=
  match slots with [] => false | _ :: _ => forallb known slots end.

Theorem eligible_exact slots s :
  In s (free_for_walk slots) <-> In s slots /\ known s = false.
Proof. unfold free_for_walk. now rewrite filter_In, negb_true_iff. Qed.

Theorem no_resend_of_refused slots s :
  known s = true -> ~ In s (free_for_walk slots).
Proof. intro H. rewrite eligible_exact. intros [_ N]. congruence. Qed.

Theorem set_aside_exact slots :
  all_refused slots = true <->
  slots <> [] /\ (forall s, In s slots -> known s = true).
Proof.
  destruct slots as [|s rest]; [cbn; intuition discriminate|].
  unfold all_refused. rewrite forallb_forall. intuition discriminate.
Qed.

Theorem slot_order_preserved prefix suffix :
  free_for_walk (prefix ++ suffix) = free_for_walk prefix ++ free_for_walk suffix.
Proof. apply filter_app. Qed.

Definition refusal_marks (votes : list (Slot * word)) :=
  map fst (filter (fun vote => refused (snd vote)) votes).

Theorem mark_provenance votes s :
  In s (refusal_marks votes) <->
  In (s, Sized) votes \/ In (s, Unsized) votes.
Proof.
  unfold refusal_marks. rewrite in_map_iff. split.
  - intros [[t w] [E H]]. apply filter_In in H as [I R].
    cbn in *. subst t. apply refusal_exact in R. destruct R; subst; auto.
  - intros [I|I]; [exists (s, Sized)|exists (s, Unsized)];
      split; [reflexivity|apply filter_In; auto|reflexivity|apply filter_In; auto].
Qed.

Definition observed_refusal votes s :=
  known s = true \/ In s (refusal_marks votes).

Theorem cumulative_refusal votes s :
  observed_refusal votes s <->
  known s = true \/ In (s, Sized) votes \/ In (s, Unsized) votes.
Proof. unfold observed_refusal. now rewrite mark_provenance. Qed.

End Slots.

Inductive disposition :=
  | Wait_for_tick
  | Keep_place
  | Keep_single
  | Divide (origin : chain).

Definition descend previous words :=
  match previous with
  | Other => Other
  | Fresh | Sized_only =>
      if forallb size_evidence words then Sized_only else Other
  end.

Definition decide_unanswered (single fixed : bool) previous words :=
  let spoke := existsb has_word words in
  if single then
    match previous with
    | Fresh => if spoke || fixed then Keep_single else Wait_for_tick
    | Sized_only | Other => Keep_single
    end
  else if spoke then Divide (descend previous words)
  else match previous with Fresh => Wait_for_tick | Sized_only | Other => Keep_place end.

Definition remember_size previous :=
  match previous with Sized_only => true | Fresh | Other => false end.

Theorem heard_exact words :
  existsb has_word words = true <-> exists w, In w words /\ w <> Quiet.
Proof.
  rewrite existsb_exists. split; intros [w [H E]]; exists w;
    destruct w; cbn in *; intuition discriminate.
Qed.

Theorem narrow_exact fixed prev words origin :
  decide_unanswered false fixed prev words = Divide origin <->
    existsb has_word words = true /\ origin = descend prev words.
Proof.
  unfold decide_unanswered. destruct (existsb has_word words) eqn:E.
  - split; [intro H; inversion H; auto|intros [_ ->]; reflexivity].
  - destruct prev; intuition discriminate.
Qed.

Theorem tick_only_when_fresh single fixed prev words :
  decide_unanswered single fixed prev words = Wait_for_tick <->
  prev = Fresh /\ existsb has_word words = false /\ (single = true -> fixed = false).
Proof.
  unfold decide_unanswered. destruct single, fixed, prev, (existsb has_word words);
    cbn; intuition discriminate.
Qed.

Theorem no_singleton_split fixed prev words :
  decide_unanswered true fixed prev words = Keep_single \/
  decide_unanswered true fixed prev words = Wait_for_tick.
Proof. unfold decide_unanswered. destruct prev; auto. destruct (_ || _); auto. Qed.

(** A batch can inherit a size only when all the way from its root
    there was positive size evidence, and no other kind of rejection.
    Keeping a quiet half across ticks does not erase that ancestry. *)
Inductive ancestry : list (list word) -> chain -> Prop :=
  | Root : ancestry [] Fresh
  | Narrow trail prev votes next :
      ancestry trail prev ->
      decide_unanswered false false prev votes = Divide next ->
      ancestry (votes :: trail) next.

Definition sized_walk words :=
  In Sized words /\ Forall (fun w => w = Sized \/ w = Quiet) words.

Lemma qualified words :
  existsb has_word words = true ->
  (forallb size_evidence words = true <-> sized_walk words).
Proof.
  rewrite heard_exact, forallb_forall.
  intros [w [I N]]. unfold sized_walk. rewrite Forall_forall. split.
  - intros E. split.
    + specialize (E _ I). destruct w; cbn in *; intuition discriminate.
    + intros x H. specialize (E _ H). destruct x; cbn in *; intuition discriminate.
  - intros [_ E] x H. specialize (E _ H). destruct E; subst; reflexivity.
Qed.

Lemma root_unique trail c : ancestry trail c -> (trail = [] <-> c = Fresh).
Proof.
  intro H. destruct H; [tauto|].
  apply narrow_exact in H0 as [_ ->].
  unfold descend. destruct prev; try destruct (forallb _ _); split; discriminate.
Qed.

Theorem size_only_from_sized_refusals trail c :
  ancestry trail c ->
  (remember_size c = true <-> trail <> [] /\ Forall sized_walk trail).
Proof.
  intros H. induction H.
  - cbn. intuition discriminate.
  - apply narrow_exact in H0 as [Spoke ->]. pose proof (qualified _ Spoke) as Q.
    pose proof (root_unique H) as R.
    assert (K : Forall sized_walk trail <-> prev <> Other).
    { destruct prev.
      - destruct R as [_ R]. specialize (R eq_refl). subst.
        split; [discriminate|constructor].
      - cbn in IHancestry. split; [discriminate|]. intros _. apply IHancestry. reflexivity.
      - cbn in IHancestry. split; [|contradiction].
        intro All. exfalso. enough (false = true) by discriminate.
        apply IHancestry. split; [intros E; apply R in E; discriminate|assumption]. }
    rewrite Forall_cons_iff, <- Q, K.
    destruct prev; unfold descend; destruct (forallb _ _); cbn; intuition discriminate.
Qed.

Theorem mixed_cannot_become_sized words :
  descend Other words = Other.
Proof. reflexivity. Qed.

(** The provider only sees the nonempty prefix that survived both the
    remembered limit and the actual rendered frame. A reply for a longer
    prefix must not consume the unsent suffix. *)
Section Requests.
Context {Fact : Type}.
Variable equal : Fact -> Fact -> bool.
Hypothesis equal_spec : forall x y, equal x y = true <-> x = y.

Fixpoint rest_after (sent facts : list Fact) :=
  match sent with
  | [] => Some facts
  | x :: xs =>
      match facts with
      | [] => None
      | y :: ys => if equal x y then rest_after xs ys else None
      end
  end.

Definition within (cap : option nat) count :=
  match cap with None => true | Some n => count <=? n end.

Definition take_request cap sent facts :=
  match sent with
  | [] => None
  | _ :: _ => if within cap (length sent) then rest_after sent facts else None
  end.

Lemma prefix_reconstruction sent xs rest :
  rest_after sent xs = Some rest <-> xs = sent ++ rest.
Proof.
  revert xs. induction sent as [|x sent IH]; intros xs.
  - cbn. split; congruence.
  - destruct xs as [|y ys]; [cbn; split; discriminate|].
    cbn. destruct (equal x y) eqn:E.
    + apply equal_spec in E. subst. rewrite IH. split; congruence.
    + split; [discriminate|]. intro H. inversion H; subst.
      rewrite (proj2 (equal_spec x x) eq_refl) in E. discriminate.
Qed.

Theorem sent_exact cap sent facts rest :
  take_request cap sent facts = Some rest <->
  sent <> [] /\ within cap (length sent) = true /\ facts = sent ++ rest.
Proof.
  unfold take_request. destruct sent; [intuition discriminate|].
  destruct (within _ _); [rewrite prefix_reconstruction|]; intuition discriminate.
Qed.

Theorem cap_enforced n sent facts rest :
  take_request (Some n) sent facts = Some rest -> length sent <= n.
Proof. rewrite sent_exact. intros [_ [E _]]. now apply Nat.leb_le. Qed.

Definition halves (sent : list Fact) :=
  let n := Nat.div2 (length sent) in (firstn n sent, skipn n sent).

Theorem ordered_split sent :
  fst (halves sent) ++ snd (halves sent) = sent.
Proof. apply firstn_skipn. Qed.

Theorem proper_split sent :
  2 <= length sent ->
  0 < length (fst (halves sent)) < length sent /\
  0 < length (snd (halves sent)) < length sent.
Proof.
  intros H. unfold halves. cbn [fst snd]. rewrite length_firstn, length_skipn.
  pose proof (Nat.lt_div2 (length sent) ltac:(lia)) as L.
  assert (0 < Nat.div2 (length sent)) by
    (destruct (length sent) as [|[|n]] in H |- *; [lia|lia|apply Nat.lt_0_succ]).
  lia.
Qed.

(** [work] counts the unresolved nodes in the worst full binary tree.
    Even if the request frame cuts off an additional suffix, the weight
    of all children together falls strictly below their parent's. *)
Definition weight (xs : list Fact) := 2 * length xs - 1.

Theorem split_work sent :
  2 <= length sent ->
  weight sent = S (weight (fst (halves sent)) + weight (snd (halves sent))).
Proof.
  intros H. pose proof (proper_split sent H) as P.
  pose proof (f_equal (@length Fact) (ordered_split sent)) as E.
  rewrite length_app in E. unfold weight. lia.
Qed.

Theorem partial_consumption cap sent facts rest :
  take_request cap sent facts = Some rest ->
  weight rest < weight facts /\ weight sent + weight rest <= weight facts.
Proof.
  rewrite sent_exact. intros [L [_ ->]]. unfold weight. rewrite length_app.
  destruct sent; [contradiction|]. cbn. lia.
Qed.

End Requests.
