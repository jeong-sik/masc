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

(** What the store does with the request of a lost run. [None] leaves it
    running until the journal of its call is read. *)
Module Lost := R.Restart.
Definition restart why its_call from :=
  match Lost.verdict_of why its_call from with
  | Lost.Left_running => None
  | Lost.Comes_back => Some C.Cmd_requeue_continuation
  | Lost.Fails => Some (C.Cmd_fail_running true true)
  end.

(** A request that comes back keeps its input and its receipts, and it can
    start again. One that ends gives up both. *)
Theorem recover role why its_call from obs cmd :
  role <> C.Role_batch_member ->
  restart why its_call from = Some cmd ->
  exists eff, C.decide_command role C.St_running cmd = C.Outcome_ok eff /\
  ((cmd = C.Cmd_requeue_continuation /\
    C.effect_input_policy eff = C.Input_preserve /\
    C.decide_command role (C.effect_next_state eff) (C.Cmd_start true) =
      C.Outcome_ok C.Eff_start /\
    task (C.effect_next_state eff) obs = R.derive_task R.Op_queued (R.derive_awaiting obs)) \/
   (cmd = C.Cmd_fail_running true true /\
    C.effect_input_policy eff = C.Input_scrub /\
    R.step (task C.St_running obs) R.Ev_restart =
      R.Out_moves_to (task (C.effect_next_state eff) []))).
Proof.
  intros Role Act. unfold restart in Act.
  destruct (Lost.verdict_of why its_call from); inversion Act; subst cmd;
    (destruct role; [| |contradiction]); eexists; (split; [reflexivity|]).
  1,2: left; repeat split; reflexivity.
  all: right; unfold task; destruct (R.derive_awaiting obs); repeat split; reflexivity.
Qed.

(** One start of the server after another. Each claim runs the request, and
    the end of the process takes the run away. *)
Definition run_lost role st (lost : Lost.call * Lost.start) :=
  match C.decide_command role st (C.Cmd_start true) with
  | C.Outcome_err _ => st
  | C.Outcome_ok started =>
    let running := C.effect_next_state started in
    match restart Lost.Process_ended (fst lost) (snd lost) with
    | None => running
    | Some cmd =>
      match C.decide_command role running cmd with
      | C.Outcome_err _ => running
      | C.Outcome_ok ended => C.effect_next_state ended
      end
    end
  end.

(** No number of restarts ends a request while each lost run leaves it its
    input or a stored wait to go on from. *)
Theorem any_number_of_restarts role lost :
  role <> C.Role_batch_member ->
  Forall (fun one => Lost.verdict_of Lost.Process_ended (fst one) (snd one) =
                     Lost.Comes_back) lost ->
  fold_left (run_lost role) lost C.St_queued = C.St_queued.
Proof.
  intros Role Back.
  induction Back as [|one rest This _ IH]; [reflexivity|].
  assert (Again : run_lost role C.St_queued one = C.St_queued).
  { unfold run_lost, restart. rewrite This.
    destruct role; [reflexivity|reflexivity|contradiction]. }
  cbn [fold_left]. rewrite Again. exact IH.
Qed.

(** The answer of a request has one place in the conversation, and so has the
    line that says it failed. A start reads that place before it judges the
    run: an answer there ends the request well, and anything else there, or a
    conversation that cannot be read, ends it as failed. *)
Inductive place := Empty | Answered | Not_an_answer.
Definition at_start said why its_call from :=
  match said with
  | Empty => restart why its_call from
  | Answered => Some (C.Cmd_succeed_running true true)
  | Not_an_answer => Some (C.Cmd_fail_running true true)
  end.

(** So a request that runs again finds the place for its answer free. *)
Theorem a_request_that_comes_back_can_be_answered said why its_call from :
  at_start said why its_call from = Some C.Cmd_requeue_continuation -> said = Empty.
Proof.
  destruct said; intro E; unfold at_start in E;
    [reflexivity|discriminate E|discriminate E].
Qed.

(** The record of a lost run holds the Keeper's one place for a running
    request, also after the request went back in the queue. [mine] says which
    row that is. Until it started again no other row is a candidate, also when
    it cannot start yet. *)
Definition candidate (mine : option (row -> bool)) rows :=
  match mine with
  | None => first rows
  | Some is_it => first (filter is_it rows)
  end.

Theorem nobody_starts_before_the_lost_request is_it rows x :
  candidate (Some is_it) rows = Some x ->
  In x rows /\ is_it x = true /\ eligible x = true.
Proof.
  intro E. unfold candidate in E. apply position in E.
  destruct E as (before & after & Split & _ & Yes).
  assert (Mine : In x (filter is_it rows)).
  { rewrite Split. apply in_or_app. right. simpl. left. reflexivity. }
  apply filter_In in Mine. destruct Mine as [Here This].
  split; [exact Here|]. split; [exact This|exact Yes].
Qed.

Theorem checkpoint_reclaim id role obs :
  eligible (make id role A.Saved obs) = true ->
  exists running,
    R.Continuation.advance (R.Continuation.make R.Op_queued true obs)
      R.Continuation.Claim = Some running /\
    R.Continuation.advance running R.Continuation.Crash =
      Some (R.Continuation.make (operation (C.effect_next_state C.Eff_requeue_continuation)) true obs) /\
    restart Lost.Process_ended Lost.Settled (Lost.Stored A.Saved) =
      Some C.Cmd_requeue_continuation /\
    C.decide_command role C.St_running C.Cmd_requeue_continuation =
      C.Outcome_ok C.Eff_requeue_continuation /\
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
  split; [assumption|]. split; [exact Crash|]. split; [reflexivity|].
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

(** What becomes of the requests that stopped for an approval or a receipt.

    The Keeper works on while they wait: on another request or in a turn of its
    own, in the same conversation of the client or in a new one. A pass over
    the waits records what the store of approvals says. A free slot takes the
    first request that is released, and [Place.resume] says whether it goes on
    or ends. All of this can happen in any order. *)
From Stdlib Require Import Lia.
Module Waits.
Module W := R.Approvals.
Module P := R.Place.

Section Keeper.
(** [name]: whatever tells two approvals, receipts, conversations, turns or tool
    lists apart. [kept]: what a request keeps of an approval. *)
Context {name kept : Type}.
Variable same : name -> name -> bool.
Hypothesis exact : forall a b, same a b = true <-> a = b.

(** [number] is new for every stop. [approvals]: what a person was asked, and
    the answer once it is there. [talk], [turn] and [tools] say where the
    request stopped. *)
Record request := stopped {
  number : nat;
  approvals : option (list name * option kept);
  receipts : list (name * R.obligation_state);
  talk : name;
  turn : name;
  tools : name
}.

Definition phase r :=
  match approvals r with
  | None => A.Saved
  | Some (_, None) => A.Gate false
  | Some (_, Some _) => A.Gate true
  end.
Definition row r :=
  Claim.make (number r) C.Role_standalone (phase r) (map snd (receipts r)).
Definition released r := Claim.eligible (row r).
Arguments released : simpl never.

(** An approval answers a call of the turn that asked. *)
Definition rule_of r :=
  match approvals r with
  | Some _ => P.At_its_own_turn
  | None => P.At_the_latest_turn
  end.

(** The conversation of the client now. [Broken]: a turn left it without a
    clean end. *)
Inductive client :=
| Nothing
| Broken
| Rests (at_talk with_tools latest : name).

Definition seen_by r now :=
  match now with
  | Nothing => P.No_conversation
  | Broken => P.Not_settled
  | Rests at_talk with_tools latest =>
    if same at_talk (talk r)
    then P.Its_conversation (same with_tools (tools r)) latest
    else P.Another_conversation
  end.
Definition outcome r now := P.resume same (rule_of r) (turn r) (seen_by r now).

(** What a pass does to one request, and what a receipt does to it. *)
Definition pass_one (reads : name -> W.reading kept) r :=
  match approvals r with
  | Some (asked, None) =>
    stopped (number r) (Some (asked, W.answer (map reads asked))) (receipts r) (talk r) (turn r) (tools r)
  | Some (_, Some _) | None => r
  end.
Definition arrive which (source_lost : bool) (one : name * R.obligation_state) :=
  R.resolve_matching _ (fun one => same (fst one) which)
    (fun one => R.has_pending_obligation [snd one])
    (fun one => (fst one, if source_lost then R.Obs_source_lost else R.Obs_in_outbox)) one.
Definition receive which source_lost r :=
  stopped (number r) (approvals r) (map (arrive which source_lost) (receipts r)) (talk r) (turn r) (tools r).

(** A request that is released by such a change joins the end of the queue. *)
Definition place r := A.place (R.derive_awaiting (Claim.ledger (row r))) (phase r) false.
Definition joins f r := A.move (place r) (place (f r)).
Arguments joins : simpl never.
Definition stays f r := negb (joins f r).
Definition change f rs := map f (filter (stays f) rs) ++ map f (filter (joins f) rs).

Fixpoint take rs :=
  match rs with
  | [] => None
  | r :: rest =>
    if released r then Some (r, rest)
    else match take rest with
         | Some (taken, others) => Some (taken, r :: others)
         | None => None
         end
  end.

Record keeper := standing {
  store : name -> W.reading kept;
  client_now : client;
  waiting : list request;
  outcomes : list (nat * P.verdict name)
}.

Inductive event :=
| Approval_says (which : name) (reading : W.reading kept)
| Receipt_comes (which : name) (source_lost : bool)
| Other_work (leaves : client)
| Request_stops (r : request)
| Pass
| Slot_free.

Definition step k e :=
  match e with
  | Approval_says which reading =>
    standing (fun one => if same one which then reading else store k one)
      (client_now k) (waiting k) (outcomes k)
  | Receipt_comes which source_lost =>
    standing (store k) (client_now k) (change (receive which source_lost) (waiting k)) (outcomes k)
  | Other_work leaves => standing (store k) leaves (waiting k) (outcomes k)
  | Request_stops r => standing (store k) (client_now k) (waiting k ++ [r]) (outcomes k)
  | Pass => standing (store k) (client_now k) (change (pass_one (store k)) (waiting k)) (outcomes k)
  | Slot_free =>
    match take (waiting k) with
    | None => k
    | Some (r, others) =>
      standing (store k) (client_now k) others ((number r, outcome r (client_now k)) :: outcomes k)
    end
  end.
Definition run evs k := fold_left step evs k.

Fixpoint stops evs :=
  match evs with
  | [] => []
  | Request_stops r :: rest => number r :: stops rest
  | (Approval_says _ _ | Receipt_comes _ _ | Other_work _ | Pass | Slot_free) :: rest => stops rest
  end.
Fixpoint slots evs :=
  match evs with
  | [] => 0
  | Slot_free :: rest => S (slots rest)
  | (Approval_says _ _ | Receipt_comes _ _ | Other_work _ | Request_stops _ | Pass) :: rest => slots rest
  end.
Definition numbers k := map number (waiting k) ++ map fst (outcomes k).

Lemma released_iff r :
  released r = true <->
  ~ In R.Obs_pending (map snd (receipts r)) /\
  match approvals r with Some (_, None) => False | Some (_, Some _) | None => True end.
Proof.
  unfold released. rewrite Claim.eligible_iff. unfold row, phase. cbn.
  destruct (approvals r) as [[asked [its|]]|]; cbn; intuition congruence.
Qed.

Lemma joins_iff f r : joins f r = true <-> released r = false /\ released (f r) = true.
Proof.
  unfold joins, place, A.move, A.place, released, Claim.eligible. cbn [Claim.role row Claim.ledger Claim.phase].
  destruct (A.claimable _ (phase r)), (A.claimable _ (phase (f r))); cbn; intuition congruence.
Qed.

(** A request that is released stays so, whatever is read or arrives. *)
Definition keeps_released f :=
  (forall r, number (f r) = number r) /\ (forall r, released r = true -> released (f r) = true).

Lemma pass_keeps reads : keeps_released (pass_one reads).
Proof.
  split; intro r; unfold pass_one.
  - destruct (approvals r) as [[? [?|]]|]; reflexivity.
  - rewrite !released_iff. destruct (approvals r) as [[? [?|]]|] eqn:N; cbn; rewrite ?N; tauto.
Qed.

Lemma receive_keeps which source_lost : keeps_released (receive which source_lost).
Proof.
  split; intro r; [reflexivity|]. rewrite !released_iff. cbn. intros [Clear Asked].
  split; [|exact Asked]. intro I. apply Clear.
  apply in_map_iff in I. destruct I as (new & State & I).
  apply in_map_iff in I. destruct I as (old & <- & I).
  apply in_map_iff. exists old. split; [|exact I]. revert State.
  unfold arrive, R.resolve_matching. destruct (same (fst old) which); [|trivial].
  destruct (snd old) eqn:Old; cbn; [trivial| |]; rewrite Old; trivial.
Qed.

Lemma change_order f rs : Permutation.Permutation (change f rs) (map f rs).
Proof.
  unfold change, stays. induction rs as [|r rest IH]; cbn; [constructor|].
  destruct (joins f r); cbn; [|constructor; exact IH].
  rewrite <- Permutation.Permutation_middle. constructor. exact IH.
Qed.

Lemma change_numbers f rs :
  keeps_released f -> Permutation.Permutation (map number (change f rs)) (map number rs).
Proof.
  intros [Same _]. rewrite (Permutation.Permutation_map number (change_order f rs)), map_map.
  rewrite (map_ext _ number Same). reflexivity.
Qed.

(** Nothing gets in front of a request that is released already. *)
Lemma change_behind f before r after :
  released r = true ->
  exists front back, change f (before ++ r :: after) = front ++ f r :: back /\
    length front <= length before.
Proof.
  intro Yes. unfold change, stays. rewrite !filter_app. cbn.
  assert (joins f r = false) as ->.
  { destruct (joins f r) eqn:J; [|reflexivity]. apply joins_iff in J. intuition congruence. }
  cbn. rewrite !map_app. cbn. rewrite <- app_assoc. cbn.
  eexists _, _. split; [reflexivity|]. rewrite length_map. apply filter_length_le.
Qed.

(** A request that a change releases has at most the others in front of it. *)
Lemma change_releases f before r after :
  released (f r) = true ->
  exists front back, change f (before ++ r :: after) = front ++ f r :: back /\
    length front <= length before + length after.
Proof.
  intro Now. unfold change.
  assert (Count : forall rs, length (filter (stays f) rs) + length (filter (joins f) rs) = length rs).
  { intro rs. pose proof (filter_length (joins f) rs) as All. unfold stays. lia. }
  destruct (joins f r) eqn:J.
  - exists (map f (filter (stays f) (before ++ r :: after)) ++ map f (filter (joins f) before)),
      (map f (filter (joins f) after)). split.
    + rewrite (filter_app (joins f)). cbn. rewrite J, map_app, <- app_assoc. reflexivity.
    + rewrite length_app, !length_map, filter_app, length_app. cbn. unfold stays at 2. rewrite J. cbn.
      pose proof (Count before). pose proof (Count after). lia.
  - rewrite !filter_app. cbn. rewrite J. unfold stays at 2. rewrite J. cbn.
    rewrite !map_app. cbn. rewrite <- app_assoc. cbn.
    eexists _, _. split; [reflexivity|]. rewrite length_map.
    pose proof (Count before). lia.
Qed.

Lemma take_split rs : forall r others,
  take rs = Some (r, others) ->
  released r = true /\
  exists before after, rs = before ++ r :: after /\ others = before ++ after.
Proof.
  induction rs as [|one rest IH]; intros r others; cbn; [discriminate|].
  destruct (released one) eqn:Now.
  - intro H. injection H as <- <-. split; [assumption|]. exists [], rest. split; reflexivity.
  - destruct (take rest) as [[taken left]|]; [|discriminate]. intro H. injection H as <- <-.
    destruct (IH taken left eq_refl) as (Yes & before & after & -> & ->).
    split; [assumption|]. exists (one :: before), after. split; reflexivity.
Qed.

Lemma take_reaches r after : released r = true -> forall before,
  take (before ++ r :: after) = Some (r, before ++ after) \/
  exists other front back,
    before = front ++ other :: back /\
    take (before ++ r :: after) = Some (other, (front ++ back) ++ r :: after).
Proof.
  intros Yes before. induction before as [|one rest IH]; cbn.
  - left. rewrite Yes. reflexivity.
  - destruct (released one) eqn:Now.
    + right. exists one, [], rest. split; reflexivity.
    + destruct IH as [-> | (other & front & back & -> & ->)]; [left; reflexivity|].
      right. exists other, (one :: front), back. split; reflexivity.
Qed.

(** What the queue claims is the request that [take] returns, the reducer lets
    it start, and a request that ends there is over: no command moves it. *)
Theorem the_queue_takes_the_same_request rs r others now :
  take rs = Some (r, others) ->
  Claim.select false (map row rs) = Some (row r) /\
  C.decide_command (Claim.role (row r)) C.St_queued (C.Cmd_start true) = C.Outcome_ok C.Eff_start /\
  forall why, outcome r now = P.Ends why ->
  exists eff,
    C.decide_command (Claim.role (row r)) (C.effect_next_state C.Eff_start)
      (C.Cmd_fail_running true true) = C.Outcome_ok eff /\
    forall cmd next,
      C.decide_command (Claim.role (row r)) (C.effect_next_state eff) cmd <> C.Outcome_ok next.
Proof.
  intro Took.
  assert (Chosen : Claim.first (map row rs) = Some (row r)).
  { revert r others Took. induction rs as [|one rest IH]; intros r others; [discriminate|].
    cbn [take map Claim.first]. change (Claim.eligible (row one)) with (released one).
    destruct (released one); [intro H; injection H as <- _; reflexivity|].
    destruct (take rest) as [[taken left]|]; [|discriminate].
    intro H. injection H as <- _. exact (IH taken left eq_refl). }
  split; [exact Chosen|].
  destruct (Claim.starts false (map row rs) (row r) Chosen) as (_ & _ & Start & _).
  split; [exact Start|]. intros _ _. exists C.Eff_fail_running.
  split; [reflexivity|]. intros cmd next.
  exact (proj1 (proj2 (Claim.terminal C.Eff_fail_running C.Role_standalone cmd [] [] eq_refl)) next).
Qed.

Lemma step_numbers k e evs :
  Permutation.Permutation (numbers k ++ stops (e :: evs)) (numbers (step k e) ++ stops evs).
Proof.
  destruct e as [which reading|which source_lost|leaves|r| |]; cbn [step stops];
    try reflexivity; unfold numbers; cbn [waiting outcomes].
  - rewrite (change_numbers _ (waiting k) (receive_keeps which source_lost)). reflexivity.
  - rewrite map_app, <- !app_assoc. apply Permutation.Permutation_app_head. cbn.
    symmetry. apply Permutation.Permutation_middle.
  - rewrite (change_numbers _ (waiting k) (pass_keeps (store k))). reflexivity.
  - destruct (take (waiting k)) as [[r others]|] eqn:Took; [|reflexivity].
    destruct (take_split _ _ _ Took) as (_ & before & after & -> & ->). cbn [waiting outcomes map fst].
    apply Permutation.Permutation_app_tail. rewrite !map_app, <- !app_assoc.
    apply Permutation.Permutation_app_head. cbn. apply Permutation.Permutation_middle.
Qed.

Lemma run_numbers evs : forall k,
  NoDup (numbers k ++ stops evs) -> NoDup (numbers (run evs k)).
Proof.
  induction evs as [|e rest IH]; intros k Fresh; cbn.
  - cbn in Fresh. rewrite app_nil_r in Fresh. exact Fresh.
  - apply IH. exact (Permutation.Permutation_NoDup (step_numbers k e rest) Fresh).
Qed.

Lemma an_outcome_stays evs : forall k one,
  In one (outcomes k) -> In one (outcomes (run evs k)).
Proof.
  induction evs as [|e rest IH]; intros k one I; [exact I|]. apply IH.
  destruct e; cbn; try exact I.
  destruct (take (waiting k)) as [[r others]|]; [right|]; exact I.
Qed.

Lemma one_verdict (all : list (nat * P.verdict name)) which one other :
  NoDup (map fst all) -> In (which, one) all -> In (which, other) all -> other = one.
Proof.
  induction all as [|[at_number says] rest IH]; cbn; [contradiction|].
  intros Fresh One Other. inversion Fresh as [|? ? New Rest]; subst.
  destruct One as [One|One], Other as [Other|Other].
  - congruence.
  - injection One as -> ->. destruct New. exact (in_map fst _ _ Other).
  - injection Other as -> ->. destruct New. exact (in_map fst _ _ One).
  - exact (IH Rest One Other).
Qed.

Lemma a_released_request_gets_its_turn evs : forall k before r after,
  waiting k = before ++ r :: after -> released r = true -> length before < slots evs ->
  exists verdict, In (number r, verdict) (outcomes (run evs k)).
Proof.
  induction evs as [|e rest IH]; intros k before r after Where Yes Enough; [inversion Enough|].
  assert (Behind : forall f, keeps_released f -> waiting (step k e) = change f (waiting k) ->
            length before < slots rest ->
            exists verdict, In (number r, verdict) (outcomes (run rest (step k e)))).
  { intros f Keeps Moved Left. destruct (change_behind f before r after Yes) as (front & back & Now & Short).
    destruct Keeps as [Same Still]. rewrite <- (Same r).
    apply (IH (step k e) front (f r) back); [rewrite Moved, Where; exact Now | exact (Still r Yes) | lia]. }
  change (run (e :: rest) k) with (run rest (step k e)).
  destruct e as [which reading|which source_lost|leaves|new| |]; cbn [slots] in Enough.
  - exact (IH (step k (Approval_says which reading)) before r after Where Yes Enough).
  - exact (Behind _ (receive_keeps which source_lost) eq_refl Enough).
  - exact (IH (step k (Other_work leaves)) before r after Where Yes Enough).
  - apply (IH _ before r (after ++ [new])); [|exact Yes|exact Enough].
    cbn. rewrite Where, <- app_assoc. reflexivity.
  - exact (Behind _ (pass_keeps (store k)) eq_refl Enough).
  - destruct (take_reaches r after Yes before) as [Took | (other & front & back & -> & Took)].
    + exists (outcome r (client_now k)). apply an_outcome_stays.
      cbn. rewrite Where, Took. left. reflexivity.
    + apply (IH _ (front ++ back) r after); [|exact Yes|].
      * cbn. rewrite Where, Took. reflexivity.
      * rewrite !length_app in *. cbn in Enough. lia.
Qed.

(** Each wait gets one outcome and no second one. One pass releases every
    request whose receipts are all there and whose approval was decided, or can
    no longer be decided. Such a request has its outcome once the slot was free
    as often as there were requests in the queue. Nothing that the others wait
    for, no work done meanwhile and no state of the conversation stops that. *)
Theorem every_wait_has_exactly_one_outcome k evs r :
  NoDup (numbers k ++ stops evs) ->
  In r (waiting k) ->
  ~ In R.Obs_pending (map snd (receipts r)) ->
  match approvals r with
  | Some (asked, None) => W.answer (map (store k) asked) <> None
  | Some (_, Some _) | None => True
  end ->
  length (waiting k) <= slots evs ->
  exists verdict,
    In (number r, verdict) (outcomes (run (Pass :: evs) k)) /\
    forall other, In (number r, other) (outcomes (run (Pass :: evs) k)) -> other = verdict.
Proof.
  intros Fresh I Clear Ready Enough.
  assert (Yes : released (pass_one (store k) r) = true).
  { apply released_iff. unfold pass_one.
    destruct (approvals r) as [[asked [its|]]|] eqn:N; cbn; rewrite ?N; split; try exact Clear; try exact I.
    all: try exact Logic.I. destruct (W.answer _); [exact Logic.I | exact (Ready eq_refl)]. }
  destruct (pass_keeps (store k)) as [Same _].
  apply in_split in I. destruct I as (before & after & Where).
  destruct (change_releases _ before r after Yes) as (front & back & Now & Short).
  destruct (a_released_request_gets_its_turn evs (step k Pass) front (pass_one (store k) r) back)
    as [verdict Got]; [cbn; rewrite Where; exact Now | exact Yes | |].
  { rewrite Where, length_app in Enough. cbn in Enough. lia. }
  rewrite (Same r) in Got. exists verdict. split; [exact Got|]. intros other Other.
  assert (All : NoDup (numbers (run (Pass :: evs) k))) by exact (run_numbers (Pass :: evs) k Fresh).
  apply NoDup_app_remove_l in All. exact (one_verdict _ _ _ _ All Got Other).
Qed.

(** What the outcome says. A request goes on only in the conversation it
    stopped in and with the tools it had, and after an approval only at the turn
    that asked. *)
Theorem a_request_goes_on_only_where_it_stopped r now here :
  outcome r now = P.Goes_on here <->
  now = Rests (talk r) (tools r) here /\ (approvals r <> None -> here = turn r).
Proof.
  unfold outcome. rewrite (P.a_request_goes_on_only_where_it_may same exact).
  assert (Rule : rule_of r = P.At_its_own_turn <-> approvals r <> None)
    by (unfold rule_of; destruct (approvals r); split; congruence).
  rewrite Rule. unfold seen_by. destruct now as [| |at_talk with_tools latest];
    [split; intros [H _]; discriminate H | split; intros [H _]; discriminate H |].
  destruct (same at_talk (talk r)) eqn:Talk.
  - apply exact in Talk. subst at_talk. split; intros [Its Own]; split; try exact Own.
    + injection Its as Tools ->. apply exact in Tools. subst with_tools. reflexivity.
    + injection Its as -> ->. rewrite (proj2 (exact _ _) eq_refl). reflexivity.
  - split; intros [H _]; [discriminate H|]. injection H as -> _ _.
    rewrite (proj2 (exact _ _) eq_refl) in Talk. discriminate Talk.
Qed.

(** The rule that this one replaces. A pass kept a decision only while the
    conversation still stood at the turn of the request, and the first request
    that it could not answer ended the pass. A request that turned out unable to
    go on went back to waiting, without its answer. *)
Definition asks_again r :=
  match approvals r with
  | Some (asked, _) => stopped (number r) (Some (asked, None)) (receipts r) (talk r) (turn r) (tools r)
  | None => r
  end.
Fixpoint old_pass (reads : name -> W.reading kept) now rs :=
  match rs with
  | [] => []
  | r :: rest =>
    match approvals r with
    | Some (asked, None) =>
      match W.first_decided (map reads asked), outcome r now with
      | None, _ => r :: old_pass reads now rest
      | Some _, P.Goes_on _ => pass_one reads r :: old_pass reads now rest
      | Some _, P.Ends _ => r :: rest
      end
    | Some (_, Some _) | None => r :: old_pass reads now rest
    end
  end.
Definition old_step k e :=
  match e with
  | Pass => standing (store k) (client_now k) (old_pass (store k) (client_now k) (waiting k)) (outcomes k)
  | Slot_free =>
    match take (waiting k) with
    | None => k
    | Some (r, others) =>
      match approvals r, outcome r (client_now k) with
      | Some _, P.Ends _ =>
        standing (store k) (client_now k) (others ++ [asks_again r]) (outcomes k)
      | Some _, P.Goes_on _ | None, _ => step k Slot_free
      end
    end
  | Approval_says _ _ | Receipt_comes _ _ | Other_work _ | Request_stops _ => step k e
  end.
Definition old_run evs k := fold_left old_step evs k.

(** No later turn has the name of the turn the request stopped at. *)
Definition moved_on r now :=
  match now with
  | Nothing | Broken => True
  | Rests _ _ latest => latest <> turn r
  end.

(** Under that rule nothing but a cancel ended the wait: whatever the person
    decides and whatever the Keeper does, the request is still in the queue and
    nothing claims it. *)
Theorem under_the_old_rule_it_waits_for_ever evs : forall k r asked,
  In r (waiting k) -> approvals r = Some (asked, None) -> receipts r = [] ->
  moved_on r (client_now k) ->
  (forall leaves, In (Other_work leaves) evs -> moved_on r leaves) ->
  In r (waiting (old_run evs k)) /\ released r = false.
Proof.
  assert (Stuck : forall r asked now, approvals r = Some (asked, None) -> moved_on r now ->
            exists why, outcome r now = P.Ends why).
  { intros r asked now N Moved. destruct (outcome r now) as [here|why] eqn:O; [|exists why; reflexivity].
    apply a_request_goes_on_only_where_it_stopped in O. destruct O as [-> Own].
    destruct Moved. apply Own. congruence. }
  assert (Kept : forall reads now r asked, approvals r = Some (asked, None) -> moved_on r now ->
            forall rs, In r rs -> In r (old_pass reads now rs)).
  { intros reads now r asked N Moved rs. induction rs as [|one rest IH]; [contradiction|].
    intros [-> | I]; cbn.
    - rewrite N. destruct (Stuck r asked now N Moved) as [why ->].
      destruct (W.first_decided _); left; reflexivity.
    - destruct (approvals one) as [[other [its|]]|]; try (right; exact (IH I)).
      destruct (W.first_decided _), (outcome one now); right; try exact (IH I). exact I. }
  induction evs as [|e rest IH]; intros k r asked I N None_owed Moved Later;
    assert (Closed : released r = false)
      by (destruct (released r) eqn:Yes; [apply released_iff in Yes; rewrite N in Yes; tauto|reflexivity]).
  - split; [exact I|exact Closed].
  - apply (IH (old_step k e) r asked); [|exact N|exact None_owed| |intros leaves Work; apply Later; right; exact Work].
    + destruct e as [which reading|which source_lost|leaves|new| |]; cbn; try exact I.
      * assert (Same : receive which source_lost r = r)
          by (unfold receive; rewrite None_owed; destruct r; cbn in *; subst; reflexivity).
        apply (Permutation.Permutation_in _ (Permutation.Permutation_sym (change_order _ _))).
        rewrite <- Same. exact (in_map _ _ _ I).
      * apply in_or_app. left. exact I.
      * exact (Kept _ _ r asked N Moved _ I).
      * destruct (take (waiting k)) as [[taken others]|] eqn:Took; [|exact I].
        destruct (take_split _ _ _ Took) as (Yes & before & after & Where & ->).
        assert (Left : In r (before ++ after)).
        { rewrite Where in I. apply in_app_or in I. apply in_or_app.
          destruct I as [I | [-> | I]]; [left; exact I | congruence | right; exact I]. }
        destruct (approvals taken), (outcome taken (client_now k));
          cbn; [exact Left | apply in_or_app; left; exact Left | exact Left | exact Left].
    + destruct e as [which reading|which source_lost|leaves|new| |]; cbn; try exact Moved.
      * apply Later. left. reflexivity.
      * destruct (take (waiting k)) as [[taken others]|]; [|exact Moved].
        destruct (approvals taken), (outcome taken (client_now k)); exact Moved.
Qed.
End Keeper.

(** Three requests of one Keeper wait: two for the approvals 10 and 11, one for
    the receipt 12. The conversation is at turn 2, where the second one stopped.
    Both approvals are decided and the receipt is there. The first request ends
    and says why, the second one goes on, and the third one reads its receipt in
    the latest turn. Under the old rule no approved request is ever released. *)
Example one_request_does_not_hold_the_others :
  let first := stopped (kept := bool) 1 (Some ([10], None)) [] 100 1 7 in
  let second := stopped 2 (Some ([11], None)) [] 100 2 7 in
  let third := stopped 3 None [(12, R.Obs_in_outbox)] 100 1 7 in
  let k := standing (fun _ => W.Decided true) (Rests 100 7 2) [first; second; third] [] in
  let evs := [Slot_free; Slot_free; Slot_free] in
  numbers k ++ stops evs = [1; 2; 3] /\ length (waiting k) = slots evs /\
  outcomes (run Nat.eqb (Pass :: evs) k) =
    [(2, P.Goes_on 2); (1, P.Ends P.Conversation_moved_on); (3, P.Goes_on 2)] /\
  waiting (run Nat.eqb (Pass :: evs) k) = [] /\
  moved_on first (client_now k) /\
  outcomes (old_run Nat.eqb (Pass :: evs) k) = [(3, P.Goes_on 2)] /\
  waiting (old_run Nat.eqb (Pass :: evs) k) = [first; second].
Proof. repeat split; try reflexivity. discriminate. Qed.
End Waits.
