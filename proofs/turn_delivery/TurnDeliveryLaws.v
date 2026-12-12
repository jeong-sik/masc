(** Which unit the Memory writer must try next, which hole an operator
    can pass and what a durable position accounts for. *)
From Coq Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Section Head.
Context {A : Type}.
Variable holds : A -> bool.

(** [seen] is a reversed prefix. A row with no item still supplies
    boundaries needed by the next question. A fault beyond the head
    cannot pass that head. *)
Fixpoint seek seen (rows : list A) :=
  match rows with
  | [] => None
  | x :: rest =>
    if holds x then Some (rev seen,x,rest)
    else seek (x :: seen) rest
  end.

Definition select rows := seek [] rows.
Definition pending (blocked : bool) rows := blocked || existsb holds rows.

Theorem seek_none seen rows :
  seek seen rows = None <-> Forall (fun x => holds x = false) rows.
Proof.
  revert seen. induction rows as [|x rows IH]; intros seen.
  - cbn. split; auto.
  - cbn. destruct (holds x) eqn:H.
    + split; [discriminate|intro E; inversion E; congruence].
    + rewrite IH. split; [auto|intro E; now inversion E].
Qed.

Theorem seek_head seen rows before head after :
  seek seen rows = Some (before,head,after) ->
  exists empty, before = rev seen ++ empty /\ rows = empty ++ head :: after /\
    Forall (fun x => holds x = false) empty /\ holds head = true.
Proof.
  revert seen. induction rows as [|x rows IH]; intros seen E; cbn in E; [discriminate|].
  destruct (holds x) eqn:H.
  - inversion E; subst. exists []. rewrite app_nil_r. auto.
  - destruct (IH _ E) as [xs [B [R [F G]]]]. exists (x :: xs).
    cbn in B. rewrite B, <- app_assoc, R. cbn. auto.
Qed.

Theorem first_item before head after rows :
  select rows = Some (before,head,after) <->
  rows = before ++ head :: after /\
  Forall (fun x => holds x = false) before /\ holds head = true.
Proof.
  split.
  - intro H. destruct (seek_head _ _ H) as [xs [B Rest]]. cbn in B. now rewrite B.
  - intros [-> [F H]]. unfold select.
    enough (E : forall seen, seek seen (before ++ head :: after) =
        Some (rev seen ++ before,head,after)) by apply (E []).
    induction F as [|x xs X F IH]; intro seen; cbn.
    + rewrite H, app_nil_r. reflexivity.
    + rewrite X, IH. cbn. now rewrite <- app_assoc.
Qed.

Theorem selected_once rows a x b c y d :
  select rows = Some (a,x,b) ->
  rows = c ++ y :: d ->
  Forall (fun z => holds z = false) c -> holds y = true ->
  a = c /\ x = y /\ b = d.
Proof.
  intros H E C Y. assert (K : select rows = Some (c,y,d)) by (apply first_item; auto).
  rewrite H in K. inversion K. auto.
Qed.

Theorem no_head rows :
  select rows = None <-> existsb holds rows = false.
Proof.
  unfold select. rewrite seek_none, Forall_forall. split.
  - intros F. destruct (existsb holds rows) eqn:E; [|reflexivity].
    apply existsb_exists in E. destruct E as [x [I H]]. specialize (F x I). congruence.
  - intros E x I. destruct (holds x) eqn:H; [|reflexivity].
    assert (K : existsb holds rows = true) by (apply existsb_exists; eauto).
    congruence.
Qed.

Theorem quiet_iff blocked rows :
  pending blocked rows = false <-> blocked = false /\ select rows = None.
Proof. unfold pending. rewrite orb_false_iff, no_head. tauto. Qed.

Theorem before_stop blocked rows :
  pending blocked rows = true ->
  (exists empty x rest, select rows = Some (empty,x,rest)) \/
  (blocked = true /\ Forall (fun x => holds x = false) rows).
Proof.
  intro H. destruct (select rows) as [[[empty x] rest]|] eqn:E; [left; eauto|].
  right. split.
  - unfold pending in H. apply no_head in E. now rewrite E, orb_false_r in H.
  - now apply (proj1 (seek_none [] rows)).
Qed.

Theorem every_unread_seen blocked rows x :
  In x rows -> holds x = true -> pending blocked rows = true.
Proof.
  intros I H. unfold pending. apply orb_true_iff. right. apply existsb_exists. eauto.
Qed.

Theorem interrupted_read rows :
  pending true rows = true.
Proof. reflexivity. Qed.
End Head.

(** A content fault at the head stops the question. Once the head
    succeeded, a later fault stops the range at the last whole span.
    Each call observes one result; the cursor does not cross the fault. *)
Section Prefix.
Context {S C : Type}.
Variable load : S -> option C.

Fixpoint read_through (seen : list (S*C)) (spans : list S) :=
  match spans with
  | [] => rev seen
  | span :: rest =>
    match load span with
    | Some content => read_through ((span,content) :: seen) rest
    | None => rev seen
    end
  end.

Definition successful_after spans := read_through [] spans.

Theorem read_through_prefix seen spans :
  exists prefix rest,
    read_through seen spans = rev seen ++ prefix /\
    spans = map fst prefix ++ rest /\
    Forall (fun pair => load (fst pair) = Some (snd pair)) prefix /\
    match rest with [] => True | s :: _ => load s = None end.
Proof.
  revert seen. induction spans as [|s spans IH]; intro seen; cbn.
  - exists [],[]. rewrite app_nil_r. auto.
  - destruct (load s) as [v|] eqn:E.
    + destruct (IH ((s,v)::seen)) as [prefix [rest [H [A [B K]]]]].
      exists ((s,v)::prefix),rest. cbn in H. rewrite H, <- app_assoc. cbn.
      split; [reflexivity|]. split; [now rewrite A|]. split; auto.
    + exists [],(s::spans). rewrite app_nil_r. cbn. auto.
Qed.

Theorem completed_only spans :
  Forall (fun pair => load (fst pair) = Some (snd pair)) (successful_after spans).
Proof.
  destruct (read_through_prefix [] spans) as [xs [ys [H [_ [P _]]]]].
  unfold successful_after. rewrite H. exact P.
Qed.

Theorem prefix_exact head value spans :
  exists rest,
    head :: spans = map fst ((head,value)::successful_after spans) ++ rest /\
    match rest with [] => True | s :: _ => load s = None end.
Proof.
  destruct (read_through_prefix [] spans) as [xs [ys [H [A [_ F]]]]].
  exists ys. unfold successful_after. rewrite H. cbn. now rewrite A.
Qed.

Theorem no_fault_crossed seen before failure later :
  load failure = None ->
  read_through seen (before ++ failure :: later) = read_through seen before.
Proof.
  intro E. revert seen. induction before as [|s xs IH]; intro seen; cbn.
  - now rewrite E.
  - destruct (load s); auto.
Qed.

Theorem all_successes prefix rest :
  Forall (fun pair => load (fst pair) = Some (snd pair)) prefix ->
  (match rest with [] => True | s :: _ => load s = None end) ->
  successful_after (map fst prefix ++ rest) = prefix.
Proof.
  intros H K. unfold successful_after.
  enough (Q : forall seen, read_through seen (map fst prefix ++ rest) =
                           rev seen ++ prefix) by apply (Q []).
  induction H as [|[s v] xs L H IH]; intro seen; cbn.
  - rewrite app_nil_r. destruct rest; cbn; [reflexivity|now rewrite K].
  - cbn in L. rewrite L, IH. cbn. now rewrite <- app_assoc.
Qed.
End Prefix.
