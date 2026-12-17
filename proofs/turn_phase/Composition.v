(** One admitted turn, from provider dispatch through terminal
    projection. The audit FSM and live registry have different clocks.
    A completed tool interval affects only the former. A new Agent Core
    round inside the same Keeper turn resets the latter. *)
From Stdlib Require Import List Bool PeanoNat.
From MascTurnFsm Require TurnFsmLaws.
From MascKeeperStateMachine Require KeeperStateMachineLaws Composition.
From MascTurnPhase Require TurnPhaseLaws.
Import ListNotations.
Module F := TurnFsmLaws.
Module K := KeeperStateMachineLaws.
Module G := MascKeeperStateMachine.Composition.Gate.
Module P := TurnPhaseLaws.

Module Provider.
Definition waiting := F.mk_composite_state F.Ts_awaiting_provider F.Ro_unset false.
Definition streaming := F.mk_composite_state F.Ts_streaming F.Ro_unset false.
Definition tool := F.mk_composite_state F.Ts_awaiting_tool_result F.Ro_unset false.
Definition completing := F.mk_composite_state F.Ts_completing F.Ro_unset false.
Definition done := F.mk_composite_state F.Ts_done F.Ro_done false.
Definition interrupted := F.mk_composite_state
  (F.Ts_cancelled F.Cr_input_required) F.Ro_cancelled false.

(** A successful runtime stop and the typed input error have different
    audit trails. Neither gives a substantive answer. *)
Inductive result := Answer | Checkpoint | AwaitInput | InputError.
Definition outcome r :=
  match r with InputError => interrupted | Answer | Checkpoint | AwaitInput => done end.
Definition deferred r :=
  match r with Answer => false | Checkpoint | AwaitInput | InputError => true end.
Definition needs_input r :=
  match r with AwaitInput | InputError => true | Answer | Checkpoint => false end.

Inductive interval := ToolWait | AgentRound.
Fixpoint audit_tail intervals r :=
  match intervals with
  | [] =>
    match r with
    | InputError => [(F.Act_input_required, interrupted)]
    | Answer | Checkpoint | AwaitInput =>
      [(F.Act_stream_complete, completing); (F.Act_finish_turn, done)]
    end
  | ToolWait :: rest =>
      (F.Act_stream_yields_tool, tool) :: (F.Act_tool_returned, streaming) :: audit_tail rest r
  | AgentRound :: rest => audit_tail rest r
  end.

Definition audit p intervals r :=
  G.transitions p ++ (F.Act_runtime_routed, waiting) ::
    (F.Act_provider_responded, streaming) :: audit_tail intervals r.

(** Policy selection precedes entering routing or execution.
    The register update starts a new round in prompting/undecided.
    The initial projection maps an absent observation to idle. *)
Definition policy := P.decision_active_to_stage P.Da_tool_policy_selected.
Definition entering := (P.Tp_prompting, P.Ds_undecided).
Definition installed := (P.Tp_prompting, policy).
Definition routing := (P.Tp_routing, policy).
Definition executing := (P.Tp_executing, policy).
Definition finalizing := (P.Tp_finalizing, policy).

Fixpoint observations intervals :=
  match intervals with
  | [] => [finalizing]
  | ToolWait :: rest => observations rest
  | AgentRound :: rest =>
      entering :: installed :: routing :: executing :: observations rest
  end.

Definition checked (src dst : P.turn_phase) :=
  match P.resolve_turn_phase_transition src dst with
  | P.Out_violation _ => False
  | P.Out_transition _ | P.Out_idempotent => True
  end.

Fixpoint observed (src : P.turn_phase * P.decision_stage) rows :=
  match rows with
  | [] => src = finalizing
  | ((phase, stage) as row) :: tail =>
    checked (fst src) phase /\
    (phase = P.Tp_routing \/ phase = P.Tp_executing \/ phase = P.Tp_finalizing ->
     snd src = P.Ds_tool_policy_selected /\ stage = P.Ds_tool_policy_selected) /\
    observed row tail
  end.

Definition idle := (P.Tp_idle, P.Ds_undecided).

Theorem missing_policy_control :
  ~ observed idle [entering; executing; finalizing].
Proof. simpl. intuition discriminate. Qed.

Theorem rounds intervals r :
  G.follows streaming (audit_tail intervals r) (outcome r) /\
  observed executing (observations intervals).
Proof.
  induction intervals as [|[|] rest [A O]].
  - destruct r; simpl; unfold checked, policy in *; simpl in *; intuition congruence.
  - simpl. unfold checked, policy in *; simpl in *; intuition congruence.
  - simpl. unfold checked, policy in *; simpl in *; intuition congruence.
Qed.

(** Prepending the runtime-routed event is legal exactly on the
    executable branch. Skipping also ends in Ts_done, so inspecting
    the last state alone would not establish dispatch. *)
Theorem dispatch_iff {E : Type} stopped phase (lookup : unit -> option E) intervals r :
  let p := K.plan_turn K.can_execute_turn stopped phase lookup in
  G.follows F.init_composite (audit p intervals r) (outcome r) <->
    exists e, lookup tt = Some e /\ stopped e = false /\ phase e = K.Running.
Proof.
  intro p. pose proof (G.observed_route stopped phase lookup) as [_ CanRoute].
  fold p in CanRoute. rewrite <- CanRoute.
  destruct p; simpl; try (split; [intuition discriminate|discriminate]).
  destruct (rounds intervals r) as [Tail _]. intuition congruence.
Qed.

Theorem close_running intervals r :
  G.follows F.init_composite (audit (K.Phase_executable K.Running) intervals r) (outcome r) /\
  observed idle (entering :: installed :: executing :: observations intervals) /\
  F.ocaml_composite_safety_inv (outcome r) /\
  (needs_input r = true -> deferred r = true /\ F.cs_stop (outcome r) = false).
Proof.
  destruct (rounds intervals r) as [A O].
  assert (Edges : G.follows F.init_composite
          (audit (K.Phase_executable K.Running) intervals r) (outcome r)).
  { simpl. intuition congruence. }
  destruct F.composite_receipt_safety_and_counterexamples as (_ & _ & Init & _).
  split; [assumption|]. split; [simpl; unfold checked, policy in *; simpl in *; intuition congruence|]. split.
  - exact (proj1 (G.trace_safe _ _ _ Edges Init)).
  - destruct r; simpl; intuition discriminate.
Qed.

Theorem response_is_not_completion :
  outcome AwaitInput = outcome Answer /\
  deferred AwaitInput <> deferred Answer /\
  needs_input AwaitInput = needs_input InputError /\
  F.cs_receipt (outcome AwaitInput) <> F.cs_receipt (outcome InputError).
Proof. repeat split; discriminate. Qed.

Theorem missing_return_control r :
  G.follows streaming
    ((F.Act_stream_yields_tool,tool) :: audit_tail [] r) (outcome r) <->
  r = InputError.
Proof. destruct r; simpl; intuition congruence. Qed.

Theorem stopped_control r :
  ~ G.follows G.noted
    ((F.Act_phase_gate_ok,G.route) :: (F.Act_runtime_routed,waiting) ::
      (F.Act_provider_responded,streaming) :: audit_tail [] r)
    (outcome r).
Proof. simpl; intuition discriminate. Qed.
End Provider.

(** Audit projection of a turn's ordered, consumed tool messages.
    Eio serializes a drain with other drains. The last poll joins the
    worker before observing this counter and emitting the stop. *)
Module Drain.
Module B := F.ToolBus.
Definition live n := if B.waiting n then Provider.tool else Provider.streaming.
Definition row edge :=
  match edge with
  | B.Enter_awaiting => (F.Act_stream_yields_tool, Provider.tool)
  | B.Leave_awaiting => (F.Act_tool_returned, Provider.streaming)
  end.

Fixpoint drain n events : nat * list (F.transition_action * F.composite_state) :=
  match events with
  | [] => (n, [])
  | e :: tail =>
    let '(next, edge) := B.advance n e in
    let '(count, rows) := drain next tail in
    (count, match edge with Some a => row a :: rows | None => rows end)
  end.

Theorem split_poll prefix suffix n :
  let '(m, front) := drain n prefix in
  let '(k, back) := drain m suffix in
  drain n (prefix ++ suffix) = (k, front ++ back).
Proof.
  revert n. induction prefix as [|e prefix IH]; intro n; simpl.
  - destruct (drain n suffix); reflexivity.
  - destruct (B.advance n e) as [m edge].
    specialize (IH m). destruct (drain m prefix) as [k front].
    destruct (drain k suffix) as [j back]. rewrite IH.
    destruct edge; reflexivity.
Qed.

Theorem prepend events n tail final :
  let '(count, rows) := drain n events in
  G.follows (live count) tail final ->
  G.follows (live n) (rows ++ tail) final.
Proof.
  revert n. induction events as [|e es IH]; intro n; [simpl; auto|].
  simpl. destruct (B.advance n e) as [m edge] eqn:Step.
  specialize (IH m). destruct (drain m es) as [k rows].
  intro H. specialize (IH H).
  pose proof (B.boundary n e) as Bound. rewrite Step in Bound.
  destruct Bound as (_ & Enter & Leave & Stay).
  unfold live in *. destruct edge as [[|]|].
  - destruct (proj1 Enter eq_refl) as [N M]. rewrite N. rewrite M in IH.
    simpl. intuition.
  - destruct (proj1 Leave eq_refl) as [N M]. rewrite N. rewrite M in IH.
    simpl. intuition.
  - rewrite (proj1 Stay eq_refl). exact IH.
Qed.

Inductive reason := Supervisor | External | Input.
Definition final why :=
  match why with
  | Supervisor => G.cancel
  | External => F.mk_composite_state (F.Ts_cancelled F.Cr_external) F.Ro_cancelled false
  | Input => Provider.interrupted
  end.
Definition terminate n why :=
  let stopped := F.mk_composite_state (F.cs_turn (live n)) F.Ro_unset true in
  match why with
  | Supervisor => [(F.Act_supervisor_requests_stop, stopped); (F.Act_honor_stop_signal, final why)]
  | External => [(F.Act_external_cancel, final why)]
  | Input => [(F.Act_input_required, final why)]
  end.

Theorem close events why :
  let '(n, rows) := drain 0 events in
  G.follows F.init_composite
    (G.transitions (K.Phase_executable K.Running) ++
       (F.Act_runtime_routed,Provider.waiting) ::
       (F.Act_provider_responded,Provider.streaming) ::
       (rows ++ terminate n why)) (final why) /\
  F.ocaml_composite_safety_inv (final why).
Proof.
  destruct (drain 0 events) as [n rows] eqn:Trace.
  pose proof (prepend events 0 (terminate n why) (final why)) as Prefix.
  rewrite Trace in Prefix.
  assert (Stop : G.follows (live n) (terminate n why) (final why)).
  { destruct n, why; simpl; intuition. }
  specialize (Prefix Stop). change (live 0) with Provider.streaming in Prefix.
  destruct F.composite_receipt_safety_and_counterexamples as (_ & _ & Init & _).
  assert (Trace' : G.follows F.init_composite
    (G.transitions (K.Phase_executable K.Running) ++
       (F.Act_runtime_routed,Provider.waiting) ::
       (F.Act_provider_responded,Provider.streaming) ::
       (rows ++ terminate n why)) (final why)) by (simpl; intuition).
  split; [assumption |exact (proj1 (G.trace_safe _ _ _ Trace' Init))].
Qed.

Theorem too_early why :
  let '(_, rows) := drain 0 [B.Called; B.Completed] in
  ~ G.follows Provider.streaming (terminate 0 why ++ rows) (final why).
Proof. destruct why; simpl; intuition discriminate. Qed.

Theorem stale_count_control :
  live (fst (drain 0 [B.Called])) <> live 0 /\
  ~ G.follows Provider.tool (terminate 0 Supervisor) (final Supervisor).
Proof. simpl; intuition discriminate. Qed.
End Drain.

(** A finite support contains all invocation keys observed in this
    history, including keys which were never pending. The implementation
    omits zero slots. The witness counts repeated attempts independently
    and an orphan completion does not advance the aggregate FSM. *)
Module Pairing.
Module B := F.ToolBus.
Section History.
Context {Key : Type} (eq_key : forall x y : Key, {x = y} + {x <> y}).
Definition slots := Key -> nat.
Definition set (m : slots) k n : slots := fun x => if eq_key x k then n else m x.
Fixpoint total (ks : list Key) (m : slots) :=
  match ks with [] => 0 | k :: tail => m k + total tail m end.

Lemma absent ks m k n :
  ~ In k ks -> total ks (set m k n) = total ks m.
Proof.
  induction ks as [|x ks IH]; simpl; [reflexivity|].
  intro H. unfold set at 1. destruct (eq_key x k); [tauto|].
  rewrite IH; tauto.
Qed.

Lemma replace_total ks m k n :
  NoDup ks -> In k ks ->
  total ks (set m k n) = n + total ks (set m k 0).
Proof.
  induction ks as [|x ks IH]; [contradiction|].
  intros Fresh Present. inversion Fresh as [|? ? Only Tail]; subst.
  simpl. unfold set at 1 3. destruct (eq_key x k) as [->|D].
  - now rewrite !absent by assumption.
  - simpl in Present. rewrite IH by tauto. apply Nat.add_shuffle3.
Qed.

Definition step m (item : Key * B.event) :=
  let '(k, event) := item in
  let '(next, forwarded) := B.correlate (m k) event in
  (set m k next, forwarded).

Theorem frame (m : slots) k other event :
  other <> k -> fst (step m (k, event)) other = m other.
Proof.
  unfold step. destruct (B.correlate (m k) event).
  simpl. unfold set. destruct (eq_key other k); tauto.
Qed.

Theorem orphan (m : slots) k :
  m k = 0 -> snd (step m (k, B.Completed)) = None /\
    forall x, fst (step m (k, B.Completed)) x = m x.
Proof.
  intro H. unfold step. rewrite H. split; [reflexivity|].
  intro x. simpl. unfold set. destruct (eq_key x k) as [->|D]; auto.
Qed.

Fixpoint route (m : slots) (items : list (Key * B.event)) : slots * list B.event :=
  match items with
  | [] => (m, [])
  | x :: xs =>
    let '(next, forwarded) := step m x in
    let '(last, rest) := route next xs in
    (last, match forwarded with None => rest | Some e => e :: rest end)
  end.

Theorem split_reads m prefix suffix :
  let '(middle, front) := route m prefix in
  let '(last, back) := route middle suffix in
  route m (prefix ++ suffix) = (last, front ++ back).
Proof.
  revert m. induction prefix as [|x xs IH]; intro m; simpl.
  - destruct (route m suffix); reflexivity.
  - destruct (step m x) as [next forwarded].
    specialize (IH next). destruct (route next xs) as [middle first].
    destruct (route middle suffix) as [last rest].
    rewrite IH. destruct forwarded; reflexivity.
Qed.

Theorem conserved ks m items :
  NoDup ks -> Forall (fun item => In (fst item) ks) items ->
  let '(last, accepted) := route m items in
  fst (Drain.drain (total ks m) accepted) = total ks last.
Proof.
  intros Fresh All. revert m. induction All as [|[k event] items Has _ IH]; intro m.
  - reflexivity.
  - simpl in Has. simpl route.
    pose proof (B.correlate_frame (m k) (total ks (set m k 0)) event) as Frame.
    destruct (B.correlate (m k) event) as [next forwarded].
    specialize (IH (set m k next)).
    destruct (route (set m k next) items) as [last rest].
    assert (Old : total ks m = m k + total ks (set m k 0)).
    { clear IH Frame. induction ks as [|x ks IH]; [contradiction|].
      inversion Fresh; subst. simpl. unfold set at 1.
      destruct (eq_key x k) as [->|D].
      - now rewrite absent by assumption.
      - simpl in Has. rewrite IH by tauto. apply Nat.add_shuffle3. }
    rewrite Old. rewrite (replace_total ks m k next Fresh Has) in IH.
    destruct Frame as [_ Count]. destruct forwarded as [e|].
    + simpl Drain.drain. destruct (B.advance _ e) as [pending edge]. simpl in Count.
      rewrite Count. destruct (Drain.drain _ rest); exact IH.
    + now rewrite Count.
Qed.

Theorem terminate_from_slots ks items why :
  NoDup ks -> Forall (fun item => In (fst item) ks) items ->
  let '(last, accepted) := route (fun _ => 0) items in
  let '(_, rows) := Drain.drain 0 accepted in
  G.follows F.init_composite
    (G.transitions (K.Phase_executable K.Running) ++
       (F.Act_runtime_routed,Provider.waiting) ::
       (F.Act_provider_responded,Provider.streaming) ::
       (rows ++ Drain.terminate (total ks last) why)) (Drain.final why).
Proof.
  intros Fresh All.
  pose proof (conserved ks (fun _ => 0) items Fresh All) as Count.
  assert (Empty : total ks (fun _ => 0) = 0).
  { clear. induction ks as [|k ks IH]; simpl; auto. }
  rewrite Empty in Count.
  destruct (route (fun _ => 0) items) as [last accepted].
  pose proof (Drain.close accepted why) as Closed.
  destruct (Drain.drain 0 accepted) as [n rows]. simpl in Count.
  rewrite <- Count. exact (proj1 Closed).
Qed.

Theorem lost_return_control (a b : Key) :
  a <> b ->
  let '(last, accepted) := route (fun _ => 0) [(a,B.Called); (b,B.Completed)] in
  last a = 1 /\ accepted = [B.Called] /\
  fst (Drain.drain 0 accepted) <> fst (Drain.drain 0 [B.Called; B.Completed]).
Proof.
  intro D. simpl. unfold set.
  destruct (eq_key b a) as [E|N]; [congruence|].
  simpl. unfold set. destruct (eq_key a b); [congruence|].
  destruct (eq_key a a); intuition congruence.
Qed.
End History.
End Pairing.

(** The successful provider result survives a dropped tool completion.
    Its audit is a prefix in that case. Separately, the run's manifest
    may have closed before the interruption reached the caller. *)
Module Settlement.
Module S := F.Finish.

Theorem success_or_prefix events :
  let '(n, rows) := Drain.drain 0 events in
  G.follows Provider.streaming rows (Drain.live n) /\
  (if F.ToolBus.waiting n
   then ~ G.follows (Drain.live n) (Provider.audit_tail [] Provider.Answer) Provider.done
   else G.follows Provider.streaming
       (rows ++ Provider.audit_tail [] Provider.Answer) Provider.done).
Proof.
  destruct (Drain.drain 0 events) as [n rows] eqn:E.
  split.
  - pose proof (Drain.prepend events 0 [] (Drain.live n)) as H.
    rewrite E, app_nil_r in H. apply H. reflexivity.
  - destruct n as [|n].
    + pose proof (Drain.prepend events 0 (Provider.audit_tail [] Provider.Answer) Provider.done) as H.
      rewrite E in H. apply H. simpl; intuition.
    + simpl. intuition discriminate.
Qed.

(** A balanced count permits the successful runtime's terminal edges.
    Positive evidence of loss independently rules out a complete trace. *)
Theorem gap_at_zero events lost orphan :
  let '(n, rows) := Drain.drain 0 events in
  n = 0 -> (lost <> 0 \/ orphan = true) ->
  F.ToolBus.complete (F.ToolBus.view n lost orphan) = false /\
  G.follows Provider.streaming
      (rows ++ Provider.audit_tail [] Provider.Answer) Provider.done.
Proof.
  pose proof (success_or_prefix events) as Trace.
  destruct (Drain.drain 0 events) as [n rows]. intros -> Gap.
  split.
  - destruct lost, orphan; cbv; intuition congruence.
  - exact (proj2 Trace).
Qed.

Theorem interrupted_once {A R : Type} events why (notices : list (S.notice A R)) :
  In S.Close notices ->
  let '(n, rows) := Drain.drain 0 events in
  (exists evidence, S.follow (Some S.Preparing) notices = (None, [evidence])) /\
  G.follows F.init_composite
    (G.transitions (K.Phase_executable K.Running) ++
       (F.Act_runtime_routed,Provider.waiting) ::
       (F.Act_provider_responded,Provider.streaming) ::
       (rows ++ Drain.terminate n why)) (Drain.final why).
Proof.
  intro Close. pose proof (Drain.close events why) as Trace.
  destruct (Drain.drain 0 events). split.
  - apply S.once; exact Close.
  - exact (proj1 Trace).
Qed.

Theorem receipt_then_interrupt {A R : Type} (a late : A) (r : R) :
  S.follow (Some S.Preparing)
    [S.Enter; S.Attempt a; S.Publish r; S.Attempt late; S.Close; S.Close] =
    (None, [S.Recorded r]) /\
  @S.follow A R (Some S.Preparing) [S.Enter; S.Attempt a; S.Close] <>
    (None, [S.Recorded r]).
Proof. split; [reflexivity|discriminate]. Qed.
(** Any pre-dispatch exit has already closed the turn audit before
    appending its receipt. A confirmed append can still be interrupted
    before the normal notification. No candidate has been observed. *)
Definition before_dispatch {R : Type} (path : option R) : list (S.notice nat R) :=
  match path with
  | None => [S.Close; S.Close]
  | Some r => [S.Publish r; S.Close; S.Close]
  end.

Definition early {R : Type} rows last (path : option R) :=
  G.follows F.init_composite rows last /\
  F.is_terminal (F.cs_turn last) = true /\
  F.Lane.facts false (F.Lane.scan []) = (0, false) /\
  S.follow (Some S.Preparing) (before_dispatch path) =
    (None, [match path with None => S.Preparing | Some r => S.Recorded r end]).

Theorem gate_exit {R : Type} p (path : option R) :
  (forall phase, p <> K.Phase_executable phase) ->
  early (G.transitions p) (G.finish p) path.
Proof.
  intro Stop. split; [apply G.audit|].
  split.
  - destruct (F.is_terminal (F.cs_turn (G.finish p))) eqn:E; [reflexivity|].
    destruct (proj1 (proj2 (G.gate_receipt p)) E) as [phase H].
    exact (False_rect _ (Stop phase H)).
  - destruct path; split; reflexivity.
Qed.

Theorem build_failed {R : Type} (exhausted : bool) (path : option R) :
  let why := if exhausted then F.Fk_runtime_unavailable else F.Fk_provider_error in
  let action := if exhausted then F.Act_runtime_unavailable else F.Act_provider_error in
  let failed := F.mk_composite_state (F.Ts_failed why) F.Ro_failed false in
  early (G.transitions (K.Phase_executable K.Running) ++ [(action, failed)]) failed path.
Proof. destruct exhausted, path; unfold early; simpl; intuition. Qed.

Theorem stop_cut_control :
  ~ G.follows F.init_composite
      [(F.Act_start_turn, G.check); (F.Act_supervisor_requests_stop, G.noted)]
      (G.finish K.Supervisor_stopped) /\
  F.Lane.facts false None <> F.Lane.facts false (Some 0).
Proof. simpl. intuition discriminate. Qed.
End Settlement.
