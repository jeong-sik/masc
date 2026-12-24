(** Which names a JSON object may carry. A decoder states the names it
    requires and the names it also takes. The object is accepted when it
    carries every required name, no other name, and no name twice.

    A refusal carries every name that is wrong, of all three kinds, so one
    answer is enough to repair the object: a renamed field shows as one
    unknown and one missing name. Each kind walks the object once per stated
    name, so a body that repeats one key many times costs its length times
    the statement and no more. *)
From Stdlib Require Import List Bool Permutation.
Import ListNotations.
Set Implicit Arguments.

Section Names.
Context {A : Type}.
Variable eqb : A -> A -> bool.

Inductive verdict :=
| Exact
| Mismatch (unknown repeated missing : list A).

Definition mem x := existsb (eqb x).

Fixpoint twice x names :=
  match names with
  | [] => false
  | y :: rest => if eqb x y then mem x rest else twice x rest
  end.

Definition unknown_names stated := filter (fun x => negb (mem x stated)).
Definition repeated_names stated names := filter (fun x => twice x names) stated.
Definition missing_names required names :=
  filter (fun x => negb (mem x names)) required.

Definition check required optional names :=
  let stated := required ++ optional in
  match unknown_names stated names, repeated_names stated names,
        missing_names required names with
  | [], [], [] => Exact
  | unknown, repeated, missing => Mismatch unknown repeated missing
  end.

Hypothesis eqb_eq : forall x y, eqb x y = true <-> x = y.

Theorem mem_exact (x : A) names : mem x names = true <-> In x names.
Proof.
  unfold mem. rewrite existsb_exists. split.
  - intros [y [H E]]. apply eqb_eq in E. now subst.
  - intro H. exists x. split; [assumption | now apply eqb_eq].
Qed.

Lemma not_mem (x : A) names : mem x names = false <-> ~ In x names.
Proof.
  rewrite <- mem_exact. destruct (mem x names); intuition discriminate.
Qed.

(** A name is reported as repeated exactly when it stands at two places. *)
Theorem twice_exact (x : A) names :
  twice x names = true <->
  exists before between after,
    names = before ++ x :: between ++ x :: after.
Proof.
  induction names as [|y rest IH]; cbn.
  - split; [discriminate |].
    intros [before [between [after H]]]. now destruct before.
  - destruct (eqb x y) eqn:E.
    + apply eqb_eq in E. subst y. rewrite mem_exact. split.
      * intro H. apply in_split in H. destruct H as [between [after H]].
        exists [], between, after. now rewrite H.
      * intros [before [between [after H]]]. destruct before as [|z before].
        -- cbn in H. injection H as ->. apply in_or_app. right. now left.
        -- cbn in H. injection H as _ ->. apply in_or_app. right. now left.
    + rewrite IH. split.
      * intros [before [between [after H]]]. exists (y :: before), between, after.
        now rewrite H.
      * intros [before [between [after H]]]. destruct before as [|z before].
        -- cbn in H. injection H as <- _.
           assert (T : eqb y y = true) by now apply eqb_eq.
           rewrite T in E. discriminate.
        -- cbn in H. injection H as _ ->. now exists before, between, after.
Qed.

Lemma never_twice (names : list A) :
  (forall x, In x names -> twice x names = false) <-> NoDup names.
Proof.
  induction names as [|y rest IH]; cbn.
  - split; [constructor | contradiction].
  - split.
    + intro H. constructor.
      * specialize (H y (or_introl eq_refl)).
        assert (T : eqb y y = true) by now apply eqb_eq.
        rewrite T in H. now apply not_mem.
      * apply IH. intros x I. specialize (H x (or_intror I)).
        destruct (eqb x y); [| assumption].
        apply not_mem in H. contradiction.
    + intros H x I. inversion H as [|? ? N D]. subst.
      destruct (eqb x y) eqn:E.
      * apply eqb_eq in E. subst. now apply not_mem.
      * destruct I as [-> | I]; [| now apply IH].
        assert (T : eqb x x = true) by now apply eqb_eq.
        rewrite T in E. discriminate.
Qed.

Theorem unknown_exact stated names (x : A) :
  In x (unknown_names stated names) <-> In x names /\ ~ In x stated.
Proof.
  unfold unknown_names. now rewrite filter_In, negb_true_iff, not_mem.
Qed.

Theorem repeated_exact stated names (x : A) :
  In x (repeated_names stated names) <->
  In x stated /\ exists before between after,
    names = before ++ x :: between ++ x :: after.
Proof.
  unfold repeated_names. now rewrite filter_In, twice_exact.
Qed.

Theorem missing_exact required names (x : A) :
  In x (missing_names required names) <-> In x required /\ ~ In x names.
Proof.
  unfold missing_names. now rewrite filter_In, negb_true_iff, not_mem.
Qed.

Lemma empty_iff (names : list A) : names = [] <-> forall x : A, ~ In x names.
Proof.
  split.
  - intros -> x H. contradiction.
  - destruct names as [|x rest]; [reflexivity |].
    intro H. exfalso. apply (H x). now left.
Qed.

Lemma in_or_not (x : A) (names : list A) : In x names \/ ~ In x names.
Proof.
  destruct (mem x names) eqn:M; [left; now apply mem_exact | right; now apply not_mem].
Qed.

(** The whole contract in one line. *)
Theorem accepted_exact required optional (names : list A) :
  check required optional names = Exact <->
  NoDup names /\ incl required names /\ incl names (required ++ optional).
Proof.
  set (stated := required ++ optional).
  assert (U : unknown_names stated names = [] <-> incl names stated).
  { rewrite empty_iff. split.
    - intros H x I. destruct (in_or_not x stated) as [S | S]; [assumption |].
      exfalso. apply (H x). now apply unknown_exact.
    - intros H x I. apply unknown_exact in I. destruct I as [I S]. now apply S, H. }
  assert (M : missing_names required names = [] <-> incl required names).
  { rewrite empty_iff. split.
    - intros H x R. destruct (in_or_not x names) as [I | I]; [assumption |].
      exfalso. apply (H x). now apply missing_exact.
    - intros H x I. apply missing_exact in I. destruct I as [R N]. now apply N, H. }
  assert (D : incl names stated -> (repeated_names stated names = [] <-> NoDup names)).
  { intro K. rewrite <- never_twice, empty_iff. unfold repeated_names. split.
    - intros H x I. destruct (twice x names) eqn:T; [| reflexivity].
      exfalso. apply (H x). apply filter_In. split; [now apply K | assumption].
    - intros H x I. apply filter_In in I. destruct I as [_ T].
      assert (P : In x names).
      { apply twice_exact in T. destruct T as [b [m [a ->]]].
        apply in_or_app. right. now left. }
      rewrite (H x P) in T. discriminate. }
  unfold check. fold stated. split.
  - destruct (unknown_names stated names); [| discriminate].
    destruct (repeated_names stated names); [| discriminate].
    destruct (missing_names required names); [| discriminate].
    intros _. assert (K : incl names stated) by now apply U.
    split; [now apply D | split; [now apply M | assumption]].
  - intros [N [R K]]. apply D in N; [| assumption].
    apply U in K. apply M in R. now rewrite K, N, R.
Qed.

(** A refusal names everything that is wrong and is never empty. *)
Theorem refusal_exact required optional names unknown repeated missing :
  check required optional names = Mismatch unknown repeated missing ->
  unknown = unknown_names (required ++ optional) names /\
  repeated = repeated_names (required ++ optional) names /\
  missing = missing_names required names /\
  unknown ++ repeated ++ missing <> [].
Proof.
  unfold check.
  destruct (unknown_names (required ++ optional) names);
  destruct (repeated_names (required ++ optional) names);
  destruct (missing_names required names); intro H; try discriminate;
  injection H as <- <- <-; repeat split; discriminate.
Qed.

(** The order in which an object writes its members does not change whether
    it is accepted. *)
Theorem order_is_free required optional (names names' : list A) :
  Permutation names names' ->
  check required optional names = Exact ->
  check required optional names' = Exact.
Proof.
  intros P H. apply accepted_exact in H. destruct H as [N [R K]].
  apply accepted_exact. repeat split.
  - now apply (Permutation_NoDup P).
  - intros x I. now apply (Permutation_in x P), R.
  - intros x I. apply K. now apply (Permutation_in x (Permutation_sym P)).
Qed.

(** An accepted object gives each required name one value: reading the first
    member of that name reads the only one. *)
Theorem required_has_one_value {B : Type} required optional (members : list (A * B)) x :
  check required optional (map fst members) = Exact ->
  In x required ->
  exists value, forall other, In (x, other) members <-> other = value.
Proof.
  intros H R. apply accepted_exact in H. destruct H as [N [I _]].
  apply I in R. apply in_map_iff in R. destruct R as [[y value] [E M]].
  cbn in E. subst y. exists value. intro other. split.
  - intro O. clear I. induction members as [|[z w] rest IH]; [contradiction |].
    cbn in N. inversion N as [|? ? F D]. subst.
    destruct M as [M | M]; destruct O as [O | O].
    + congruence.
    + injection M as -> ->. exfalso. apply F. now apply (in_map fst _ (x, other)).
    + injection O as -> ->. exfalso. apply F. now apply (in_map fst _ (x, value)).
    + now apply IH.
  - intros ->. assumption.
Qed.
End Names.
