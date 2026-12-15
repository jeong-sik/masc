(** A queue id is shared by all external operations on one Keeper.
    Automatic turn completions and schedule withdrawals have canonical
    addresses. Only a *new* external claim runs [available]. A retained
    operation is compared with its recorded request first. *)
From Coq Require Import List Bool.
Import ListNotations.

Inductive issuer := Operator | Scheduled | Turn.
Inductive action := Cancel | Transfer | Acknowledge.

Definition available (owner : issuer) (evicted : bool) : bool :=
  match owner with Operator => negb evicted | Scheduled | Turn => false end.

(** At displacement the adapter checks the typed turn completion
    or the full scheduled address, including source and admission.
    An older paused ACK may still have its own durable requester. *)
Definition keep (who : issuer) (what : action) (paused : unit -> bool) :=
  match what, who with
  | Cancel, Scheduled => false
  | Acknowledge, Turn => paused tt
  | _, _ => true
  end.

Theorem available_iff who evicted :
  available who evicted = true <-> who = Operator /\ evicted = false.
Proof. destruct who, evicted; simpl; intuition congruence. Qed.

Theorem retired_busy who : available who true = false.
Proof. destruct who; reflexivity. Qed.

Theorem transfer_kept who paused : keep who Transfer paused = true.
Proof. destruct who; reflexivity. Qed.

Theorem paused_ack_kept who paused :
  paused tt = true -> keep who Acknowledge paused = true.
Proof. destruct who; simpl; auto. Qed.

Theorem dropped_iff who what paused :
  keep who what paused = false <->
    (who = Scheduled /\ what = Cancel) \/
    (who = Turn /\ what = Acknowledge /\ paused tt = false).
Proof. destruct who, what; simpl; intuition congruence. Qed.

Theorem external_kept who evicted what paused :
  available who evicted = true -> keep who what paused = true.
Proof. rewrite available_iff. intros [-> _]. destruct what; reflexivity. Qed.

Section History.
Context {id : Type}.
Record entry := {
  operation : id;
  owner : issuer;
  kind : action;
  standing : unit -> bool
}.

(** The newest projected receipt is full. Every subsequent retirement
    decides only the previous full slot, never an older compact entry. *)
Record history := { last : entry; compact : list id }.

Definition advance (h : history) (next : entry) :=
  let previous := last h in
  {| last := next;
     compact := if keep (owner previous) (kind previous) (standing previous)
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
    destruct (keep (owner (last h)) (kind (last h)) (standing (last h))); simpl; auto.
Qed.

Theorem new_claim_visible e old evicted suffix :
  available (owner e) evicted = true ->
  present (operation e) (fold_left advance suffix {| last := e; compact := old |}).
Proof.
  intros Fresh. destruct suffix as [|next tail]; simpl.
  - left. reflexivity.
  - right. apply compact_monotone. unfold advance. simpl.
    rewrite (external_kept _ _ (kind e) (standing e) Fresh). left. reflexivity.
Qed.

Theorem transfer_visible e old suffix :
  kind e = Transfer ->
  present (operation e) (fold_left advance suffix {| last := e; compact := old |}).
Proof.
  intros Move. destruct suffix as [|next tail]; simpl.
  - left. reflexivity.
  - right. apply compact_monotone. unfold advance. simpl.
    rewrite Move, transfer_kept. left. reflexivity.
Qed.

Theorem automation_does_not_accumulate h next :
  keep (owner (last h)) (kind (last h)) (standing (last h)) = false ->
  compact (advance h next) = compact h.
Proof. intro Drop. unfold advance. simpl. now rewrite Drop. Qed.

End History.
