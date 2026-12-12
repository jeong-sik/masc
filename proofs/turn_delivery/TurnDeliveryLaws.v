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
