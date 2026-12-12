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

From Coq Require Import Sorting.Permutation.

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

(** A pass assigns each due fact to the ledger, a quiet retry or an
    isolated place. Persisted reservations for the active queue are
    recovery metadata, not a second copy of the work. *)
Section Flight.
Context {F : Type}.
Inductive result := Recorded | Waiting_for_tick | Isolated.
Record flight := Flight
  { queue : list (list F)
  ; returned : list (F * result)
  }.

Definition due s := map fst (returned s) ++ concat (queue s).
Fixpoint work (q : list (list F)) :=
  match q with [] => 0 | x :: xs => weight x + work xs end.

Inductive progress : flight -> flight -> Prop :=
  | CutFrame x y later done :
      x <> [] -> y <> [] ->
      progress (Flight ((x ++ y) :: later) done)
               (Flight (x :: y :: later) done)
  | SplitBatch batch later done :
      2 <= length batch ->
      progress (Flight (batch :: later) done)
               (Flight (fst (halves batch) :: snd (halves batch) :: later) done)
  | Finish batch later done outcome :
      batch <> [] ->
      progress (Flight (batch :: later) done)
               (Flight later (done ++ map (fun fact => (fact, outcome)) batch)).

Lemma batch_tags batch (outcome : result) :
  map fst (map (fun fact : F => (fact, outcome)) batch) = batch.
Proof. induction batch; cbn; congruence. Qed.

Theorem pass_preserves_due s t :
  progress s t -> due s = due t.
Proof.
  intro H. destruct H; unfold due; cbn [returned queue concat].
  - f_equal. now rewrite app_assoc.
  - f_equal. now rewrite app_assoc, ordered_split.
  - now rewrite map_app, batch_tags, app_assoc.
Qed.

Theorem pass_work_decreases s t :
  progress s t -> work (queue t) < work (queue s).
Proof.
  intro H. destruct H; cbn [queue work].
  - unfold weight. rewrite length_app. destruct x; [contradiction|].
    destruct y; [contradiction|]. cbn. lia.
  - rewrite (split_work batch H). lia.
  - unfold weight. destruct batch; [contradiction|]. cbn. lia.
Qed.

Inductive pass_prefix (initial : flight) : flight -> Prop :=
  | Open : pass_prefix initial initial
  | Advance s t : pass_prefix initial s -> progress s t -> pass_prefix initial t.

Theorem pass_settles_its_facts s t :
  pass_prefix s t -> queue t = [] -> due s = map fst (returned t).
Proof.
  intros P E. assert (due s = due t) as D.
  { clear E. induction P; [reflexivity|]. rewrite IHP. now apply pass_preserves_due. }
  rewrite D. unfold due. rewrite E. cbn. apply app_nil_r.
Qed.

(** A scheduler may stutter (other work, I/O, a slot walk). A pass with
    work left cannot remain at exactly that queue forever. *)
Theorem fair_pass_ends (run : nat -> flight) :
  (forall i, run i = run (S i) \/ progress (run i) (run (S i))) ->
  (forall i, queue (run i) <> [] ->
     exists j, i <= j /\ progress (run j) (run (S j))) ->
  forall i, exists j, i <= j /\ queue (run j) = [] /\
     due (run i) = map fst (returned (run j)).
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
End Flight.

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
  | Place batch => batch <> [] /\ incl batch (question o)
  | Retry f => answered o = false /\ In f (question o)
  | Size n => answered o = true /\ n = length (question o) /\
              ancestry (lineage o) Sized_only
  end.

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

(** Any earlier notes may be discarded at reconciliation. A new note
    must have a witness in this particular walk, including actual refusal
    votes for an individual fact. *)
Inductive journal : knowledge -> knowledge -> Prop :=
  | Restart m : journal m (reset m)
  | Reconcile m kept : incl kept (held m) ->
      journal m (Knowledge (generation m) (S (revision m)) (observed m) kept)
  | Record_walk m issued closed o retained learned :
      may_publish Nat.eqb closed issued (revision m) = true ->
      incl retained (held m) -> Forall (supports o) learned ->
      journal m (Knowledge (generation m) (S (revision m))
                 ((generation m, o) :: observed m) (learned ++ retained))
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
  - intros x I. apply H. auto.
  - intros x I. apply in_app_or in I as [L|R].
    + exists o. split; [now left|]. rewrite Forall_forall in H2. auto.
    + destruct (H x (H1 x R)) as [prior [V W]]. exists prior. split; [now right|auto].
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
