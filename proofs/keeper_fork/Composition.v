(** One original Keeper, fork id and frozen input. The queue and
    producer write different stores. [same] means the whole retained
    identity (including destination) agrees. [strict_ok] covers the
    queue snapshot, any required file and directory sync, and WAL
    retirement. [cached] names the exact current snapshot. A lost
    return or a stale producer revision still cannot confirm a join. *)
From Coq Require Import List Bool PeanoNat Lia.
From MascEventQueueTransition Require EventQueueTransitionLaws.
From MascKeeperFork Require KeeperForkLaws.

Module F := KeeperForkLaws.
Module Q := EventQueueTransitionLaws.
Module P := Q.Publication.
Module V := Q.Verdict.

Module Handoff.
Inductive position := Unseen | Enqueued | InOutbox | Consumed.

Definition matches (where_ : position) (same : bool) :=
  match where_ with
  | Unseen => true
  | Enqueued | InOutbox => same
  | Consumed =>
      match V.observe true same true with
      | V.Settled => true
      | _ => false
      end
  end.

Definition retained where_ :=
  match where_ with Unseen => false | _ => true end.

Definition published where_ same cached (strict_ok : bool) :=
  matches where_ same &&
    match P.plan (retained where_) true cached with
    | P.Refresh => true
    | P.Write | P.Reconfirm => strict_ok
    | P.Keep => false
    end.

Theorem publication_iff where_ same cached strict_ok :
  published where_ same cached strict_ok = true <->
  (where_ = Unseen /\ strict_ok = true) \/
  (where_ <> Unseen /\ same = true /\ (cached = true \/ strict_ok = true)).
Proof. destruct where_, same, cached, strict_ok; simpl; intuition congruence. Qed.

Section Producer.
Context {D R E id : Type}.
Variable eqb : id -> id -> bool.
Variable receipt : id.
Variable mode : F.scope.
Variable answer : F.outcome D R E.
Local Notation state := (F.phase D R E).

Definition accepted where_ same cached strict_ok returned :=
  if published where_ same cached strict_ok
  then F.replay_delivery eqb receipt returned
  else F.Not_confirmed.

Definition commit where_ same cached strict_ok returned current observed (s : state) :=
  F.transition Nat.eqb mode current observed s
    (F.Join (accepted where_ same cached strict_ok returned)).

Theorem commit_iff where_ same cached strict_ok returned current observed :
  commit where_ same cached strict_ok returned current observed (F.Ready answer) =
    Some (F.Joined answer) <->
  current = observed /\ published where_ same cached strict_ok = true /\
    exists seen, returned = Some seen /\ eqb receipt seen = true.
Proof.
  unfold commit, F.transition, accepted.
  rewrite <- Nat.eqb_eq, <- F.replay_requires_receipt.
  destruct (current =? observed), (published where_ same cached strict_ok),
           returned as [seen|]; simpl; try destruct (eqb receipt seen);
    simpl; intuition congruence.
Qed.

Theorem after_consumption same cached strict_ok returned current observed :
  commit Consumed same cached strict_ok returned current observed (F.Ready answer) =
    Some (F.Joined answer) <->
  current = observed /\ same = true /\ (cached = true \/ strict_ok = true) /\
    exists seen, returned = Some seen /\ eqb receipt seen = true.
Proof. rewrite commit_iff, publication_iff. intuition congruence. Qed.

Theorem no_return where_ same cached strict_ok current observed :
  commit where_ same cached strict_ok None current observed (F.Ready answer) = None.
Proof.
  unfold commit, F.transition, accepted.
  destruct (current =? observed), (published where_ same cached strict_ok); reflexivity.
Qed.

Theorem conflict where_ cached strict_ok returned current observed :
  where_ <> Unseen ->
  commit where_ false cached strict_ok returned current observed (F.Ready answer) = None.
Proof. intro H. destruct where_; try contradiction;
  unfold commit, F.transition; destruct (current =? observed); reflexivity. Qed.

Theorem stale_producer where_ same cached strict_ok returned current observed :
  current <> observed ->
  commit where_ same cached strict_ok returned current observed (F.Ready answer) = None.
Proof.
  intro H. unfold commit, F.transition. now apply Nat.eqb_neq in H; rewrite H.
Qed.

(* A durable insert can become visible before any reply. Producer CAS,
   direct acknowledgement, transfer into the outbox and retirement are
   distinct steps. Failed reads and uncommitted writes stutter. *)
Inductive history : position -> state -> nat -> nat -> Prop :=
| Initial : history Unseen (F.Ready answer) 0 0
| Insert s n m :
    history Unseen s n m -> history Enqueued s (S n) m
| Direct s n m :
    history Enqueued s n m -> history Consumed s n (S m)
| Outbox s n m :
    history Enqueued s n m -> history InOutbox s n (S m)
| Retire s n m :
    history InOutbox s n m -> history Consumed s n m
| Producer q n m s s' same cached strict_ok returned current observed :
    history q s n m -> q <> Unseen ->
    commit q same cached strict_ok returned current observed s = Some s' ->
    history q s' n m.

Theorem invariant q s n m :
  history q s n m ->
  n = (match q with Unseen => 0 | _ => 1 end) /\
  m = (match q with Unseen | Enqueued => 0 | _ => 1 end) /\
  (s = F.Ready answer \/ (s = F.Joined answer /\ q <> Unseen)).
Proof.
  intro H. induction H; simpl in *; try solve [intuition congruence].
  destruct IHhistory as (N & M & Status).
  unfold commit, F.transition in H1.
  destruct (current =? observed); try discriminate.
  destruct Status as [-> | [-> _]]; destruct (accepted _ _ _ _ _) in H1;
    simpl in H1; intuition congruence.
Qed.

Theorem one_admission_one_consumption q s n m :
  history q s n m ->
  n <= 1 /\ m <= n /\ F.settled s = Some answer /\
  (s = F.Joined answer -> n = 1).
Proof.
  intro H. destruct (invariant _ _ _ _ H) as (-> & -> & [-> | [-> N]]);
    destruct q; simpl; intuition (congruence || lia).
Qed.

Theorem crash_then_consume (revision : nat) :
  eqb receipt receipt = true ->
  history Consumed (F.Joined answer) 1 1.
Proof.
  intro Refl.
  eapply (Producer Consumed _ _ (F.Ready answer) _ true false true
    (Some receipt) revision revision).
  - apply Direct, Insert, Initial.
  - discriminate.
  - apply after_consumption. split; [reflexivity|].
    split; [reflexivity|]. split; [now right|now exists receipt].
Qed.

End Producer.
End Handoff.
