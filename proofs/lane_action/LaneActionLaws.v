(** The receipt a Lane host keeps for one action request.

    A receipt belongs to one request of one worker lifetime. The host writes
    it before it queues the request and again at each later step, so the file
    says how far the request got. This module is the table of those steps and
    what holds for every history the table permits.

    The table is read from [lib/lane_addon/lane_addon_runtime.ml]:
    [admit_action], [perform_action], [finalize_actions] and
    [retained_action_unlocked].

    Design: docs/rfc/RFC-an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did.md
    §3.1 gives the table and where each event arises, §3.2 the rules.

    A state here is the last one the host knows it stored. A write that fails
    after its rename can leave the file one step ahead of the table.

    "The worker" stands for whatever carries the request out. For an action a
    webhook port declares that is the host's own HTTP POST, made at the same
    step, and the table and the count are the same. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

Inductive state :=
  | Queued
  | Running
  | Confirmed
  | Failed_before_effect
  | Outcome_unknown.

(** What the package says about its own call. *)
Inductive package_status :=
  | Package_confirmed
  | Package_failed_before_effect
  | Package_outcome_unknown.

(** What a worker observed about the writes or sends of one action.
    A successful read, or replay of a recorded result, needs no new
    transfer. A write is complete only after the required syncs. *)
Inductive transfer :=
  | Not_attempted
  | Started
  | Completed.

(** [has_result] means the requested answer is available. A prepared
    answer cannot confirm a transfer that did not finish. *)
Definition worker_status (io : transfer) (has_result : bool) : package_status :=
  match io, has_result with
  | Not_attempted, false => Package_failed_before_effect
  | Started, _ | Completed, false => Package_outcome_unknown
  | Not_attempted, true | Completed, true => Package_confirmed
  end.

(** What can happen to a stored receipt.

    - [Dispatch_recorded]: the Running record is on disk. The worker is called
      next, and at no other step.
    - [Dispatch_record_failed]: the Running record could not be written. The
      worker is not called.
    - [Package_answered]: the package's result and the receipt are on disk,
      and so is its evidence. A webhook action has no evidence to store.
    - [Result_not_kept]: the call gave no valid result, or its evidence or the
      receipt could not be written.
    - [Owner_gone]: the worker's lifetime ended, the worker retired while the
      first record was being written, or a reader found no running worker
      that holds the request.
    - [Asked_again]: the same request arrived again. *)
Inductive event :=
  | Dispatch_recorded
  | Dispatch_record_failed
  | Package_answered (status : package_status)
  | Result_not_kept
  | Owner_gone
  | Asked_again.

Definition state_of_package (status : package_status) : state :=
  match status with
  | Package_confirmed => Confirmed
  | Package_failed_before_effect => Failed_before_effect
  | Package_outcome_unknown => Outcome_unknown
  end.

Definition settled (s : state) : bool :=
  match s with
  | Queued => false
  | Running => false
  | Confirmed => true
  | Failed_before_effect => true
  | Outcome_unknown => true
  end.

(** [None] leaves the receipt as it is. *)
Definition next (s : state) (e : event) : option state :=
  match s with
  | Queued =>
    match e with
    | Dispatch_recorded => Some Running
    | Dispatch_record_failed => Some Failed_before_effect
    | Package_answered _ => None
    | Result_not_kept => None
    | Owner_gone => Some Failed_before_effect
    | Asked_again => None
    end
  | Running =>
    match e with
    | Dispatch_recorded => None
    | Dispatch_record_failed => None
    | Package_answered status => Some (state_of_package status)
    | Result_not_kept => Some Outcome_unknown
    | Owner_gone => Some Outcome_unknown
    | Asked_again => None
    end
  | Confirmed => None
  | Failed_before_effect => None
  | Outcome_unknown => None
  end.

(** What the host answers a request that names a receipt it may already keep. *)
Inductive admission :=
  | Take_new
  | Return_kept
  | Refuse_other_caller
  | Refuse_other_input.

Definition admission_of (kept same_caller same_input : bool) : admission :=
  if kept
  then
    if same_caller
    then if same_input then Return_kept else Refuse_other_input
    else Refuse_other_caller
  else Take_new.

(** * Histories *)

(** The one step at which the host calls the worker. *)
Definition calls_worker (s : state) (e : event) : bool :=
  match s, e with
  | Queued, Dispatch_recorded => true
  | _, _ => false
  end.

Definition step (s : state) (e : event) : state :=
  match next s e with
  | Some after => after
  | None => s
  end.

Fixpoint run (s : state) (es : list event) : state :=
  match es with
  | [] => s
  | e :: rest => run (step s e) rest
  end.

Fixpoint calls (s : state) (es : list event) : nat :=
  match es with
  | [] => 0
  | e :: rest => (if calls_worker s e then 1 else 0) + calls (step s e) rest
  end.

Definition rank (s : state) : nat :=
  match s with
  | Queued => 0
  | Running => 1
  | Confirmed => 2
  | Failed_before_effect => 2
  | Outcome_unknown => 2
  end.

Definition budget (s : state) : nat :=
  match s with
  | Queued => 1
  | _ => 0
  end.

Definition confirmed_answer : event := Package_answered Package_confirmed.
Definition no_effect_answer : event := Package_answered Package_failed_before_effect.

(** * What holds *)

Theorem no_effect_requires_no_transfer io answer :
  worker_status io answer = Package_failed_before_effect <->
  io = Not_attempted /\ answer = false.
Proof. destruct io, answer; simpl; intuition congruence. Qed.

Theorem confirmed_requires_answer_and_finished_io io answer :
  worker_status io answer = Package_confirmed <->
  answer = true /\ io <> Started.
Proof. destruct io, answer; simpl; intuition congruence. Qed.

Theorem an_interrupted_transfer_leaves_an_unknown_receipt answer :
  next Running (Package_answered (worker_status Started answer)) =
    Some Outcome_unknown.
Proof. destruct answer; reflexivity. Qed.

Theorem a_lost_result_after_a_transfer_is_unknown io :
  io <> Not_attempted ->
  next Running (Package_answered (worker_status io false)) =
    Some Outcome_unknown.
Proof. destruct io; intros H; [contradiction | reflexivity | reflexivity]. Qed.

Theorem only_a_request_without_a_receipt_is_taken kept same_caller same_input :
  admission_of kept same_caller same_input = Take_new <-> kept = false.
Proof.
  destruct kept, same_caller, same_input; simpl; split; intros H;
    try reflexivity; discriminate.
Qed.

Theorem a_settled_receipt_stays s e : settled s = true -> next s e = None.
Proof. destruct s; simpl; intros H; try reflexivity; discriminate. Qed.

Theorem every_change_moves_forward s e after :
  next s e = Some after -> rank s < rank after.
Proof.
  destruct s; destruct e as [| | status | | |]; simpl; intros H;
    try discriminate; inversion H; subst; try destruct status; simpl; lia.
Qed.

Lemma calls_within_budget : forall es s, calls s es <= budget s.
Proof.
  induction es as [| e rest IH]; intros s; simpl; [lia |].
  specialize (IH (step s e)).
  destruct s; destruct e as [| | status | | |]; try destruct status;
    unfold step, budget in *; simpl in *; lia.
Qed.

Theorem the_worker_is_called_at_most_once es : calls Queued es <= 1.
Proof. exact (calls_within_budget es Queued). Qed.

Lemma confirmed_history : forall es s,
  run s es = Confirmed ->
  match s with
  | Queued => calls s es = 1 /\ In confirmed_answer es
  | Running => calls s es = 0 /\ In confirmed_answer es
  | Confirmed => True
  | Failed_before_effect => False
  | Outcome_unknown => False
  end.
Proof.
  induction es as [| e rest IH]; intros s H.
  - simpl in H. subst s. exact I.
  - simpl in H. specialize (IH (step s e) H).
    pose proof (calls_within_budget rest (step s e)) as B.
    destruct s; destruct e as [| | status | | |]; try destruct status;
      simpl in *; unfold step, budget, confirmed_answer in *; simpl in *;
      try exact I; try contradiction;
      try (match goal with K : _ /\ _ |- _ => destruct K as [C M] end;
           split; [lia | auto]);
      try (split; [lia | auto]).
Qed.

Theorem a_confirmed_receipt_had_one_call_and_its_answer es :
  run Queued es = Confirmed ->
  calls Queued es = 1 /\ In confirmed_answer es.
Proof. intros H. exact (confirmed_history es Queued H). Qed.

Lemma no_effect_history : forall es s,
  run s es = Failed_before_effect ->
  match s with
  | Queued => calls s es = 0 \/ In no_effect_answer es
  | Running => In no_effect_answer es
  | Confirmed => False
  | Failed_before_effect => True
  | Outcome_unknown => False
  end.
Proof.
  induction es as [| e rest IH]; intros s H.
  - simpl in H. subst s. exact I.
  - simpl in H. specialize (IH (step s e) H).
    pose proof (calls_within_budget rest (step s e)) as B.
    destruct s; destruct e as [| | status | | |]; try destruct status;
      simpl in *; unfold step, budget, no_effect_answer in *; simpl in *;
      try exact I; try contradiction;
      try (match goal with K : _ = _ \/ _ |- _ => destruct K as [C | M] end;
           [left; lia | right; auto]);
      try (left; lia);
      auto.
Qed.

Theorem no_effect_means_no_call_or_the_package_said_so es :
  run Queued es = Failed_before_effect ->
  calls Queued es = 0 \/ In no_effect_answer es.
Proof. intros H. exact (no_effect_history es Queued H). Qed.

Theorem a_lost_owner_is_never_called_again s es :
  calls (step s Owner_gone) es = 0.
Proof.
  pose proof (calls_within_budget es (step s Owner_gone)) as B.
  destruct s; unfold step in *; simpl in *; lia.
Qed.

Theorem a_lost_owner_settles_every_open_receipt s :
  settled (step s Owner_gone) = true.
Proof. destruct s; reflexivity. Qed.
