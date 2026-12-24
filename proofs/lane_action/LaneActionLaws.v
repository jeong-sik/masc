(** The receipt a Lane host keeps for one action request.

    A receipt belongs to one request of one worker lifetime. The host writes
    it before it queues the request and again at each later step, so the file
    says how far the request got. This module is the table of those steps and
    what holds for every history the table permits.

    The table is read from [lib/lane_addon/lane_addon_action_dispatch.ml]:
    [admit_action], [perform_action], [finalize_actions] and
    [retained_action_unlocked].

    An act that a schedule owes outlives a worker: it can hold a receipt of
    each lifetime it was given to. [due_act_of] reads them all and says where
    the act goes next; [scheduled_act] asks it.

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
    - [Asked_again]: the same request arrived again.
    - [Withdrawn]: the request's turn came, and its schedule no longer owes
      it. The worker is not called. *)
Inductive event :=
  | Dispatch_recorded
  | Dispatch_record_failed
  | Package_answered (status : package_status)
  | Result_not_kept
  | Owner_gone
  | Asked_again
  | Withdrawn.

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
    | Withdrawn => Some Failed_before_effect
    end
  | Running =>
    match e with
    | Dispatch_recorded => None
    | Dispatch_record_failed => None
    | Package_answered status => Some (state_of_package status)
    | Result_not_kept => Some Outcome_unknown
    | Owner_gone => Some Outcome_unknown
    | Asked_again => None
    | Withdrawn => None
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

(** * An act that is due *)

(** The act may be over: a worker was called with it, or may have been.
    [asked] says that the receipt names the worker the host called, so a
    package that answered "failed before effect" was called. *)
Definition may_have_started (s : state) (asked : bool) : bool :=
  match s with
  | Queued => false
  | Running => true
  | Confirmed => true
  | Failed_before_effect => asked
  | Outcome_unknown => true
  end.

Definition waits_in_a_queue (s : state) : bool :=
  match s with
  | Queued => true
  | Running => false
  | Confirmed => false
  | Failed_before_effect => false
  | Outcome_unknown => false
  end.

(** What the host sees of the installation that the act names.

    - [Unread]: the declarations were not read yet, or not all of them.
    - [Without_worker]: declared and on, and no worker of it takes acts now.
      The host tries to attach one on every configuration pass. *)
Inductive installation (worker : Type) :=
  | Unread
  | Not_declared
  | Switched_off
  | Without_worker
  | With_worker (its : worker).
Arguments Unread {worker}. Arguments Not_declared {worker}.
Arguments Switched_off {worker}. Arguments Without_worker {worker}.
Arguments With_worker {worker}.

Inductive wait :=
  | Until_declarations_are_read
  | Until_a_worker_attaches
  | Until_its_turn.

(** Why the act is given up without a start. [Start_not_recorded]: the worker
    that takes acts now had this one and could not record its start. *)
Inductive ending :=
  | Declaration_missing
  | Declaration_off
  | Start_not_recorded.

Inductive due_act (receipt worker : Type) :=
  | Over (kept : receipt)
  | Wait (why : wait)
  | Give_to (its : worker)
  | Give_up (why : ending).
Arguments Over {receipt worker}. Arguments Wait {receipt worker}.
Arguments Give_to {receipt worker}. Arguments Give_up {receipt worker}.

Section Due.
Context {receipt worker : Type}.
Variable state_of : receipt -> state.
Variable asked : receipt -> bool.
Variable is_of : worker -> receipt -> bool.

Definition began (r : receipt) : bool := may_have_started (state_of r) (asked r).
Definition in_a_queue (r : receipt) : bool := waits_in_a_queue (state_of r).

(** Where a due act goes, from every receipt it holds. One that may have
    started is over, whatever came of it. One that waits in a queue is not
    given to a second worker. *)
Definition due_act_of (kept : list receipt) (now : installation worker) : due_act receipt worker :=
  match find began kept with
  | Some r => Over r
  | None =>
    if existsb in_a_queue kept
    then Wait Until_its_turn
    else
      match now with
      | Unread => Wait Until_declarations_are_read
      | Not_declared => Give_up Declaration_missing
      | Switched_off => Give_up Declaration_off
      | Without_worker => Wait Until_a_worker_attaches
      | With_worker its =>
        if existsb (is_of its) kept then Give_up Start_not_recorded else Give_to its
      end
  end.

(** The two answers that let an act go hold what they say. *)
Theorem an_act_is_over_only_when_it_may_have_started kept now r :
  due_act_of kept now = Over r -> In r kept /\ began r = true.
Proof.
  unfold due_act_of. destruct (find began kept) as [x |] eqn:F.
  - intros H. inversion H; subst. exact (find_some _ _ F).
  - destruct (existsb in_a_queue kept); [discriminate |].
    destruct now as [| | | | its]; try discriminate.
    destruct (existsb (is_of its) kept); discriminate.
Qed.

Theorem an_act_is_given_only_when_nothing_of_it_began_or_waits kept now its :
  due_act_of kept now = Give_to its ->
  now = With_worker its /\
  forall r, In r kept -> began r = false /\ in_a_queue r = false /\ is_of its r = false.
Proof.
  unfold due_act_of. destruct (find began kept) as [x |] eqn:F; [discriminate |].
  destruct (existsb in_a_queue kept) eqn:Q; [discriminate |].
  destruct now as [| | | | w]; try discriminate.
  destruct (existsb (is_of w) kept) eqn:O; [discriminate |].
  intros H. inversion H; subst. split; [reflexivity |]. intros r M.
  split; [exact (find_none _ _ F r M) |]. split.
  - destruct (in_a_queue r) eqn:E; [| reflexivity].
    rewrite <- Q. symmetry. apply existsb_exists. exists r. split; assumption.
  - destruct (is_of its r) eqn:E; [| reflexivity].
    rewrite <- O. symmetry. apply existsb_exists. exists r. split; assumption.
Qed.
End Due.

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
  destruct s; destruct e as [| | status | | | |]; simpl; intros H;
    try discriminate; inversion H; subst; try destruct status; simpl; lia.
Qed.

Lemma calls_within_budget : forall es s, calls s es <= budget s.
Proof.
  induction es as [| e rest IH]; intros s; simpl; [lia |].
  specialize (IH (step s e)).
  destruct s; destruct e as [| | status | | | |]; try destruct status;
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
    destruct s; destruct e as [| | status | | | |]; try destruct status;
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
    destruct s; destruct e as [| | status | | | |]; try destruct status;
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

(** * One due act over several workers *)

(** The receipt of one worker lifetime. The host names the worker in the
    Running record, so [called] is false while the act waits in a queue. *)
Record receipt := Receipt { lifetime : nat; its_state : state; called : bool }.

(** How the schedule's occurrence was closed. [Expired]: its time ran out.
    [Taken_back]: a person cancelled the schedule. [Changed]: the schedule was
    changed. The changed schedule owes an act of its own, under a request id of
    its own, also when it keeps the due time. *)
Inductive closing :=
  | Done
  | Given_up (why : ending)
  | Expired
  | Taken_back
  | Changed.

(** The words that tell a person that the act did not run. A change says it
    too: when the due time stays, the changed schedule's own act runs for it. *)
Definition says_never_ran (how : closing) : bool :=
  match how with
  | Given_up _ | Expired | Changed => true
  | Done | Taken_back => false
  end.

(** [receipts] is what is on disk, [running] the worker lifetimes whose loop
    still runs, [lifetimes] how many there have been, and [starts] how often
    a worker was called with the act. [closed] is empty while the schedule
    owes the act. *)
Record world := World
  { receipts : list receipt
  ; running : list nat
  ; lifetimes : nat
  ; closed : option closing
  ; starts : nat
  }.

Definition nothing_yet : world := World [] [] 0 None 0.

Definition of_lifetime (l : nat) (r : receipt) : bool := Nat.eqb (lifetime r) l.
Definition runs (w : world) (l : nat) : bool := existsb (Nat.eqb l) (running w).
Definition owed (w : world) : bool :=
  match closed w with None => true | Some _ => false end.

(** [Runner_asks]: the schedule's runner asks about the act. [lands] says
    whether the ledger kept what the answer closes. [Time_runs_out]: the runner
    finds the occurrence past its expiry. [Schedule_changes]: a person or a
    Keeper sends the schedule's replacement. *)
Inductive move :=
  | Worker_attaches
  | Worker_ends (l : nat)
  | Runner_asks (now : installation nat) (lands : bool)
  | Time_runs_out
  | Schedule_changes
  | At_worker (l : nat) (e : event)
  | Person_takes_it_back
  | Receipts_removed (l : nat).

(** What the host keeps.
    - The runner is told of a worker only while its loop runs.
    - A loop that ended does nothing more, and a loop asks whether the act is
      still owed before it records a start. Asking and recording are one move,
      so nothing closes the occurrence between them.
    - An expiry and a change look at the receipts and close the occurrence in
      one move, so no start comes between those two either.
    - The receipts of a worker that is gone stay while they hold one of an act
      that is still owed. *)
Definition allowed (w : world) (m : move) : bool :=
  match m with
  | Worker_attaches => true
  | Worker_ends _ => true
  | Runner_asks now _ =>
    match now with
    | With_worker l => runs w l
    | Unread | Not_declared | Switched_off | Without_worker => true
    end
  | Time_runs_out => true
  | Schedule_changes => true
  | At_worker l e =>
    runs w l &&
    match e with
    | Dispatch_recorded => owed w
    | Dispatch_record_failed | Package_answered _ | Result_not_kept
    | Owner_gone | Asked_again | Withdrawn => true
    end
  | Person_takes_it_back => true
  | Receipts_removed l =>
    negb (runs w l) && (negb (owed w) || negb (existsb (of_lifetime l) (receipts w)))
  end.

(** A reader settles the receipt of a loop that ended before it answers. *)
Definition read_back (w : world) (r : receipt) : receipt :=
  if runs w (lifetime r) then r
  else Receipt (lifetime r) (step (its_state r) Owner_gone) (called r).

Definition calls_with (l : nat) (e : event) (r : receipt) : bool :=
  of_lifetime l r && calls_worker (its_state r) e.

Definition moved (l : nat) (e : event) (r : receipt) : receipt :=
  if of_lifetime l r
  then Receipt (lifetime r) (step (its_state r) e) (called r || calls_worker (its_state r) e)
  else r.

Definition answer_for (w : world) (now : installation nat) : due_act receipt nat :=
  due_act_of its_state called of_lifetime (map (read_back w) (receipts w)) now.

Definition started : receipt -> bool := began its_state called.

(** An expiry and a change close only an act that did not start. One that may
    have started stays owed: the next question closes it, and the change is
    refused. *)
Definition closed_unless_started (w : world) (how : closing) : world :=
  let kept := map (read_back w) (receipts w) in
  World kept (running w) (lifetimes w)
    (if owed w && negb (existsb started kept) then Some how else closed w) (starts w).

Definition after (w : world) (m : move) : world :=
  match m with
  | Worker_attaches =>
    World (receipts w) (lifetimes w :: running w) (S (lifetimes w)) (closed w) (starts w)
  | Worker_ends l =>
    World (receipts w) (filter (fun k => negb (Nat.eqb l k)) (running w)) (lifetimes w)
      (closed w) (starts w)
  | Runner_asks now lands =>
    if owed w
    then
      let kept := map (read_back w) (receipts w) in
      let close how := World kept (running w) (lifetimes w) (if lands then Some how else None) (starts w) in
      match answer_for w now with
      | Over _ => close Done
      | Wait _ => World kept (running w) (lifetimes w) None (starts w)
      | Give_to l => World (Receipt l Queued false :: kept) (running w) (lifetimes w) None (starts w)
      | Give_up why => close (Given_up why)
      end
    else w
  | Time_runs_out => closed_unless_started w Expired
  | Schedule_changes => closed_unless_started w Changed
  | At_worker l e =>
    World (map (moved l e) (receipts w)) (running w) (lifetimes w) (closed w)
      (starts w + length (filter (calls_with l e) (receipts w)))
  | Person_takes_it_back =>
    World (receipts w) (running w) (lifetimes w)
      (match closed w with None => Some Taken_back | Some how => Some how end) (starts w)
  | Receipts_removed l =>
    World (filter (fun r => negb (of_lifetime l r)) (receipts w)) (running w) (lifetimes w)
      (closed w) (starts w)
  end.

Fixpoint play (w : world) (ms : list move) : world :=
  match ms with
  | [] => w
  | m :: rest => play (after w m) rest
  end.

Fixpoint follows (w : world) (ms : list move) : bool :=
  match ms with
  | [] => true
  | m :: rest => allowed w m && follows (after w m) rest
  end.

(** ** What every history keeps *)

Definition queued : receipt -> bool := in_a_queue its_state.
Definition busy (r : receipt) : bool := started r || queued r.

Definition named (r : receipt) : Prop :=
  match its_state r with
  | Queued => called r = false
  | Running => called r = true
  | Confirmed | Failed_before_effect | Outcome_unknown => True
  end.

Record sound (w : world) : Prop :=
  { one_is_busy : length (filter busy (receipts w)) <= 1
  ; each_is_named : Forall named (receipts w)
  ; receipts_are_old : Forall (fun r => lifetime r < lifetimes w) (receipts w)
  ; workers_are_old : Forall (fun l => l < lifetimes w) (running w)
  ; owed_counts : closed w = None -> starts w = length (filter started (receipts w))
  ; at_most_one : starts w <= 1
  ; done_started : closed w = Some Done -> starts w = 1
  ; never_ran : forall how, closed w = Some how -> says_never_ran how = true -> starts w = 0
  }.

Lemma no_member_no_length {A} (f : A -> bool) l :
  (forall x, In x l -> f x = false) -> filter f l = [].
Proof.
  induction l as [| x l IH]; simpl; intros H; [reflexivity |].
  rewrite (H x (or_introl eq_refl)). apply IH. intros y M. apply H. right. exact M.
Qed.

Lemma find_none_filter {A} (f : A -> bool) l : find f l = None -> filter f l = [].
Proof.
  intros F. apply no_member_no_length. intros x M. exact (find_none _ _ F x M).
Qed.

Lemma find_some_filter {A} (f : A -> bool) l x : find f l = Some x -> 1 <= length (filter f l).
Proof.
  intros F. destruct (find_some _ _ F) as [M T].
  assert (I : In x (filter f l)) by (apply filter_In; split; assumption).
  destruct (filter f l); [contradiction | simpl; lia].
Qed.

Lemma mapped_no_longer {A} (f : A -> bool) (g : A -> A) l :
  Forall (fun x => f (g x) = true -> f x = true) l ->
  length (filter f (map g l)) <= length (filter f l).
Proof.
  induction 1 as [| x l H _ IH]; simpl; [lia |].
  destruct (f (g x)) eqn:E; [rewrite (H eq_refl); simpl; lia |].
  destruct (f x); simpl; lia.
Qed.

Lemma mapped_adds {A} (f added : A -> bool) (g : A -> A) l :
  Forall (fun x => f (g x) = f x || added x /\ f x && added x = false) l ->
  length (filter f (map g l)) = length (filter f l) + length (filter added l).
Proof.
  induction 1 as [| x l [H D] _ IH]; simpl; [reflexivity |].
  rewrite H. destruct (f x), (added x); simpl in *; try discriminate; lia.
Qed.

Lemma sublist_no_longer {A} (f keep : A -> bool) l :
  length (filter f (filter keep l)) <= length (filter f l).
Proof.
  induction l as [| x l IH]; simpl; [lia |].
  destruct (keep x); simpl; destruct (f x); simpl; lia.
Qed.

Ltac one_receipt r :=
  destruct r as [k s c]; destruct s; destruct c; unfold named in *; simpl in *; try discriminate.

Lemma read_back_keeps w r :
  named r ->
  named (read_back w r) /\ started (read_back w r) = started r /\
  (busy (read_back w r) = true -> busy r = true) /\ lifetime (read_back w r) = lifetime r.
Proof.
  intros N. unfold read_back. destruct (runs w (lifetime r)); [auto |].
  one_receipt r; repeat split; auto.
Qed.

Lemma moved_keeps l e r :
  named r ->
  named (moved l e r) /\
  (started (moved l e r) = started r || calls_with l e r /\ started r && calls_with l e r = false) /\
  (busy (moved l e r) = true -> busy r = true) /\ lifetime (moved l e r) = lifetime r.
Proof.
  intros N. unfold moved, calls_with. destruct (of_lifetime l r); simpl.
  - one_receipt r; destruct e as [| | status | | | |]; try destruct status;
      repeat split; auto.
  - rewrite orb_false_r, andb_false_r. auto.
Qed.

Lemma kept_as_read w l :
  Forall named l ->
  Forall named (map (read_back w) l) /\
  length (filter started (map (read_back w) l)) = length (filter started l) /\
  length (filter busy (map (read_back w) l)) <= length (filter busy l).
Proof.
  intros N. repeat split.
  - apply Forall_map. eapply Forall_impl; [| exact N]. intros r H. apply read_back_keeps. exact H.
  - rewrite (mapped_adds started (fun _ => false)).
    + rewrite (no_member_no_length (fun _ => false)) by reflexivity. simpl. lia.
    + eapply Forall_impl; [| exact N]. intros r H.
      destruct (read_back_keeps w r H) as [_ [S _]]. rewrite S, orb_false_r, andb_false_r. auto.
  - apply mapped_no_longer. eapply Forall_impl; [| exact N].
    intros r H. apply read_back_keeps. exact H.
Qed.

Lemma lifetimes_as_read w (P : nat -> Prop) l :
  Forall (fun r => P (lifetime r)) l -> Forall (fun r => P (lifetime r)) (map (read_back w) l).
Proof.
  intros H. apply Forall_map. eapply Forall_impl; [| exact H]. intros r K.
  unfold read_back. destruct (runs w (lifetime r)); exact K.
Qed.

Lemma a_running_worker_is_old w l : sound w -> runs w l = true -> l < lifetimes w.
Proof.
  intros S R. unfold runs in R. apply existsb_exists in R. destruct R as [k [M E]].
  apply Nat.eqb_eq in E. subst k.
  exact (proj1 (Forall_forall _ _) (workers_are_old w S) l M).
Qed.

Lemma nothing_calls_unless_recorded l e rs :
  e <> Dispatch_recorded -> filter (calls_with l e) rs = [].
Proof.
  intros H. apply no_member_no_length. intros r _. unfold calls_with.
  destruct (of_lifetime l r); [| reflexivity].
  destruct (its_state r); destruct e; simpl; try reflexivity. contradiction.
Qed.

Lemma asking_keeps w now lands :
  sound w -> allowed w (Runner_asks now lands) = true -> closed w = None ->
  sound (after w (Runner_asks now lands)).
Proof.
  intros S A C.
  destruct (kept_as_read w _ (each_is_named w S)) as [N [B Q]].
  pose proof (lifetimes_as_read w (fun k => k < lifetimes w) _ (receipts_are_old w S)) as O.
  pose proof (one_is_busy w S) as One. pose proof (owed_counts w S C) as Count.
  pose proof (at_most_one w S) as Most. pose proof (workers_are_old w S) as Old.
  unfold after, owed. rewrite C.
  assert (Same : forall how, (says_never_ran how = true -> starts w = 0) -> (how = Done -> starts w = 1) ->
    sound (World (map (read_back w) (receipts w)) (running w) (lifetimes w)
             (if lands then Some how else None) (starts w))).
  { intros how G D. constructor; simpl.
    - lia.
    - exact N.
    - exact O.
    - exact Old.
    - destruct lands; [discriminate | intros _; lia].
    - exact Most.
    - destruct lands; [| discriminate]. intros H. inversion H as [E]. exact (D E).
    - intros other. destruct lands; [| discriminate]. intros H. inversion H as [E]. rewrite <- E. exact G. }
  unfold answer_for, due_act_of.
  destruct (find (began its_state called) (map (read_back w) (receipts w))) as [r |] eqn:F.
  - apply Same; [discriminate |]. intros _.
    pose proof (find_some_filter _ _ _ F) as K. fold started in K. lia.
  - pose proof (find_none_filter _ _ F) as Z. fold started in Z. rewrite Z in B. simpl in B.
    assert (Unstarted : starts w = 0) by lia.
    assert (Waiting : sound (World (map (read_back w) (receipts w)) (running w) (lifetimes w) None (starts w))).
    { constructor; simpl; [lia | exact N | exact O | exact Old | | exact Most | discriminate | discriminate].
      intros _. rewrite Z. exact Unstarted. }
    destruct (existsb (in_a_queue its_state) (map (read_back w) (receipts w))) eqn:E.
    + apply Waiting.
    + assert (Idle : filter busy (map (read_back w) (receipts w)) = []).
      { apply no_member_no_length. intros r M. unfold busy, started, queued.
        rewrite (find_none _ _ F r M). simpl.
        destruct (in_a_queue its_state r) eqn:X; [| reflexivity].
        rewrite <- E. symmetry. apply existsb_exists. exists r. split; assumption. }
      destruct now as [| | | | l].
      * exact Waiting.
      * apply Same; [intros _; exact Unstarted | discriminate].
      * apply Same; [intros _; exact Unstarted | discriminate].
      * exact Waiting.
      * destruct (existsb (of_lifetime l) (map (read_back w) (receipts w))).
        -- apply Same; [intros _; exact Unstarted | discriminate].
        -- constructor; simpl.
           ++ rewrite Idle. simpl. lia.
           ++ constructor; [reflexivity | exact N].
           ++ constructor; [exact (a_running_worker_is_old w l S A) | exact O].
           ++ exact Old.
           ++ intros _. rewrite Z. simpl. exact Unstarted.
           ++ exact Most.
           ++ discriminate.
           ++ discriminate.
Qed.

Lemma closing_unstarted_keeps w how :
  says_never_ran how = true -> sound w -> sound (closed_unless_started w how).
Proof.
  intros Says S.
  destruct (kept_as_read w _ (each_is_named w S)) as [N [B Q]].
  pose proof (lifetimes_as_read w (fun k => k < lifetimes w) _ (receipts_are_old w S)) as O.
  pose proof (one_is_busy w S) as One. unfold closed_unless_started.
  destruct (owed w && negb (existsb started (map (read_back w) (receipts w)))) eqn:E.
  - apply andb_true_iff in E. destruct E as [Owed None].
    assert (C : closed w = Datatypes.None) by (unfold owed in Owed; destruct (closed w); [discriminate | reflexivity]).
    apply negb_true_iff in None.
    assert (Z : filter started (map (read_back w) (receipts w)) = []).
    { apply no_member_no_length. intros r M. destruct (started r) eqn:T; [| reflexivity].
      rewrite <- None. symmetry. apply existsb_exists. exists r. split; assumption. }
    rewrite Z in B. simpl in B.
    assert (Unstarted : starts w = 0) by (rewrite (owed_counts w S C); lia).
    constructor; simpl; [lia | exact N | exact O | exact (workers_are_old w S) | discriminate | lia | |].
    + intros H. inversion H. subst how. discriminate.
    + intros other _ _. exact Unstarted.
  - constructor; simpl; [lia | exact N | exact O | exact (workers_are_old w S) | | | |].
    + intros C. rewrite B. exact (owed_counts w S C).
    + exact (at_most_one w S).
    + exact (done_started w S).
    + exact (never_ran w S).
Qed.

Lemma working_keeps w l e :
  sound w -> allowed w (At_worker l e) = true -> sound (after w (At_worker l e)).
Proof.
  intros S A.
  pose proof (each_is_named w S) as N. pose proof (one_is_busy w S) as One.
  assert (Busy : length (filter busy (map (moved l e) (receipts w))) <= 1).
  { eapply Nat.le_trans; [apply mapped_no_longer | exact One].
    eapply Forall_impl; [| exact N]. intros r H. apply moved_keeps. exact H. }
  assert (Named : Forall named (map (moved l e) (receipts w))).
  { apply Forall_map. eapply Forall_impl; [| exact N]. intros r H. apply moved_keeps. exact H. }
  assert (Aged : Forall (fun r => lifetime r < lifetimes w) (map (moved l e) (receipts w))).
  { apply Forall_map. eapply Forall_impl; [| exact (receipts_are_old w S)].
    intros r H. unfold moved. destruct (of_lifetime l r); exact H. }
  assert (Count : length (filter started (map (moved l e) (receipts w))) =
                  length (filter started (receipts w)) + length (filter (calls_with l e) (receipts w))).
  { apply mapped_adds. eapply Forall_impl; [| exact N]. intros r H. apply moved_keeps. exact H. }
  assert (Fewer : length (filter started (map (moved l e) (receipts w))) <=
                  length (filter busy (map (moved l e) (receipts w)))).
  { clear. induction (map (moved l e) (receipts w)) as [| r rs IH]; simpl; [lia |].
    unfold busy at 1. destruct (started r); simpl; [lia |]. destruct (queued r); simpl; lia. }
  simpl in A. apply andb_true_iff in A. destruct A as [_ A].
  unfold after. destruct (closed w) as [how |] eqn:C.
  - assert (Z : filter (calls_with l e) (receipts w) = []).
    { apply nothing_calls_unless_recorded. intros E. subst e. unfold owed in A. rewrite C in A. discriminate. }
    rewrite Z. simpl. rewrite Nat.add_0_r.
    constructor; simpl; auto; try discriminate.
    + exact (workers_are_old w S).
    + exact (at_most_one w S).
    + intros H. apply (done_started w S). rewrite C. exact H.
    + intros other H. apply (never_ran w S other). rewrite C. exact H.
  - pose proof (owed_counts w S C) as K.
    constructor; simpl; auto; try discriminate; try lia. exact (workers_are_old w S).
Qed.

Lemma after_keeps w m : sound w -> allowed w m = true -> sound (after w m).
Proof.
  intros S A. destruct m as [| l | now lands | | | l e | | l].
  - constructor; simpl; try apply S.
    + eapply Forall_impl; [| exact (receipts_are_old w S)]. simpl. lia.
    + constructor; [lia |]. eapply Forall_impl; [| exact (workers_are_old w S)]. simpl. lia.
  - constructor; simpl; try apply S.
    apply Forall_forall. intros k M. apply filter_In in M. destruct M as [M _].
    exact (proj1 (Forall_forall _ _) (workers_are_old w S) k M).
  - destruct (closed w) as [how |] eqn:C.
    + unfold after, owed. rewrite C. exact S.
    + exact (asking_keeps w now lands S A C).
  - exact (closing_unstarted_keeps w Expired eq_refl S).
  - exact (closing_unstarted_keeps w Changed eq_refl S).
  - exact (working_keeps w l e S A).
  - constructor; simpl; try apply S; try (destruct (closed w); discriminate).
    + destruct (closed w) as [how |] eqn:C; [| discriminate].
      intros H. apply (done_started w S). rewrite C. exact H.
    + intros other. destruct (closed w) as [how |] eqn:C.
      * intros H. apply (never_ran w S other). rewrite C. exact H.
      * intros H. inversion H. discriminate.
  - simpl in A. apply andb_true_iff in A. destruct A as [_ A].
    pose proof (sublist_no_longer busy (fun r => negb (of_lifetime l r)) (receipts w)) as Shorter.
    pose proof (one_is_busy w S) as One.
    constructor; simpl; try apply S; try lia.
    + apply Forall_forall. intros r M. apply filter_In in M. destruct M as [M _].
      exact (proj1 (Forall_forall _ _) (each_is_named w S) r M).
    + apply Forall_forall. intros r M. apply filter_In in M. destruct M as [M _].
      exact (proj1 (Forall_forall _ _) (receipts_are_old w S) r M).
    + intros C. unfold owed in A. rewrite C in A. simpl in A.
      rewrite (owed_counts w S C). f_equal. f_equal. symmetry.
      apply negb_true_iff in A. clear - A.
      induction (receipts w) as [| r rs IH]; simpl in *; [reflexivity |].
      apply orb_false_iff in A. destruct A as [H T]. rewrite H. simpl. rewrite (IH T). reflexivity.
Qed.

Lemma nothing_yet_is_sound : sound nothing_yet.
Proof. constructor; simpl; auto; try lia; try discriminate. Qed.

Lemma play_keeps : forall ms w, sound w -> follows w ms = true -> sound (play w ms).
Proof.
  induction ms as [| m rest IH]; intros w S F; simpl in *; [exact S |].
  apply andb_true_iff in F. destruct F as [A F].
  exact (IH _ (after_keeps w m S A) F).
Qed.

(** ** The guarantees *)

(** Over every worker the act was given to, one call at most. *)
Theorem a_due_act_starts_at_most_once ms :
  follows nothing_yet ms = true -> starts (play nothing_yet ms) <= 1.
Proof. intros F. exact (at_most_one _ (play_keeps ms _ nothing_yet_is_sound F)). Qed.

(** The schedule writes "done" for an act that a worker was called with. A word
    that says the act did not run is written only for one that no worker was
    called with. *)
Theorem an_act_closed_as_done_was_started_once ms :
  follows nothing_yet ms = true -> closed (play nothing_yet ms) = Some Done ->
  starts (play nothing_yet ms) = 1.
Proof. intros F. exact (done_started _ (play_keeps ms _ nothing_yet_is_sound F)). Qed.

Theorem an_act_said_not_to_have_run_was_never_started ms how :
  follows nothing_yet ms = true -> closed (play nothing_yet ms) = Some how ->
  says_never_ran how = true -> starts (play nothing_yet ms) = 0.
Proof. intros F. exact (never_ran _ (play_keeps ms _ nothing_yet_is_sound F) how). Qed.

(** Once the occurrence is closed nothing starts the act, also when it still
    waits in a queue: a cancelled act does not run. *)
Theorem nothing_starts_a_closed_act : forall ms w how,
  closed w = Some how -> follows w ms = true ->
  closed (play w ms) = Some how /\ starts (play w ms) = starts w.
Proof.
  induction ms as [| m rest IH]; intros w how C F; simpl in *; [split; [exact C | reflexivity] |].
  apply andb_true_iff in F. destruct F as [A F].
  assert (One : closed (after w m) = Some how /\ starts (after w m) = starts w).
  { destruct m as [| l | now lands | | | l e | | l]; simpl; try (split; [exact C | reflexivity]).
    - unfold owed. rewrite C. split; [exact C | reflexivity].
    - unfold owed. rewrite C. split; reflexivity.
    - unfold owed. rewrite C. split; reflexivity.
    - split; [exact C |].
      rewrite nothing_calls_unless_recorded; [simpl; lia |].
      intros E. subst e. simpl in A. unfold owed in A. rewrite C, andb_false_r in A. discriminate.
    - rewrite C. split; reflexivity. }
  destruct One as [C' S']. destruct (IH _ how C' F) as [K1 K2]. split; [exact K1 | lia].
Qed.

(** A changed schedule that keeps its due time owes a new act for it. Only an
    act that no worker was called with makes room for the next one, so one due
    time starts one act at most, however often the schedule was changed. *)
Theorem a_due_time_starts_at_most_once_over_its_changes changes last :
  Forall (fun ms => follows nothing_yet ms = true /\
                    closed (play nothing_yet ms) = Some Changed) changes ->
  follows nothing_yet last = true ->
  list_sum (map (fun ms => starts (play nothing_yet ms)) changes) +
    starts (play nothing_yet last) <= 1.
Proof.
  intros C L. pose proof (a_due_act_starts_at_most_once last L) as Last.
  assert (None : list_sum (map (fun ms => starts (play nothing_yet ms)) changes) = 0).
  { induction C as [| ms rest [F E] _ IH]; [reflexivity |].
    cbn [map list_sum fold_right].
    rewrite (an_act_said_not_to_have_run_was_never_started ms Changed F E eq_refl). exact IH. }
  lia.
Qed.

Lemma a_gone_worker_leaves_a_settled_receipt w r :
  runs w (lifetime r) = false ->
  in_a_queue its_state (read_back w r) = false /\ read_back w (read_back w r) = read_back w r.
Proof.
  destruct r as [k s c]. unfold read_back. cbn [lifetime its_state called]. intros R.
  rewrite R. cbn [lifetime its_state called]. rewrite R. destruct s; split; reflexivity.
Qed.

Lemma ending_every_worker : forall ls w,
  (forall k, In k (running w) -> In k ls) ->
  play w (map Worker_ends ls) = World (receipts w) [] (lifetimes w) (closed w) (starts w) /\
  follows w (map Worker_ends ls) = true.
Proof.
  induction ls as [| l ls IH]; intros w H; simpl.
  - split; [| reflexivity]. destruct w as [rs [| k ks] n c s]; [reflexivity |].
    destruct (H k (or_introl eq_refl)).
  - destruct (IH (after w (Worker_ends l))) as [P F]; [| split; assumption].
    simpl. intros k M. apply filter_In in M. destruct M as [M N].
    destruct (H k M) as [E | I]; [subst k; rewrite Nat.eqb_refl in N; discriminate | exact I].
Qed.

Lemma play_app : forall one two w, play w (one ++ two) = play (play w one) two.
Proof. induction one as [| m rest IH]; intros two w; simpl; [reflexivity | apply IH]. Qed.

Lemma follows_app : forall one two w,
  follows w (one ++ two) = follows w one && follows (play w one) two.
Proof.
  induction one as [| m rest IH]; intros two w; simpl; [reflexivity |].
  rewrite IH, andb_assoc. reflexivity.
Qed.

(** The server stops and comes back: every worker ends, and one attaches. *)
Definition next_worker (w : world) : list move :=
  let l := lifetimes w in
  map Worker_ends (running w) ++
  [ Worker_attaches; Runner_asks (With_worker l) true; At_worker l Dispatch_recorded
  ; Runner_asks (With_worker l) true ].

(** An act that no worker was called with is not lost with the workers that
    held it. While the schedule owes it, the next worker is given it, starts
    it, and only then is it done. *)
Theorem a_stop_loses_no_act ms :
  let w := play nothing_yet ms in
  follows nothing_yet ms = true -> closed w = None -> starts w = 0 ->
  follows w (next_worker w) = true /\
  closed (play w (next_worker w)) = Some Done /\ starts (play w (next_worker w)) = 1.
Proof.
  intros w F C Z.
  pose proof (play_keeps ms _ nothing_yet_is_sound F) as S. fold w in S. clearbody w. clear F.
  unfold next_worker. rewrite play_app, follows_app.
  destruct (ending_every_worker (running w) w (fun k M => M)) as [P G]. rewrite P, G. clear P G.
  pose proof (each_is_named w S) as N. pose proof (receipts_are_old w S) as O.
  pose proof (owed_counts w S C) as Count. rewrite Z in Count.
  destruct w as [rs ks n c s]. cbn [receipts running lifetimes closed starts] in *. subst c s.
  set (w1 := World rs [n] (Datatypes.S n) None 0).
  assert (Gone : forall r, In r rs -> runs w1 (lifetime r) = false /\ of_lifetime n r = false).
  { intros r M. pose proof (proj1 (Forall_forall _ _) O r M) as L. simpl in L.
    unfold runs, of_lifetime. simpl. split; [| apply Nat.eqb_neq; lia].
    rewrite (proj2 (Nat.eqb_neq (lifetime r) n)) by lia. reflexivity. }
  assert (Settled : forall r, In r (map (read_back w1) rs) ->
            began its_state called r = false /\ in_a_queue its_state r = false /\
            of_lifetime n r = false /\ read_back w1 r = r).
  { intros r M. apply in_map_iff in M. destruct M as [x [E M]]. subst r.
    destruct (Gone x M) as [R L].
    destruct (read_back_keeps w1 x (proj1 (Forall_forall _ _) N x M)) as [_ [B [_ Same]]].
    destruct (a_gone_worker_leaves_a_settled_receipt w1 x R) as [Q Stays].
    repeat split; [| exact Q | | exact Stays].
    - change (started (read_back w1 x) = false). rewrite B.
      destruct (started x) eqn:T; [| reflexivity].
      assert (I : In x (filter started rs)) by (apply filter_In; split; assumption).
      destruct (filter started rs); [contradiction | discriminate].
    - unfold of_lifetime in *. rewrite Same. exact L. }
  set (kept := map (read_back w1) rs) in *.
  assert (NoneBegan : find (began its_state called) kept = None).
  { destruct (find (began its_state called) kept) as [r |] eqn:E; [| reflexivity].
    destruct (find_some _ _ E) as [M B]. rewrite (proj1 (Settled r M)) in B. discriminate. }
  assert (NoneQueued : existsb (in_a_queue its_state) kept = false).
  { destruct (existsb (in_a_queue its_state) kept) eqn:E; [| reflexivity].
    apply existsb_exists in E. destruct E as [r [M B]].
    rewrite (proj1 (proj2 (Settled r M))) in B. discriminate. }
  assert (NoneHere : existsb (of_lifetime n) kept = false).
  { destruct (existsb (of_lifetime n) kept) eqn:E; [| reflexivity].
    apply existsb_exists in E. destruct E as [r [M B]].
    rewrite (proj1 (proj2 (proj2 (Settled r M)))) in B. discriminate. }
  set (w2 := World (Receipt n Queued false :: kept) [n] (Datatypes.S n) None 0).
  set (w3 := World (Receipt n Running true :: kept) [n] (Datatypes.S n) None 1).
  assert (Runs : existsb (Nat.eqb n) [n] = true) by (simpl; rewrite Nat.eqb_refl; reflexivity).
  assert (Attached : after (World rs [] n None 0) Worker_attaches = w1) by reflexivity.
  assert (Given : after w1 (Runner_asks (With_worker n) true) = w2).
  { unfold after. change (owed w1) with true. unfold answer_for, due_act_of.
    change (receipts w1) with rs. fold kept. rewrite NoneBegan, NoneQueued, NoneHere. reflexivity. }
  assert (Taken : after w2 (At_worker n Dispatch_recorded) = w3).
  { unfold after. change (receipts w2) with (Receipt n Queued false :: kept).
    assert (Others : map (moved n Dispatch_recorded) kept = kept).
    { rewrite <- (map_id kept) at 2. apply map_ext_in. intros r M. unfold moved.
      rewrite (proj1 (proj2 (proj2 (Settled r M)))). reflexivity. }
    assert (NoCalls : filter (calls_with n Dispatch_recorded) kept = []).
    { apply no_member_no_length. intros r M. unfold calls_with.
      rewrite (proj1 (proj2 (proj2 (Settled r M)))). reflexivity. }
    cbn [map filter]. rewrite Others, NoCalls.
    unfold moved, calls_with, of_lifetime. cbn [lifetime its_state called].
    rewrite Nat.eqb_refl. reflexivity. }
  assert (Closes : closed (after w3 (Runner_asks (With_worker n) true)) = Some Done /\
                   starts (after w3 (Runner_asks (With_worker n) true)) = 1).
  { assert (Mine : read_back w3 (Receipt n Running true) = Receipt n Running true).
    { unfold read_back, runs. change (running w3) with [n]. cbn [lifetime]. rewrite Runs. reflexivity. }
    unfold after. change (owed w3) with true. unfold answer_for.
    change (receipts w3) with (Receipt n Running true :: kept). cbn [map]. rewrite Mine.
    split; reflexivity. }
  cbn [play follows]. rewrite Attached, Given, Taken. split; [| exact Closes].
  cbn [allowed]. unfold runs, w1, w2, w3. cbn [running]. rewrite Runs. reflexivity.
Qed.

(** ** The rules are met, and each one is needed *)

(** The act waits behind other work, starts, and is closed one question
    later. *)
Theorem an_act_is_done_once_its_worker_started_it :
  let ms :=
    [ Worker_attaches; Runner_asks (With_worker 0) true; Runner_asks (With_worker 0) true
    ; At_worker 0 Dispatch_recorded; At_worker 0 confirmed_answer
    ; Runner_asks (With_worker 0) true ] in
  follows nothing_yet ms = true /\
  closed (play nothing_yet ms) = Some Done /\ starts (play nothing_yet ms) = 1.
Proof. repeat split. Qed.

(** An act that still waits at its expiry expires. One that started before it
    stays owed, and the next question closes it as done. *)
Theorem an_expiry_ends_only_an_act_that_did_not_start :
  let waiting := [Worker_attaches; Runner_asks (With_worker 0) true] in
  let late := waiting ++ [Time_runs_out] in
  let in_time :=
    waiting ++ [At_worker 0 Dispatch_recorded; Time_runs_out; Runner_asks (With_worker 0) true] in
  follows nothing_yet late = true /\ closed (play nothing_yet late) = Some Expired /\
  starts (play nothing_yet late) = 0 /\
  follows nothing_yet in_time = true /\ closed (play nothing_yet in_time) = Some Done /\
  starts (play nothing_yet in_time) = 1.
Proof. repeat split. Qed.

(** A change is taken while the act waits, and the loop finds that its schedule
    no longer owes it. One that comes after the start is refused: the act stays
    owed, and the next question closes it as done. *)
Theorem a_change_replaces_only_an_act_that_did_not_start :
  let waiting := [Worker_attaches; Runner_asks (With_worker 0) true] in
  let in_time := waiting ++ [Schedule_changes; At_worker 0 Withdrawn] in
  let late :=
    waiting ++ [At_worker 0 Dispatch_recorded; Schedule_changes; Runner_asks (With_worker 0) true] in
  follows nothing_yet in_time = true /\ closed (play nothing_yet in_time) = Some Changed /\
  starts (play nothing_yet in_time) = 0 /\
  follows nothing_yet late = true /\ closed (play nothing_yet late) = Some Done /\
  starts (play nothing_yet late) = 1.
Proof. repeat split. Qed.

(** A receipt in the queue says only that the act was handed over. Closing the
    occurrence there loses the act: no later move starts it. *)
Theorem closing_a_queued_act_as_done_loses_it ms :
  let handed := play nothing_yet [Worker_attaches; Runner_asks (With_worker 0) true] in
  let early := World (receipts handed) (running handed) (lifetimes handed) (Some Done) (starts handed) in
  receipts early = [Receipt 0 Queued false] /\
  (follows early ms = true -> starts (play early ms) = 0).
Proof.
  intros handed early. split; [reflexivity |]. intros F.
  exact (proj2 (nothing_starts_a_closed_act ms early Done eq_refl F)).
Qed.

(** The receipts of a worker that is gone leave while the act is still owed:
    the next worker is given an act that already ran. *)
Theorem removing_the_receipt_of_an_owed_act_starts_it_twice :
  let ms :=
    [ Worker_attaches; Runner_asks (With_worker 0) true; At_worker 0 Dispatch_recorded
    ; Worker_ends 0; Receipts_removed 0; Worker_attaches; Runner_asks (With_worker 1) true
    ; At_worker 1 Dispatch_recorded ] in
  follows nothing_yet ms = false /\ starts (play nothing_yet ms) = 2.
Proof. split; reflexivity. Qed.

(** A loop that does not ask starts an act a person took back. *)
Theorem a_loop_that_does_not_ask_runs_a_cancelled_act :
  let handed :=
    [Worker_attaches; Runner_asks (With_worker 0) true; Person_takes_it_back] in
  follows nothing_yet (handed ++ [At_worker 0 Dispatch_recorded]) = false /\
  starts (play nothing_yet (handed ++ [At_worker 0 Dispatch_recorded])) = 1 /\
  follows nothing_yet (handed ++ [At_worker 0 Withdrawn]) = true /\
  starts (play nothing_yet (handed ++ [At_worker 0 Withdrawn])) = 0.
Proof. repeat split. Qed.

(** A change that does not look at the receipts drops an act that started. The
    changed schedule owes one for the same due time, and it starts too. *)
Theorem a_change_that_does_not_look_starts_a_due_time_twice :
  let to_the_start :=
    [Worker_attaches; Runner_asks (With_worker 0) true; At_worker 0 Dispatch_recorded] in
  let before := play nothing_yet to_the_start in
  let dropped :=
    World (receipts before) (running before) (lifetimes before) (Some Changed) (starts before) in
  follows nothing_yet to_the_start = true /\
  starts dropped + starts (play nothing_yet to_the_start) = 2.
Proof. split; reflexivity. Qed.
