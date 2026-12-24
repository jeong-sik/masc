(** What the signal bridge tells of something that it looks at again and again:
    the files of a folder, the running programs, the connected devices, a
    repository, an address on the web (add-on OCaml RFC #60623, layer 6).

    A look is a list of named things, each with what was seen of it, in
    ascending order of their names. [watch_run] puts the looks of a whole run
    together, for the proofs. *)

From Stdlib Require Import Arith Bool Lia List Setoid Sorted.
Import ListNotations.

Section Watch.

Variable key value : Type.
Variable compare : key -> key -> comparison.
Variable same_value : value -> value -> bool.
Hypothesis compare_eq : forall one other, compare one other = Eq <-> one = other.
Hypothesis compare_flip : forall one other, compare one other = Gt -> compare other one = Lt.
Hypothesis compare_trans : forall one two three,
  compare one two = Lt -> compare two three = Lt -> compare one three = Lt.

Definition look := list (key * value).

Inductive news :=
| Appeared (what : key) (now : value)
| Gone (what : key) (last : value)
| Changed (what : key) (last now : value).

(** Both looks are read once, side by side. *)
Fixpoint changes (last now : look) : list news :=
  let fix against (now : look) : list news :=
    match last, now with
    | [], [] => []
    | [], (k, v) :: rest => Appeared k v :: against rest
    | (k, v) :: rest, [] => Gone k v :: changes rest []
    | (k, v) :: last', (k', v') :: now' =>
      match compare k k' with
      | Lt => Gone k v :: changes last' now
      | Gt => Appeared k' v' :: against now'
      | Eq => if same_value v v' then changes last' now' else Changed k v v' :: changes last' now'
      end
    end
  in against now.

(** The first look tells nothing, and one that failed is as if it had not been
    made. *)
Definition watch (last now : option look) : option look * list news :=
  match now, last with
  | None, _ => (last, [])
  | Some now, None => (Some now, [])
  | Some now, Some last => (Some now, changes last now)
  end.

(* -- What there is to tell of one thing between two looks. -- *)

Definition same_key (one other : key) : bool :=
  match compare one other with Eq => true | Lt | Gt => false end.

Fixpoint find (wanted : key) (l : look) : option value :=
  match l with
  | [] => None
  | (k, v) :: rest => if same_key wanted k then Some v else find wanted rest
  end.

Definition difference (what : key) (last now : option value) : list news :=
  match last, now with
  | None, None => []
  | None, Some v => [Appeared what v]
  | Some v, None => [Gone what v]
  | Some v, Some v' => if same_value v v' then [] else [Changed what v v']
  end.

Definition about (wanted : key) (told : news) : bool :=
  same_key wanted match told with Appeared k _ => k | Gone k _ => k | Changed k _ _ => k end.

Definition below (one other : key * value) : Prop := compare (fst one) (fst other) = Lt.
Definition ascending (l : look) : Prop := StronglySorted below l.

Lemma changes_new k v rest : changes [] ((k, v) :: rest) = Appeared k v :: changes [] rest.
Proof. reflexivity. Qed.

Lemma changes_gone k v rest : changes ((k, v) :: rest) [] = Gone k v :: changes rest [].
Proof. reflexivity. Qed.

Lemma changes_both k v last k' v' now :
  changes ((k, v) :: last) ((k', v') :: now) =
  match compare k k' with
  | Lt => Gone k v :: changes last ((k', v') :: now)
  | Gt => Appeared k' v' :: changes ((k, v) :: last) now
  | Eq => if same_value v v' then changes last now else Changed k v v' :: changes last now
  end.
Proof. reflexivity. Qed.

Lemma told_head wanted one rest :
  filter (about wanted) (one :: rest) =
  if about wanted one then one :: filter (about wanted) rest else filter (about wanted) rest.
Proof. reflexivity. Qed.

Lemma find_head wanted k v rest :
  find wanted ((k, v) :: rest) = if same_key wanted k then Some v else find wanted rest.
Proof. reflexivity. Qed.

Lemma same_key_iff one other : same_key one other = true <-> one = other.
Proof.
  unfold same_key. rewrite <- (compare_eq one other).
  destruct (compare one other); split; intros E; congruence.
Qed.

Lemma find_below wanted l :
  Forall (fun one => compare wanted (fst one) = Lt) l -> find wanted l = None.
Proof.
  induction l as [|[k v] rest IH]; intros F; [reflexivity|].
  pose proof (Forall_inv F) as H. cbn beta iota delta [fst] in H.
  rewrite find_head. unfold same_key. rewrite H. exact (IH (Forall_inv_tail F)).
Qed.

Lemma head_is_absent k v rest : ascending ((k, v) :: rest) -> find k rest = None.
Proof.
  intros A. apply StronglySorted_inv in A. destruct A as [_ F]. apply find_below. exact F.
Qed.

Lemma lower_is_absent wanted k v rest :
  compare wanted k = Lt -> ascending ((k, v) :: rest) -> find wanted ((k, v) :: rest) = None.
Proof.
  intros L A. apply StronglySorted_inv in A. destruct A as [_ F].
  apply find_below. constructor; [exact L|].
  eapply Forall_impl; [|exact F]. intros one H.
  exact (compare_trans wanted k (fst one) L H).
Qed.

(** Of each thing exactly the difference between the two looks is told. *)
Theorem each_difference_is_told_once wanted : forall last now,
  ascending last -> ascending now ->
  filter (about wanted) (changes last now) = difference wanted (find wanted last) (find wanted now).
Proof.
  induction last as [|[k v] last IHl]; intros now.
  - induction now as [|[k' v'] now IHn]; intros B A; [reflexivity|].
    pose proof (head_is_absent _ _ _ A) as N.
    pose proof (IHn B (proj1 (StronglySorted_inv A))) as I.
    rewrite changes_new, told_head, find_head.
    change (about wanted (Appeared k' v')) with (same_key wanted k').
    destruct (same_key wanted k') eqn:E; [|exact I].
    apply same_key_iff in E. subst k'. rewrite I, N. reflexivity.
  - induction now as [|[k' v'] now IHn]; intros B A;
      pose proof (head_is_absent _ _ _ B) as Nl;
      pose proof (proj1 (StronglySorted_inv B)) as B'.
    + pose proof (IHl [] B' A) as I.
      rewrite changes_gone, told_head, find_head.
      change (about wanted (Gone k v)) with (same_key wanted k).
      destruct (same_key wanted k) eqn:E; [|exact I].
      apply same_key_iff in E. subst k. rewrite I, Nl. reflexivity.
    + pose proof (head_is_absent _ _ _ A) as Nn.
      pose proof (proj1 (StronglySorted_inv A)) as A'.
      rewrite changes_both. destruct (compare k k') eqn:C.
      * apply compare_eq in C. subst k'. pose proof (IHl now B' A') as I.
        rewrite !find_head.
        destruct (same_value v v') eqn:V.
        -- destruct (same_key wanted k) eqn:E; [|exact I].
           apply same_key_iff in E. subst k. rewrite I, Nl, Nn. unfold difference. rewrite V. reflexivity.
        -- rewrite told_head. change (about wanted (Changed k v v')) with (same_key wanted k).
           destruct (same_key wanted k) eqn:E; [|exact I].
           apply same_key_iff in E. subst k. rewrite I, Nl, Nn. unfold difference. rewrite V. reflexivity.
      * pose proof (IHl ((k', v') :: now) B' A) as I.
        rewrite told_head, (find_head wanted k v last).
        change (about wanted (Gone k v)) with (same_key wanted k).
        destruct (same_key wanted k) eqn:E; [|exact I].
        apply same_key_iff in E. subst k.
        rewrite I, Nl, (lower_is_absent _ _ _ _ C A). reflexivity.
      * apply compare_flip in C. pose proof (IHn B A') as I.
        rewrite told_head, (find_head wanted k' v' now).
        change (about wanted (Appeared k' v')) with (same_key wanted k').
        destruct (same_key wanted k') eqn:E; [|exact I].
        apply same_key_iff in E. subst k'.
        rewrite I, Nn, (lower_is_absent _ _ _ _ C B). reflexivity.
Qed.

(* -- A whole run. [None] is a look that failed. -- *)

Fixpoint watch_run (last : option look) (looks : list (option look)) : list news :=
  match looks with
  | [] => []
  | now :: rest => snd (watch last now) ++ watch_run (fst (watch last now)) rest
  end.

Fixpoint good (looks : list (option look)) : list look :=
  match looks with
  | [] => []
  | None :: rest => good rest
  | Some now :: rest => now :: good rest
  end.

(** The differences between each good look and the good one before it. *)
Fixpoint steps (wanted : key) (last : look) (looks : list look) : list news :=
  match looks with
  | [] => []
  | now :: rest => difference wanted (find wanted last) (find wanted now) ++ steps wanted now rest
  end.

Lemma run_from wanted looks : forall last, ascending last -> Forall ascending (good looks) ->
  filter (about wanted) (watch_run (Some last) looks) = steps wanted last (good looks).
Proof.
  induction looks as [|[now|] rest IH]; intros last L F; cbn [watch_run watch good fst snd steps].
  - reflexivity.
  - cbn [good] in F. pose proof (Forall_inv F) as N.
    rewrite filter_app, (each_difference_is_told_once wanted last now L N).
    rewrite (IH now N (Forall_inv_tail F)). reflexivity.
  - exact (IH last L F).
Qed.

(** From the first good look on, of each thing exactly the differences between
    a good look and the one before it are told, in their order. *)
Theorem a_run_tells_the_differences_of_its_good_looks wanted looks :
  Forall ascending (good looks) ->
  filter (about wanted) (watch_run None looks) =
  match good looks with [] => [] | first :: rest => steps wanted first rest end.
Proof.
  induction looks as [|[now|] rest IH]; intros F; cbn [watch_run watch good fst snd app].
  - reflexivity.
  - cbn [good] in F. exact (run_from wanted rest now (Forall_inv F) (Forall_inv_tail F)).
  - exact (IH F).
Qed.

End Watch.

(* -- A battery that runs low. -- *)

(** [charge] is in percent, when the computer told it. *)
Record battery := Battery { plugged_in : bool; charge : option nat }.

(** Low at or under [low]; well again from [well] on, or on the mains. [warned]
    is [None] before the first look, which only finds out where things stand. *)
Definition battery_step (low well : nat) (warned : option bool) (now : battery) : bool * option bool :=
  let is_low := match charge now with None => false | Some percent => percent <=? low end in
  let is_well := plugged_in now ||
    match charge now with None => false | Some percent => well <=? percent end in
  match warned with
  | None => (false, Some (negb is_well && is_low))
  | Some warned =>
    if is_well then (false, Some false)
    else if is_low then (negb warned, Some true)
    else (false, Some warned)
  end.

Fixpoint battery_run (low well : nat) (warned : option bool) (looks : list battery) : list bool :=
  match looks with
  | [] => []
  | now :: rest =>
    fst (battery_step low well warned now) :: battery_run low well (snd (battery_step low well warned now)) rest
  end.

Definition well_again (well : nat) (now : battery) : Prop :=
  plugged_in now = true \/ exists percent, charge now = Some percent /\ well <= percent.

(** After a warning there is no other one until the battery was well again. *)
Theorem no_second_warning_without_a_recovery low well looks :
  Forall (fun now => ~ well_again well now) looks ->
  Forall (fun rings => rings = false) (battery_run low well (Some true) looks).
Proof.
  induction looks as [|now rest IH]; intros F; [constructor|].
  pose proof (Forall_inv F) as N. cbn beta in N. specialize (IH (Forall_inv_tail F)).
  assert (W : plugged_in now ||
    match charge now with None => false | Some percent => well <=? percent end = false).
  { apply orb_false_iff. split.
    - destruct (plugged_in now) eqn:P; [|reflexivity]. exfalso. apply N. left. exact P.
    - destruct (charge now) as [percent|] eqn:C; [|reflexivity].
      apply Nat.leb_gt. destruct (Nat.lt_ge_cases percent well) as [L|G]; [exact L|].
      exfalso. apply N. right. exists percent. split; [exact C|exact G]. }
  cbn [battery_run]. unfold battery_step at 1 2. rewrite W.
  destruct (match charge now with None => false | Some percent => percent <=? low end);
    cbn [fst snd negb]; constructor; try reflexivity; exact IH.
Qed.

(** A battery that was not low and runs low is told. *)
Theorem a_battery_that_runs_low_is_told low well now percent :
  low < well -> plugged_in now = false -> charge now = Some percent -> percent <= low ->
  battery_step low well (Some false) now = (true, Some true).
Proof.
  intros B P C L. unfold battery_step. rewrite P, C.
  assert (W : (well <=? percent) = false) by (apply Nat.leb_gt; lia).
  assert (Z : (percent <=? low) = true) by (apply Nat.leb_le; exact L).
  rewrite W, Z. reflexivity.
Qed.
