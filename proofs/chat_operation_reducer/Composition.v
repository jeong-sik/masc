(** [claim_next] reads a sequence-ordered snapshot in one SQLite write
    transaction. The ledger alone cannot decide a claim. Map rows before
    the optional batch freeze. Freezing may change the selected standalone
    row into a leader, never into an unclaimable batch member. *)
From Coq Require Import List Bool.
From MascReceiptWaitState Require ReceiptWaitStateLaws.
From MascChatOperationReducer Require ChatOperationReducerLaws.
Import ListNotations.
Module C := ChatOperationReducerLaws.
Module R := ReceiptWaitStateLaws.
Module A := R.Admission.

Module Claim.
Definition operation st :=
  match st with
  | C.St_queued => R.Op_queued
  | C.St_running => R.Op_running
  | C.St_failed => R.Op_failed
  | C.St_cancelled => R.Op_cancelled
  | C.St_succeeded => R.Op_succeeded
  end.
Definition task st obs := R.derive_task (operation st) (R.derive_awaiting obs).
Record row := make {
  identity : nat;
  role : C.batch_role;
  phase : A.phase;
  ledger : list R.obligation_state
}.
Definition eligible x :=
  match role x with
  | C.Role_batch_member => false
  | C.Role_standalone | C.Role_batch_leader =>
    A.claimable (R.derive_awaiting (ledger x)) (phase x)
  end.

Fixpoint first rows :=
  match rows with
  | [] => None
  | x :: tail => if eligible x then Some x else first tail
  end.
Definition select (running : bool) rows :=
  if running then None else first rows.

Theorem eligible_iff x :
  eligible x = true <->
    role x <> C.Role_batch_member /\
    ~ In R.Obs_pending (ledger x) /\ A.open_phase (phase x) = true.
Proof.
  rewrite <- A.claimable_iff. unfold eligible.
  destruct (role x); intuition congruence.
Qed.

Theorem position rows x :
  first rows = Some x <->
  exists prefix suffix, rows = prefix ++ x :: suffix /\
    Forall (fun y => eligible y = false) prefix /\ eligible x = true.
Proof.
  split.
  - induction rows as [|y tail IH]; [discriminate|]. simpl.
    destruct (eligible y) eqn:Take.
    + intro E. inversion E; subst. exists [], tail. repeat split; auto.
    + intro E. destruct (IH E) as (p & s & -> & Skips & Yes).
      exists (y :: p), s. simpl. repeat split; auto.
  - intros (p & s & -> & Skips & Yes).
    induction Skips as [|y ys No _ IH]; simpl; [rewrite Yes|rewrite No]; auto.
Qed.

Theorem starts busy rows x :
  select busy rows = Some x ->
  busy = false /\ In x rows /\
  C.decide_command (role x) C.St_queued (C.Cmd_start true) = C.Outcome_ok C.Eff_start /\
  R.step (task C.St_queued (ledger x)) R.Ev_claim =
    R.Out_moves_to (task (C.effect_next_state C.Eff_start) (ledger x)) /\
  C.effect_input_policy C.Eff_start = C.Input_preserve /\
  ~ In R.Obs_pending (ledger x) /\ A.open_phase (phase x) = true.
Proof.
  destruct busy; [discriminate|]. intro E. apply position in E.
  destruct E as (p & s & -> & _ & Yes).
  apply eligible_iff in Yes. destruct Yes as (Role & Clear & Phase).
  split; [reflexivity|]. split; [apply in_or_app; right; simpl; auto |].
  split; [destruct (role x); try contradiction; reflexivity|].
  split; [|repeat split; assumption]. unfold task.
  destruct R.derive_awaiting_characterization_iff as [_ [Pending _]].
  rewrite <- Pending in Clear. destruct (R.derive_awaiting (ledger x)); try contradiction; reflexivity.
Qed.

Theorem admitted_freeze st role :
  role <> C.Role_batch_member ->
  C.decide_command role st (C.Cmd_start true) =
    C.decide_command C.Role_batch_leader st (C.Cmd_start true).
Proof. destruct role; try contradiction; try reflexivity; auto. Qed.

(** A requeued continuation moves to a fresh sequence number. The
    deadline can change eligibility later. Retention alone is no claim. *)
Definition restart p :=
  if A.retain p then C.Cmd_requeue_continuation else C.Cmd_fail_running true true.
Theorem recover role p obs :
  role <> C.Role_batch_member ->
  exists eff, C.decide_command role C.St_running (restart p) = C.Outcome_ok eff /\
  (if A.retain p then
     C.decide_command role (C.effect_next_state eff) (C.Cmd_move_queued true) =
       C.Outcome_ok C.Eff_move_queued /\
     C.effect_input_policy eff = C.Input_preserve /\
     task (C.effect_next_state C.Eff_move_queued) obs = R.derive_task R.Op_queued (R.derive_awaiting obs)
   else
     C.effect_input_policy eff = C.Input_scrub /\
     R.step (task C.St_running obs) R.Ev_restart =
       R.Out_moves_to (task (C.effect_next_state eff) [])).
Proof.
  destruct role; intro H; [| |contradiction]; unfold restart;
    destruct (A.retain p); eexists; split; try reflexivity;
    unfold task; destruct (R.derive_awaiting obs); repeat split; reflexivity.
Qed.

Theorem checkpoint_reclaim id role obs :
  eligible (make id role A.Saved obs) = true ->
  exists running,
    R.Continuation.advance (R.Continuation.make R.Op_queued true obs)
      R.Continuation.Claim = Some running /\
    R.Continuation.advance running R.Continuation.Crash =
      Some (R.Continuation.make (operation (C.effect_next_state C.Eff_requeue_continuation)) true obs) /\
    C.decide_command role C.St_running (restart A.Saved) = C.Outcome_ok C.Eff_requeue_continuation /\
    ~ In R.Obs_pending obs.
Proof.
  intro Yes. apply eligible_iff in Yes. simpl in Yes.
  destruct Yes as (Role & Clear & _).
  assert (Can : exists running, R.Continuation.advance
      (R.Continuation.make R.Op_queued true obs) R.Continuation.Claim = Some running).
  { destruct R.derive_awaiting_characterization_iff as [_ [Pending _]].
    rewrite <- Pending in Clear. unfold R.Continuation.advance.
    cbn [R.Continuation.ledger R.Continuation.saved R.Continuation.op].
    destruct (R.derive_awaiting obs); try contradiction; eexists; reflexivity. }
  destruct Can as [running E]. exists running.
  destruct (R.Continuation.every_reclaim_keeps_receipts obs running E) as (_ & _ & Crash & _).
  split; [assumption|]. split; [exact Crash|].
  split; [destruct role; try contradiction; try reflexivity; auto|assumption].
Qed.

Theorem terminal eff role cmd obs obs' :
  C.effect_input_policy eff = C.Input_scrub ->
  let st := C.effect_next_state eff in
  task st obs = task st obs' /\
  (forall next, C.decide_command role st cmd <> C.Outcome_ok next) /\
  R.step (task st obs) R.Ev_claim = R.Out_rejected.
Proof.
  intro Scrub.
  apply (proj1 (proj1 C.effect_next_state_and_terminal_input_scrubbing_iff eff)) in Scrub.
  intro st. split.
  - apply (proj1 C.is_terminal_characterization_iff _) in Scrub.
    unfold st. destruct Scrub as [-> | [-> | ->]]; unfold task;
      destruct (R.derive_awaiting obs), (R.derive_awaiting obs'); reflexivity.
  - split.
    + intro next. apply (proj1 C.terminal_states_absorb_all_commands_iff); exact Scrub.
    + apply (proj1 C.is_terminal_characterization_iff _) in Scrub.
      unfold st. destruct Scrub as [-> | [-> | ->]]; unfold task;
      destruct (R.derive_awaiting obs), (R.derive_awaiting obs'); reflexivity.
Qed.

Theorem last_release id role p before after peers :
  role <> C.Role_batch_member ->
  A.release_at_tail (A.claimable (R.derive_awaiting before) p)
                    (A.claimable (R.derive_awaiting after) p) = true ->
  let x := make id role p after in
  (first (peers ++ [x]) = match first peers with Some h => Some h | None => Some x end) /\
  A.release_at_tail (eligible x) (eligible x) = false.
Proof.
  intros Role Release x.
  apply (proj1 (A.release_once _ _)) in Release. destruct Release as [_ Ready].
  assert (Yes : eligible x = true).
  { unfold x, eligible; simpl. destruct role; try contradiction; try reflexivity; auto. }
  split.
  - induction peers as [|y ys IH]; simpl; [rewrite Yes|destruct (eligible y)]; auto.
  - rewrite Yes. reflexivity.
Qed.

Theorem queue_only_control :
  let x := make 1 C.Role_standalone A.Await_input [R.Obs_in_outbox] in
  let y := make 2 C.Role_standalone A.Plain [] in
  task C.St_queued (ledger x) = R.Tk_ready /\
  C.decide_command (role x) C.St_queued (C.Cmd_start true) = C.Outcome_ok C.Eff_start /\
  select false [x;y] = Some y /\ select true [x;y] = None /\
  select false [make 3 C.Role_batch_leader (A.Gate true) [R.Obs_pending]] = None /\
  select false [make 4 C.Role_batch_member A.Plain []] = None.
Proof. repeat split; reflexivity. Qed.
End Claim.

(** One read of the clock and one ordered snapshot of queued originals.
    The bit is present for a stored retry deadline or nonzero input
    restart time. [clear] models the successful CAS in the transaction.
    A second scan at this same time must leave the order unchanged. *)
From Coq Require Import Sorting.Permutation.
Module Clock.
Definition item := (Claim.row * bool)%type.
Definition due (i : item) :=
  let x := fst i in
  match A.place (R.derive_awaiting (Claim.ledger x)) (Claim.phase x) (snd i) with
  | A.Join_tail => true
  | A.Blocked | A.In_place => false
  end.
Definition clear (i : item) : item := (fst i, false).
Definition keep i := negb (due i).
Definition settle rows := filter keep rows ++ map clear (filter due rows).
Definition heads rows := map fst (settle rows).

Theorem clearing i :
  due i = true ->
  let x := fst i in
  ~ In R.Obs_pending (Claim.ledger x) /\ A.open_phase (Claim.phase x) = true /\
  (Claim.role x <> C.Role_batch_member -> Claim.eligible x = true) /\
  due (clear i) = false.
Proof.
  unfold due. set (x := fst i).
  destruct (A.place _ _ _) eqn:E; try discriminate.
  apply A.tail_iff in E. intros _. destruct E as (P & O & _).
  split; [exact P|]. split; [exact O|]. split.
  - intro H. apply Claim.eligible_iff. auto.
  - unfold clear. simpl. unfold A.place.
    destruct (A.claimable _ _); reflexivity.
Qed.

Theorem preserves_rows rows :
  Permutation.Permutation (heads rows) (map fst rows).
Proof.
  unfold heads, settle. rewrite map_app, map_map.
  induction rows as [|i tail IH]; simpl; [constructor|].
  unfold keep in *. destruct (due i); simpl.
  - rewrite <- Permutation.Permutation_middle. constructor. exact IH.
  - constructor. exact IH.
Qed.

Theorem stable rows :
  Forall (fun i => due i = false) (settle rows).
Proof.
  apply Forall_app. split; apply Forall_forall; intros i H.
  - apply filter_In in H. destruct H as [_ H]. apply negb_true_iff in H; exact H.
  - apply in_map_iff in H. destruct H as (old & <- & Was).
    apply filter_In in Was. destruct (clearing _ (proj2 Was)) as (_ & _ & _ & No). exact No.
Qed.

Theorem never_moves_twice rows :
  settle (settle rows) = settle rows.
Proof.
  assert (Fixed : forall xs, Forall (fun i => due i = false) xs -> settle xs = xs).
  { intros xs H. unfold settle, keep. induction H; simpl; [reflexivity|].
    rewrite H; simpl. rewrite IHForall. reflexivity. }
  apply Fixed. apply stable.
Qed.

Theorem late_scan retry peer later :
  due retry = true -> due peer = false -> due later = false ->
  Claim.eligible (fst peer) = true -> Claim.eligible (fst retry) = true ->
  settle [retry;peer] = [peer; clear retry] /\
  Claim.first (heads [retry;peer]) = Some (fst peer) /\
  Claim.first (heads [clear retry;later]) = Some (fst retry) /\
  Claim.first (map fst [retry;peer]) = Some (fst retry).
Proof.
  intros T P L Choose Resume.
  unfold heads, settle, keep; simpl; rewrite T, P, L;
    destruct (clearing _ T) as (_ & _ & _ & Cleared);
    rewrite Cleared; simpl; rewrite Choose, Resume; intuition congruence.
Qed.
End Clock.
