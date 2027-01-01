(** An ordinary memory ID names content. Removing it and later observing
    identical content does not continue its former lifetime.

    The host authenticates a receipt and checks consecutive journal rows.
    [Anchor] is a row matching that receipt, even if another already matched.
    [Inspect] projects the effects of one other row onto the ID being followed.
    A missing or unverified journal is never a list of [Keep] observations. *)

From Stdlib Require Import List Bool.
Import ListNotations.

Section Replacement.
Context {K : Type}.
Variable eqb : K -> K -> bool.

Inductive change :=
| Keep
| Removed
| Move (target : K)
| Invalid.

Inductive event :=
| Anchor (original successor : K)
| Inspect (lookup : K -> change).

Inductive path :=
| Waiting
| Following (current : K) (earlier : list K)
| Ended (last : K) (earlier : list K)
| Conflict.

Definition advance (p : path) (e : event) : path :=
  match e with
  | Anchor original successor =>
      match p with
      | Waiting => if eqb successor original then Conflict
                   else Following successor [original]
      | Following _ _ => Conflict
      | Ended _ _ => Conflict
      | Conflict => Conflict
      end
  | Inspect lookup =>
      match p with
      | Waiting => Waiting
      | Following current earlier =>
          match lookup current with
          | Keep => Following current earlier
          | Removed => Ended current earlier
          | Move target =>
              if existsb (eqb target) (current :: earlier) then Conflict
              else Following target (current :: earlier)
          | Invalid => Conflict
          end
      | Ended last earlier => Ended last earlier
      | Conflict => Conflict
      end
  end.

Fixpoint replay (p : path) (es : list event) : path :=
  match es with
  | [] => p
  | e :: rest => replay (advance p e) rest
  end.

Definition count_step (n : nat) (e : event) :=
  match e with Anchor _ _ => S n | Inspect _ => n end.

Definition sound (n : nat) (p : path) : Prop :=
  match p with
  | Waiting => n = 0
  | Following k past | Ended k past => n = 1 /\ NoDup (k :: past)
  | Conflict => True
  end.

Hypothesis eqb_ok : forall x y, eqb x y = true <-> x = y.

Theorem first_match_starts_the_path a b :
  a <> b -> advance Waiting (Anchor a b) = Following b [a].
Proof.
  intros different. cbn [advance]. destruct (eqb b a) eqn:E.
  - apply eqb_ok in E. symmetry in E. contradiction.
  - reflexivity.
Qed.

Theorem fresh_move_extends_the_path k past target (lookup : K -> change) :
  lookup k = Move target -> ~ In target (k :: past) ->
  advance (Following k past) (Inspect lookup) = Following target (k :: past).
Proof.
  intros move fresh. cbn [advance]. rewrite move.
  destruct (existsb (eqb target) (k :: past)) eqn:E.
  - apply existsb_exists in E. destruct E as [x [seen matches]].
    apply eqb_ok in matches. subst x. contradiction.
  - reflexivity.
Qed.

Theorem an_unrelated_edit_preserves_the_path k past (lookup : K -> change) :
  lookup k = Keep -> advance (Following k past) (Inspect lookup) = Following k past.
Proof. intros stable. cbn [advance]. now rewrite stable. Qed.

Lemma absent_if_missed x xs :
  existsb (eqb x) xs = false -> ~ In x xs.
Proof.
  intros miss present.
  assert (hit : existsb (eqb x) xs = true).
  { apply existsb_exists. exists x. split.
    - exact present.
    - apply (proj2 (eqb_ok x x)). reflexivity. }
  rewrite miss in hit. discriminate.
Qed.

Lemma step_preserves_soundness n p e :
  sound n p -> sound (count_step n e) (advance p e).
Proof.
  destruct e as [a b | lookup], p as [| k past | k past |];
    cbn [advance sound count_step]; intros H; try exact I; try exact H.
  - destruct (eqb b a) eqn:E; simpl; [exact I |].
    split; [now subst n |]. constructor.
    + intros [same | impossible].
      * subst b. rewrite (proj2 (eqb_ok a a) eq_refl) in E. discriminate.
      * contradiction.
    + constructor; [intro bad; inversion bad | constructor].
  - destruct (lookup k) as [| | target |]; cbn [sound]; try exact H; try exact I.
    destruct (existsb (eqb target) (k :: past)) eqn:E.
    + exact I.
    + destruct H as [one unique]. split; [exact one |].
      constructor; [now apply absent_if_missed | exact unique].
Qed.

Lemma replay_preserves_soundness es n p :
  sound n p -> sound (fold_left count_step es n) (replay p es).
Proof.
  revert n p. induction es as [|e es IH]; intros n p H; simpl.
  - exact H.
  - apply IH. now apply step_preserves_soundness.
Qed.

Theorem one_anchor_without_cycles es k past :
  replay Waiting es = Following k past \/ replay Waiting es = Ended k past ->
  fold_left count_step es 0 = 1 /\ NoDup (k :: past).
Proof.
  pose proof (replay_preserves_soundness es 0 Waiting eq_refl) as H.
  intros [link | link]; rewrite link in H; exact H.
Qed.

Theorem conflict_is_final es : replay Conflict es = Conflict.
Proof.
  induction es as [|e es IH]; [reflexivity |].
  destruct e; exact IH.
Qed.

Theorem another_match_breaks_the_link k past a b es :
  replay (Following k past) (Anchor a b :: es) = Conflict /\
  replay (Ended k past) (Anchor a b :: es) = Conflict.
Proof. cbn [replay advance]. split; apply conflict_is_final. Qed.

Theorem no_resurrection k past es :
  replay (Ended k past) es = Ended k past \/ replay (Ended k past) es = Conflict.
Proof.
  induction es as [|e es IH]; [now left |].
  destruct e.
  - right. cbn [replay advance]. apply conflict_is_final.
  - exact IH.
Qed.

Theorem removal_ends_the_path k past (lookup : K -> change) es :
  lookup k = Removed ->
  replay (Following k past) (Inspect lookup :: es) = Ended k past \/
  replay (Following k past) (Inspect lookup :: es) = Conflict.
Proof. intros drop. simpl. rewrite drop. apply no_resurrection. Qed.

Theorem a_fork_cannot_be_repaired k past (lookup : K -> change) es :
  lookup k = Invalid ->
  replay (Following k past) (Inspect lookup :: es) = Conflict.
Proof. intros fork. simpl. rewrite fork. apply conflict_is_final. Qed.
End Replacement.
