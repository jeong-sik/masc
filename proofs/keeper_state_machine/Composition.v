(** Admission observes one registry entry. These are the audit edges
    in Keeper_unified_turn and Keeper_unified_turn_phase_gate. The FSM's
    [Ro_done] covers a skip. It is not evidence of a provider reply. *)
From Stdlib Require Import List Bool.
From MascTurnFsm Require TurnFsmLaws.
From MascKeeperStateMachine Require KeeperStateMachineLaws.
Import ListNotations.
Module K := KeeperStateMachineLaws.
Module F := TurnFsmLaws.

Module Gate.
Definition check := F.mk_composite_state F.Ts_phase_gating F.Ro_unset false.
Definition noted := F.mk_composite_state F.Ts_phase_gating F.Ro_unset true.
Definition route := F.mk_composite_state F.Ts_runtime_routing F.Ro_unset false.
Definition cancel := F.mk_composite_state (F.Ts_cancelled F.Cr_supervisor_stop) F.Ro_cancelled true.
Definition skip := F.mk_composite_state F.Ts_done F.Ro_done false.
Definition missing := F.mk_composite_state (F.Ts_failed F.Fk_runtime_error) F.Ro_failed false.

Definition finish (p : K.turn_plan K.phase) :=
  match p with
  | K.Supervisor_stopped => cancel
  | K.Registry_phase_missing => missing
  | K.Phase_not_executable _ => skip
  | K.Phase_executable _ => route
  end.

Definition transitions (p : K.turn_plan K.phase) :=
  (F.Act_start_turn, check) ::
  match p with
  | K.Supervisor_stopped =>
      [(F.Act_supervisor_requests_stop, noted); (F.Act_honor_stop_signal, cancel)]
  | K.Registry_phase_missing => [(F.Act_generic_fail, missing)]
  | K.Phase_not_executable _ => [(F.Act_phase_gate_skip, skip)]
  | K.Phase_executable _ => [(F.Act_phase_gate_ok, route)]
  end.

(** The omitted audit context must admit the same actions as one
    consistent stop-bit history. A per-edge witness would not ensure
    that the stop bit passed to the following edge is the same. *)
Fixpoint follows before steps last : Prop :=
  match steps with
  | [] => before = last
  | (action, after) :: tail =>
    F.classify_transition F.Ctx_omitted (F.cs_turn before) (F.cs_turn after) = Some action /\
    F.classify_transition (F.Ctx_present (F.cs_stop before) (F.cs_stop after))
       (F.cs_turn before) (F.cs_turn after) = Some action /\
    F.receipt_transition action (F.cs_receipt before) (F.cs_receipt after) /\
    (action = F.Act_supervisor_requests_stop \/ F.cs_stop after = F.cs_stop before) /\
    follows after tail last
  end.

Theorem audit p : follows F.init_composite (transitions p) (finish p).
Proof. destruct p; simpl; intuition. Qed.

Theorem trace_safe before steps last :
  follows before steps last -> F.ocaml_composite_safety_inv before ->
  F.ocaml_composite_safety_inv last /\ (F.cs_stop before = true -> F.cs_stop last = true).
Proof.
  destruct F.composite_receipt_safety_and_counterexamples as (_ & _ & _ & Preserve & _).
  revert before. induction steps as [|[a after] tail IH]; simpl.
  - intros before -> Safe. auto.
  - intros before (_ & Edge & Receipt & Frame & Rest) Safe.
    assert (Step : F.ocaml_composite_step before after) by (exists a; auto).
    destruct (Preserve _ _ Safe Step) as [Next Monotone].
    destruct (IH _ Rest Next). auto.
Qed.

Theorem gate_receipt p :
  F.ocaml_composite_safety_inv (finish p) /\
  (F.is_terminal (F.cs_turn (finish p)) = false <-> exists s, p = K.Phase_executable s).
Proof.
  destruct F.composite_receipt_safety_and_counterexamples as (_ & _ & Init & _).
  split.
  - exact (proj1 (trace_safe _ _ _ (audit p) Init)).
  - destruct p; simpl; split; try discriminate; try (intros [s Impossible]; discriminate); eauto.
Qed.

Theorem observed_route {E : Type} stopped phase (lookup : unit -> option E) :
  let p := K.plan_turn K.can_execute_turn stopped phase lookup in
  follows F.init_composite (transitions p) (finish p) /\
  (F.is_terminal (F.cs_turn (finish p)) = false <->
    exists e, lookup tt = Some e /\ stopped e = false /\ phase e = K.Running).
Proof.
  intro p. split; [apply audit|]. rewrite (proj2 (gate_receipt p)).
  unfold p. split.
  - intros (s & Selected). apply K.plan_from_one_entry in Selected as [-> One]. exact One.
  - intro One. exists K.Running. now apply K.plan_from_one_entry.
Qed.

Definition decide (signal : bool) (p : option K.phase) :=
  K.plan_turn K.can_execute_turn (fun _ => signal) (fun x => x) (fun _ => p).

Theorem routed_iff signal c :
  finish (decide signal (Some (K.derive_phase c))) = route <->
    signal = false /\ K.fiber_alive c = true /\
    K.stop_requested c = false /\ K.operator_paused c = false.
Proof.
  rewrite <- K.derive_phase_running_iff.
  destruct signal, (K.derive_phase c); cbv [decide K.plan_turn K.can_execute_turn finish route skip cancel]; intuition congruence.
Qed.

(** A successful lifecycle trace maintains phase agreement and cannot
    clear a stop request without a fresh fiber. *)
Theorem same_fiber p c events q d :
  p = K.derive_phase c -> K.apply_events p c events = Some (q,d) ->
  q = K.derive_phase d /\
  (K.stop_requested c = true -> ~ In K.Fiber_started events -> K.stop_requested d = true).
Proof.
  revert p c. induction events as [|e tail IH]; intros p c Agree Path; simpl in Path.
  - inversion Path; subst; auto.
  - destruct (K.apply_event p c e) as [tr|err] eqn:Apply; [|discriminate].
    destruct (proj1 K.apply_event_ok_step_invariants p c e tr Apply)
      as (_ & _ & Updated & Phase & _).
    destruct (IH _ _ Phase Path) as [End Stop].
    split; [assumption|]. intros Initial NoneStarted. apply Stop.
    + rewrite Updated. apply K.stop_requested_monotonic_within_fiber_life; auto.
      intro Eq. apply NoneStarted. left. now symmetry.
    + intro InTail. apply NoneStarted. now right.
Qed.

Theorem stopped_trace_cannot_route c events q d signal :
  K.stop_requested c = true ->
  K.apply_events (K.derive_phase c) c events = Some (q,d) ->
  finish (decide signal (Some q)) = route -> In K.Fiber_started events.
Proof.
  intros Stop Path Routed. destruct (same_fiber _ _ _ _ _ eq_refl Path) as [-> Keep].
  apply routed_iff in Routed as (_ & _ & Clear & _).
  destruct (in_dec (fun x y : K.event => ltac:(decide equality)) K.Fiber_started events);
    [assumption|]. specialize (Keep Stop n). congruence.
Qed.

Theorem restart_preserves_pause c :
  K.operator_paused c = true ->
  finish (decide false (Some (K.derive_phase (K.update_conditions c K.Fiber_started)))) = skip.
Proof.
  intro Pause. destruct (K.fiber_started_resets_per_fiber_and_preserves_pause c)
    as (_ & _ & _ & _ & _ & _ & Phase). rewrite Phase, Pause. reflexivity.
Qed.

(** Existence of a recovery trace does not schedule any event. A
    closed Keeper takes the skip edge if no external stop is raised. *)
Theorem recovery_or_skip c :
  exists evs p d,
    length evs <= 3 /\
    K.apply_events (K.derive_phase c) c evs = Some (p,d) /\
    (p = K.Running /\ finish (decide false (Some p)) = route \/
     p = K.Stopped /\ finish (decide false (Some p)) = skip).
Proof.
  destruct (K.universal_recovery_or_close_reachability c) as (evs & p & d & Bound & Steps & Done).
  exists evs, p, d. split; [assumption|]. split; [assumption|].
  destruct Done as [-> | ->]; auto.
Qed.

(** Combining the first entry's unset stop signal with a replacement's
    Running phase could admit work that neither observation permits. *)
Theorem mixed_entries_control :
  finish (decide false (Some K.Paused)) = skip /\
  finish (decide true (Some K.Running)) = cancel /\
  finish (decide false (Some K.Running)) = route /\
  F.classify_transition (F.Ctx_present true true) F.Ts_phase_gating F.Ts_runtime_routing = None.
Proof. repeat split; reflexivity. Qed.
End Gate.
