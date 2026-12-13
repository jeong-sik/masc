(** Reverse a finite sequence of observed changes from a certified end
    count. The display sorts by time, then revision. Its reverse must be
    nonincreasing in revision and every row must have a usable date. *)

From Coq Require Import List Bool Arith Lia.
Import ListNotations.

Record change := {
  revision : nat;
  placed : bool;
  added : nat;
  removed : nat
}.

Definition before_count cap after row :=
  if (added row <=? after) && (after <=? cap) then
    let kept := after - added row in
    if removed row <=? cap - kept then Some (kept + removed row)
    else None
  else None.

Definition transition cap before row after :=
  before <= cap /\ after <= cap /\ removed row <= before /\
  after = before - removed row + added row.

Theorem before_iff cap after row before :
  before_count cap after row = Some before <->
  transition cap before row after.
Proof.
  unfold before_count, transition.
  destruct (Nat.leb_spec0 (added row) after), (Nat.leb_spec0 after cap); cbn [andb].
  - destruct (Nat.leb_spec0 (removed row) (cap - (after - added row))).
    + split; [intro E; inversion E; lia | intro; f_equal; lia].
    + split; [discriminate|lia].
  - split; [discriminate|lia].
  - split; [discriminate|lia].
  - split; [discriminate|lia].
Qed.

Theorem no_wrap cap after row prior :
  before_count cap after row = Some prior ->
  added row <= after /\ after - added row + removed row <= cap.
Proof. rewrite before_iff. unfold transition. lia. Qed.

(** [rows] is newest first. [posts] is oldest first. Each element is
    the count immediately after the corresponding change. *)
Inductive history (cap : nat) : nat -> nat -> list change -> nat -> list nat -> Prop :=
| Empty : forall ceiling total, total <= cap -> history cap ceiling total [] total []
| Latest : forall ceiling total row older opening prior posts,
    placed row = true -> revision row <= ceiling ->
    transition cap prior row total ->
    history cap (revision row) prior older opening posts ->
    history cap ceiling total (row :: older) opening (posts ++ [total]).

Fixpoint collect (cap ceiling total : nat) rows acc :=
  match rows with
  | [] => if total <=? cap then Some (total, acc) else None
  | row :: older =>
    if placed row && (revision row <=? ceiling) then
      match before_count cap total row with
      | None => None
      | Some prior => collect cap (revision row) prior older (total :: acc)
      end
    else None
  end.

Theorem collect_sound cap rows ceiling total acc opening values :
  collect cap ceiling total rows acc = Some (opening, values) ->
  exists posts, history cap ceiling total rows opening posts /\ values = posts ++ acc.
Proof.
  revert ceiling total acc. induction rows as [|row older IH]; intros ceiling total acc E.
  - cbn in E. destruct (total <=? cap) eqn:B; [|discriminate].
    apply Nat.leb_le in B. inversion E; subst. exists []; split; [constructor|]; auto.
  - cbn [collect] in E.
    destruct (placed row && (revision row <=? ceiling)) eqn:B; [|discriminate].
    apply andb_true_iff in B as [P R]. apply Nat.leb_le in R.
    destruct (before_count cap total row) as [prior|] eqn:T; [|discriminate].
    apply before_iff in T. destruct (IH _ _ _ E) as [posts [H K]].
    exists (posts ++ [total]). split; [econstructor; eauto|].
    now rewrite <- app_assoc.
Qed.

Theorem collect_complete cap rows ceiling total posts opening :
  history cap ceiling total rows opening posts ->
  forall acc, collect cap ceiling total rows acc = Some (opening, posts ++ acc).
Proof.
  intro H. induction H as [ceiling total B|ceiling total row older opening prior posts P R T L IH];
    intro acc; cbn [collect].
  - now rewrite (proj2 (Nat.leb_le total cap) B).
  - rewrite P, (proj2 (Nat.leb_le _ _) R), (proj2 (before_iff _ _ _ _) T).
    rewrite <- app_assoc. apply IH.
Qed.

Definition reconstruct cap total rows := collect cap cap total rows [].

Theorem reconstruct_iff cap total rows opening posts :
  reconstruct cap total rows = Some (opening, posts) <->
  history cap cap total rows opening posts.
Proof.
  unfold reconstruct. split; intro H.
  - apply collect_sound in H as [values [G K]]. now rewrite K, app_nil_r.
  - now rewrite (collect_complete _ _ _ _ _ _ H []), app_nil_r.
Qed.

Theorem deterministic cap total rows a b xs ys :
  history cap cap total rows a xs -> history cap cap total rows b ys ->
  a = b /\ xs = ys.
Proof. rewrite <- !reconstruct_iff. intros E F. rewrite E in F. inversion F. auto. Qed.

Theorem all_bounded cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  opening <= cap /\ total <= cap /\ Forall (fun n => n <= cap) posts.
Proof.
  intro H. induction H; [auto|]. unfold transition in *.
  rewrite Forall_app. repeat split; intuition auto.
Qed.

Theorem one_count_per_row cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  length rows = length posts /\ Forall (fun r => placed r = true) rows.
Proof.
  intro H. induction H; [auto|]. rewrite length_app. cbn. split; [lia|].
  constructor; intuition.
Qed.

Theorem endpoint cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  last posts opening = total.
Proof.
  intro H. inversion H; subst; [reflexivity|].
  match goal with |- last (?xs ++ _) _ = _ => clear; induction xs as [|h t IH] end.
  - reflexivity.
  - destruct t; [reflexivity|exact IH].
Qed.

Fixpoint sum_by (f : change -> nat) rows :=
  match rows with [] => 0 | row :: more => f row + sum_by f more end.

Theorem conservation cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  opening + sum_by added rows = total + sum_by removed rows.
Proof. intro H. induction H; cbn; unfold transition in *; lia. Qed.

Theorem ordered cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  Forall (fun r => revision r <= ceiling) rows.
Proof.
  intro H. induction H; constructor; [assumption|].
  eapply Forall_impl; [|eassumption]. cbn. intros. lia.
Qed.

Theorem rollback_denied cap total row previous rest :
  revision row < revision previous ->
  reconstruct cap total (row :: previous :: rest) = None.
Proof.
  intro R. destruct (reconstruct _ _ _) as [[opening posts]|] eqn:E; [|reflexivity].
  apply reconstruct_iff in E. inversion E; subst.
  match goal with H : history _ _ _ (previous :: _) _ _ |- _ =>
    apply ordered in H; inversion H; lia end.
Qed.

Example same_time_order :
  reconstruct 9 0 [Build_change 2 true 0 1; Build_change 1 true 1 0] =
  Some (0, [1;0]).
Proof. reflexivity. Qed.

Example missing_middle :
  reconstruct 9 3 [Build_change 3 true 1 0; Build_change 2 false 1 0;
                   Build_change 1 true 1 0] = None.
Proof. reflexivity. Qed.
