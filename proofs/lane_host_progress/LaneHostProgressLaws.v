(** Decisions of a single installation's host loop.

    A walk includes every listing and waits for all requests it started.
    While a walk runs, the worker can commit one result even if another
    request is still open. [Accepted] is emitted only after that commit.
    Publication reads the worker's current rows. It never starts a walk
    or grants permission to retry a request.

    The owner takes a decision and installs its successor before yielding.
    [again] records a request for one more walk. [dirty] records the need
    to read rows again, including a result received during publication.
    These obligations are independent. A [Batching] walk may cause a model
    call on observation. Its owner waits for it and coalesces reads across
    consecutive walks. Connected readers can also sample. Intermediate
    rows are visible to Patchbay without triggering automatic source reads. *)

From Stdlib Require Import Bool List.

Inductive state :=
  | Quiet
  | Requested
  | Walking (again dirty : bool)
  | Batching (again : bool)
  | Finishing (again : bool)
  | Retired.

Inductive event :=
  | Request
  | Begin_walk (batch : bool)
  | Accepted
  | Walk_ended
  | Retire.

Definition advance (s : state) (e : event) : state :=
  match e with
  | Request =>
      match s with
      | Quiet => Requested
      | Requested => Requested
      | Walking _ dirty => Walking true dirty
      | Batching _ => Batching true
      | Finishing _ => Finishing true
      | Retired => Retired
      end
  | Begin_walk batch =>
      match s with
      | Requested => if batch then Batching false else Walking false false
      | Quiet | Walking _ _ | Batching _ | Finishing _ | Retired => s
      end
  | Accepted =>
      match s with
      | Walking again _ => Walking again true
      | Quiet | Requested | Batching _ | Finishing _ | Retired => s
      end
  | Walk_ended =>
      match s with
      | Walking again _ => Finishing again
      | Batching again => if again then Requested else Quiet
      | Quiet | Requested | Finishing _ | Retired => s
      end
  | Retire => Retired
  end.

(** The host loop alone takes work. [Wait] leaves ordinary source
    refreshes to the owner. [Act] keeps the current host state until
    the action has settled. *)
Inductive decision :=
  | Wait
  | Act
  | Start
  | Publish (next : state).

Definition take (s : state) (queued : bool) : decision :=
  match s with
  | Quiet => if queued then Act else Wait
  | Requested => if queued then Act else Start
  | Walking again dirty =>
      if dirty then Publish (Walking again false) else Wait
  | Batching _ => Wait
  | Finishing again => Publish (if again then Requested else Quiet)
  | Retired => Wait
  end.

(** Consult the installed successor before starting the read. This choice
    travels with the observation through persistence. An add-on can connect
    while the binding is being written, even through another reader. *)
Definition refresh_dependents (s : state) : bool :=
  match s with
  | Quiet => true
  | Requested | Walking _ _ | Batching _ | Finishing _ | Retired => false
  end.

Theorem interim_rows_do_not_refresh_dependents : forall again dirty queued next,
  take (advance (Walking again dirty) Accepted) queued = Publish next ->
  refresh_dependents next = false.
Proof. intros a d q s H. cbn in H. inversion H. reflexivity. Qed.

Theorem only_the_last_walk_refreshes_dependents : forall again queued next,
  take (Finishing again) queued = Publish next ->
  refresh_dependents next = negb again.
Proof. intros [] q s H; cbn in H; inversion H; reflexivity. Qed.

Theorem only_requested_can_start : forall s queued,
  take s queued = Start <-> s = Requested /\ queued = false.
Proof.
  intros [| |a d|a|a|] q; destruct q; try destruct d; cbn; intuition discriminate.
Qed.

Theorem actions_wait_for_the_walk : forall s queued,
  take s queued = Act <-> queued = true /\ (s = Quiet \/ s = Requested).
Proof.
  intros [| |a d|a|a|] q; destruct q; try destruct d; cbn; intuition discriminate.
Qed.

Theorem no_second_start_during_a_walk : forall batch queued,
  take (advance (advance Requested (Begin_walk batch)) Request) queued = Wait.
Proof. destruct batch; reflexivity. Qed.

Theorem sampling_does_not_publish_per_answer : forall again queued,
  advance Requested (Begin_walk true) = Batching false /\
  advance (Batching again) Accepted = Batching again /\
  take (advance (Batching again) Accepted) queued = Wait.
Proof. repeat split; reflexivity. Qed.

Theorem sampling_drains_owed_walks_before_reading :
  take (advance (Batching true) Walk_ended) false = Start /\
  take (advance (Batching true) Walk_ended) true = Act /\
  advance (Batching false) Walk_ended = Quiet.
Proof. repeat split; reflexivity. Qed.

Theorem requests_coalesce : forall s,
  advance (advance s Request) Request = advance s Request.
Proof. destruct s; reflexivity. Qed.

Theorem an_accepted_result_can_publish : forall again dirty queued,
  take (advance (Walking again dirty) Accepted) queued =
    Publish (Walking again false).
Proof. reflexivity. Qed.

Theorem observing_consumes_the_signal_once : forall again queued,
  take (Walking again false) queued = Wait /\
  take (advance (Walking again false) Accepted) queued =
    Publish (Walking again false).
Proof. split; reflexivity. Qed.

Theorem another_walk_waits_for_publication : forall again dirty queued,
  take (advance (advance (Walking again dirty) Request) Walk_ended) queued =
    Publish Requested /\
  take (advance (advance (Walking again dirty) Walk_ended) Request) queued =
    Publish Requested.
Proof. split; reflexivity. Qed.

Theorem completion_does_not_invent_a_walk : forall dirty queued,
  take (advance (Walking false dirty) Walk_ended) queued = Publish Quiet.
Proof. reflexivity. Qed.

(** Arbitrary intervening events cannot hide a pending publication.
    This says what the next decision is, not when an OS schedules it. *)
Definition owed (s : state) : Prop :=
  match s with
  | Walking _ true | Finishing _ => True
  | Quiet | Requested | Walking _ false | Batching _ | Retired => False
  end.

Lemma owed_preserved : forall events s,
  ~ In Retire events -> owed s -> owed (fold_left advance events s).
Proof.
  induction events as [|e rest IH]; intros s live pending; cbn; auto.
  apply IH.
  - intro inside. apply live. right. exact inside.
  - destruct e.
    + destruct s; exact pending.
    + destruct s; cbn in *; tauto.
    + destruct s; cbn in *; tauto.
    + destruct s; cbn in *; tauto.
    + exfalso. apply live. left. reflexivity.
Qed.

Theorem a_live_accepted_result_stays_visible : forall events again dirty queued,
  ~ In Retire events ->
  exists next, take (fold_left advance events (advance (Walking again dirty) Accepted)) queued =
    Publish next.
Proof.
  intros events a d q live.
  pose proof (owed_preserved events (advance (Walking a d) Accepted) live I) as due.
  destruct (fold_left advance events (advance (Walking a d) Accepted)) as [| |b c|b|b|];
    try destruct c; cbn in *; try contradiction; eauto.
Qed.

Theorem retirement_absorbs_every_event : forall events s queued,
  take (fold_left advance events (advance s Retire)) queued = Wait.
Proof.
  intros events s q. cbn. induction events as [|e rest IH].
  - reflexivity.
  - destruct e; exact IH.
Qed.
