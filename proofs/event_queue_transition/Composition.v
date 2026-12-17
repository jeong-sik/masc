(** Workspace approval -> Keeper verdict queue -> Workspace acknowledgement.
    The two reads can disagree. Both are for the same approval item and
    the queue observations refer to that item's post at its producer.
    [queue_ok] is the result of the strict snapshot transaction, including
    admission or import of retained history on Insert. An OK notification
    is neither required nor sufficient. [returned] is true only after the
    receiving marker has matched and been synced. Failure of this check
    aborts admission. [sync_ok] refers to the separate verdict digest.
    The no-Keeper path has a separate
    routing check and cannot be used as a queue receipt. *)
From Stdlib Require Import List Bool.
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascEventQueueTransition Require EventQueueTransitionLaws.
Import ListNotations.
Module T := TaskLifecycleLaws.
Module D := T.VerdictDelivery.
Module C := T.VerdictConfirmation.
Module Q := EventQueueTransitionLaws.
Module V := Q.Verdict.
Module A := Q.VerdictArchive.
Module R := Q.ReturnedVerdict.

Module Approval.

(** [finish] proposes the new rows. Only the primary write installs
    them. A mirror failure after that commit does not roll it back.
    A failed call alone cannot establish which rows another caller reads. *)
Inductive primary := Unchanged | Committed | Unknown.

Definition persisted {A : Type} (prior : A) (proposal : option A) status :=
  match proposal, status with
  | None, _ | Some _, Unchanged => Some prior
  | Some next, Committed => Some next
  | Some _, Unknown => None
  end.

Theorem write_boundaries {A : Type} (prior next : A) :
  persisted prior (Some next) Unchanged = Some prior /\
  persisted prior (Some next) Committed = Some next /\
  persisted prior (Some next) Unknown = None.
Proof. repeat split; reflexivity. Qed.

Definition evidence prior returned pending past (sync_ok queue_ok : bool) :=
  let file_ok :=
    match A.route prior returned pending past with
    | R.Ordinary Q.Receipt.Withhold => false
    | R.Ordinary Q.Receipt.Sync_digest | R.Sync_return => sync_ok
    | R.Ordinary Q.Receipt.Insert | R.Ordinary Q.Receipt.Resume
    | R.Ordinary Q.Receipt.Confirm_queue => true
    end in
  if file_ok && queue_ok then C.Queue_committed else C.Retry.

Theorem publication_iff prior received pending past sync_ok queue_ok :
  evidence prior received pending past sync_ok queue_ok = C.Queue_committed <->
  let plan := A.route prior received pending past in
  queue_ok = true /\ plan <> R.Ordinary Q.Receipt.Withhold /\
  ((plan = R.Ordinary Q.Receipt.Sync_digest \/ plan = R.Sync_return) ->
   sync_ok = true).
Proof.
  unfold evidence. destruct (A.route _ _ _ _) as [[]|];
    destruct sync_ok, queue_ok; simpl; intuition congruence.
Qed.

Section Source.
Context {row : Type}.
Variables target submission : row -> bool.
Variable equal : row -> row -> bool.
Hypothesis eq_spec : forall a b, equal a b = true <-> a = b.
Variable item : row.

Definition live rows :=
  filter target rows = [item] /\ submission item = true.

Definition finish before after (first second : bool) prior received pending past
    sync_ok queue_ok :=
  match D.inspect row target submission equal item before with
  | D.Current =>
    if first then
      C.confirm row target submission equal item second
        (evidence prior received pending past sync_ok queue_ok) after
    else None
  | D.Retired | D.Conflict => None
  end.

Theorem finish_iff before after first second prior received pending past
    sync_ok queue_ok rest :
  finish before after first second prior received pending past sync_ok queue_ok =
    Some rest <->
  live before /\ first = true /\ live after /\ second = true /\
  evidence prior received pending past sync_ok queue_ok = C.Queue_committed /\
  rest = filter (fun r => negb (target r)) after.
Proof.
  unfold finish, live.
  rewrite <- (D.current_iff row target submission equal item eq_spec before).
  destruct (D.inspect _ _ _ _ _ before), first; try (split; intuition congruence).
  rewrite (C.confirmed_iff row target submission equal item eq_spec).
  unfold evidence. destruct (_ && _); intuition congruence.
Qed.

Theorem replacement_survives before after first second prior received pending past
    sync_ok queue_ok replacement :
  filter target after = [replacement] -> replacement <> item ->
  finish before after first second prior received pending past sync_ok queue_ok = None.
Proof.
  intros New Different. destruct (finish _ _ _ _ _ _ _ _ _ _) eqn:E; [|reflexivity].
  apply finish_iff in E. destruct E as (_ & _ & [Only _] & _). congruence.
Qed.

Theorem cannot_republish before after first second prior received pending past
    sync_ok queue_ok rest :
  finish before after first second prior received pending past sync_ok queue_ok =
    Some rest ->
  forall later a b digest received' now history synced persisted,
    finish rest later a b digest received' now history synced persisted = None.
Proof.
  unfold finish at 1.
  destruct (D.inspect _ _ _ _ _ before), first; try discriminate.
  intros Ack later a b digest received' now history synced persisted.
  unfold finish.
  rewrite (C.cannot_reissue row target submission equal item eq_spec _ _ _ _ Ack
    submission item). reflexivity.
Qed.

(** A second publisher may already have passed its first check before
    the first acknowledgement committed. It must inspect the new rows
    under the lock. The pre-commit observation can be arbitrary. *)
Theorem racing_ack before after first second prior received pending past
    sync_ok queue_ok rest :
  finish before after first second prior received pending past sync_ok queue_ok =
    Some rest ->
  forall earlier a b digest returned now history synced persisted_queue,
    finish earlier rest a b digest returned now history synced persisted_queue = None.
Proof.
  unfold finish at 1.
  destruct (D.inspect _ _ _ _ _ before), first; try discriminate.
  intros Ack earlier a b digest returned now history synced persisted_queue.
  pose proof (C.cannot_reissue row target submission equal item eq_spec _ _ _ _ Ack
    submission item) as Gone.
  unfold finish, C.confirm. rewrite Gone.
  destruct (D.inspect _ _ _ _ _ earlier), a; reflexivity.
Qed.

(** Under a live second read, observed removal of this obligation
    in the immediate post-state is equivalent to a committed proposal.
    An uncertain write does not establish absence. *)
Theorem retirement_iff before after first second prior received pending past
    sync_ok queue_ok status :
  live after ->
  let proposal := finish before after first second prior received pending past
                         sync_ok queue_ok in
  (exists rows, persisted after proposal status = Some rows /\ filter target rows = []) <->
  status = Committed /\ exists rows, proposal = Some rows.
Proof.
  intros [Live _] proposal. destruct proposal as [rest|] eqn:P.
  - assert (Gone : filter target rest = []).
    { apply finish_iff in P. destruct P as (_ & _ & _ & _ & _ & ->).
      clear Live. induction after as [|h t IH]; simpl; auto.
      destruct (target h) eqn:E; simpl; rewrite ?E; auto. }
    destruct status; cbn.
    + split; [intros (rows & E & H); inversion E; congruence|intuition discriminate].
    + split; intro; eauto.
    + split; [intros (? & E & _); discriminate|intuition discriminate].
  - split; [intros (rows & E & H); inversion E; congruence|].
    intros (_ & ? & E); discriminate.
Qed.

(** A consumed post can disappear from pending between publication and a
    retried reconciliation. A matching terminal observation, or its durable
    digest, can finish the handoff. Neither permits inserting the post again. *)
Theorem after_consumption before after first second (archived : bool) sync_ok queue_ok rest :
  let prior := if archived then A.Finished else A.Missing in
  let past := if archived then V.Absent else V.observe true true true in
  A.route prior false V.Absent past <> R.Ordinary Q.Receipt.Insert /\
  (finish before after first second prior false V.Absent past sync_ok queue_ok =
     Some rest <->
   live before /\ first = true /\ live after /\ second = true /\
   (archived = true -> sync_ok = true) /\ queue_ok = true /\
   rest = filter (fun r => negb (target r)) after).
Proof.
  cbv zeta. split; [destruct archived; discriminate|].
  rewrite finish_iff, publication_iff.
  destruct archived; cbn [A.route R.route Q.Receipt.route V.observe V.combine V.decide];
    intuition congruence.
Qed.

(** A queue receipt can also confirm a returned rejection. In this case
    the source changes representation and must stay available to intake. *)
Theorem rejection_retained eligible rows delivered receipts rest prior received
    pending past sync_ok queue_ok :
  T.Rejection.finish row target submission equal item eligible
    (evidence prior received pending past sync_ok queue_ok) rows delivered =
      Some (rest,receipts) <->
  evidence prior received pending past sync_ok queue_ok = C.Queue_committed /\
  existsb target delivered = false /\ live rows /\ eligible = true /\
  rest = filter (fun r => negb (target r)) rows /\ receipts = item :: delivered.
Proof.
  unfold evidence, live. destruct (_ && _).
  - rewrite (T.Rejection.delivered_iff row target submission equal item eq_spec).
    tauto.
  - rewrite T.Rejection.unconfirmed. intuition discriminate.
Qed.
Section Returned.
Context {actor stamp verification text : Type}.
Variable same : actor -> actor -> bool.
Hypothesis owner_eq : forall x y, same x y = true <-> x = y.
Variable producer : actor.

Definition running (s : option (T.status actor stamp verification text)) :=
  match s with Some (T.InProgress owner _) => Some owner | _ => None end.

Definition active d a s := T.Rejection.active same producer d a (running s).

Lemma active_iff d a s :
  active d a s = true <->
  (exists start, s = Some (T.InProgress producer start)) /\ d = false /\ a = false.
Proof.
  unfold active. rewrite T.Rejection.active_iff by exact owner_eq.
  split.
  - intros (R & -> & ->). destruct s as [[]|]; cbn in R; try discriminate.
    inversion R; subst. repeat split; eauto.
  - intros ([start ->] & -> & ->). auto.
Qed.

Definition reject before delivered d a s after receipts d' a' s'
    prior received pending past sync_ok queue_ok :=
  match D.inspect row target submission equal item before with
  | D.Current =>
    if negb (existsb target delivered) && active d a s
    then T.Rejection.finish row target submission equal item (active d' a' s')
      (evidence prior received pending past sync_ok queue_ok) after receipts
    else None
  | D.Retired | D.Conflict => None
  end.

Theorem reject_iff before delivered d a s after receipts d' a' s'
    prior received pending past sync_ok queue_ok rest marked :
  reject before delivered d a s after receipts d' a' s'
    prior received pending past sync_ok queue_ok = Some (rest,marked) <->
  live before /\ existsb target delivered = false /\
  ((exists t, s = Some (T.InProgress producer t)) /\ d = false /\ a = false) /\
  evidence prior received pending past sync_ok queue_ok = C.Queue_committed /\
  existsb target receipts = false /\ live after /\
  ((exists t, s' = Some (T.InProgress producer t)) /\ d' = false /\ a' = false) /\
  rest = filter (fun r => negb (target r)) after /\ marked = item :: receipts.
Proof.
  unfold reject. rewrite <- !active_iff.
  assert (H : live before <-> D.inspect row target submission equal item before = D.Current)
    by (symmetry; apply D.current_iff; exact eq_spec).
  rewrite H. destruct (D.inspect _ _ _ _ _ before);
    try (split; intuition congruence).
  destruct (negb _ && _) eqn:E.
  - rewrite rejection_retained. apply andb_true_iff in E.
    destruct E as [No Live]. apply negb_true_iff in No. tauto.
  - split; [discriminate|].
    intros (_ & No & Live & _). rewrite No, Live in E. discriminate.
Qed.

Theorem changed_owner before delivered d a s after receipts d' a' other start
    prior received pending past sync_ok queue_ok status :
  other <> producer ->
  persisted (after,receipts)
    (reject before delivered d a s after receipts d' a'
       (Some (T.InProgress other start)) prior received pending past sync_ok queue_ok)
    status = Some (after,receipts).
Proof.
  intro Ne. destruct (reject _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _) as [[rest marked]|] eqn:E;
    [|reflexivity].
  apply reject_iff in E. destruct E as (_ & _ & _ & _ & _ & _ & [[t F] _] & _).
  congruence.
Qed.
End Returned.
End Source.

Section Completion.
Context {actor stamp : Type}.
Variables same : actor -> actor -> bool.
Variables at_time : stamp -> stamp -> bool.
Hypothesis eq_actor : forall x y, same x y = true <-> x = y.
Hypothesis eq_time : forall x y, at_time x y = true <-> x = y.

(** Use the actual Done check for both snapshots. An unchanged outbox
    does not authorize a changed producer or a different commit time. *)
Theorem done_twice {row : Type} target submission equal (item : row)
    (eq_row : forall a b, equal a b = true <-> a = b)
    before after producer committed d r task d' r' task'
    prior received pending past sync_ok queue_ok rest :
  finish target submission equal item before after
    (D.matches_done actor stamp same at_time producer committed d r task)
    (D.matches_done actor stamp same at_time producer committed d' r' task')
    prior received pending past sync_ok queue_ok = Some rest ->
  task = Some (producer, committed) /\ task' = task /\
  d = false /\ r = false /\ d' = false /\ r' = false /\ queue_ok = true.
Proof.
  rewrite (finish_iff target submission equal eq_row item).
  intros (_ & Done & _ & Again & Published & _).
  apply (D.matches_done_iff actor stamp same at_time eq_actor eq_time) in Done, Again.
  apply publication_iff in Published. intuition congruence.
Qed.
End Completion.

Theorem failed_digest_sync_control :
  let ack := finish (fun _ => true) (fun _ => true) Bool.eqb true
    [true] [true] true true A.Finished false V.Absent V.Absent in
  ack false true = None /\ ack true true = Some [] /\
  C.settle bool (fun _ => true) C.Queue_committed [true] = Some [].
Proof. repeat split; reflexivity. Qed.

Theorem same_post_changed_payload_control :
  let pending := V.observe true false false in
  evidence A.Missing false pending V.Absent true true = C.Retry /\
  evidence A.Missing false (V.observe true true false) V.Absent true true =
    C.Queue_committed.
Proof. split; reflexivity. Qed.
End Approval.

From MascBoardAttention Require BoardAttentionLaws.
Module Board.
Module B := BoardAttentionLaws.
Module D := Q.BoardDelivery.
Module P := Q.Publication.
Import B.

(** A single immutable, forwardable candidate of a single Keeper. This
    trace starts at the recorded judgment or the recorded human failure.
    Filtered, absent and non-forwarded candidates have separate settlement
    paths. [grant] remembers that the producer can finish consumption,
    even if an ACK or transfer has meanwhile withdrawn this local row. *)
Inductive family := Relevant | HumanFailure.
Definition recorded f := match f with
  | Relevant => CK_Judged | HumanFailure => CK_Judgment_failed end.
Definition finished f := match f with
  | Relevant => CK_Consumed_judged | HumanFailure => CK_Consumed_failed end.
Definition consume f := match f with
  | Relevant => CA_Consume_judged | HumanFailure => CA_Consume_failed end.
Definition root f := match f with
  | Relevant => PK_Completed | HumanFailure => PK_Failed end.

Inductive position := Unseen | Enqueued | AckPrepared | InOutbox | Projected | Archived.
Definition route q :=
  let live := match q with
    | Enqueued | AckPrepared => V.observe true true false
    | _ => V.Absent end in
  let retired := match q with
    | Unseen | Enqueued => V.Absent
    | _ => V.observe true true true end in
  D.route live retired.

(** Movement of the local row by a consumer. Outbox recovery and
    displacement retain the exact identity. The last edge covers a
    previously withdrawn event explicitly transferred back. *)
Inductive moves : position -> position -> Prop :=
| BeginAck : moves Enqueued AckPrepared
| CommitAck : moves AckPrepared Archived
| Claim : moves Enqueued InOutbox
| ClaimPrepared : moves AckPrepared InOutbox
| Project : moves InOutbox Projected
| Displace : moves Projected Archived
| Return q : route q = V.Confirm -> moves q AckPrepared.

Definition inserted q := match q with Unseen => O | _ => 1 end.

Lemma movement_preserves_count q q' : moves q q' -> inserted q' = inserted q.
Proof. intros H; destruct H; try reflexivity. destruct q; try reflexivity; discriminate. Qed.

Definition published action cached strict_ok :=
  let unchanged := match action with V.Insert => false | _ => true end in
  match action, P.plan unchanged true cached with
  | V.Withhold, _ | _, P.Keep => false
  | _, P.Refresh => true
  | _, (P.Write | P.Reconfirm) => strict_ok
  end.

Theorem strict_required action cached :
  published action cached false = true ->
  cached = true /\ (action = V.Resume \/ action = V.Confirm).
Proof. destruct action, cached; simpl; intuition congruence. Qed.

Theorem bad_scan_cannot_grant before after prior cached ok :
  let bad := fold_left V.combine (before ++ V.Conflict :: after) V.Absent in
  published (D.route bad prior) cached ok = false /\
  published (D.route prior bad) cached ok = false.
Proof.
  intros bad. destruct (D.conflict_at_any_position before after prior) as [L R].
  unfold bad. rewrite L, R. split; reflexivity.
Qed.

(** Each constructor advances one successful visible write or observation.
    Failures before a write, unchanged priority retries, and read failures
    stutter. A visible rename followed by failed strict confirmation can
    change the queue without granting consumption. Two stale producers can
    race to consume using the same grant. The candidate decision is on the
    row reread under the candidate lock. *)
Inductive reached (f : family) :
  position -> bool -> candidate_kind -> partition_kind -> nat -> nat -> Prop :=
| Begin : reached f Unseen false (recorded f) (root f) 0 0
| Publish q grant c p n m cached ok :
    reached f q grant c p n m ->
    reached f (match route q with V.Insert => Enqueued | _ => q end)
      (published (route q) cached ok) c p
      (match route q with V.Insert => S n | _ => n end) m
| Withdraw q q' grant c p n m :
    reached f q grant c p n m -> moves q q' ->
    reached f q' grant c p n m
| LoseGrant q grant c p n m :
    reached f q grant c p n m -> reached f q false c p n m
| Consume q c p n m same delivery :
    reached f q true c p n m ->
    candidate_decide c (consume f) same delivery = CD_Write ->
    reached f q true (finished f) p n (S m)
| Settle q grant c p n m :
    reached f q grant c p n m ->
    candidate_decide c (consume f) true true = CD_Already_same ->
    partition_legal p PK_Settled PG_Unbound false false false = true ->
    reached f q grant c PK_Settled n m.

Definition invariant f q (grant : bool) c p n m :=
  n = inserted q /\ (grant = true -> n = 1) /\
  ((c = recorded f /\ m = 0 /\ p = root f) \/
   (c = finished f /\ m = 1 /\ n = 1 /\ (p = root f \/ p = PK_Settled))).

Theorem trace_invariant f q grant c p n m :
  reached f q grant c p n m -> invariant f q grant c p n m.
Proof.
  intro H; induction H as [|q grant c p n m cached ok H IH
    |q q' grant c p n m H IH Move|q grant c p n m H IH
    |q c p n m same delivery H IH Write|q grant c p n m H IH Done Legal].
  - unfold invariant. simpl. intuition congruence.
  - unfold invariant in *. destruct IH as [-> [_ Cases]].
    destruct q; simpl in *; intuition congruence.
  - unfold invariant in *. rewrite (movement_preserves_count _ _ Move). exact IH.
  - unfold invariant in *. intuition congruence.
  - unfold invariant in *. destruct IH as [N [G [[-> [-> ->]]|[-> Rest]]]].
    + intuition congruence.
    + destruct f, same, delivery; discriminate.
  - unfold invariant in *. destruct IH as [N [G [[-> Rest]|Cases]]].
    + destruct f; simpl in Done; discriminate.
    + intuition congruence.
Qed.

Theorem one_admission_one_consumption f q grant c p n m :
  reached f q grant c p n m ->
  n <= 1 /\ m <= n /\ (p = PK_Settled -> n = 1 /\ m = 1 /\ c = finished f).
Proof.
  intro H. destruct (trace_invariant _ _ _ _ _ _ _ H)
    as [N [_ [[C [-> ->]]|[C [-> [-> P']]]]]].
  - subst n. destruct q, f; simpl; intuition (try solve [repeat constructor | congruence]).
  - intuition (try solve [repeat constructor | congruence]).
Qed.

Theorem opposite_family_cannot_consume f q grant c p n m same delivery :
  reached f q grant c p n m ->
  let other := match f with Relevant => HumanFailure | HumanFailure => Relevant end in
  candidate_decide c (consume other) same delivery = CD_Error_kind.
Proof.
  intro H. destruct (trace_invariant _ _ _ _ _ _ _ H) as [_ [_ [[-> _]|[-> _]]]];
    destruct f; reflexivity.
Qed.

(** A concrete crash after the first queue rename. The consumer acts
    before the next producer attempt. Both families can still finish. *)
Theorem producer_retry_after_ack f :
  reached f Archived true (finished f) PK_Settled 1 1.
Proof.
  assert (H : reached f Enqueued false (recorded f) (root f) 1 0).
  { exact (Publish f _ _ _ _ _ _ false false (Begin f)). }
  pose proof (Withdraw f _ _ _ _ _ _ _ H BeginAck) as H1.
  pose proof (Withdraw f _ _ _ _ _ _ _ H1 CommitAck) as H2.
  pose proof (Publish f _ _ _ _ _ _ false true H2) as H3.
  apply Settle with (p := root f).
  - apply Consume with (c := recorded f) (same := true) (delivery := false).
    + exact H3.
    + destruct f; reflexivity.
  - destruct f; reflexivity.
  - destruct f; reflexivity.
Qed.
End Board.

(** A refusal is specific to one candidate only after its delivery
    failure has been recorded. A shared queue failure has no next
    snapshot accumulator. Successful receipts use the ordinary path. *)
Module BoardWalk.
Module B := BoardAttentionLaws.
Module S := B.Snapshot.
Module D := Q.BoardDelivery.

Section Capture.
Context {member : Type}.
Definition held_step (m : member) authority prior :=
  match authority with
  | S.Hold => Some (S.advance prior (S.Held m))
  | S.Finished | S.Stop => None
  end.

Theorem collision_is_local (x y : member) before after history prior trailing :
  let live := fold_left V.combine (before ++ V.Conflict :: after) V.Absent in
  let action := D.route live history in
  action = V.Withhold /\
  held_step x (S.failed S.LocalReceipt B.CK_Judged true) prior =
    Some (fst prior, x :: snd prior) /\
  S.walk (S.Held x :: S.Settled y :: map S.Held trailing) prior =
    (Some y, rev trailing ++ x :: snd prior).
Proof.
  intros live action. split.
  - exact (proj1 (D.conflict_at_any_position before after history)).
  - split. { reflexivity. }
    exact (S.later_settlement [S.Held x] y trailing prior).
Qed.

Theorem no_progress_without_evidence (x : member) prior :
  held_step x (S.failed S.LocalReceipt B.CK_Judged false) prior = None /\
  held_step x (S.failed S.SharedQueue B.CK_Judged true) prior = None.
Proof. split; reflexivity. Qed.

Theorem continuation_after_capture same (items : list (@S.outcome member)) remaining :
  S.continuation same (snd (S.walk items (None, []))) remaining = true <->
  exists p, In p remaining /\
     forall old, In old (S.held_items items) -> same p old = false.
Proof.
  rewrite S.continuation_iff, S.held_exact. simpl. rewrite app_nil_r.
  split; intros [p [I H]]; exists p; split; auto; intros old O; apply H.
  - rewrite <- in_rev. exact O.
  - rewrite <- in_rev in O. exact O.
Qed.
End Capture.

Theorem concurrent_finish_requires_consumption q grant c p n m source evidence :
  Board.reached Board.Relevant q grant c p n m ->
  S.failed source c evidence = S.Finished ->
  n = 1 /\ m = 1 /\ c = B.CK_Consumed_judged.
Proof.
  intros H Done. apply S.finished_iff in Done.
  destruct (Board.trace_invariant _ _ _ _ _ _ _ H) as [_ [_ Cases]].
  simpl in Cases. intuition congruence.
Qed.
End BoardWalk.

(** [dispatch_one] or a quorum, on one fixed eligible roster. The
    queue and older evidence belong to the same event and recipient.
    There is no lock across the group. Each intake must recheck that
    particular recipient before inserting or committing a fork. *)
From Stdlib Require Import Permutation PeanoNat.
From MascPatchbayLoop Require PatchbayLoopLaws.
Module PatchDelivery.
Module Source := PatchbayLoopLaws.Source.
Module L := PatchbayLoopLaws.Recipients.
Module U := Q.Admission.
Import Q.Handoff.

Section Members.
Context {K I E : Type}.
Variable equal : K -> K -> bool.
Hypothesis identity : forall x y, equal x y = true <-> x = y.
Variable queue : K -> outcome (option I) E.
Variable earlier : K -> unit -> outcome bool E.

Definition prior k :=
  match U.held (U.available (queue k) (earlier k)) with
  | Stored true => L.Receipt_found
  | Stored false => L.Receipt_absent
  | Failed _ => L.Receipt_unread
  end.

Definition known k :=
  queue k = Stored None \/
  exists w, queue k = Stored (Some w) /\ earlier k tt = Stored true.

Definition missing k :=
  exists w, queue k = Stored (Some w) /\ earlier k tt = Stored false.

Definition uncertain k :=
  exists e, queue k = Failed e \/
    exists w, queue k = Stored (Some w) /\ earlier k tt = Failed e.

Theorem observed k :
  (prior k = L.Receipt_found <-> known k) /\
  (prior k = L.Receipt_absent <-> missing k) /\
  (prior k = L.Receipt_unread <-> uncertain k).
Proof.
  unfold prior, known, missing, uncertain.
  rewrite <- U.held_iff, <- U.missing_iff. setoid_rewrite <- U.unread_iff.
  destruct (U.held (U.available (queue k) (earlier k))) as [[|]|e];
    repeat split; try discriminate; try reflexivity;
    try (intros [x H]; discriminate); try (exists e; reflexivity).
Qed.

Definition holders names := fst (L.survey prior names).

Theorem members names k :
  In k (holders names) <-> In k names /\ known k.
Proof. unfold holders. rewrite L.held_iff, (proj1 (observed k)). reflexivity. Qed.

Theorem retry_iff required names rank :
  L.assign equal prior required names rank = None <->
  length (holders names) < required /\ exists k, In k names /\ uncertain k.
Proof.
  rewrite L.wait_iff. unfold holders.
  setoid_rewrite (fun k => proj2 (proj2 (observed k))). reflexivity.
Qed.

Theorem retained required names rank chosen k :
  L.assign equal prior required names rank = Some chosen ->
  length (holders names) <= required ->
  In k names -> known k -> In k chosen.
Proof.
  intros Selected Fits Inside Seen.
  apply (L.retained equal prior required names rank chosen k Selected Fits Inside).
  now apply (proj1 (observed k)).
Qed.

(** Every selected seat is backed by one of two observations.
    Only a definite absence may name a *new* Keeper. With the same
    evidence, none of the others can acquire an insertion closure. *)
Theorem seats required names rank chosen :
  NoDup names -> Permutation names (rank tt) -> required <= length names ->
  L.assign equal prior required names rank = Some chosen ->
  NoDup chosen /\ length chosen = required /\
  forall k, In k chosen ->
    In k names /\ ~ uncertain k /\
    ((known k /\ U.available (queue k) (earlier k) = Stored None) \/
     (missing k /\ exists w, U.available (queue k) (earlier k) = Stored (Some w))).
Proof.
  intros Unique Order Enough Assigned.
  destruct (L.filled equal prior identity required names rank chosen
             Unique Order Enough Assigned) as [Different [Count Member]].
  repeat split; try assumption.
  - apply Member; assumption.
  - destruct (observed k) as [_ [_ Unread]].
    rewrite <- Unread. apply Member; assumption.
  - destruct (Member k H) as [_ Readable].
    destruct (observed k) as [Seen [Absent _]].
    destruct (prior k).
    + left. assert (Prior : known k) by (apply Seen; reflexivity).
      split; [assumption|]. apply U.held_iff in Prior.
      destruct (U.available (queue k) (earlier k)) as [[w|]|e]; try discriminate.
      reflexivity.
    + right. assert (Fresh : missing k) by (apply Absent; reflexivity).
      split; [assumption|]. destruct Fresh as [w Facts]. exists w. now apply U.fresh_iff.
    + contradiction.
Qed.

(** [allocate] adds information about omitted identities to the
    visible-roster decision. If any fresh seat is issued, every
    omitted candidate must have positive absence evidence too. *)
Theorem allocated_iff required names possible aliases rank chosen :
  L.allocate equal prior required names possible aliases rank = L.Assigned chosen <->
  required <= length names /\
  L.assign equal prior required names rank = Some chosen /\
  (forall x, In x chosen -> missing x -> forall k, In k (aliases ++ possible) -> missing k).
Proof.
  rewrite L.assigned_iff.
  assert (Absent : forall k, prior k = L.Receipt_absent <-> missing k).
  { intro k. exact (proj1 (proj2 (observed k))). }
  split.
  - intros [Fits [Gave Safe]]. repeat split; try assumption.
    intros x Selected Fresh k Hidden. rewrite <- (Absent k).
    rewrite <- (Absent x) in Fresh.
    assert (Contra : prior k <> L.Receipt_absent -> False).
    { intro Maybe.
      assert (L.replaces prior (aliases ++ possible) chosen = true).
      { rewrite (L.replacement_iff equal prior). split; [exists x|exists k]; split; assumption. }
      congruence. }
    destruct (prior k); intuition discriminate.
  - intros [Fits [Gave Safe]]. repeat split; try assumption.
    destruct (L.replaces prior (aliases ++ possible) chosen) eqn:Replace; try reflexivity.
    rewrite (L.replacement_iff equal prior) in Replace.
    destruct Replace as [[x [Selected Fresh]] [k [Hidden Could]]].
    exfalso. apply Could. rewrite Absent. apply (Safe x Selected); [rewrite <- Absent|]; assumption.
Qed.

(** The adapter records a retryable report for either kind of gap.
    Prefix and suffix consist of all other effects of the same pass. *)
Definition waiting {Detail : Type} (detail : L.gap -> Detail)
    (decision : L.allocation K) :=
  match decision with
  | L.Wait why => [Source.Retry (detail why)]
  | L.Insufficient | L.Assigned _ => []
  end.

Theorem omitted_holder {Detail : Type} (detail : L.gap -> Detail)
    rule stopping pre post required names possible aliases rank chosen x k :
  required <= length names ->
  L.assign equal prior required names rank = Some chosen ->
  In x chosen -> missing x ->
  In k (aliases ++ possible) -> known k \/ uncertain k ->
  let plan := L.allocate equal prior required names possible aliases rank in
  plan = L.Wait L.Delivery_history /\
  Source.run rule stopping (pre ++ waiting detail plan ++ post) <> Source.Advance.
Proof.
  intros Enough Assigned Fresh Missing Hidden Could.
  assert (Replace : L.replaces prior (aliases ++ possible) chosen = true).
  { rewrite (L.replacement_iff equal prior). split.
    - exists x. split; [assumption|]. now apply (proj1 (proj2 (observed x))).
    - exists k. split; [assumption|].
      destruct (observed k) as [Seen [_ Unread]].
      rewrite <- Seen, <- Unread in Could. intuition congruence. }
  unfold L.allocate. apply Nat.leb_le in Enough.
  rewrite Enough, Assigned, Replace. split; [reflexivity|].
  apply Source.preserves_retry.
Qed.

Theorem omitted_seats {Detail : Type} (detail : L.gap -> Detail)
    rule stopping pre post required names possible aliases rank :
  length names < required <= length names + length possible ->
  Source.run rule stopping
    (pre ++ waiting detail (L.allocate equal prior required names possible aliases rank) ++ post)
  <> Source.Advance.
Proof.
  intro Fits. rewrite (proj2 (L.recoverable_iff equal prior required names possible aliases rank) Fits).
  apply Source.preserves_retry.
Qed.
End Members.

(** The member that took the event is now stopped. The idle member
    ranks first. Losing the pending row before publishing the ledger
    must not create a second delivery. *)
Definition probe (first : outcome (option unit) unit) (receipt : outcome bool unit) :=
  @L.assign bool Bool.eqb
    (prior (fun k : bool => if k then first else Stored (Some tt))
       (fun k _ => if k then receipt else Stored false)) 1
    [false;true] (fun _ => [false;true]).

Theorem restart :
  probe (Stored None) (Failed tt) = Some [true] /\
  probe (Stored (Some tt)) (Stored true) = Some [true] /\
  probe (Failed tt) (Stored true) = None /\
  probe (Stored (Some tt)) (Failed tt) = None /\
  probe (Stored (Some tt)) (Stored false) = Some [false].
Proof. repeat split; reflexivity. Qed.
End PatchDelivery.
