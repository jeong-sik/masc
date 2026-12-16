(** One original Keeper, fork id and frozen input. The queue and
    producer write different stores. [same] means the whole retained
    identity (including destination) agrees. [strict_ok] covers the
    queue snapshot, any required file and directory sync, and WAL
    retirement. [cached] names the exact current snapshot. A lost
    return or a stale revision in the producer's acknowledgement
    transaction cannot confirm a join. [observed] is the revision read
    inside that transaction after rechecking the original ticket, input
    and receipt. A destination can have closed since the request left.
    The revision at send time need not survive until this read. *)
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

(* The queue's publication and the producer's confirmation can be far
   apart. A strict write may fail after the primary became visible.
   Neither consumption nor outbox retirement creates a new reply. *)
Inductive response :=
| Lost
| Reply (at_publication : position) (same cached strict_ok : bool)
        (returned : option id).

Definition receive grant current observed (s : state) :=
  match grant with
  | Lost => None
  | Reply q same cached strict_ok returned =>
      commit q same cached strict_ok returned current observed s
  end.

Theorem receive_iff grant current observed next :
  receive grant current observed (F.Ready answer) = Some next <->
  next = F.Joined answer /\ current = observed /\
    exists q same cached strict_ok seen,
      grant = Reply q same cached strict_ok (Some seen) /\
      published q same cached strict_ok = true /\ eqb receipt seen = true.
Proof.
  split.
  - destruct grant as [|q same cached strict_ok returned]; simpl; [discriminate|].
    intro H. assert (N : next = F.Joined answer).
    { unfold commit, F.transition in H.
      destruct (current =? observed), (accepted q same cached strict_ok returned) in H;
        simpl in H; congruence. }
    subst next. apply commit_iff in H as (Same & Confirmed & seen & -> & Exact).
    repeat split; auto. now exists q, same, cached, strict_ok, seen.
  - intros (-> & -> & q & same & cached & strict_ok & seen & -> & Issued & Exact).
    simpl. apply commit_iff. repeat split; auto. now exists seen.
Qed.

Definition after_publication q :=
  match q with Unseen => Enqueued | _ => q end.

(* A trace follows the single retained identity under the queue lock.
   Each visible insertion is counted at Publish, including an insert for
   which strict synchronization or the return message failed. An unchanged
   publication cannot silently disappear from the stored history.
   The two removal paths require preservation of the consumed identity.
   Failed observations, conflicts and writes with no visible effect stutter. *)
Inductive history : position -> state -> response -> nat -> nat -> Prop :=
| Initial : history Unseen (F.Ready answer) Lost 0 0
| Publish q s prior n m same cached strict_ok returned :
    history q s prior n m -> matches q same = true ->
    history (after_publication q) s (Reply q same cached strict_ok returned)
            (if retained q then n else S n) m
| Lose q s grant n m :
    history q s grant n m -> history q s Lost n m
| Direct s grant n m :
    history Enqueued s grant n m -> history Consumed s grant n (S m)
| Outbox s grant n m :
    history Enqueued s grant n m -> history InOutbox s grant n (S m)
| Retire s grant n m :
    history InOutbox s grant n m -> history Consumed s grant n m
| Producer q s grant n m current observed next :
    history q s grant n m ->
    receive grant current observed s = Some next ->
    history q next Lost n m.

Theorem invariant q s grant n m :
  history q s grant n m ->
  n = (match q with Unseen => 0 | _ => 1 end) /\
  m = (match q with Unseen | Enqueued => 0 | _ => 1 end) /\
  (q = Unseen -> grant = Lost) /\
  (s = F.Ready answer \/ (s = F.Joined answer /\ q <> Unseen)).
Proof.
  intro H. induction H.
  - simpl. auto.
  - destruct q; simpl in *; intuition congruence.
  - intuition congruence.
  - simpl in *; intuition congruence.
  - simpl in *; intuition congruence.
  - simpl in *; intuition congruence.
  - destruct IHhistory as (N & M & Origin & Status).
    assert (Seen : q <> Unseen) by (intro E0; rewrite (Origin E0) in H0; discriminate).
    destruct Status as [-> | [-> _]].
    + apply receive_iff in H0. intuition congruence.
    + destruct grant; simpl in H0; [discriminate|].
      unfold commit, F.transition in H0. destruct (current =? observed); discriminate.
Qed.

Theorem one_admission_one_consumption q s grant n m :
  history q s grant n m ->
  n <= 1 /\ m <= n /\ F.settled s = Some answer /\
  (s = F.Joined answer -> n = 1).
Proof.
  intro H. destruct (invariant _ _ _ _ _ H) as (-> & -> & _ & [-> | [-> N]]);
    destruct q; simpl; intuition (congruence || lia).
Qed.

Theorem crash_then_consume (revision : nat) :
  eqb receipt receipt = true ->
  history Consumed (F.Ready answer) Lost 1 1 /\
  receive (Reply Consumed true false true (Some receipt))
    revision revision (F.Ready answer) = Some (F.Joined answer) /\
  history Consumed (F.Joined answer) Lost 1 1.
Proof.
  intro Refl.
  assert (Crash : history Consumed (F.Ready answer) Lost 1 1).
  { apply Direct. eapply (Lose _ _ (Reply Unseen true false true (Some receipt))).
    exact (Publish _ _ _ _ _ true false true (Some receipt) Initial eq_refl). }
  assert (Ack : receive (Reply Consumed true false true (Some receipt))
    revision revision (F.Ready answer) = Some (F.Joined answer)).
  { simpl. apply after_consumption. split; [reflexivity|].
    split; [reflexivity|]. split; [now right|now exists receipt]. }
  split; [assumption|]. split; [assumption|].
  exact (Producer _ _ _ _ _ _ _ _
    (Publish _ _ _ _ _ true false true (Some receipt) Crash eq_refl) Ack).
Qed.

Theorem late_confirmation (revision : nat) :
  eqb receipt receipt = true ->
  let grant := Reply Unseen true false true (Some receipt) in
  history Consumed (F.Ready answer) grant 1 1 /\
  receive grant revision revision (F.Ready answer) = Some (F.Joined answer) /\
  history Consumed (F.Joined answer) Lost 1 1.
Proof.
  intros Refl grant.
  assert (Delayed : history Consumed (F.Ready answer) grant 1 1).
  { apply Retire, Outbox. exact (Publish _ _ _ _ _ true false true (Some receipt) Initial eq_refl). }
  assert (Ack : receive grant revision revision (F.Ready answer) = Some (F.Joined answer)).
  { simpl. apply commit_iff. split; [reflexivity|].
    split; [reflexivity|now exists receipt]. }
  split; [assumption|]. split; [assumption|].
  exact (Producer _ _ _ _ _ _ _ _ Delayed Ack).
Qed.

(** A callback replaces a queue while holding one owner lock. Project
    fork rows to their arrival and immutable identity, and scheduled
    rows to arrival numbers. [before] and [after] contain just fork
    identities. A non-fork row always passes the fork inclusion test.
    Schedule insertions are checked separately against their archive.
    This trace covers a visible replacement. The adapter records a
    removed fork before publishing the new snapshot. *)
Section Replacement.
Context {Token Arrival : Type}.
Variable same_token : Token -> Token -> bool.
Hypothesis reflects : forall a b, same_token a b = true <-> a = b.

Definition contains t entries := existsb (same_token t) entries.

Lemma contains_iff t entries : contains t entries = true <-> In t entries.
Proof.
  unfold contains. rewrite existsb_exists. split.
  - intros [u [Member Same]]. apply reflects in Same. now subst.
  - intro Member. exists t. split; [assumption|]. now apply reflects.
Qed.

Definition replaces (before after : list Token) (prior : list Arrival) still_pending :=
  Q.Generation.retained (fun t => contains t before) after &&
  Q.Generation.retained still_pending prior.

Theorem replacement_iff before after prior still_pending :
  replaces before after prior still_pending = true <->
  (forall t, In t after -> In t before) /\
  (forall a, In a prior -> still_pending a = true).
Proof.
  unfold replaces. rewrite andb_true_iff, !Q.Generation.retained_iff.
  split; intros [A B]; split; try assumption; intros t Hin.
  - apply contains_iff. now apply A.
  - apply contains_iff. now apply A.
Qed.

Definition next_position q (present : bool) :=
  match q with
  | Enqueued => if present then Enqueued else Consumed
  | _ => q
  end.

Definition next_count q (present : bool) m :=
  match q with Enqueued => if present then m else S m | _ => m end.

Theorem replacement_history q s grant n m t before after prior still_pending :
  history q s grant n m ->
  (In t before <-> q = Enqueued) ->
  replaces before after prior still_pending = true ->
  let present := contains t after in
  let q' := next_position q present in
  (forall a, In a prior -> still_pending a = true) /\
  (In t after <-> q' = Enqueued) /\
  history q' s grant n (next_count q present m).
Proof.
  intros Trace Before Passed. apply replacement_iff in Passed as [Subset Kept].
  cbv zeta. split; [exact Kept|].
  rewrite <- contains_iff. destruct (contains t after) eqn:Present.
  - pose proof (Subset t (proj1 (contains_iff _ _) Present)) as Old.
    apply Before in Old; subst q. cbn. split; [split; reflexivity | exact Trace].
  - destruct q; cbn; split; try (split; discriminate); try assumption.
    now apply Direct.
Qed.

Theorem replacement_preserves_answer q s grant n m t before after prior still_pending :
  history q s grant n m ->
  (In t before <-> q = Enqueued) ->
  replaces before after prior still_pending = true ->
  F.settled s = Some answer /\
  next_count q (contains t after) m <= n /\ n <= 1 /\
  (s = F.Joined answer -> n = 1) /\
  (forall a, In a prior -> still_pending a = true).
Proof.
  intros H Member Valid.
  destruct (replacement_history _ _ _ _ _ _ _ _ _ _ H Member Valid) as [Kept [_ Trace]].
  pose proof (one_admission_one_consumption _ _ _ _ _ Trace). tauto.
Qed.
End Replacement.

End Producer.
End Handoff.
