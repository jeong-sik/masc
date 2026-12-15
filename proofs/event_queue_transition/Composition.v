(** Workspace approval -> Keeper verdict queue -> Workspace acknowledgement.
    The two reads can disagree. Both are for the same approval item and
    the queue observations refer to that item's post at its producer.
    [queue_ok] is the result of the strict snapshot transaction, including
    admission or import of retained history on Insert. An OK notification
    is neither required nor sufficient. The no-Keeper path has a separate
    routing check and cannot be used as a queue receipt. *)
From Coq Require Import List Bool.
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

Theorem cannot_ack_twice before after first second prior received pending past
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

(** A consumed post can disappear from pending between publication and a
    retried reconciliation. A matching terminal observation, or its durable
    digest, can finish the handoff. Neither permits inserting the post again. *)
Theorem after_consumption before after first second archived sync_ok queue_ok rest :
  let prior := if archived : bool then A.Finished else A.Missing in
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
