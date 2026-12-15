(** A queue id is shared by all external operations on one Keeper.
    Automatic turn completions and schedule withdrawals have canonical
    addresses. Only an operator can claim or replay an external request.
    A retired id alone cannot prove a replay. *)
From Coq Require Import List Bool.
Import ListNotations.

Inductive issuer := Operator | Scheduled | Turn.
Inductive action := Cancel | Transfer | Acknowledge | Complete.

(** The adapter compares the automatic address with the current source
    digest and admission. A withdrawal also requires a scheduled wake.
    A typed completion and a human acknowledgement share a wire prefix. *)
Definition accepts (who : issuer) (what : action) (address : bool) :=
  match who, what with
  | Operator, Cancel | Operator, Transfer | Operator, Acknowledge => true
  | Scheduled, Cancel | Turn, Complete => address
  | _, _ => false
  end.

Definition keep (who : issuer) :=
  match who with Operator => true | Scheduled | Turn => false end.

Definition available (owner : issuer) (evicted : bool) : bool :=
  match owner with Operator => negb evicted | Scheduled | Turn => false end.

Theorem accepts_iff who what address :
  accepts who what address = true <->
    (who = Operator /\ what <> Complete) \/
    (who = Scheduled /\ what = Cancel /\ address = true) \/
    (who = Turn /\ what = Complete /\ address = true).
Proof. destruct who, what, address; simpl; intuition congruence. Qed.

Theorem turn_iff who address :
  accepts who Complete address = true <-> who = Turn /\ address = true.
Proof. destruct who, address; simpl; intuition congruence. Qed.

Theorem withdrawal_iff what address :
  accepts Scheduled what address = true <-> what = Cancel /\ address = true.
Proof. destruct what, address; simpl; intuition congruence. Qed.

Theorem keep_iff who : keep who = true <-> who = Operator.
Proof. destruct who; simpl; intuition congruence. Qed.

Theorem available_iff who evicted :
  available who evicted = true <-> who = Operator /\ evicted = false.
Proof. destruct who, evicted; simpl; intuition congruence. Qed.

Theorem retired_busy who : available who true = false.
Proof. destruct who; reflexivity. Qed.

Theorem transfer_kept who address :
  accepts who Transfer address = true -> keep who = true.
Proof. destruct who; simpl; congruence. Qed.

Theorem intrinsic_ack_kept who address :
  accepts who Acknowledge address = true -> keep who = true.
Proof. destruct who; simpl; congruence. Qed.

Theorem dropped_iff who what address :
  accepts who what address = true ->
  (keep who = false <->
    (who = Scheduled /\ what = Cancel /\ address = true) \/
    (who = Turn /\ what = Complete /\ address = true)).
Proof. destruct who, what, address; simpl; intuition congruence. Qed.

Theorem external_kept who evicted :
  available who evicted = true -> keep who = true.
Proof. rewrite available_iff. intros [-> _]. reflexivity. Qed.

Theorem internal_never_external who what address evicted :
  accepts who what address = true ->
  (who = Scheduled \/ what = Complete) ->
  available who evicted = false.
Proof. destruct who, what; simpl; intuition congruence. Qed.

(** Using an old action's transition prefix as part of the comparison
    could hide the same operation on a different action. *)
Definition retired {id : Type} (eqb : id -> id -> bool)
    (key : id) (entries : list id) := existsb (eqb key) entries.

Theorem retired_iff {id : Type} (eqb : id -> id -> bool)
    (exact : forall x y, eqb x y = true <-> x = y) key entries :
  retired eqb key entries = true <-> In key entries.
Proof.
  unfold retired. rewrite existsb_exists. split.
  - intros [other [Seen Same]]. apply exact in Same. now subst.
  - intros Seen. exists key. split; [assumption | apply exact; reflexivity].
Qed.

Section History.
Context {id : Type}.
Record entry := {
  operation : id;
  owner : issuer;
  kind : action
}.

(** The newest projected receipt is full. Every subsequent retirement
    decides only the previous full slot, never an older compact entry. *)
Record history := { last : entry; compact : list id }.

Definition advance (h : history) (next : entry) :=
  let previous := last h in
  {| last := next;
     compact := if keep (owner previous)
                then operation previous :: compact h
                else compact h |}.

Definition present (key : id) (h : history) :=
  operation (last h) = key \/ In key (compact h).

Theorem compact_monotone key h suffix :
  In key (compact h) -> In key (compact (fold_left advance suffix h)).
Proof.
  revert h. induction suffix as [|next tail IH]; simpl; intros h Found.
  - exact Found.
  - apply IH. unfold advance. simpl.
    destruct (keep (owner (last h))); simpl; auto.
Qed.

Theorem new_claim_visible e old evicted suffix :
  available (owner e) evicted = true ->
  present (operation e) (fold_left advance suffix {| last := e; compact := old |}).
Proof.
  intros Fresh. destruct suffix as [|next tail]; simpl.
  - left. reflexivity.
  - right. apply compact_monotone. unfold advance. simpl.
    rewrite (external_kept _ _ Fresh). left. reflexivity.
Qed.

Theorem transfer_visible e old suffix address :
  accepts (owner e) (kind e) address = true ->
  kind e = Transfer ->
  present (operation e) (fold_left advance suffix {| last := e; compact := old |}).
Proof.
  intros Valid Move. destruct suffix as [|next tail]; simpl.
  - left. reflexivity.
  - right. apply compact_monotone. unfold advance. simpl.
    rewrite Move in Valid. rewrite (transfer_kept _ _ Valid). left. reflexivity.
Qed.

Theorem automation_does_not_accumulate h next :
  keep (owner (last h)) = false ->
  compact (advance h next) = compact h.
Proof. intro Drop. unfold advance. simpl. now rewrite Drop. Qed.

End History.
