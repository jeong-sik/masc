(** World Memory curator. A walk can return a validated answer, or one
    word per eligible slot. Slots not called by the lane are Quiet. The
    two cases of a missed deadline and an unusable response are evidence
    for narrowing but neither is evidence for setting a fact aside. *)
From Stdlib Require Import List Arith Bool Lia.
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

(** A commit cannot spend a queued quiet retry. The tick draws quiet
    facts into its pool but places are always asked separately. *)
Definition in_pool w (placed quiet : bool) :=
  negb placed && match w with Tick => true | Commit => negb quiet end.

Theorem reask_only_on_tick w placed :
  in_pool w placed true = true <-> w = Tick /\ placed = false.
Proof. destruct w, placed; cbn; intuition discriminate. Qed.

Theorem no_mixing_places w quiet : in_pool w true quiet = false.
Proof. reflexivity. Qed.

Definition request_cap {F} (as_is : bool) (kept : option nat) (batch : list F) :=
  if as_is then Some (length batch) else kept.

Theorem resume_preserves_cap F kept (batch : list F) :
  request_cap false kept batch = kept /\ request_cap true kept batch = Some (length batch).
Proof. split; reflexivity. Qed.

From Stdlib Require Import Sorting.Permutation.

(** A generation over a finite set of distinct fact identities. The first
    block contains *all* arrivals, including future facts. Waiting fresh
    facts and later arrivals can mix inside it. Taking out a frame or
    freezing a place cuts a block; a refusal splits the selected block.
    Empty remainders need no cut. Parked and finished blocks count as
    leaves even when the runtime has no work left on them. A change of
    identity or generation starts a new history for the affected work. *)
Section Generation.
Context {F : Type}.
Variable universe : list F.
Hypothesis identities : NoDup universe.

Inductive refinement : list (list F) -> list (list F) -> Prop :=
  | Begin : refinement [universe] []
  | Reorder blocks blocks' cuts :
      refinement blocks cuts -> Permutation blocks blocks' ->
      refinement blocks' cuts
  | Regroup_inside old fresh others cuts :
      refinement (old :: others) cuts -> Permutation old fresh ->
      refinement (fresh :: others) cuts
  | Branch parent rest cuts left right :
      refinement (parent :: rest) cuts ->
      Permutation parent (left ++ right) ->
      left <> [] -> right <> [] ->
      refinement (left :: right :: rest) (parent :: cuts).

Lemma reorder_concat (blocks changed : list (list F)) :
  Permutation blocks changed -> Permutation (concat blocks) (concat changed).
Proof.
  intros P. induction P; cbn.
  - constructor.
  - apply Permutation_app_head; assumption.
  - rewrite !app_assoc. apply Permutation_app_tail. apply Permutation_app_comm.
  - eapply Permutation_trans; eauto.
Qed.

Theorem partition_preserved blocks cuts :
  refinement blocks cuts ->
  Permutation universe (concat blocks) /\ length blocks = S (length cuts).
Proof.
  intros H. induction H; cbn.
  - rewrite app_nil_r. auto.
  - destruct IHrefinement as [E L]. split.
    + eapply Permutation_trans; [exact E|]. now apply reorder_concat.
    + rewrite <- (Permutation_length H0). exact L.
  - destruct IHrefinement as [E L]. split; [|exact L].
    eapply Permutation_trans; [exact E|]. apply Permutation_app_tail. assumption.
  - destruct IHrefinement as [E L]. cbn in *.
    split; [|lia]. rewrite app_assoc.
    eapply Permutation_trans; [exact E|]. now apply Permutation_app_tail.
Qed.

Theorem no_duplicate_work blocks cuts :
  refinement blocks cuts -> NoDup (concat blocks).
Proof.
  intro H. eapply Permutation_NoDup; [exact (proj1 (partition_preserved H))|exact identities].
Qed.

Lemma cross_disjoint (l r : list F) :
  NoDup (l ++ r) -> forall x, In x l -> ~ In x r.
Proof.
  induction l as [|a tl IH]; cbn; [tauto|].
  intros H x [E|I] J; inversion H; subst.
  - apply H2. apply in_or_app. now right.
  - eapply IH; eauto.
Qed.

Lemma cannot_contain (parent left right : list F) :
  NoDup parent -> Permutation parent (left ++ right) ->
  left <> [] -> right <> [] ->
  ~ incl parent left /\ ~ incl parent right.
Proof.
  intros N P A B. pose proof (Permutation_length P) as L.
  rewrite length_app in L. destruct left; [contradiction|].
  destruct right; [contradiction|].
  split; intro I; pose proof (NoDup_incl_length N I); cbn in *; lia.
Qed.

(** Neither an isolated child nor a different block can supply all
    members of a previously split parent. This also rules out sending
    a permutation of that parent. *)
Theorem no_parent_rebuilt blocks cuts :
  refinement blocks cuts ->
  forall prior leaf, In prior cuts -> In leaf blocks -> ~ incl prior leaf.
Proof.
  intros H. induction H as [|bs bs' cs H IH P|old fresh rest cs H IH P|p rest cs l r H IH P L R].
  - cbn. tauto.
  - intros a b A B. apply (IH a b A). eapply Permutation_in; [apply Permutation_sym; exact P|exact B].
  - intros a b A [E|B] S.
    + subst b. eapply (IH a old A (or_introl eq_refl)).
      intros x I. eapply Permutation_in; [apply Permutation_sym; exact P|auto].
    + exact (IH a b A (or_intror B) S).
  - intros a b [E|A] B S.
    + subst a. pose proof (no_duplicate_work H) as D. cbn in D.
      pose proof (NoDup_app_remove_r _ _ D) as N.
      destruct (cannot_contain N P L R) as [X Y].
      destruct B as [E|[E|B]]; [subst; contradiction|subst; contradiction|].
      destruct p as [|x xs].
      * apply Permutation_nil in P. apply app_eq_nil in P. tauto.
      * eapply (cross_disjoint _ _ D x); [now left|].
        apply in_concat. exists b. split; [exact B|apply S; now left].
    + destruct B as [E|[E|B]].
      * subst b. eapply (IH a p A (or_introl eq_refl)).
        intros x I. eapply Permutation_in; [apply Permutation_sym; exact P|].
        apply in_or_app. left. auto.
      * subst b. eapply (IH a p A (or_introl eq_refl)).
        intros x I. eapply Permutation_in; [apply Permutation_sym; exact P|].
        apply in_or_app. right. auto.
      * eapply (IH a b A (or_intror B)); exact S.
Qed.

Theorem no_multi_resend blocks cuts sent leaf :
  refinement blocks cuts -> In sent cuts -> In leaf blocks ->
  forall suffix, leaf <> sent ++ suffix.
Proof.
  intros H A B suffix E. apply (no_parent_rebuilt H A B).
  rewrite E. apply incl_appl. apply incl_refl.
Qed.

Lemma block_count (blocks : list (list F)) :
  Forall (fun xs => xs <> []) blocks -> length blocks <= length (concat blocks).
Proof.
  intros H. induction H; [cbn; lia|].
  cbn. rewrite length_app. destruct x; [contradiction|cbn; lia].
Qed.

Lemma live_blocks blocks cuts :
  universe <> [] -> refinement blocks cuts -> Forall (fun xs => xs <> []) blocks.
Proof.
  intros N H. induction H.
  - constructor; auto.
  - rewrite Forall_forall in *. intros b I. eapply IHrefinement.
    eapply Permutation_in; [apply Permutation_sym; exact H0|exact I].
  - inversion IHrefinement; subst. constructor; [|assumption].
    intro E. subst. apply Permutation_sym, Permutation_nil in H0. contradiction.
  - inversion IHrefinement; subst. repeat constructor; auto.
Qed.

(** Count distinct refused requests, not provider calls. The [cuts]
    include all multi-fact refusals and can include additional frame cuts.
    Each distinct singleton refusal contributes at most one, even if
    different slots refuse that fact on different ticks. *)
Theorem refusals_within_two_n_minus_one blocks cuts (singles : list F) :
  universe <> [] -> refinement blocks cuts ->
  NoDup singles -> incl singles universe ->
  length cuts + length singles <= 2 * length universe - 1.
Proof.
  intros N H U S.
  pose proof (NoDup_incl_length U S).
  pose proof (block_count (live_blocks N H)).
  destruct (partition_preserved H) as [P K].
  apply Permutation_length in P. lia.
Qed.


Theorem refused_batch_count blocks cuts (multi : list (list F)) singles :
  universe <> [] -> refinement blocks cuts ->
  NoDup multi -> incl multi cuts -> NoDup singles -> incl singles universe ->
  length multi + length singles <= 2 * length universe - 1.
Proof.
  intros N H M I U J.
  pose proof (NoDup_incl_length M I).
  pose proof (refusals_within_two_n_minus_one N H U J). lia.
Qed.

Theorem narrowing_refines sent rest cuts :
  refinement (sent :: rest) cuts -> 2 <= length sent ->
  refinement (fst (halves sent) :: snd (halves sent) :: rest) (sent :: cuts).
Proof.
  intros H N. destruct (proper_split sent N) as [[A _] [B _]].
  eapply Branch; [exact H|rewrite ordered_split; auto| |].
  - intros E. rewrite E in A. cbn in A. lia.
  - intros E. rewrite E in B. cbn in B. lia.
Qed.

Theorem frame_refines (equal : F -> F -> bool) cap sent facts tail rest cuts :
  (forall x y, equal x y = true <-> x = y) ->
  refinement (facts :: rest) cuts ->
  take_request equal cap sent facts = Some tail ->
  (tail = [] /\ facts = sent) \/
    refinement (sent :: tail :: rest) (facts :: cuts).
Proof.
  intros Eq H E. apply (sent_exact equal Eq) in E as [N [_ K]].
  destruct tail as [|x xs].
  - left. rewrite app_nil_r in K. auto.
  - right. eapply Branch; [exact H|rewrite K; auto|assumption|discriminate].
Qed.
End Generation.

(** Progress between passes for a particular fact. A walk that is
    entirely quiet consumes one interruption, as does admitting a new
    fact into the fresh pool or resetting the generation. This is a ghost
    bound on an execution, never a runtime retry count. Fair scheduling
    permits arbitrary finite stretches of other work and waiting. *)
Section Focus.
Context {F : Type}.
Variable focus : F.
Variable bound : nat.

Inductive situation :=
  | Classified
  | At_bottom
  | Asking (interruptions : nat) (batch : list F).

Definition settled s :=
  match s with Classified | At_bottom => True | Asking _ _ => False end.

Definition rank s :=
  match s with
  | Classified | At_bottom => 0
  | Asking n batch => S (n * S bound + length batch)
  end.

Inductive visit : situation -> situation -> Prop :=
  | Answer n batch : In focus batch -> visit (Asking n batch) Classified
  | Single n fixed previous words :
      decide_unanswered true fixed previous words = Keep_single ->
      visit (Asking n [focus]) At_bottom
  | Descend n batch child previous words origin :
      In focus child -> 2 <= length batch ->
      decide_unanswered false false previous words = Divide origin ->
      (child = fst (halves batch) \/ child = snd (halves batch)) ->
      visit (Asking n batch) (Asking n child)
  | Frame n batch part : In focus part -> incl part batch -> length part < length batch ->
      visit (Asking n batch) (Asking n part)
  | QuietWalk n batch words : In focus batch -> existsb has_word words = false ->
      visit (Asking (S n) batch) (Asking n batch)
  | Regroup n before after : In focus before -> In focus after -> length after <= bound ->
      visit (Asking (S n) before) (Asking n after).

Theorem visits_descend s t : visit s t -> rank t < rank s.
Proof.
  intros H. destruct H; cbn [rank].
  - apply Nat.lt_0_succ.
  - apply Nat.lt_0_succ.
  - pose proof (proper_split batch H0). destruct H2; subst; lia.
  - lia.
  - rewrite Nat.mul_succ_l. lia.
  - rewrite Nat.mul_succ_l. lia.
Qed.

Theorem settles_when_scheduled (run : nat -> situation) :
  (forall i, run i = run (S i) \/ visit (run i) (run (S i))) ->
  (forall i, ~ settled (run i) ->
    exists j, i <= j /\ visit (run j) (run (S j))) ->
  forall i, exists j, i <= j /\ settled (run j).
Proof.
  intros Steps Fair i.
  assert (Mono : forall a b, a <= b -> rank (run b) <= rank (run a)).
  { intros a b L. induction L; [lia|]. destruct (Steps m) as [E|V].
    - now rewrite <- E.
    - pose proof (visits_descend V). lia. }
  remember (rank (run i)) as k. revert i Heqk.
  induction k using lt_wf_ind. intros i E.
  destruct (run i) eqn:Now.
  - exists i; rewrite Now; cbn; auto.
  - exists i; rewrite Now; cbn; auto.
  - destruct (Fair i ltac:(rewrite Now; cbn; tauto)) as [j [L V]].
    pose proof (visits_descend V). pose proof (Mono i j L).
    rewrite <- Now in E. destruct (H (rank (run (S j))) ltac:(lia) (S j) eq_refl)
      as [later [P D]]. exists later. split; auto. lia.
Qed.

(** In an entirely mute lane, every tick may run and see only Quiet.
    Such a trace need not settle even under fair scheduling of ticks. *)
Definition mute_visit s t :=
  visit s t \/
  exists n batch, s = Asking n batch /\ t = s /\
    decide_unanswered true false Fresh [Quiet] = Wait_for_tick.

Theorem always_silent :
  exists run : nat -> situation,
    (forall i, mute_visit (run i) (run (S i))) /\
    (forall i, ~ settled (run i)).
Proof.
  exists (fun _ => Asking 0 [focus]). split.
  - intros i. right. exists 0, [focus]. auto.
  - cbn. tauto.
Qed.

Definition failed_target n (batch : list F) previous fixed words t :=
  match batch with
  | [] => False
  | [_] =>
    match decide_unanswered true fixed previous words with
    | Keep_single => t = At_bottom
    | Wait_for_tick => t = Asking (Nat.pred n) batch
    | Keep_place | Divide _ => False
    end
  | _ :: _ :: _ =>
    match decide_unanswered false false previous words with
    | Wait_for_tick | Keep_place => t = Asking (Nat.pred n) batch
    | Divide _ =>
        t = Asking n (fst (halves batch)) \/ t = Asking n (snd (halves batch))
    | Keep_single => False
    end
  end.

Theorem every_failed_walk_has_a_visit n batch previous fixed words :
  In focus batch ->
  (existsb has_word words = false -> n > 0) ->
  exists t, failed_target n batch previous fixed words t /\ visit (Asking n batch) t.
Proof.
  intros I Silence. destruct batch as [|x [|y rest]].
  - contradiction.
  - destruct I as [E|E]; [subst x|contradiction].
    destruct (no_singleton_split fixed previous words) as [K|Q].
    + exists At_bottom. split; [unfold failed_target; now rewrite K|eapply Single; eauto].
    + pose proof (proj1 (tick_only_when_fresh _ _ _ _) Q) as [_ [S _]].
      specialize (Silence S). destruct n as [|k]; [lia|].
      exists (Asking k [focus]). split; [unfold failed_target; now rewrite Q|].
      eapply QuietWalk; [now left|exact S].
  - destruct (existsb has_word words) eqn:E.
    + assert (D : decide_unanswered false false previous words =
                  Divide (descend previous words)) by (apply narrow_exact; auto).
      assert (L : 2 <= length (x :: y :: rest)) by (cbn; lia).
      rewrite <- (ordered_split (x :: y :: rest)) in I.
      apply in_app_or in I as [A|B].
      * exists (Asking n (fst (halves (x :: y :: rest)))).
        split; [unfold failed_target; rewrite D; auto|]. eapply Descend; eauto.
      * exists (Asking n (snd (halves (x :: y :: rest)))).
        split; [unfold failed_target; rewrite D; auto|]. eapply Descend; eauto.
    + specialize (Silence eq_refl). destruct n as [|k]; [lia|].
      exists (Asking k (x :: y :: rest)). split; [|eapply QuietWalk; [exact I|exact E]].
      unfold failed_target, decide_unanswered. rewrite E. now destruct previous.
Qed.
End Focus.

(** The server serializes publication and reset. Classification uses a
    fresh revision for every outstanding question. Briefing has one owner
    and one walk at a time and uses a fresh revision on each reset. The
    comparison is physical identity in both cases. *)
Definition may_publish {T} (eq : T -> T -> bool) (stopped : bool) issued current :=
  if stopped then false else eq issued current.

Theorem admission_exact T (eq : T -> T -> bool)
    (E : forall x y, eq x y = true <-> x = y) closed issued current :
  may_publish eq closed issued current = true <->
  closed = false /\ issued = current.
Proof. destruct closed; cbn; [intuition discriminate|rewrite E; tauto]. Qed.

Section Evidence.
Context {F Slot : Type}.

Inductive note :=
  | Refusal (fact : F) (slot : Slot)
  | Place (batch : list F)
  | Retry (fact : F)
  | Size (n : nat).

Record observation := Observation
  { question : list F
  ; votes : list (Slot * word)
  ; lineage : list (list word)
  ; answered : bool
  }.

Definition supports (o : observation) (m : note) :=
  match m with
  | Refusal f s =>
      answered o = false /\ question o = [f] /\ In s (refusal_marks (votes o))
  | Place batch => answered o = false /\ batch <> [] /\ incl batch (question o)
  | Retry f => answered o = false /\ In f (question o) /\
               existsb has_word (map snd (votes o)) = false
  | Size n => answered o = true /\ n = length (question o) /\
              ancestry (lineage o) Sized_only
  end.

Definition learned (o : observation) (prior : chain) (fixed : bool) :=
  let xs := question o in
  if answered o then
    if remember_size prior then [Size (length xs)] else []
  else
    match xs with
    | [] => []
    | first :: rest =>
      match decide_unanswered
              (match rest with [] => true | _ => false end)
              fixed prior (map snd (votes o)) with
      | Wait_for_tick => map Retry xs
      | Keep_place => [Place xs]
      | Keep_single => Place xs :: map (Refusal first) (refusal_marks (votes o))
      | Divide _ => [Place (fst (halves xs)); Place (snd (halves xs))]
      end
    end.

Theorem learned_from_walk o prior fixed :
  ancestry (lineage o) prior -> Forall (supports o) (learned o prior fixed).
Proof.
  intros T. unfold learned. destruct (answered o) eqn:A.
  - destruct prior; cbn [remember_size]; try constructor; [|constructor].
    cbn. auto.
  - destruct (question o) as [|f rest] eqn:X; [constructor|].
    assert (B : supports o (Place (f :: rest))).
    { cbn. rewrite X. repeat split; [assumption|discriminate|apply incl_refl]. }
    remember (match rest with [] => true | _ => false end) as single.
    destruct (decide_unanswered single fixed prior (map snd (votes o))) eqn:D.
    + apply tick_only_when_fresh in D as [_ [W _]].
      apply Forall_forall. intros m I. apply in_map_iff in I as [x [E K]].
      subst m. cbn. rewrite X. auto.
    + constructor; auto.
    + assert (L : rest = []).
      { destruct rest as [|g rest]; [auto|]. subst single.
        unfold decide_unanswered in D.
        destruct (existsb _ _); [discriminate|destruct prior; discriminate]. }
      subst rest. constructor; [exact B|].
      apply Forall_forall. intros m I. apply in_map_iff in I as [s [E K]].
      subst m. cbn. auto.
    + assert (L : 2 <= length (f :: rest)).
      { destruct rest; [|cbn; lia]. subst single.
        destruct (no_singleton_split fixed prior (map snd (votes o))); congruence. }
      set (xs := f :: rest).
      destruct (proper_split xs L) as [[U _] [V _]].
      assert (P : incl (fst (halves xs)) xs /\ incl (snd (halves xs)) xs).
      { split; intros x I; rewrite <- (ordered_split xs); apply in_or_app; auto. }
      constructor; [|constructor; [|constructor]]; cbn [supports]; rewrite X;
        split; [assumption| |assumption|]; split; try tauto;
        intro E; [rewrite E in U|rewrite E in V]; cbn in *; lia.
Qed.

Record knowledge := Knowledge
  { generation : nat
  ; revision : nat
  ; observed : list (nat * observation)
  ; held : list note
  }.

Definition clear gen ticket := Knowledge gen ticket [] [].
Definition reset m := clear (S (generation m)) (S (revision m)).

Definition grounded m :=
  forall mark, In mark (held m) ->
    exists o, In (generation m, o) (observed m) /\ supports o mark.

(** A partial read, deletion or a frame cut can leave several disjoint
    descendants of one prior reservation. Their evidence survives even
    when a missing member was in the middle of that reservation. *)
Inductive retained_from (before : list note) : note -> Prop :=
  | Unchanged x : In x before -> retained_from before x
  | Subgroup parent child : In (Place parent) before ->
      child <> [] -> incl child parent -> retained_from before (Place child).

Theorem retained_witness m mark :
  grounded m -> retained_from (held m) mark ->
  exists o, In (generation m, o) (observed m) /\ supports o mark.
Proof.
  intros H R. destruct R; [auto|].
  destruct (H _ H0) as [o [I [A [_ K]]]]. exists o.
  split; [exact I|cbn]. repeat split; auto. eapply incl_tran; eauto.
Qed.

(** Resolve the ancestry against actual earlier splits in this
    generation. A lineage cannot invent a parent or omit a mixed split.
    Here, as in the refusal bound, identities denote live occurrences. *)
Definition parent_split (target : list F) (o : observation) :=
  answered o = false /\ existsb has_word (map snd (votes o)) = true /\
  2 <= length (question o) /\ incl target (question o) /\
  length target < length (question o).

Inductive lineage_of (g : nat) (target : list F)
  : list (nat * observation) -> list (list word) -> Prop :=
  | Empty_lineage : lineage_of g target [] []
  | Earlier o hist trail :
      parent_split target o -> lineage_of g target hist trail ->
      lineage_of g target ((g, o) :: hist) (map snd (votes o) :: trail)
  | Unrelated g' o hist trail :
      ~ (g = g' /\ parent_split target o) -> lineage_of g target hist trail ->
      lineage_of g target ((g', o) :: hist) trail.

Lemma lineage_witness g xs hist trail words :
  lineage_of g xs hist trail ->
  (In words trail <->
    exists p, In (g, p) hist /\ parent_split xs p /\ words = map snd (votes p)).
Proof.
  intro R. induction R.
  - split; [contradiction|intros [p [I _]]; inversion I].
  - split.
    + intros [E|I]; [exists o; split; [now left|auto]|].
      apply IHR in I as [p [G K]]. exists p; split; [now right|auto].
    + intros [p [[E|I] [P K]]]; [inversion E; subst; now left|].
      right. apply IHR. exists p. auto.
  - split.
    + intro I. apply IHR in I as [p [G K]]. exists p. split; [now right|auto].
    + intros [p [[E|I] [P K]]]; [inversion E; subst; exfalso; now apply H|].
      apply IHR. exists p. auto.
Qed.

Theorem actual_size_parents m o prior fixed n :
  ancestry (lineage o) prior ->
  lineage_of (generation m) (question o) (observed m) (lineage o) ->
  In (Size n) (learned o prior fixed) ->
  answered o = true /\ n = length (question o) /\
  (exists p, In (generation m,p) (observed m) /\ parent_split (question o) p) /\
  forall p, In (generation m,p) (observed m) -> parent_split (question o) p ->
    sized_walk (map snd (votes p)).
Proof.
  intros A R I. pose proof (learned_from_walk o fixed A) as L.
  rewrite Forall_forall in L. destruct (L _ I) as [E [N C]].
  destruct (proj1 (size_only_from_sized_refusals C) eq_refl) as [P K].
  rewrite Forall_forall in K. split; [exact E|]. split; [exact N|]. split.
  - assert (V : exists w, In w (lineage o)).
    { destruct (lineage o); [contradiction|]. eexists; now left. }
    destruct V as [w V].
    apply (lineage_witness w R) in V as [p [G [D _]]]. eauto.
  - intros p G D. apply K. apply (lineage_witness _ R). exists p. auto.
Qed.

(** Any earlier notes may be discarded at reconciliation. A new note
    must have a witness in this particular walk, including actual refusal
    votes for an individual fact. *)
Inductive journal : knowledge -> knowledge -> Prop :=
  | Restart m : journal m (reset m)
  | Reconcile m kept : Forall (retained_from (held m)) kept ->
      journal m (Knowledge (generation m) (S (revision m)) (observed m) kept)
  | Record_walk m issued closed o retained prior fixed :
      may_publish Nat.eqb closed issued (revision m) = true ->
      Forall (retained_from (held m)) retained -> ancestry (lineage o) prior ->
      lineage_of (generation m) (question o) (observed m) (lineage o) ->
      journal m (Knowledge (generation m) (S (revision m))
                 ((generation m, o) :: observed m) (learned o prior fixed ++ retained))
  | Discard m issued closed :
      may_publish Nat.eqb closed issued (revision m) = false -> journal m m.

Theorem reset_empties m :
  held (reset m) = [] /\ observed (reset m) = [] /\
  generation (reset m) = S (generation m).
Proof. repeat split. Qed.

Theorem late_write_cannot_follow_reset m closed :
  may_publish Nat.eqb closed (revision m) (revision (reset m)) = false.
Proof. destruct closed; [reflexivity|]. unfold may_publish, reset. cbn.
  apply Nat.eqb_neq. lia. Qed.

Theorem grounded_step m m' : grounded m -> journal m m' -> grounded m'.
Proof.
  intros H J. destruct J; [intros x I; inversion I| | |assumption].
  - intros x I. rewrite Forall_forall in H0. exact (retained_witness H (H0 x I)).
  - intros x I. apply in_app_or in I as [L|R].
    + exists o. split; [now left|]. pose proof (learned_from_walk o fixed H2) as J.
      rewrite Forall_forall in J. auto.
    + rewrite Forall_forall in H1. destruct (retained_witness H (H1 x R)) as [past [V W]]. exists past. split; [now right|auto].
Qed.

Inductive journal_trace gen ticket : knowledge -> Prop :=
  | New_generation : journal_trace gen ticket (clear gen ticket)
  | Write_memory m m' :
      journal_trace gen ticket m -> journal m m' -> journal_trace gen ticket m'.

Theorem memory_is_of_this_generation gen ticket m :
  journal_trace gen ticket m -> grounded m.
Proof.
  intro J. induction J; [intros x I; inversion I|eapply grounded_step; eauto].
Qed.

Theorem aside_witness gen ticket m f slots :
  journal_trace gen ticket m ->
  (forall s, In s slots -> In (Refusal f s) (held m)) ->
  forall s, In s slots ->
    exists o, In (generation m, o) (observed m) /\ answered o = false /\
      question o = [f] /\ (In (s, Sized) (votes o) \/ In (s, Unsized) (votes o)).
Proof.
  intros J All s I.
  destruct (memory_is_of_this_generation J _ (All s I)) as [o [K [A [B C]]]].
  exists o. repeat split; auto. now apply mark_provenance.
Qed.
End Evidence.

(** The same failed walk reducer drives both accounting and the pass.
    An answer has already passed validation and reached the ledger. *)
Inductive walk :=
  | Accepted
  | Unanswered (fixed : bool) (prior : chain) (words : list word).
Inductive effect := Record_answer | Wait | Stand | Split_children.

Definition single {F} (xs : list F) :=
  match xs with [_] => true | _ => false end.

Definition resolve {F} (xs : list F) outcome :=
  match outcome with
  | Accepted => Record_answer
  | Unanswered fixed prior words =>
      match decide_unanswered (single xs) fixed prior words with
      | Wait_for_tick => Wait
      | Divide _ => Split_children
      | Keep_place | Keep_single => Stand
      end
  end.

Definition rejected outcome :=
  match outcome with
  | Accepted => false
  | Unanswered _ _ words => existsb refused words
  end.

Theorem no_narrow_at_bottom F (xs : list F) outcome :
  xs <> [] -> resolve xs outcome = Split_children -> 2 <= length xs.
Proof.
  intros N E. destruct xs as [|x [|y rest]]; [contradiction| |cbn; lia].
  destruct outcome as [|fixed prior words]; [discriminate|].
  unfold resolve, single in E. destruct (no_singleton_split fixed prior words) as [H|H];
    rewrite H in E; discriminate.
Qed.

Theorem rejection_cuts F (xs : list F) outcome :
  2 <= length xs -> rejected outcome = true -> resolve xs outcome = Split_children.
Proof.
  destruct outcome as [|fixed prior words]; [discriminate|].
  destruct xs as [|x [|y rest]]; cbn; [lia|lia|].
  intros _ R. apply existsb_exists in R as [w [I A]].
  assert (E : existsb has_word words = true).
  { apply heard_exact. exists w. split; [exact I|]. intro Q. subst. discriminate. }
  unfold decide_unanswered. now rewrite E.
Qed.

(** An appearance ending in a confirmed removal and a later new arrival
    are separate occurrences. A transient read failure ends neither an
    occurrence nor a generation. At every walk, pending work can be
    reordered and a frame may send any nonempty part of one block. Fresh
    quiet work can rejoin all later arrivals. Only permanent separation is
    charged. We keep even finished leaves for the accounting argument. *)
Section WalkHistory.
Context {F : Type}.
Variable eq_dec : forall x y : F, {x = y} + {x <> y}.
Variable facts : list F.
Hypothesis distinct : NoDup facts.

Record history := History
  { leaves : list (list F)
  ; multiples : list (list F)
  ; individuals : list F
  }.

Definition put_rest (rest : list F) (others : list (list F)) :=
  match rest with [] => others | _ => rest :: others end.

Definition new_leaves (sent rest : list F) others outcome :=
  let more := put_rest rest others in
  match resolve sent outcome with
  | Wait => (sent ++ rest) :: others
  | Split_children => fst (halves sent) :: snd (halves sent) :: more
  | Stand | Record_answer => sent :: more
  end.

Definition remember h sent rest others outcome :=
  let ls := new_leaves sent rest others outcome in
  if rejected outcome then
    match sent with
    | [f] => History ls (multiples h)
                 (if in_dec eq_dec f (individuals h) then individuals h else f :: individuals h)
    | _ :: _ :: _ => History ls (sent :: multiples h) (individuals h)
    | [] => h
    end
  else History ls (multiples h) (individuals h).

Inductive walks : history -> Prop :=
  | Starting : walks (History [facts] [] [])
  | Next_walk h parent others sent rest outcome :
      walks h -> Permutation (leaves h) (parent :: others) ->
      Permutation parent (sent ++ rest) -> sent <> [] ->
      walks (remember h sent rest others outcome).

Definition counted h :=
  exists cuts, refinement facts (leaves h) cuts /\
    NoDup (multiples h) /\ incl (multiples h) cuts /\
    NoDup (individuals h) /\ incl (individuals h) facts.

Lemma isolate_sent sent rest others cuts :
  refinement facts ((sent ++ rest) :: others) cuts -> sent <> [] ->
  exists added, refinement facts (sent :: put_rest rest others) added /\ incl cuts added.
Proof.
  intros R N. destruct rest as [|x xs].
  - rewrite app_nil_r in R. exists cuts. split; [assumption|apply incl_refl].
  - exists ((sent ++ x :: xs) :: cuts). split.
    + eapply Branch; [exact R|reflexivity|exact N|discriminate].
    + apply incl_tl. apply incl_refl.
Qed.

Lemma walk_refines sent rest others cuts outcome :
  refinement facts ((sent ++ rest) :: others) cuts -> sent <> [] ->
  exists added, refinement facts (new_leaves sent rest others outcome) added /\
    incl cuts added /\ (2 <= length sent -> rejected outcome = true -> In sent added).
Proof.
  intros R N. destruct (@isolate_sent sent rest others cuts R N) as [more [T I]].
  unfold new_leaves. destruct (resolve sent outcome) eqn:E.
  - exists more. repeat split; auto. intros L A. rewrite (rejection_cuts sent outcome L A) in E.
    discriminate.
  - exists cuts. split; [exact R|]. split; [apply incl_refl|].
    intros L A. rewrite (rejection_cuts sent outcome L A) in E. discriminate.
  - exists more. repeat split; auto. intros L A. rewrite (rejection_cuts sent outcome L A) in E.
    discriminate.
  - exists (sent :: more). split.
    + apply narrowing_refines; [exact T|eapply no_narrow_at_bottom; eauto].
    + split; [apply incl_tl; exact I|intros; now left].
Qed.

Theorem history_counted h : walks h -> counted h.
Proof.
  intros W. induction W as [|h parent others sent rest outcome W IH B P N].
  - exists []. split; [constructor|]. cbn. repeat split; try constructor; intros x I; inversion I.
  - destruct IH as [cuts [R [M [I [U V]]]]].
    assert (A : refinement facts ((sent ++ rest) :: others) cuts).
    { eapply Regroup_inside; [eapply Reorder; [exact R|exact B]|exact P]. }
    destruct (@walk_refines sent rest others cuts outcome A N) as [added [T [J L]]].
    assert (K : incl (multiples h) added) by (eapply incl_tran; eauto).
    exists added. unfold remember. destruct (rejected outcome) eqn:E.
    + destruct sent as [|f [|g more]]; [contradiction| |].
      * assert (F0 : In f facts).
        { eapply Permutation_in; [apply Permutation_sym; exact (proj1 (partition_preserved A))|].
          now left. }
        destruct (in_dec eq_dec f (individuals h)) as [Y|Y]; cbn [multiples leaves individuals].
        -- auto 6.
        -- repeat split; auto; [constructor; assumption|now apply incl_cons].
      * cbn [multiples leaves individuals].
        assert (Fresh_cut : ~ In (f :: g :: more) (multiples h)).
        { intro Z. eapply (no_parent_rebuilt distinct A (I _ Z) (or_introl eq_refl)).
          apply incl_appl. apply incl_refl. }
        split; [exact T|]. split; [constructor; auto|].
        split; [apply incl_cons; [apply L; [cbn; lia|reflexivity]|exact K]|auto].
    + cbn [multiples leaves individuals]. auto 6.
Qed.

Theorem generation_refusal_bound h :
  walks h -> facts <> [] ->
  length (multiples h) + length (individuals h) <= 2 * length facts - 1.
Proof.
  intros H N. destruct (history_counted H) as [cuts [R [M [I [U V]]]]].
  eapply refused_batch_count; eauto.
Qed.

Theorem earlier_refusal_not_sendable h parent sent :
  walks h -> In parent (leaves h) -> incl sent parent ->
  forall old, In old (multiples h) -> ~ incl old sent.
Proof.
  intros W P I old H. destruct (history_counted W) as [cuts [T [_ [J _]]]].
  intro U. apply (no_parent_rebuilt distinct T (J _ H) P).
  eapply incl_tran; eauto.
Qed.
End WalkHistory.

(** Work in a pass. A missing origin denotes a fresh, unplaced pool.
    A placed singleton may still be Fresh when it first spoke alone.
    Reservations for in-flight items belong to the queue until settled.
    [credit] bounds all-quiet walks on unresolved items. The server
    has no such counter. *)
Section Flight.
Context {F : Type}.
Record item := Item { members : list F; origin : option chain }.
Definition previous o := match o with Some c => c | None => Fresh end.
Definition pinned (o : option chain) := match o with Some _ => true | None => false end.
Definition disposition_of xs o words :=
  decide_unanswered (@single F xs) (pinned o) (previous o) words.

Definition bottom xs o := @single F xs && pinned o.
Definition charge xs o words :=
  if bottom xs o || existsb has_word words then 0 else 1.

Record flight := Flight
  { queue : list item
  ; classified : list F
  ; quiet : list F
  ; places : list item
  ; credit : nat
  }.

Fixpoint flatten (q : list item) :=
  match q with [] => [] | b :: bs => members b ++ flatten bs end.
Definition returned s := classified s ++ quiet s ++ flatten (places s).
Definition due s := flatten (queue s) ++ returned s.
Fixpoint work (q : list item) :=
  match q with [] => 0 | b :: bs => weight (members b) + work bs end.

Inductive progress : flight -> flight -> Prop :=
  | CutFrame x y o later l q p n :
      x <> [] -> y <> [] ->
      progress (Flight (Item (x ++ y) o :: later) l q p n)
               (Flight (Item x o :: Item y o :: later) l q p n)
  | SplitBatch xs o later l q p n words c :
      xs <> [] -> disposition_of xs o words = Divide c ->
      progress (Flight (Item xs o :: later) l q p n)
               (Flight (Item (fst (halves xs)) (Some c) ::
                        Item (snd (halves xs)) (Some c) :: later) l q p n)
  | SaveAnswer xs o later l q p n :
      xs <> [] ->
      progress (Flight (Item xs o :: later) l q p n) (Flight later (xs ++ l) q p n)
  | WaitQuiet xs o later l q p n words :
      xs <> [] -> disposition_of xs o words = Wait_for_tick ->
      progress (Flight (Item xs o :: later) l q p (charge xs o words + n))
               (Flight later l (xs ++ q) p n)
  | SavePlace xs o later l q p n words :
      xs <> [] -> (disposition_of xs o words = Keep_single \/
                    disposition_of xs o words = Keep_place) ->
      progress (Flight (Item xs o :: later) l q p (charge xs o words + n))
               (Flight later l q (Item xs (Some (previous o)) :: p) n).

Lemma divide_facts xs o words c :
  xs <> [] -> disposition_of xs o words = Divide c ->
  2 <= length xs /\ c <> Fresh.
Proof.
  intros N D. unfold disposition_of in D.
  assert (B : single xs = false).
  { destruct (single xs); [|reflexivity].
    destruct (no_singleton_split (pinned o) (previous o) words); congruence. }
  split.
  - destruct xs as [|a [|b xs]]; [contradiction|discriminate|cbn; lia].
  - rewrite B in D. apply narrow_exact in D as [_ ->].
    unfold descend. destruct (previous o); try destruct (forallb _ _); discriminate.
Qed.

Theorem pass_preserves_due s t :
  progress s t -> Permutation (due s) (due t).
Proof.
  intro H. destruct H; unfold due, returned;
    cbn [queue classified quiet places flatten members].
  - now rewrite <- !app_assoc.
  - rewrite <- !app_assoc. now rewrite (app_assoc (fst _) (snd _)), ordered_split.
  - rewrite <- !app_assoc. apply Permutation_app_swap_app.
  - rewrite <- !app_assoc. rewrite (Permutation_app_swap_app xs (flatten later)).
    apply Permutation_app_head. apply Permutation_app_swap_app.
  - rewrite <- !app_assoc. rewrite (Permutation_app_swap_app xs (flatten later)).
    apply Permutation_app_head. rewrite (Permutation_app_swap_app xs l).
    apply Permutation_app_head. apply Permutation_app_swap_app.
Qed.

Theorem pass_work_decreases s t :
  progress s t -> work (queue t) < work (queue s).
Proof.
  intro H. destruct H; cbn [queue work members].
  - unfold weight. rewrite length_app. destruct x; [contradiction|].
    destruct y; [contradiction|]. cbn. lia.
  - rewrite (split_work xs (proj1 (@divide_facts xs o words c H H0))). lia.
  - unfold weight. destruct xs; [contradiction|]. cbn. lia.
  - unfold weight. destruct xs; [contradiction|]. cbn. lia.
  - unfold weight. destruct xs; [contradiction|]. cbn. lia.
Qed.

Inductive pass_prefix (initial : flight) : flight -> Prop :=
  | Open : pass_prefix initial initial
  | Advance s t : pass_prefix initial s -> progress s t -> pass_prefix initial t.

Theorem pass_prefix_inventory s t :
  pass_prefix s t -> Permutation (due s) (due t).
Proof.
  intro P. induction P; [reflexivity|].
  eapply Permutation_trans; [exact IHP|now apply pass_preserves_due].
Qed.

Theorem pass_settles_its_facts s t :
  pass_prefix s t -> queue t = [] -> Permutation (due s) (returned t).
Proof.
  intros P E. pose proof (pass_prefix_inventory P) as D. unfold due in D.
  rewrite E in D. exact D.
Qed.

Lemma in_flatten f xs :
  In f (flatten xs) <-> exists g, In g xs /\ In f (members g).
Proof.
  induction xs as [|b xs IH].
  - cbn. firstorder.
  - cbn. rewrite in_app_iff, IH. split.
    + intros [I|[g [J K]]]; [exists b|exists g]; auto.
    + intros [g [[E|J] K]]; [subst; auto|right; exists g; auto].
Qed.

Theorem completed_destinations s t f :
  pass_prefix s t -> queue t = [] -> In f (flatten (queue s)) ->
  In f (classified t) \/ In f (quiet t) \/
    exists g, In g (places t) /\ In f (members g).
Proof.
  intros H E I.
  assert (K : In f (returned t)).
  { eapply Permutation_in; [exact (pass_settles_its_facts H E)|].
    unfold due. apply in_or_app. now left. }
  unfold returned in K. now rewrite !in_app_iff, in_flatten in K.
Qed.

Theorem parked_excluded s t :
  NoDup (due s) -> pass_prefix s t ->
  NoDup (due t) /\ forall f, In f (returned t) -> ~ In f (flatten (queue t)).
Proof.
  intros N P. pose proof (Permutation_NoDup (pass_prefix_inventory P) N) as T.
  split; [assumption|]. intros f I J. exact (cross_disjoint _ _ T f J I).
Qed.

(** Weak system scheduling while a pass is active. The owner serializes
    walks, so no individual item needs its own fairness assumption. *)
Theorem fair_pass_ends (run : nat -> flight) :
  (forall i, run i = run (S i) \/ progress (run i) (run (S i))) ->
  (forall i, queue (run i) <> [] ->
     exists j, i <= j /\ progress (run j) (run (S j))) ->
  forall i, exists j, i <= j /\ queue (run j) = [] /\
     Permutation (due (run i)) (returned (run j)).
Proof.
  intros Steps Fair.
  assert (Path : forall i j, i <= j -> pass_prefix (run i) (run j)).
  { intros i j L. induction L; [constructor|].
    destruct (Steps m) as [E|P]; [now rewrite <- E|eapply Advance; eauto]. }
  assert (Bound : forall a b, pass_prefix a b -> work (queue b) <= work (queue a)).
  { intros a b P. induction P; [lia|].
    pose proof (pass_work_decreases H). lia. }
  assert (Ends : forall n i, work (queue (run i)) <= n ->
         exists j, i <= j /\ queue (run j) = []).
  { induction n as [|n IH]; intros i W; destruct (queue (run i)) eqn:E.
    - exists i; auto.
    - destruct (Fair i ltac:(rewrite E; discriminate)) as [k [L H]].
      pose proof (Bound _ _ (Path i k L)). pose proof (pass_work_decreases H).
      rewrite E in *. lia.
    - exists i; auto.
    - destruct (Fair i ltac:(rewrite E; discriminate)) as [k [L H]].
      pose proof (Bound _ _ (Path i k L)). pose proof (pass_work_decreases H).
      rewrite E in *. destruct (IH (S k) ltac:(lia)) as [j [K T]].
      exists j. split; auto. lia. }
  intros i. destruct (Ends _ i (Nat.le_refl _)) as [j [L E]].
  exists j. repeat split; auto. exact (pass_settles_its_facts (Path i j L) E).
Qed.


(** A fresh pool pays two per member. A narrowed group has already
    spent one unit. A placed singleton is at the bottom even when some
    slots remain eligible. Frame cuts cost no credit. *)
Definition burden xs o :=
  if bottom xs o then 0 else
  match previous o with Fresh => 2 * length xs | _ => weight xs end.

Fixpoint load (groups : list item) :=
  match groups with
  | [] => 0
  | b :: bs => burden (members b) (origin b) + load bs
  end.

Definition potential s :=
  credit s + load (queue s) + 2 * length (quiet s) + load (places s).

Lemma cut_burden xs ys o :
  xs <> [] -> ys <> [] -> burden xs o + burden ys o <= burden (xs ++ ys) o.
Proof.
  intros A B. assert (M : single (xs ++ ys) = false).
  { destruct xs as [|a [|b xs]]; [contradiction|destruct ys; [contradiction|auto]|auto]. }
  unfold burden, bottom, weight. rewrite M. cbn [andb]. rewrite length_app.
  assert (length xs > 0) by (destruct xs; [contradiction|cbn; lia]).
  assert (length ys > 0) by (destruct ys; [contradiction|cbn; lia]).
  destruct (single xs && _), (single ys && _), (previous o); lia.
Qed.

Lemma split_burden xs o words c :
  xs <> [] -> disposition_of xs o words = Divide c ->
  burden (fst (halves xs)) (Some c) + burden (snd (halves xs)) (Some c)
  < burden xs o.
Proof.
  intros N E. destruct (@divide_facts xs o words c N E) as [L C].
  pose proof (split_work xs L) as W.
  assert (S : single xs = false) by
    (destruct xs as [|a [|b xs]]; cbn in *; [lia|lia|auto]).
  unfold burden, bottom. rewrite S. cbn [andb previous].
  assert (weight xs <= 2 * length xs) by (unfold weight; lia).
  destruct c; [contradiction| |]; destruct (previous o),
    (single (fst _) && _), (single (snd _) && _); lia.
Qed.

Lemma quiet_burden xs o words :
  disposition_of xs o words = Wait_for_tick ->
  2 * length xs < burden xs o + charge xs o words.
Proof.
  unfold disposition_of. rewrite tick_only_when_fresh. intros [P [W S]].
  assert (B : bottom xs o = false).
  { unfold bottom. destruct (single xs); [rewrite S; auto|auto]. }
  unfold burden, charge. rewrite B, W, P. cbn [orb]. lia.
Qed.

Lemma place_burden xs o words :
  xs <> [] -> (disposition_of xs o words = Keep_single \/
               disposition_of xs o words = Keep_place) ->
  burden xs (Some (previous o)) <= burden xs o + charge xs o words /\
  (burden xs (Some (previous o)) < burden xs o + charge xs o words \/ burden xs o = 0).
Proof.
  intros N E.
  destruct (single xs) eqn:S.
  - unfold burden, bottom. rewrite S. cbn [andb pinned]. lia.
  - assert (W : existsb has_word words = false).
    { unfold disposition_of in E. rewrite S in E.
      destruct (existsb has_word words) eqn:H; [|reflexivity].
      rewrite (proj2 (narrow_exact _ _ _ (descend (previous o) words)) (conj H eq_refl)) in E.
      intuition discriminate. }
    unfold burden, charge, bottom. rewrite S, W. cbn [andb orb previous]. lia.
Qed.

Theorem walk_descent s t :
  progress s t -> potential t <= potential s /\
    (potential t < potential s \/ load (queue s) <= load (queue t)).
Proof.
  intro H. destruct H; unfold potential;
    cbn [credit queue load members origin places quiet].
  - pose proof (@cut_burden x y o H H0). lia.
  - pose proof (@split_burden xs o words c H H0). lia.
  - lia.
  - pose proof (@quiet_burden xs o words H0). rewrite length_app. lia.
  - pose proof (@place_burden xs o words H H0). lia.
Qed.

Theorem pass_descent s t :
  pass_prefix s t -> queue t = [] -> 0 < load (queue s) ->
  potential t < potential s.
Proof.
  intros P E U. assert (D : potential t < potential s \/
                       (potential t = potential s /\ load (queue s) <= load (queue t))).
  { clear E. induction P; [auto|]. pose proof (walk_descent H). lia. }
  rewrite E in D. cbn [load] in D. lia.
Qed.

(** A failed walk without a word calls every eligible slot. Each
    unresolved batch can draw on a nonmute slot. A refusal veto on
    that slot is possible only after reaching an isolated singleton.
    Thus the ghost account consumes no more than the number of actual
    silences by nonmute slots, with no assumption on mute slots. *)
Theorem silence_charge Slot xs o (heard : list (Slot * word)) (mute : Slot -> bool) :
  (bottom xs o = false -> exists s w, In (s, w) heard /\ mute s = false) ->
  charge xs o (map snd heard) <=
    length (filter (fun v => negb (mute (fst v)) && negb (has_word (snd v))) heard).
Proof.
  intros Eligible. unfold charge.
  destruct (bottom xs o) eqn:B; [apply Nat.le_0_l|].
  destruct (existsb has_word (map snd heard)) eqn:W; [apply Nat.le_0_l|].
  destruct (Eligible eq_refl) as [s [w [I M]]].
  assert (Q : has_word w = false).
  { destruct (has_word w) eqn:D; [|reflexivity]. exfalso.
    enough (existsb has_word (map snd heard) = true) by congruence.
    apply existsb_exists. exists w. split; [|exact D].
    apply in_map_iff. exists (s, w). auto. }
  assert (V : In (s, w)
         (filter (fun v => negb (mute (fst v)) && negb (has_word (snd v))) heard)).
  { apply filter_In. split; [exact I|cbn; now rewrite M,Q]. }
  destruct (filter _ _); [contradiction|cbn; lia].
Qed.

Record idle := Idle
  { new_facts : list F
  ; ledger : list F
  ; sleeping : list F
  ; waiting : list item
  ; remaining : nat
  }.

Definition inventory i := new_facts i ++ ledger i ++ sleeping i ++ flatten (waiting i).
Definition unsettled i := 2 * length (new_facts i) + 2 * length (sleeping i) + load (waiting i).
Definition distance i := unsettled i + remaining i.
Definition idle_after s := Idle [] (classified s) (quiet s) (places s) (credit s).
Definition pool xs back := match xs with [] => back | _ => Item xs None :: back end.

(** Project out empty commit wakes. A tick takes all still unresolved
    groups, plus any retried singletons, in pending order. Only isolated
    singletons whose slots have all refused may be left behind. *)
Inductive start_pass : idle -> flight -> Prop :=
  | OnCommit xs done q p n :
      xs <> [] ->
      start_pass (Idle xs done q p n) (Flight (pool xs []) done q p n)
  | OnTick xs done q p n fresh back skipped :
      Permutation (xs ++ q) fresh ->
      Permutation p (back ++ skipped) -> load skipped = 0 ->
      start_pass (Idle xs done q p n) (Flight (pool fresh back) done [] skipped n).

Lemma pool_load xs back : load (pool xs back) = 2 * length xs + load back.
Proof.
  destruct xs; [reflexivity|]. cbn [pool load members origin].
  unfold burden, bottom. now rewrite andb_false_r.
Qed.

Lemma load_app xs ys : load (xs ++ ys) = load xs + load ys.
Proof. induction xs; cbn; lia. Qed.

Lemma load_permutation xs ys : Permutation xs ys -> load xs = load ys.
Proof. intro P. induction P; cbn [load]; lia. Qed.

Theorem wake_covers_work i s :
  start_pass i s -> potential s = distance i /\
    (0 < unsettled i -> 0 < load (queue s)).
Proof.
  intros B. destruct B; unfold distance, unsettled, potential;
    cbn [credit queue quiet places waiting new_facts sleeping remaining]; rewrite pool_load.
  - destruct xs; [contradiction|]. cbn [length load]. lia.
  - rewrite <- (Permutation_length H), length_app, (load_permutation H0), load_app.
    cbn [length]. lia.
Qed.

Lemma flatten_pool xs back : flatten (pool xs back) = xs ++ flatten back.
Proof. now destruct xs. Qed.

Lemma flatten_app xs ys : flatten (xs ++ ys) = flatten xs ++ flatten ys.
Proof. induction xs; cbn [app flatten]; [auto|]. now rewrite IHxs, app_assoc. Qed.

Lemma flatten_permutation xs ys :
  Permutation xs ys -> Permutation (flatten xs) (flatten ys).
Proof.
  intro P. induction P; cbn [flatten].
  - reflexivity.
  - now apply Permutation_app_head.
  - apply Permutation_app_swap_app.
  - eapply Permutation_trans; eauto.
Qed.

Theorem wake_inventory i s : start_pass i s -> Permutation (inventory i) (due s).
Proof.
  intro H. destruct H; unfold inventory, due, returned;
    cbn [queue quiet classified places waiting new_facts ledger sleeping]; rewrite flatten_pool.
  - cbn [flatten]. now rewrite app_nil_r.
  - rewrite (flatten_permutation H0), flatten_app, (Permutation_app_swap_app done q).
    rewrite (Permutation_app_swap_app done (flatten back)), (app_assoc xs q), H.
    cbn [app]. now rewrite <- !app_assoc.
Qed.

Inductive episode : idle -> idle -> Prop :=
  | Full_pass i s t : start_pass i s -> pass_prefix s t -> queue t = [] ->
      episode i (idle_after t).

Theorem episode_progress i j :
  episode i j -> Permutation (inventory i) (inventory j) /\
     (0 < unsettled i -> distance j < distance i).
Proof.
  intro Ep. destruct Ep as [i s t B P E]. split.
  - eapply Permutation_trans; [exact (wake_inventory B)|exact (pass_settles_its_facts P E)].
  - intros U. destruct (wake_covers_work B) as [D Q].
    pose proof (pass_descent P E (Q U)) as L.
    rewrite <- D. unfold distance, unsettled, idle_after.
    unfold potential at 1 in L. rewrite E in L.
    cbn [load new_facts sleeping waiting remaining length] in *. lia.
Qed.

Definition settled_at i f :=
  In f (ledger i) \/ exists o, In (Item [f] (Some o)) (waiting i).

Lemma load_zero groups :
  load groups = 0 -> forall f, In f (flatten groups) ->
    exists o, In (Item [f] (Some o)) groups.
Proof.
  induction groups as [|[xs o] rest IH]; cbn [load flatten members origin].
  - contradiction.
  - intros L f I. apply in_app_or in I as [X|X].
    + assert (B : burden xs o = 0) by lia.
      destruct xs as [|a [|b xs]]; [contradiction| |].
      * destruct X as [E|X]; [subst a|contradiction].
        destruct o as [c|]; [exists c; now left|discriminate].
      * destruct o as [[| |]|]; discriminate.
    + destruct (IH ltac:(lia) _ X) as [c C]. exists c. now right.
Qed.

Theorem zero_settles_all i :
  unsettled i = 0 -> forall f, In f (inventory i) -> settled_at i f.
Proof.
  unfold unsettled, inventory, settled_at. intros U f I.
  assert (N : new_facts i = []) by (apply length_zero_iff_nil; lia).
  assert (Q : sleeping i = []) by (apply length_zero_iff_nil; lia).
  rewrite N,Q in I. cbn in I. apply in_app_or in I as [K|K].
  - now left.
  - right. apply load_zero; [lia|exact K].
Qed.

(** A lane-wide hold or host interruption leaves reservations intact.
    Unsent fresh members return to the pool they came from. A reset
    discards every reservation, including an in-flight one. Both retain
    exactly the answers which reached the ledger before interruption. *)
Fixpoint restore_pool (was_quiet : F -> bool) (xs : list F) (i : idle) :=
  match xs with
  | [] => i
  | x :: rest =>
      let r := restore_pool was_quiet rest i in
      let n := new_facts r in
      let q := sleeping r in
      if was_quiet x then Idle n (ledger r) (x :: q) (waiting r) (remaining r)
      else Idle (x :: n) (ledger r) q (waiting r) (remaining r)
  end.

Fixpoint restore_queue was_quiet (bs : list item) i :=
  match bs with
  | [] => i
  | Item xs None :: rest =>
      restore_pool was_quiet xs (restore_queue was_quiet rest i)
  | b :: rest =>
      let r := restore_queue was_quiet rest i in
      Idle (new_facts r) (ledger r) (sleeping r) (b :: waiting r) (remaining r)
  end.

Lemma restore_pool_inventory w xs i :
  Permutation (xs ++ inventory i) (inventory (restore_pool w xs i)).
Proof.
  induction xs as [|x xs IH]; [reflexivity|].
  cbn [app restore_pool]. eapply Permutation_trans; [apply perm_skip; exact IH|].
  destruct (w x); [|reflexivity]. unfold inventory.
  cbn [new_facts ledger sleeping waiting].
  rewrite (Permutation_middle (new_facts _)).
  apply Permutation_app_head. apply Permutation_middle.
Qed.

Lemma restore_queue_inventory w bs i :
  Permutation (flatten bs ++ inventory i) (inventory (restore_queue w bs i)).
Proof.
  induction bs as [|[xs [c|]] bs IH]; [reflexivity| |];
    cbn [flatten restore_queue members]; rewrite <- app_assoc;
    eapply Permutation_trans; [apply Permutation_app_head; exact IH| |apply Permutation_app_head; exact IH|].
  - unfold inventory. cbn [new_facts ledger sleeping waiting flatten members].
    rewrite (Permutation_app_swap_app xs (new_facts _)). apply Permutation_app_head.
    rewrite (Permutation_app_swap_app xs (ledger _)). apply Permutation_app_head.
    apply Permutation_app_swap_app.
  - apply restore_pool_inventory.
Qed.

Definition paused w t := restore_queue w (queue t) (idle_after t).
Definition restarted t :=
  Idle (flatten (queue t) ++ quiet t ++ flatten (places t)) (classified t) [] [] (credit t).

Theorem interrupt_inventory i s t w :
  start_pass i s -> pass_prefix s t ->
  Permutation (inventory i) (inventory (paused w t)) /\
  Permutation (inventory i) (inventory (restarted t)) /\
  ledger (restarted t) = classified t /\ sleeping (restarted t) = [] /\ waiting (restarted t) = [].
Proof.
  intros B P. pose proof (Permutation_trans (wake_inventory B) (pass_prefix_inventory P)) as I.
  split.
  - eapply Permutation_trans; [exact I|]. exact (restore_queue_inventory w (queue t) (idle_after t)).
  - split; [|auto]. eapply Permutation_trans; [exact I|].
    unfold restarted, inventory, due, returned.
    cbn [new_facts ledger sleeping waiting flatten app].
    rewrite app_nil_r, <- app_assoc. apply Permutation_app_head. apply Permutation_app_comm.
Qed.

(** Episodes are complete passes. [fair_pass_ends] justifies this
    projection under weak scheduling of the one owner. [fuel] bounds
    future arrivals, resets and interruptions together. It need not be known by the
    owner. Neither the position of a fact nor its next visit is assumed. *)
Inductive activity : idle -> nat -> idle -> nat -> Prop :=
  | RunPass i j fuel : episode i j -> activity i fuel j fuel
  | Arrive i f fuel : ~ In f (inventory i) ->
      activity i (S fuel)
        (Idle (new_facts i ++ [f]) (ledger i) (sleeping i) (waiting i) (remaining i)) fuel
  | Change_generation i xs fuel :
      Permutation (new_facts i ++ sleeping i ++ flatten (waiting i)) xs ->
      activity i (S fuel) (Idle xs (ledger i) [] [] (remaining i)) fuel
  | Interrupted i s t w fuel : start_pass i s -> pass_prefix s t ->
      (forall f, w f = true <-> In f (sleeping i)) ->
      activity i (S fuel) (paused w t) fuel
  | Reset_during_pass i s t xs fuel : start_pass i s -> pass_prefix s t ->
      Permutation (new_facts (restarted t)) xs ->
      activity i (S fuel) (Idle xs (classified t) [] [] (credit t)) fuel.

Theorem keeps_arrivals i a j b :
  activity i a j b -> incl (inventory i) (inventory j).
Proof.
  intro A. destruct A; intros x I.
  - eapply Permutation_in; [exact (proj1 (episode_progress H))|exact I].
  - unfold inventory in *. cbn [new_facts ledger sleeping waiting].
    rewrite <- app_assoc. apply in_app_or in I. apply in_or_app.
    destruct I as [I|I]; [now left|right; now right].
  - unfold inventory in *. cbn [new_facts ledger sleeping waiting flatten app].
    rewrite app_nil_r. rewrite <- H. rewrite <- !app_assoc.
    rewrite (Permutation_app_comm (ledger i) (sleeping i ++ flatten (waiting i))) in I.
    now rewrite <- !app_assoc in I.
  - eapply Permutation_in; [exact (proj1 (interrupt_inventory w H H0))|exact I].
  - eapply Permutation_in; [|exact I].
    eapply Permutation_trans;
      [exact (proj1 (proj2 (interrupt_inventory (fun _ => false) H H0)))|].
    apply Permutation_app_tail. exact H1.
Qed.

Lemma activity_decreases i a j b :
  activity i a j b -> 0 < unsettled i ->
  b < a \/ (b = a /\ distance j < distance i).
Proof.
  intros K U. destruct K; [right; split; [auto|apply (proj2 (episode_progress H)); auto]|lia|lia|lia|lia].
Qed.

Theorem system_settles (run : nat -> idle) (fuel : nat -> nat) :
  (forall i, (run i = run (S i) /\ fuel i = fuel (S i)) \/
      activity (run i) (fuel i) (run (S i)) (fuel (S i))) ->
  (forall i, 0 < unsettled (run i) ->
     exists j, i <= j /\ activity (run j) (fuel j) (run (S j)) (fuel (S j))) ->
  forall i f, In f (inventory (run i)) -> exists j, i <= j /\ settled_at (run j) f.
Proof.
  intros Steps Fair.
  assert (First : forall i, 0 < unsettled (run i) ->
    exists j, i < j /\ activity (run i) (fuel i) (run j) (fuel j)).
  { intros i U. destruct (Fair i U) as [k [L A]].
    assert (P : (run i = run k /\ fuel i = fuel k) \/
                exists j, i < j /\ activity (run i) (fuel i) (run j) (fuel j)).
    { clear A. induction L; [auto|].
      destruct IHL as [[R F0]|D]; [|auto].
      destruct (Steps m) as [[R' F']|J].
      - left. split; congruence.
      - right. exists (S m). rewrite R,F0. split; [lia|exact J]. }
    destruct P as [[R F0]|D]; [|exact D].
    exists (S k). rewrite R,F0. split; [lia|exact A]. }
  assert (Finish : forall a d i, fuel i <= a -> distance (run i) <= d ->
           exists j, i <= j /\ unsettled (run j) = 0).
  { intro a. induction a using lt_wf_ind. intro d. induction d using lt_wf_ind.
    intros i A D. destruct (Nat.eq_dec (unsettled (run i)) 0) as [Z|U]; [exists i; auto|].
    destruct (First i ltac:(lia)) as [k [L K]].
    assert (Dec : fuel k < fuel i \/
           (fuel k = fuel i /\ distance (run k) < distance (run i))).
    { apply (activity_decreases K). lia. }
    destruct Dec as [X|[X Y]].
    - destruct (H (fuel k) ltac:(lia) _ k (Nat.le_refl _) (Nat.le_refl _)) as [j [J E]].
      exists j; split; [lia|exact E].
    - destruct (H0 (distance (run k)) ltac:(lia) k ltac:(lia) (Nat.le_refl _)) as [j [J E]].
      exists j; split; [lia|exact E]. }
  intros i f I. destruct (Finish _ _ i (Nat.le_refl _) (Nat.le_refl _)) as [j [L E]].
  exists j. split; [exact L|apply zero_settles_all; [exact E|]].
  clear E. induction L; [exact I|].
  destruct (Steps m) as [[R _]|A]; [now rewrite <- R|eapply keeps_arrivals; eauto].
Qed.

Lemma restore_pool_keeps_quiet w xs i f :
  In f (sleeping (restore_pool w xs i)) <->
    In f (sleeping i) \/ (In f xs /\ w f = true).
Proof.
  induction xs as [|x xs IH]; [cbn; tauto|].
  cbn [restore_pool In]. destruct (w x) eqn:E; cbn [sleeping In]; rewrite IH;
    split; intros H; intuition (subst; auto; congruence).
Qed.

Theorem pause_retains_unasked_quiet i s t w f xs :
  start_pass i s -> pass_prefix s t ->
  (forall x, w x = true <-> In x (sleeping i)) ->
  In (Item xs None) (queue t) -> In f xs -> In f (sleeping i) ->
  In f (sleeping (paused w t)).
Proof.
  intros B P W I X Q. unfold paused. clear B P.
  generalize (idle_after t). revert I. generalize (queue t).
  intros bs. induction bs as [|[ys [c|]] bs IH]; intros I r; [contradiction| |].
  - destruct I as [E|I]; [discriminate|apply IH; auto].
  - cbn [restore_queue]. apply restore_pool_keeps_quiet.
    destruct I as [E|I]; [inversion E; subst; right; split; [auto|now apply W]|left; auto].
Qed.

(** A fresh quiet prefix can rejoin a subsequent arrival on a tick.
    The same run can then isolate a refused fact and record its sibling. *)
Theorem quiet_then_poison a b n :
  episode (Idle [a] [] [] [] (S n)) (Idle [] [] [a] [] n) /\
  episode (Idle [b] [] [a] [] n) (Idle [] [b] [] [Item [a] (Some Other)] n).
Proof.
  split.
  - change (episode (Idle [a] [] [] [] (S n)) (idle_after (Flight [] [] [a] [] n))).
    eapply Full_pass; [apply OnCommit; discriminate| |reflexivity].
    eapply Advance; [apply Open|]. apply (@WaitQuiet [a] None [] [] [] [] n [Quiet]);
      [discriminate|reflexivity].
  - change (episode (Idle [b] [] [a] [] n) (idle_after (Flight [] [b] [] [Item [a] (Some Other)] n))).
    eapply Full_pass with (s := Flight (pool [a;b] []) [] [] [] n).
    + eapply OnTick; [apply perm_swap|reflexivity|reflexivity].
    + eapply Advance; [eapply Advance; [eapply Advance; [constructor|]|]|].
      * apply (@SplitBatch [a;b] None [] [] [] [] n [Unsized] Other);
          [discriminate|reflexivity].
      * apply (@SavePlace [a] (Some Other) [Item [b] (Some Other)] [] [] [] n [Unsized]);
          [discriminate|left; reflexivity].
      * apply SaveAnswer. discriminate.
    + reflexivity.
Qed.
End Flight.

(** Projection on one live fact in one generation. A confirmed removal,
    an answer or a reset ends this projection. A read failure leaves it
    untouched. Multi-fact failures do not supply singleton vetoes.
    An unplaced fact may be sent alone after the frame shortens a larger
    request, whose slots were chosen before that cut. *)
Section LiveSlots.
Context {Slot : Type}.
Variable eqb : Slot -> Slot -> bool.
Hypothesis eqb_spec : forall x y, eqb x y = true <-> x = y.
Variable lane : list Slot.

Record at_fact := AtFact
  { alone : bool
  ; marked : Slot -> bool
  ; attempts : list (list (Slot * word))
  }.

Definition candidates h :=
  if alone h then free_for_walk (marked h) lane else lane.

Definition reported h (reply : Slot -> word) :=
  map (fun s => (s, reply s)) (candidates h).

Definition after_attempt h prior reply :=
  let v := reported h reply in
  match decide_unanswered true (alone h) prior (map snd v) with
  | Keep_single =>
      AtFact true (fun s => marked h s || existsb (eqb s) (refusal_marks v))
             (v :: attempts h)
  | Wait_for_tick | Keep_place | Divide _ =>
      AtFact (alone h) (marked h) (v :: attempts h)
  end.

Inductive live : at_fact -> Prop :=
  | First_fact : live (AtFact false (fun _ => false) [])
  | Child h : live h -> live (AtFact true (marked h) (attempts h))
  | Attempt h prior reply : live h -> live (after_attempt h prior reply).

Definition denied h s :=
  exists v, In v (attempts h) /\ (In (s, Sized) v \/ In (s, Unsized) v).

Lemma marks_match v s :
  existsb (eqb s) (refusal_marks v) = true <->
  In (s, Sized) v \/ In (s, Unsized) v.
Proof.
  rewrite <- mark_provenance, existsb_exists. split.
  - intros [t [I E]]. apply eqb_spec in E. now subst.
  - intro I. exists s. split; [exact I|apply eqb_spec; reflexivity].
Qed.

Lemma mark_means_spoke (v : list (Slot * word)) s :
  In (s, Sized) v \/ In (s, Unsized) v -> existsb has_word (map snd v) = true.
Proof.
  intros [I|I]; apply heard_exact; [exists Sized|exists Unsized];
    split; try discriminate; apply in_map_iff; [exists (s, Sized)|exists (s, Unsized)]; auto.
Qed.

Theorem live_marks h : live h ->
  forall s, (marked h s = true <-> denied h s) /\ (marked h s = true -> alone h = true).
Proof.
  intro L. induction L; intros s; unfold denied in *; cbn [marked attempts alone].
  - split; [split; [discriminate|intros [v [I _]]; inversion I]|discriminate].
  - specialize (IHL s). tauto.
  - specialize (IHL s). unfold after_attempt.
    remember (reported h reply) as v.
    destruct (no_singleton_split (alone h) prior (map snd v)) as [K|Q].
    + rewrite K. cbn [marked attempts alone]. rewrite orb_true_iff, marks_match.
      split; [|auto]. split.
      * intros [M|M].
        -- destruct (proj1 (proj1 IHL) M) as [p [I R]]. exists p. split; [now right|auto].
        -- exists v. split; [now left|auto].
      * intros [p [[E|I] R]]; [subst; auto|left; apply (proj2 (proj1 IHL)); exists p; auto].
    + rewrite Q. cbn [marked attempts alone]. split; [|tauto].
      split.
      * intro M. destruct (proj1 (proj1 IHL) M) as [p [I R]].
        exists p. split; [now right|auto].
      * intros [p [[E|I] R]].
        -- subst p. apply tick_only_when_fresh in Q as [_ [W _]].
           pose proof (mark_means_spoke v s R). congruence.
        -- apply (proj2 (proj1 IHL)). exists p. auto.
Qed.

Theorem every_next_call h s :
  live h -> (In s (candidates h) <-> In s lane /\ ~ denied h s).
Proof.
  intro L. destruct (live_marks L s) as [K A].
  unfold candidates. destruct (alone h).
  - rewrite eligible_exact. destruct (marked h s); intuition discriminate.
  - destruct (marked h s); intuition discriminate.
Qed.

Theorem never_retry_a_denied_slot h s :
  live h -> denied h s -> alone h = true /\ ~ In s (candidates h).
Proof.
  intros H D. split.
  - destruct (live_marks H s) as [R A]. tauto.
  - rewrite every_next_call; [tauto|assumption].
Qed.

Theorem set_aside_has_all_witnesses h :
  live h -> (all_refused (marked h) lane = true <->
            lane <> [] /\ forall s, In s lane -> denied h s).
Proof.
  intro H. rewrite set_aside_exact. split; intros [N K]; split; auto; intros s I;
    apply (proj1 (live_marks H s)); auto.
Qed.

Theorem unresolved_has_full_lane h :
  live h -> alone h = false -> candidates h = lane /\ forall s, ~ denied h s.
Proof.
  intros L A. split; [unfold candidates; now rewrite A|].
  intros s D. pose proof (never_retry_a_denied_slot L D) as [K _]. congruence.
Qed.
End LiveSlots.

(** A walk with only the slots still eligible for one fact cannot
    certify that all other work should wait. A slot not consulted in
    that walk needs independent lane-wide evidence of rest. *)
Definition lane_at_rest {Slot} (exhausted held : Slot -> bool) (slots : list Slot) :=
  match slots with
  | [] => false
  | _ => forallb (fun s => exhausted s || held s) slots
  end.

Theorem lane_rest_exact Slot (exhausted held : Slot -> bool) slots :
  lane_at_rest exhausted held slots = true <->
  slots <> [] /\ forall s, In s slots -> exhausted s = true \/ held s = true.
Proof.
  destruct slots as [|s rest]; [cbn; intuition discriminate|].
  unfold lane_at_rest. rewrite forallb_forall. split.
  - intro H. split; [discriminate|intros t I; apply orb_true_iff; auto].
  - intros [_ H] t I. apply orb_true_iff. auto.
Qed.

Theorem ready_sibling_continues Slot (exhausted held : Slot -> bool) slots s :
  In s slots -> exhausted s = false -> held s = false ->
  lane_at_rest exhausted held slots = false.
Proof.
  intros I A B. destruct (lane_at_rest _ _ _) eqn:E; [|reflexivity].
  apply lane_rest_exact in E as [_ E]. destruct (E _ I); congruence.
Qed.

(** Replacing a split by a return of the refused parent admits an
    infinite fair retry with no Quiet slot and no settled member. *)
Definition resent :=
  Idle [] [] [] [Item [0;1] (Some Other)] 0.

Definition return_parent i j :=
  exists s, start_pass i s /\ queue s = [Item [0;1] (Some Other)] /\
    rejected (Unanswered true Other [Unsized]) = true /\
    j = Idle [] (classified s) (quiet s) (queue s ++ places s) (credit s).

Theorem resend_loses_progress :
  exists run : nat -> idle, (forall n, return_parent (run n) (run (S n))) /\
  (forall n, In 0 (inventory (run n)) /\ ~ settled_at (run n) 0) /\
  ~ episode (run 0) (run 1).
Proof.
  exists (fun _ => resent). split.
  - intro n. exists (Flight [Item [0;1] (Some Other)] [] [] [] 0).
    split; [|repeat split].
    apply (@OnTick nat [] [] [] [Item [0;1] (Some Other)] 0 [] [Item [0;1] (Some Other)] []);
      reflexivity.
  - split.
    + intro n. split; [now left|]. cbn. intros [I|[o [E|I]]]; [contradiction|discriminate|contradiction].
    + intro E. apply (Nat.lt_irrefl (distance resent)).
      apply (proj2 (episode_progress E)). cbn. lia.
Qed.

Theorem one_slot_then_all :
  let lane := [0;1] in
  let first := @AtFact nat false (fun _ => false) [] in
  let next := after_attempt Nat.eqb lane first Fresh
                 (fun s => if s =? 0 then Sized else Quiet) in
  let last := after_attempt Nat.eqb lane next Fresh (fun _ => Unsized) in
  candidates lane next = [1] /\ all_refused (marked next) lane = false /\
  candidates lane last = [] /\ all_refused (marked last) lane = true /\
  live Nat.eqb lane last.
Proof.
  cbn zeta. repeat split; [apply Attempt; apply Attempt; constructor].
Qed.
