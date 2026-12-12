(** Identity of the single outstanding ask in one Writer mailbox.
    A small display counter may wrap. A fiber and its completion share
    a freshly allocated ticket, independent of that counter. *)
From Coq Require Import List Arith Lia Bool.
Import ListNotations.
Set Implicit Arguments.

Definition number limit last := if last <? limit then S last else 1.

Theorem displayed_positive limit last :
  0 < limit -> 1 <= number limit last <= limit.
Proof.
  intro H. unfold number. destruct (last <? limit) eqn:E; [apply Nat.ltb_lt in E|]; lia.
Qed.

Theorem rollover limit : number limit limit = 1.
Proof. unfold number. now rewrite Nat.ltb_irrefl. Qed.

Definition current {A} (same : A -> A -> bool) held returned := same held returned.

Inductive change (A : Type) :=
  | Keep | Start (now : A) | Cancel | Replace (now : A).
Arguments Keep {A}.
Arguments Start {A} _.
Arguments Cancel {A}.
Arguments Replace {A} _.

Definition follow {A} (same : A -> A -> bool) before after :=
  match before, after with
  | None, None => Keep
  | Some was, Some now => if current same was now then Keep else Replace now
  | None, Some now => Start now
  | Some _, None => Cancel
  end.

Section Fiber.
Context {A T : Type} (ticket : A -> T)
    (same : T -> T -> bool) (equal : forall a b, same a b = true <-> a = b).
Definition by_ticket x y := same (ticket x) (ticket y).
Definition run held (action : change A) :=
  match action with
  | Keep => held
  | Cancel => None
  | Start a | Replace a => Some (ticket a)
  end.

Theorem follows_owner before after :
  run (option_map ticket before) (follow by_ticket before after) = option_map ticket after.
Proof.
  destruct before as [x|],after as [y|]; cbn; auto.
  unfold current,by_ticket. destruct (same (ticket x) (ticket y)) eqn:E; cbn; auto.
  now rewrite (proj1 (equal _ _) E).
Qed.

Theorem unchanged_fiber before after :
  follow by_ticket before after = Keep <->
  option_map ticket before = option_map ticket after.
Proof.
  destruct before as [x|],after as [y|]; cbn; try (intuition discriminate).
  unfold current,by_ticket. destruct (same (ticket x) (ticket y)) eqn:E.
  - apply equal in E. intuition congruence.
  - split; [discriminate|]. intro H. injection H as H. apply equal in H. congruence.
Qed.

Theorem replacement_only x y :
  follow by_ticket (Some x) (Some y) = Replace y <-> ticket x <> ticket y.
Proof.
  cbn. unfold current,by_ticket. rewrite <- equal.
  destruct (same (ticket x) (ticket y)); intuition discriminate.
Qed.
End Fiber.

(** [issued] is a ghost ordinal for ticket creation. There is no
    machine-integer allocation counter. The concrete writer uses a
    fresh OCaml reference whose identity is unique while held. *)
Module Session.
Record state := State {
  issued : nat;
  display : nat;
  active : option nat;
  committed : list nat }.

Definition initial := State 0 0 None [].
Inductive event :=
  | Begin
  | Withdraw
  | Finish (id : nat) (writes : bool)
  | Other.

Definition accepts s id :=
  match active s with Some now => current Nat.eqb now id | None => false end.

Definition advance limit s e :=
  match e with
  | Begin => State (S (issued s)) (number limit (display s))
                 (Some (S (issued s))) (committed s)
  | Withdraw => State (issued s) (display s) None (committed s)
  | Finish id writes =>
    if accepts s id then
      State (issued s) (display s) None
        (if writes then id :: committed s else committed s)
    else s
  | Other => s
  end.

Theorem current_only s id : accepts s id = true <-> active s = Some id.
Proof.
  unfold accepts,current. destruct (active s); [rewrite Nat.eqb_eq|]; intuition congruence.
Qed.

Theorem late_dropped limit s id writes :
  active s <> Some id -> advance limit s (Finish id writes) = s.
Proof.
  intro H. cbn. destruct (accepts s id) eqn:E; auto. apply current_only in E. congruence.
Qed.

Theorem consumes limit s id writes :
  active s = Some id ->
  active (advance limit s (Finish id writes)) = None /\
  committed (advance limit s (Finish id writes)) =
    if writes then id :: committed s else committed s.
Proof. intros H. cbn. rewrite (proj2 (current_only s id) H). auto. Qed.

Definition valid s :=
  NoDup (committed s) /\
  Forall (fun id => 0 < id <= issued s) (committed s) /\
  (forall id, active s = Some id ->
      id = issued s /\ 0 < id /\ ~In id (committed s)).

Lemma initial_valid : valid initial.
Proof. unfold valid. cbn. repeat split; try constructor; discriminate. Qed.

Lemma preserves limit s e : valid s -> valid (advance limit s e).
Proof.
  intros V. pose proof V as [Unique [Bound Open]].
  destruct e as [| |id writes|]; [| | |exact V].
  - unfold valid. cbn. rewrite Forall_forall in Bound |- *. split; [exact Unique|].
    split.
    + intros i I. specialize (Bound i I). lia.
    + intros i E. injection E as E. split; [lia|]. split; [lia|].
      intro I. specialize (Bound i I). lia.
  - unfold valid. cbn. intuition congruence.
  - cbn. destruct (accepts s id) eqn:E; [|exact V].
    apply current_only in E. destruct (Open id E) as [N [P Fresh]].
    unfold valid. cbn. destruct writes; repeat split; try assumption;
      try (constructor; auto; lia); congruence.
Qed.

Definition execute limit events := fold_left (advance limit) events initial.

Theorem invariant limit events : valid (execute limit events).
Proof.
  induction events using rev_ind.
  - apply initial_valid.
  - unfold execute in *. rewrite fold_left_app. apply preserves. auto.
Qed.

Theorem answer_at_most_once limit events :
  NoDup (committed (execute limit events)).
Proof. exact (proj1 (invariant limit events)). Qed.

Theorem answer_only_when_current limit s e row :
  committed (advance limit s e) = row :: committed s ->
  e = Finish row true /\ active s = Some row.
Proof.
  assert (N : committed s <> row :: committed s).
  { intro H. apply (f_equal (@length nat)) in H. cbn in H. lia. }
  destruct e as [| |id writes|]; cbn; try contradiction.
  destruct (accepts s id) eqn:E; [|contradiction].
  apply current_only in E. destruct writes; cbn; intuition congruence.
Qed.

Theorem repeated_callback limit events id writes :
  In id (committed (execute limit events)) ->
  advance limit (execute limit events) (Finish id writes) = execute limit events.
Proof.
  intro H. apply late_dropped. intro A.
  destruct (invariant limit events) as [_ [_ Live]]. now apply (proj2 (proj2 (Live id A))).
Qed.

Theorem display_is_not_identity :
  let s := execute 1 [Begin; Withdraw; Begin] in
  display s = 1 /\ active s = Some 2 /\
  advance 1 s (Finish 1 true) = s /\
  committed (advance 1 s (Finish 2 true)) = [2].
Proof. repeat split. Qed.
End Session.
