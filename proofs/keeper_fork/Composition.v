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
From Stdlib Require Import List Bool PeanoNat Lia.
From MascReceiptWaitState Require ReceiptWaitStateLaws.
From MascChatOperationReducer Require ChatOperationReducerLaws Composition.
From MascKeeperScheduling Require KeeperSchedulingLaws Composition.
From MascEventQueueTransition Require EventQueueTransitionLaws.
From MascKeeperCycle Require KeeperCycleLaws.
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
Local Abbreviation state := (F.phase D R E).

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

(** Which waiting chat turn the Owner starts while channel forks hold rooms.
    A room is one Slack thread or one Discord channel. A fork of the Keeper's
    present lifetime holds its room until it joins. A fork of an earlier
    lifetime holds it only while it runs or sends. A send whose end is unknown
    holds it in both cases ([Keeper_fork_order]). The store passes over a row
    that its own phase or receipts block, and a row whose room is held. It
    starts the first row that is left
    ([Keeper_chat_operation_queue.claim_next]).

    The Owner publishes such a scan and gives the free slot to a line with it
    ([Keeper_owner]). The claim scans again and can find other rows and other
    forks. One scan reads the fork journal at most once. [None] is a journal
    that does not read. *)
Module RoomTurn.
Module R := MascReceiptWaitState.ReceiptWaitStateLaws.
Module A := R.Admission.
Module O := MascChatOperationReducer.ChatOperationReducerLaws.
Module C := MascChatOperationReducer.Composition.Claim.
Module S := MascKeeperScheduling.KeeperSchedulingLaws.
Module Slot := MascKeeperScheduling.Composition.Handoff.

Section Rooms.
Context {id D R P Token : Type}.
Variable eq_id : id -> id -> bool.
Variable same : Token -> Token -> bool.
Hypothesis exact : forall a b, same a b = true <-> a = b.

Record waiting := { turn : C.row; room : option (F.conversation_key id) }.

(** [own] says that the fork belongs to the Keeper's present lifetime. *)
Record fork := {
  place : F.conversation_key id;
  own : bool;
  stage : F.phase D R P
}.

Definition holds f := F.room_predecessor (own f) (stage f).
Definition held := option_map (fun forks => map place (filter holds forks)).
Definition free journal w := F.may_claim_turn eq_id (room w) (held journal).

(** The row that can start, and whether the scan passed over a row because
    the journal did not read. *)
Fixpoint scan journal rows :=
  match rows with
  | nil => (None, false)
  | w :: rest =>
      if C.eligible (turn w) then
        if free journal w then (Some w, false)
        else let (found, missing) := scan journal rest in
             (found, negb (S.is_some_bool journal) || missing)
      else scan journal rest
  end.
Definition next journal rows := fst (scan journal rows).

(** Whether the Owner reads the queue again and offers the slot, when it
    looks at its retry waits. [due] is a published deadline that passed.
    [changed] is a wait that the store replaced just now. *)
Definition observes journal rows due changed :=
  F.retry_observation (snd (scan journal rows)) due changed
    (S.is_some_bool (next journal rows)).

(** The rows that the slot's own model reads. *)
Definition open journal rows := map turn (filter (free journal) rows).

Lemma next_is_first journal rows :
  option_map turn (next journal rows) = C.first (open journal rows).
Proof.
  unfold next, open. induction rows as [|w rest IH]; [reflexivity|]. simpl.
  destruct (C.eligible (turn w)) eqn:Can, (free journal w); simpl;
    rewrite ?Can; try exact IH; try reflexivity.
  destruct (scan journal rest). exact IH.
Qed.

Theorem next_iff journal rows w :
  next journal rows = Some w <->
  exists earlier later, rows = earlier ++ w :: later /\
    C.eligible (turn w) = true /\ free journal w = true /\
    Forall (fun x => C.eligible (turn x) = false \/ free journal x = false)
      earlier.
Proof.
  unfold next. split.
  - induction rows as [|x rest IH]; [discriminate|]. simpl.
    destruct (C.eligible (turn x)) eqn:Can;
      [destruct (free journal x) eqn:Free|].
    + intro H. inversion H; subst. exists nil, rest. repeat split; auto.
    + destruct (scan journal rest). simpl in *. intro H.
      destruct (IH H) as (p & s & -> & Ready & Open & Past).
      exists (x :: p), s. repeat split; auto.
    + intro H. destruct (IH H) as (p & s & -> & Ready & Open & Past).
      exists (x :: p), s. repeat split; auto.
  - intros (p & s & -> & Ready & Open & Past).
    induction Past as [|x p No _ IH]; simpl; [now rewrite Ready, Open|].
    destruct (C.eligible (turn x)); [|exact IH].
    destruct No as [No| ->]; [discriminate|].
    destruct (scan journal (p ++ w :: s)). exact IH.
Qed.

(** A chat turn never starts in a room where an earlier fork can still write,
    nor before a fork of the present lifetime has joined. *)
Theorem starts_in_a_quiet_room journal rows w k :
  next journal rows = Some w -> room w = Some k ->
  exists forks, journal = Some forks /\
    forall f, In f forks -> F.same_conversation eq_id k (place f) = true ->
      own f = false /\ F.occupied (stage f) = false.
Proof.
  rewrite next_iff. intros (p & s & _ & _ & Open & _) Room.
  unfold free in Open. rewrite Room in Open.
  destruct journal as [forks|]; [|discriminate].
  exists forks. split; [reflexivity|]. intros f Here There.
  destruct (holds f) eqn:Holds.
  - assert (In (place f) (map place (filter holds forks))) as Busy
      by now apply in_map, filter_In.
    pose proof (proj1 (F.claim_respects_all_rooms eq_id k _) Open _ Busy).
    congruence.
  - unfold holds, F.room_predecessor in Holds.
    now apply orb_false_iff in Holds as [-> ->].
Qed.

(** [f] is a fork that holds the room of [w]. *)
Definition waits_for forks w f :=
  In f forks /\ holds f = true /\
  exists k, room w = Some k /\ F.same_conversation eq_id k (place f) = true.

Lemma not_free forks w :
  free (Some forks) w = false -> exists f, waits_for forks w f.
Proof.
  unfold free, F.may_claim_turn. simpl.
  destruct (room w) as [k|] eqn:Room; [|discriminate].
  rewrite negb_false_iff, existsb_exists. intros (p & Here & Same).
  apply in_map_iff in Here. destruct Here as (f & <- & Here).
  apply filter_In in Here. destruct Here as [Here Holds].
  exists f. unfold waits_for. eauto.
Qed.

Lemma nothing_next journal rows w :
  next journal rows = None -> In w rows -> C.eligible (turn w) = true ->
  free journal w = false /\
  (journal = None -> snd (scan journal rows) = true).
Proof.
  unfold next. induction rows as [|x rest IH]; [contradiction|]. simpl.
  intros Nothing Here Can.
  destruct (C.eligible (turn x)) eqn:Ready;
    [destruct (free journal x) eqn:Free; [discriminate|]|].
  - destruct (scan journal rest). simpl in *. split; [|now intros ->].
    destruct Here as [->|Here]; [exact Free|]. now apply IH.
  - destruct Here as [->|Here]; [congruence|]. auto.
Qed.

(** When the Owner looks and does not read the queue again, no turn misses the
    slot. This reading has no turn that can start, and each turn that only its
    room holds back waits for a fork that the reading names. *)
Theorem skipped_observation journal rows due changed :
  observes journal rows due changed = false ->
  due = false /\ changed = false /\ next journal rows = None /\
  forall w, In w rows -> C.eligible (turn w) = true ->
    exists forks f, journal = Some forks /\ waits_for forks w f.
Proof.
  unfold observes, F.retry_observation. rewrite !orb_false_iff.
  intros [[[Read ->] ->] Ready].
  destruct (next journal rows) as [x|] eqn:Next; [discriminate|].
  repeat split. intros w Here Can.
  destruct (nothing_next _ _ _ Next Here Can) as [Held Unread].
  destruct journal as [forks|]; [|now rewrite Unread in Read].
  destruct (not_free _ _ Held) as [f Waits]. eauto.
Qed.

(** While the journal does not read, only a turn without a room can start.
    One row that its role, phase and receipts let start is enough for the
    Owner to read again, whatever the other reasons say. *)
Theorem unreadable_journal rows due changed w :
  In w rows -> C.eligible (turn w) = true ->
  observes None rows due changed = true /\
  forall x, next None rows = Some x -> room x = None.
Proof.
  intros Here Can. split.
  - unfold observes, F.retry_observation.
    destruct (next None rows) eqn:Next; [now rewrite orb_true_r|].
    now rewrite (proj2 (nothing_next _ _ _ Next Here Can) eq_refl).
  - intros x Next. destruct (room x) as [k|] eqn:Room; [|reflexivity].
    destruct (starts_in_a_quiet_room _ _ _ _ Next Room) as (? & [=] & _).
Qed.

(** While some turn can start and the Owner is open for chat, a free slot goes
    to the chat line now or after one turn of the other line. *)
Theorem next_takes_the_slot choice last parked (token : Token) journal rows w :
  next journal rows = Some w ->
  let slot line := Slot.reserve token choice line true false
    (open journal rows) parked in
  slot last = S.Permit.Reserved token \/
  slot last = S.Permit.Busy /\
  slot (Some S.Sl_autonomous) = S.Permit.Reserved token.
Proof.
  intros Next slot.
  unfold slot, Slot.reserve, Slot.winner, Slot.ready, C.select.
  rewrite <- next_is_first, Next.
  destruct choice, last as [[]|], parked; simpl; auto.
Qed.

(** The child that holds the slot gets the next row of its own reading. A
    room that a fork took after the offer is passed over. *)
Theorem claim_reads_again journal rows token :
  Slot.take same (S.Permit.Reserved token) (Some token) true false
    (open journal rows) = option_map turn (next journal rows).
Proof.
  unfold Slot.take, C.select. simpl.
  now rewrite (proj2 (exact token token) eq_refl), next_is_first.
Qed.

Section Retry.
Context {T : Type}.
Variable eqb : T -> T -> bool.
Hypothesis eqb_exact : forall x y, eqb x y = true <-> x = y.
Variable cooling : T -> bool.

(** The wait that the Owner still holds for one queued retry. It keeps a
    replacement only while that has a deadline. *)
Definition kept old proposed stored :=
  match A.witness eqb old proposed stored with
  | A.Discard => None
  | A.Prior => Some old
  | A.Replacement =>
      match proposed with
      | Some new => if cooling new then Some new else None
      | None => None
      end
  end.

(** The Owner asked the store to replace a wait, and the answer was lost. The
    store holds the old wait or the new one. The retry is not forgotten: the
    Owner holds the same wait as the store, or it reads the queue again, or
    the turn waits for a fork that this reading names. *)
Theorem lost_answer old new stored early journal rows w :
  stored = old \/ stored = new ->
  In w rows ->
  C.role (turn w) <> O.Role_batch_member ->
  ~ In R.Obs_pending (C.ledger (turn w)) ->
  C.phase (turn w) = A.Retry (cooling stored && early) ->
  kept old (Some new) (Some stored) = Some stored \/
  observes journal rows false false = true \/
  exists forks f, journal = Some forks /\ waits_for forks w f.
Proof.
  intros Which Here Role Clear Phase.
  destruct (cooling stored) eqn:Cools.
  - left. unfold kept, A.witness. destruct (eqb stored new) eqn:New.
    + apply eqb_exact in New. subst. now rewrite Cools.
    + destruct Which as [->| ->].
      * now rewrite (proj2 (eqb_exact old old) eq_refl).
      * now rewrite (proj2 (eqb_exact new new) eq_refl) in New.
  - right. destruct (observes journal rows false false) eqn:Look; [auto|].
    destruct (skipped_observation _ _ _ _ Look) as (_ & _ & _ & Waits).
    right. apply Waits; [exact Here|].
    apply C.eligible_iff. rewrite Phase. auto.
Qed.
End Retry.
End Rooms.

(** One thread, and a turn behind it that has no room. A reply whose send
    is unknown no longer holds the thread once it joined. *)
Theorem room_order_control :
  let thread := F.SlackThread 1 2 3 in
  let row n r :=
    {| turn := C.make n O.Role_standalone A.Plain nil; room := r |} in
  let inside := row 1 (Some thread) in
  let outside := row 2 None in
  let forks s : option (list (@fork nat unit unit unit)) :=
    Some ({| place := thread; own := false; stage := s |} :: nil) in
  let starts journal := next Nat.eqb journal (inside :: outside :: nil) in
  starts (forks F.Running) = Some outside /\
  starts (forks (F.Joined (F.Uncertain tt tt))) = Some inside /\
  starts (forks F.Waiting) = Some inside /\
  starts None = Some outside /\
  observes Nat.eqb (forks F.Running) (inside :: nil) false false = false /\
  observes (D := unit) (R := unit) (P := unit) Nat.eqb None (inside :: nil)
    false false = true.
Proof. repeat split. Qed.
End RoomTurn.

(** After the warm-up, a heartbeat turn that took no approval's row can carry
    the first ready approval in the queue, unless that approval goes to another
    turn, or one of the turn's rows came from a Slack or Discord conversation
    or reports a finished fork ([select_hitl_resolutions]). A turn that
    completes, stops at a checkpoint or fails after the provider answered
    records the approvals that it carried, except a call of the host whose
    result is not written yet ([settle_hitl_continuations]). *)
Module Grant.
Module E := MascKeeperCycle.KeeperCycleLaws.Exit.
Module T := MascKeeperScheduling.KeeperSchedulingLaws.Turn_rows.

Section Turn.
Context {Meta Route Approval : Type}.
(** The approval goes to a turn of its own route ([elsewhere] below). *)
Variable conversation : Approval -> bool.

(** One admitted row. *)
Record stimulus := {
  resolved : option Approval;
  in_conversation : bool;
  fork_done : bool
}.

Definition own_approvals := flat_map (fun s =>
  match resolved s with Some a => a :: nil | None => nil end).

(** [warm] is past the warm-up. [waiting] is the first ready approval in the
    queue. If the batch's own approvals changed since admission, no turn runs
    and none is carried. *)
Definition carried (warm : bool) batch (waiting : option Approval) :=
  match own_approvals batch with
  | nil =>
      if negb warm || existsb fork_done batch then nil else
      match waiting with
      | Some a =>
          if F.allow_peek (existsb in_conversation batch) (conversation a) then a :: nil
          else nil
      | None => nil
      end
  | own => own
  end.

(** [settled] is false for an approved call of the host whose result is not
    written when the turn ends, and for the unused approval of a call that the
    Keeper makes when the work of the turn goes on. When the work ends that
    approval is closed. A rejected one has nothing to wait for
    ([Keeper_approval_queue_delivery.settled_continuation_readiness], which
    asks [approved_effect]). *)
Variable settled : Approval -> bool.
Definition recorded (answered : Route -> bool) (x : E.outcome Meta Route)
    (approvals : list Approval) :=
  match E.continuation answered x with
  | E.Pending => nil
  | E.Recorded | E.After_answer _ => filter settled approvals
  end.

(** The ends that record what the turn carried. *)
Definition settles (answered : Route -> bool) (x : E.outcome Meta Route) :=
  (exists m, x = E.Completed m) \/ x = E.Checkpointed \/
  exists r, x = E.Failed r /\ answered r = true.

Theorem recorded_iff answered x approvals a :
  In a (recorded answered x approvals) <->
  In a approvals /\ settled a = true /\ settles answered x.
Proof.
  unfold recorded, settles. destruct x; simpl;
    try destruct (answered route) eqn:Answer; simpl; rewrite ?filter_In; split;
    intros; repeat match goal with
    | H : _ /\ _ |- _ => destruct H
    | H : _ \/ _ |- _ => destruct H
    | H : exists _, _ |- _ => destruct H
    end; try discriminate; try contradiction; eauto 7; congruence.
Qed.

(** When a turn that took no approval's row records the first ready one. The
    heartbeat and the fork law say whether the turn carries it. The cycle law
    says whether the turn's end records it. The turn does not look at an
    approval behind the first one. *)
Theorem borrowed_iff answered x warm batch a :
  own_approvals batch = nil ->
  In a (recorded answered x (carried warm batch (Some a))) <->
  (warm = true /\ existsb fork_done batch = false /\
   existsb in_conversation batch = false /\ conversation a = false) /\
  settled a = true /\ settles answered x.
Proof.
  intro None_own. rewrite recorded_iff. unfold carried. rewrite None_own.
  unfold F.allow_peek.
  destruct warm, (existsb fork_done batch), (existsb in_conversation batch), (conversation a);
    simpl; intuition congruence.
Qed.

(** However the turn ends, it records an approval that goes to a turn of its
    own route only when it took that approval's own row. An approval that waits
    for another thread's turn stays unrecorded. *)
Theorem conversation_approval_needs_its_row answered x warm batch waiting a :
  In a (recorded answered x (carried warm batch waiting)) ->
  conversation a = true -> In a (own_approvals batch).
Proof.
  rewrite recorded_iff. intros [Carried _] Conversation. unfold carried in Carried.
  destruct (own_approvals batch); [|exact Carried].
  destruct (negb warm || existsb fork_done batch); [contradiction|].
  destruct waiting as [b|]; [|contradiction].
  destruct (F.allow_peek _ _) eqn:Lent; [|contradiction].
  apply F.peek_has_no_conversation in Lent. destruct Lent as [_ Other].
  destruct Carried as [->|[]]. congruence.
Qed.
End Turn.

(** The approvals that a turn can use. *)
Section Use.
Context {Approval Channel : Type}.
Variables same_talk same_route : Channel -> Channel -> bool.
Variable place_of : Channel -> T.place.
Variable home : Channel.
Hypothesis route_self : forall c, place_of c <> T.Nowhere -> same_route c c = true.
Hypothesis route_sym : forall a b, same_route a b = true -> same_route b a = true.
Hypothesis route_trans : forall a b c,
  same_route a b = true -> same_route b c = true -> same_route a c = true.
Hypothesis route_talks : forall a b, same_route a b = true -> same_talk a b = true.
Hypothesis talk_sym : forall a b, same_talk a b = true -> same_talk b a = true.
Hypothesis talk_trans : forall a b c,
  same_talk a b = true -> same_talk b c = true -> same_talk a c = true.
Hypothesis home_is : forall c, place_of c = T.Home -> same_route c home = true.
Hypothesis home_route : forall c, same_talk c home = true -> same_route c home = true.

(** [asked]: where the call of the approval was asked. [reviewed]: the Gate
    lets the call through only on that route. *)
Variable asked : Approval -> Channel.
Variable reviewed : Approval -> bool.
Hypothesis a_review_names_a_place : forall a,
  reviewed a = true -> place_of (asked a) <> T.Nowhere.
Variable row_of : stimulus (Approval := Approval) -> T.row (Channel := Channel).
Hypothesis a_decision_row : forall s a,
  resolved s = Some a -> row_of s = T.Decision (asked a).

Definition usable (route : Channel) (a : Approval) : bool :=
  negb (reviewed a) || same_route (asked a) route.

(** Asked of an approval whose row the turn did not take. [opens]: that row
    opens a turn. It opens none of a person's Keeper, where an approval that
    is not lent would wait for good. *)
Variable opens : bool.
Definition elsewhere (route : Channel) (a : Approval) : bool :=
  match place_of (asked a) with
  | T.Apart => true
  | T.Nowhere | T.Home | T.Shared => opens && negb (usable route a)
  end.

(** A turn that hears of an approved call can make it. The rows that a turn
    takes run it on the route of each decision among them, and an approval of
    another route is not lent. *)
Theorem a_turn_can_use_what_it_carries batch turn warm waiting route a :
  batch = nil \/ T.joined same_talk same_route place_of (map row_of batch) turn ->
  T.runs_on same_talk place_of home (map row_of batch) route -> opens = true ->
  In a (carried (elsewhere route) warm batch waiting) -> usable route a = true.
Proof.
  intros Batch Runs Opens Carried. unfold carried in Carried.
  destruct (own_approvals batch) as [|first rest] eqn:Own.
  - destruct (negb warm || existsb fork_done batch); [contradiction|].
    destruct waiting as [b|]; [|contradiction].
    destruct (F.allow_peek _ _) eqn:Lent; [|contradiction].
    destruct Carried as [->|[]]. apply F.peek_has_no_conversation in Lent.
    destruct Lent as [_ Here]. unfold elsewhere in Here. rewrite Opens in Here.
    destruct (place_of (asked a)); try discriminate; now apply negb_false_iff in Here.
  - rewrite <- Own in Carried. unfold own_approvals in Carried.
    apply in_flat_map in Carried. destruct Carried as [s [Of Resolved]].
    destruct (resolved s) as [b|] eqn:Row; [|contradiction].
    destruct Resolved as [->|[]]. unfold usable.
    destruct (reviewed a) eqn:Review; [|reflexivity]. simpl.
    destruct Batch as [->|Joined]; [contradiction|].
    refine (T.a_decision_is_good_in_its_turn _ _ _ _ _ _ _ _ _ _ _ _ _ turn (asked a) route
      Joined _ _ Runs); try assumption.
    + rewrite <- (a_decision_row _ _ Row). now apply in_map.
    + now apply a_review_names_a_place.
Qed.
End Use.
End Grant.
