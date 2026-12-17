(** [claim_next] reads a sequence-ordered snapshot in one SQLite write
    transaction. The ledger alone cannot decide a claim. Map rows before
    the optional batch freeze. Freezing may change the selected standalone
    row into a leader, never into an unclaimable batch member. *)
From Stdlib Require Import List Bool.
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
From Stdlib Require Import Sorting.Permutation.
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

(** The start of this path is a direct native InputRequired result whose
    original checkpoint and retirement were confirmed. The agent builds
    from its own pending value. The Owner checks the full request and
    exclusively holds the receipt from [Keeper_input_wait_response.install].
    The store must still check the current intent inside the transaction. *)
From MascAgentLifecycle Require AgentLifecycleLaws.
From MascTurnFsm Require TurnFsmLaws.
From MascTurnPhase Require Composition.
Module Answer.
Module I := AgentLifecycleLaws.Input.
Module U := C.InputRelease.
Module T := MascTurnPhase.Composition.Provider.

(** A closed provider interval can leave the original blocked even when
    all earlier receipt obligations have arrived. A new receipt wait and
    a new input wait are mutually exclusive in Keeper_turn. *)
Theorem parked (intervals : list T.interval) result id role obs :
  T.needs_input result = true ->
  T.observed T.idle (T.entering :: T.installed :: T.executing :: T.observations intervals) /\
  T.deferred result = true /\
  TurnFsmLaws.cs_stop (T.outcome result) = false /\
  Claim.eligible (Claim.make id role A.Await_input obs) = false /\
  A.place (R.derive_awaiting obs) A.Await_input false = A.Blocked.
Proof.
  intro Needs.
  destruct (T.close_running intervals result) as (_ & Trace & _ & Input).
  split; [exact Trace|].
  destruct (Input Needs) as [D S]. split; [exact D|]. split; [exact S|].
  unfold Claim.eligible. cbn [Claim.role Claim.ledger Claim.phase].
  destruct role, (R.derive_awaiting obs); split; reflexivity.
Qed.

Section Transfer.
Context {P Id Reason State Error Intent Ref : Type}.
Variable key : P -> Id * Id.
Variable by_id : Id -> Id -> bool.
Variables absent stale : Reason.
Variable build : P -> State.
Variable save : State -> I.result unit Error.
Variable by_intent : Intent -> Intent -> bool.
Variable by_ref : Ref -> Ref -> bool.
Variable plan : State -> Intent.
Variable confirmed : State -> bool.
Variable local : Intent -> bool.
Variable anchor : Intent -> Ref.
Variable matches_wait : Intent -> bool.

Hypothesis id_eq : forall x y, by_id x y = true <-> x = y.
Hypothesis intent_eq : forall x y, by_intent x y = true <-> x = y.
Hypothesis ref_eq : forall x y, by_ref x y = true <-> x = y.

(** [plan] projects a successful preparation, including destination and
    exact source. [confirmed] requires the physical installation of this
    exact candidate, including predecessor CAS or retained branch object.
    The native Agent save and the Keeper installation are distinct. *)
Definition prepared current supplied :=
  I.attempt key by_id absent stale build save current supplied.

Definition journal recorded candidate direct idle branch global :=
  U.writable by_ref (local candidate) (anchor candidate) branch global &&
  U.consume by_intent recorded candidate direct idle (matches_wait candidate)
    (U.anchored by_ref (local candidate) (anchor candidate) branch).

Definition aligned i branch global :=
  (local i = false /\ branch = None /\ global = Some (anchor i)) \/
  (local i = true /\ (branch = None \/ branch = Some (anchor i)) /\ global <> None).

Theorem journal_iff recorded candidate direct idle branch global :
  journal recorded candidate direct idle branch global = true <->
    recorded = Some candidate /\ direct = true /\ idle = true /\
    matches_wait candidate = true /\ aligned candidate branch global.
Proof.
  unfold journal, aligned. rewrite andb_true_iff, U.consume_iff by assumption.
  split.
  - intros [W (Pin & D & Free & Same & _)].
    apply U.predecessor in W; [tauto|assumption].
  - intros (Pin & D & Free & Same & Aligned).
    apply (proj2 (U.predecessor by_ref ref_eq _ _ _ _)) in Aligned.
    split; [exact Aligned|]. repeat split; try assumption.
    destruct global; simpl in Aligned; [now apply andb_true_iff in Aligned; tauto|discriminate].
Qed.

(** [committed] records the durable effect on the original queued row.
    A lost acknowledgment can accompany either durable outcome. *)
Definition released current supplied recorded direct idle branch global committed :=
  match prepared current supplied with
  | I.Stored next => confirmed next &&
      journal recorded (plan next) direct idle branch global && committed
  | I.Refused _ | I.Unwritten _ => false
  end.

Theorem released_iff current supplied recorded direct idle branch global committed :
  released current supplied recorded direct idle branch global committed = true <->
  exists owned, current = Some owned /\ key owned = key supplied /\
    save (build owned) = I.Success tt /\ confirmed (build owned) = true /\
    recorded = Some (plan (build owned)) /\ direct = true /\ idle = true /\
    matches_wait (plan (build owned)) = true /\
    aligned (plan (build owned)) branch global /\ committed = true.
Proof.
  split.
  - unfold released, prepared.
    destruct (I.attempt _ _ _ _ _ _ _ _) as [| |next] eqn:Step; try discriminate.
    rewrite !andb_true_iff, journal_iff. intro Release.
    apply I.stored_iff in Step; [|assumption].
    destruct Step as (p & Current & Same & -> & Saved). exists p. tauto.
  - intros (p & Current & Same & Saved & Rest).
    assert (Step : prepared current supplied = I.Stored (build p)).
    { apply I.stored_iff; [assumption|]. exists p. auto. }
    unfold released. rewrite Step, !andb_true_iff, journal_iff. tauto.
Qed.

Definition next_phase (consumed : bool) :=
  if consumed then A.Saved else A.Await_input.

Definition move obs consumed :=
  let aw := R.derive_awaiting obs in
  A.move (A.place aw A.Await_input false) (A.place aw (next_phase consumed) false).

Theorem moves_iff obs consumed :
  move obs consumed = true <->
    consumed = true /\ ~ In R.Obs_pending obs.
Proof.
  assert (Ready : A.claimable (R.derive_awaiting obs) A.Saved = true <->
                  ~ In R.Obs_pending obs).
  { rewrite A.claimable_iff. simpl. tauto. }
  rewrite <- Ready. unfold move, next_phase.
  destruct (R.derive_awaiting obs), consumed; simpl; intuition discriminate.
Qed.

(** The original moves behind prior work once, not in front of it. The
    receipt ledger is unchanged by input settlement. *)
Theorem appends_once id role obs peers consumed :
  role <> C.Role_batch_member ->
  move obs consumed = true ->
  let x := Claim.make id role (next_phase consumed) obs in
  Claim.eligible x = true /\
  A.move (A.place (R.derive_awaiting obs) (Claim.phase x) false)
         (A.place (R.derive_awaiting obs) (Claim.phase x) false) = false /\
  Claim.select false (peers ++ [x]) =
    match Claim.first peers with Some y => Some y | None => Some x end.
Proof.
  intros Role Move.
  apply moves_iff in Move. destruct Move as [-> Clear].
  intro x.
  assert (Eligible : Claim.eligible x = true).
  { apply Claim.eligible_iff. simpl. auto. }
  split; [assumption|]. split.
  - unfold x, next_phase. cbn [Claim.phase]. destruct (R.derive_awaiting obs); reflexivity.
  - unfold Claim.select. induction peers as [|y ys IH]; simpl.
    + change ((if Claim.eligible x then Some x else None) = Some x). now rewrite Eligible.
    + destruct (Claim.eligible y); [reflexivity|assumption].
Qed.

Theorem release_and_queue current supplied recorded direct idle branch global committed obs :
  move obs (released current supplied recorded direct idle branch global committed) = true <->
  ~ In R.Obs_pending obs /\
  exists owned, current = Some owned /\ key owned = key supplied /\
    save (build owned) = I.Success tt /\ confirmed (build owned) = true /\
    recorded = Some (plan (build owned)) /\ direct = true /\ idle = true /\
    matches_wait (plan (build owned)) = true /\
    aligned (plan (build owned)) branch global /\ committed = true.
Proof. rewrite moves_iff, released_iff. tauto. Qed.
End Transfer.

(** Concrete controls use the same frozen candidate in both destinations.
    Installing an earlier canonical intent cannot follow a promotion to
    the branch. An arrived receipt alone cannot answer the question. *)
Definition example (recorded : option bool) (installed confirmed committed : bool) :=
  @released nat nat unit nat unit bool nat (fun n => (5,n)) Nat.eqb tt tt
    S (fun _ => I.Success tt) Bool.eqb Nat.eqb (fun _ => installed)
    (fun _ => confirmed) (fun i => i) (fun _ => 2) (fun _ => true)
    (Some 1) 1 recorded true true None (Some 2) committed.

Theorem controls :
  move [R.Obs_in_outbox] (example (Some false) false true true) = true /\
  move [] (example (Some true) true true true) = true /\
  move [] (example None false true true) = false /\
  move [] (example (Some true) false true true) = false /\
  move [] (example (Some false) false false true) = false /\
  move [] (example (Some false) false true false) = false /\
  move [R.Obs_pending] (example (Some false) false true true) = false.
Proof. repeat split; reflexivity. Qed.
End Answer.
