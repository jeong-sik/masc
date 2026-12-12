(** Keeper Librarian width memory. Unit counts ignore empty spans.
    Ranges are head-relative, innermost first. Each level consumes
    only its own coordinate. *)
From Coq Require Import Arith Bool Lia List.
Import ListNotations.
Set Implicit Arguments.

Inductive width := All | Units (n : nat) | Items (n : nat).
Record offered := Offer { units : nat; head_items : nat }.
Inductive passed := Whole_units (n : nat) | Head_items (n : nat).
Record range := Range { size : nat; remaining : nat }.
Record memory := Memory
  { unit_ranges : list range
  ; item_ranges : list range
  }.

Definition empty := Memory [] [].
Definition wider q :=
  (1 <? units q) || (Nat.eqb (units q) 1 && (1 <? head_items q)).

Definition passed_count q (partial : bool) :=
  if partial then Head_items (head_items q) else Whole_units (units q).

Definition push (level : list range) n :=
  match level with
  | [] => [Range n n]
  | e :: _ =>
      if Nat.eqb (size e) n && Nat.eqb (remaining e) n
      then level else Range n n :: level
  end.

Definition refused m asked q :=
  let u := match asked with
    | Items _ => unit_ranges m
    | All | Units _ => push (unit_ranges m) (units q)
    end in
  let i := if Nat.eqb (units q) 1
           then push (item_ranges m) (head_items q)
           else item_ranges m in
  Memory u i.

Fixpoint sub (level : list range) k :=
  match level with
  | [] => []
  | e :: rest =>
      if k <? remaining e
      then Range (size e) (remaining e - k) :: sub rest k
      else sub rest k
  end.

Definition committed m movement :=
  match movement with
  | Whole_units n =>
      if 0 <? n then Memory (sub (unit_ranges m) n) [] else m
  | Head_items n =>
      if 0 <? n then Memory (unit_ranges m) (sub (item_ranges m) n) else m
  end.

Definition limit e :=
  if Nat.eqb (remaining e) (size e) && (1 <? size e)
  then Nat.div2 (size e) else remaining e.

Definition next m :=
  match item_ranges m, unit_ranges m with
  | e :: _, _ => Items (limit e)
  | [], e :: _ => Units (limit e)
  | [], [] => All
  end.

Theorem breadth_exact q :
  wider q = true <-> 2 <= units q \/ (units q = 1 /\ 2 <= head_items q).
Proof.
  unfold wider. rewrite orb_true_iff, andb_true_iff, Nat.eqb_eq, !Nat.ltb_lt.
  lia.
Qed.

Theorem no_entry_offers_all m :
  next m = All <-> unit_ranges m = [] /\ item_ranges m = [].
Proof.
  destruct m as [[|u us] [|i is]]; cbn; intuition discriminate.
Qed.

Theorem no_progress m :
  committed m (Whole_units 0) = m /\ committed m (Head_items 0) = m.
Proof. split; reflexivity. Qed.

Theorem partial_keeps_outer m k :
  unit_ranges (committed m (Head_items k)) = unit_ranges m.
Proof. unfold committed. now destruct (0 <? k). Qed.

Theorem entire_releases_inner m k :
  0 < k -> item_ranges (committed m (Whole_units k)) = [].
Proof. intros K. unfold committed. now rewrite (proj2 (Nat.ltb_lt _ _) K). Qed.

Theorem sub_exact rs k e :
  In e (sub rs k) <->
  exists old, In old rs /\ k < remaining old /\
    e = Range (size old) (remaining old - k).
Proof.
  induction rs as [|r rs IH]; cbn [sub In].
  - split; [contradiction|intros [old [I _]]; contradiction].
  - destruct (k <? remaining r) eqn:K.
    + apply Nat.ltb_lt in K. cbn [In]. rewrite IH. split.
      * intros [E|[o [I R]]]; [exists r|exists o]; auto.
      * intros [o [[E|I] [L H]]]; [subst; auto|right; exists o; auto].
    + apply Nat.ltb_ge in K. rewrite IH. split.
      * intros [o [I R]]. exists o. auto.
      * intros [o [[E|I] [L H]]]; [subst; lia|exists o; auto].
Qed.

(** Independent specification. Prepend a full range, then collapse
    exactly equal adjacent records. Equal unread tails with different
    original sizes must remain distinguishable. *)
Definition once rs :=
  match rs with
  | (Range a b) :: (Range c d) :: tail =>
      if Nat.eq_dec a c then
        if Nat.eq_dec b d then Range c d :: tail else rs
      else rs
  | _ => rs
  end.

Theorem push_once rs n : push rs n = once (Range n n :: rs).
Proof.
  destruct rs as [|[a b] rs]; [reflexivity|].
  cbn [once push size remaining]. destruct (Nat.eq_dec n a), (Nat.eq_dec n b),
    (a =? n) eqn:A, (b =? n) eqn:B;
    apply Nat.eqb_eq in A || apply Nat.eqb_neq in A;
    apply Nat.eqb_eq in B || apply Nat.eqb_neq in B; cbn; congruence.
Qed.

Lemma push_head rs n : exists tail, push rs n = Range n n :: tail.
Proof.
  rewrite push_once. destruct rs as [|[a b] rs]; [exists []; reflexivity|].
  cbn [once]. destruct (Nat.eq_dec n a), (Nat.eq_dec n b); subst; eexists; reflexivity.
Qed.

Lemma half_exact n :
  2 <= n -> 0 < Nat.div2 n < n /\ n <= 2 * Nat.div2 n + 1.
Proof.
  intro L. pose proof (Nat.lt_div2 n ltac:(lia)).
  pose proof (Nat.div2_odd n). destruct (Nat.odd n); cbn [Nat.b2n] in *; lia.
Qed.

Theorem whole_limit n :
  2 <= n -> limit (Range n n) = Nat.div2 n.
Proof.
  intros N. unfold limit. cbn [remaining size].
  now rewrite Nat.eqb_refl, (proj2 (Nat.ltb_lt _ _) N).
Qed.

(** Every real offer obeys the requested coordinate. A request for
    items cannot report that it carried several units. *)
Definition fits asked q :=
  match asked with
  | All => True
  | Units n => units q <= n
  | Items n => units q = 1 /\ head_items q <= n
  end.

Definition smaller q :=
  if Nat.eqb (units q) 1
  then Items (Nat.div2 (head_items q))
  else Units (Nat.div2 (units q)).

Theorem immediate_half m q :
  wider q = true -> fits (next m) q ->
  next (refused m (next m) q) = smaller q.
Proof.
  intros W F. apply breadth_exact in W.
  unfold smaller, refused. destruct (units q =? 1) eqn:E.
  - apply Nat.eqb_eq in E. destruct (push_head (item_ranges m) (head_items q)) as [i I].
    rewrite I. cbn [next item_ranges]. now rewrite whole_limit by lia.
  - apply Nat.eqb_neq in E.
    assert (D : 2 <= units q) by lia.
    destruct m as [us [|e es]].
    + destruct (push_head us (units q)) as [u U].
      destruct us; cbn [next item_ranges unit_ranges] in *;
        rewrite U; cbn [next item_ranges unit_ranges]; now rewrite whole_limit by lia.
    + cbn [next item_ranges unit_ranges fits] in F. lia.
Qed.

Theorem half_step q :
  wider q = true ->
  match smaller q with
  | Items k => units q = 1 /\ 0 < k < head_items q /\ head_items q <= 2*k + 1
  | Units k => 2 <= units q /\ 0 < k < units q /\ units q <= 2*k + 1
  | All => False
  end.
Proof.
  rewrite breadth_exact. intro W. unfold smaller. destruct (units q =? 1) eqn:E.
  - apply Nat.eqb_eq in E. split; [auto|apply half_exact; lia].
  - apply Nat.eqb_neq in E. split; [lia|apply half_exact; lia].
Qed.
