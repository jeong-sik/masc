(** Formally verified laws for MASC Keeper wake timing, adaptive idle backoff,
    event delivery, and single-flight turn ownership.

    Scope of extracted OCaml code ([lib/keeper_heartbeat_laws/keeper_heartbeat_laws.{ml,mli}]):
    - [sender_kind] (5), [input_kind] (11), [stimulus_wake_policy] (3),
      [completion_authority_kind] (2), and their canonical finite enumerations.
    - [sender_of_authority], [sender_of_canceller], total 11x5 = 55-cell
      [stimulus_wake_policy_of], [task_verdict_wake_policy] and
      [cancellation_wake_policy] (wired into [Keeper_stimulus_wake_policy]).
    - [idle_backoff_stage] (3), [idle_activity] (2), [effective_idle_stage],
      and [next_self_wake_stage] (wired into [Keeper_keepalive_signal]).

    Proof-only mechanizations (not extracted):
    - Unbounded-[nat] [KeeperHeartbeat] protocol ([hb_turn_state], [hb_state],
      [hb_step], [hb_reachable]): exact signal accounting,
      [NoMissedSignals], [QuiescentImpliesServed], exact 4-state reachability,
      bounded 1..2-step serviceability, and [MissedWakeup] refutation.
    - Unbounded-[nat] [KeeperEventQueue] protocol ([keq_state], [keq_step]):
      [Conservation], [QueueDepthMatchesLedger], [QueuedWorkRoutable], and
      [MissedDirectedWake] refutation.
    - Unbounded-fleet ([nat -> ktsf_lane]), unbounded-[nat]
      [KeeperTurnSingleFlight] protocol ([ktsf_step]): [SingleFlight],
      arrival conservation, cross-Keeper concurrency reachability, and
      [BypassLane] refutation. *)

From Stdlib Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Stimulus wake policy domain and 11x5 total matrix *)

Inductive sender_kind : Type :=
| Sk_human
| Sk_connector
| Sk_keeper
| Sk_own_async
| Sk_system.

Definition all_sender_kinds : list sender_kind :=
  [ Sk_human; Sk_connector; Sk_keeper; Sk_own_async; Sk_system ].

Inductive input_kind : Type :=
| Ik_direct_message
| Ik_board_mention_or_reply
| Ik_board_broadcast
| Ik_board_reaction_or_vote
| Ik_board_attention_ambient
| Ik_delegate_completion
| Ik_own_async_completion
| Ik_task_cancelled_or_rejected
| Ik_task_outcome_approved
| Ik_scheduled_wake
| Ik_workspace_broadcast.

Definition all_input_kinds : list input_kind :=
  [ Ik_direct_message
  ; Ik_board_mention_or_reply
  ; Ik_board_broadcast
  ; Ik_board_reaction_or_vote
  ; Ik_board_attention_ambient
  ; Ik_delegate_completion
  ; Ik_own_async_completion
  ; Ik_task_cancelled_or_rejected
  ; Ik_task_outcome_approved
  ; Ik_scheduled_wake
  ; Ik_workspace_broadcast
  ].

Inductive stimulus_wake_policy : Type :=
| Wp_now
| Wp_at_tick
| Wp_carry.

Definition all_stimulus_wake_policies : list stimulus_wake_policy :=
  [ Wp_now; Wp_at_tick; Wp_carry ].

Inductive completion_authority_kind : Type :=
| Auth_human_operator
| Auth_system_llm_agent.

Definition all_completion_authority_kinds : list completion_authority_kind :=
  [ Auth_human_operator; Auth_system_llm_agent ].

Definition sender_of_authority (auth : completion_authority_kind) : sender_kind :=
  match auth with
  | Auth_human_operator => Sk_human
  | Auth_system_llm_agent => Sk_system
  end.

(** Explicit wildcard-free 11x5 = 55-cell match so extracted OCaml compiles
    cleanly under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)
Definition stimulus_wake_policy_of
    (ik : input_kind) (sk : sender_kind) : stimulus_wake_policy :=
  match ik with
  | Ik_own_async_completion =>
    match sk with
    | Sk_human => Wp_now
    | Sk_connector => Wp_now
    | Sk_keeper => Wp_now
    | Sk_own_async => Wp_now
    | Sk_system => Wp_now
    end
  | Ik_scheduled_wake =>
    match sk with
    | Sk_human => Wp_now
    | Sk_connector => Wp_now
    | Sk_keeper => Wp_now
    | Sk_own_async => Wp_now
    | Sk_system => Wp_now
    end
  | Ik_direct_message =>
    match sk with
    | Sk_human => Wp_now
    | Sk_connector => Wp_now
    | Sk_keeper => Wp_at_tick
    | Sk_own_async => Wp_now
    | Sk_system => Wp_now
    end
  | Ik_board_mention_or_reply =>
    match sk with
    | Sk_human => Wp_now
    | Sk_connector => Wp_now
    | Sk_keeper => Wp_at_tick
    | Sk_own_async => Wp_at_tick
    | Sk_system => Wp_at_tick
    end
  | Ik_board_broadcast =>
    match sk with
    | Sk_human => Wp_now
    | Sk_connector => Wp_now
    | Sk_keeper => Wp_at_tick
    | Sk_own_async => Wp_at_tick
    | Sk_system => Wp_at_tick
    end
  | Ik_workspace_broadcast =>
    match sk with
    | Sk_human => Wp_now
    | Sk_connector => Wp_now
    | Sk_keeper => Wp_at_tick
    | Sk_own_async => Wp_at_tick
    | Sk_system => Wp_at_tick
    end
  | Ik_delegate_completion =>
    match sk with
    | Sk_human => Wp_now
    | Sk_connector => Wp_now
    | Sk_keeper => Wp_at_tick
    | Sk_own_async => Wp_now
    | Sk_system => Wp_at_tick
    end
  | Ik_task_cancelled_or_rejected =>
    match sk with
    | Sk_human => Wp_now
    | Sk_connector => Wp_now
    | Sk_keeper => Wp_at_tick
    | Sk_own_async => Wp_at_tick
    | Sk_system => Wp_at_tick
    end
  | Ik_board_reaction_or_vote =>
    match sk with
    | Sk_human => Wp_carry
    | Sk_connector => Wp_carry
    | Sk_keeper => Wp_carry
    | Sk_own_async => Wp_carry
    | Sk_system => Wp_carry
    end
  | Ik_board_attention_ambient =>
    match sk with
    | Sk_human => Wp_carry
    | Sk_connector => Wp_carry
    | Sk_keeper => Wp_carry
    | Sk_own_async => Wp_carry
    | Sk_system => Wp_carry
    end
  | Ik_task_outcome_approved =>
    match sk with
    | Sk_human => Wp_carry
    | Sk_connector => Wp_carry
    | Sk_keeper => Wp_carry
    | Sk_own_async => Wp_carry
    | Sk_system => Wp_carry
    end
  end.

Definition task_verdict_wake_policy
    (ik : input_kind) (auth : completion_authority_kind) : stimulus_wake_policy :=
  stimulus_wake_policy_of ik (sender_of_authority auth).

(** Who cancelled a Task. Only an agent's name is looked up among the Keepers.
    An operator or the system is no Keeper, however its identity is spelled. *)
Inductive canceller : Type :=
| Canceller_operator
| Canceller_agent (names_a_keeper : bool)
| Canceller_system.

Definition sender_of_canceller (c : canceller) : sender_kind :=
  match c with
  | Canceller_operator => Sk_human
  | Canceller_agent true => Sk_keeper
  | Canceller_agent false => Sk_human
  | Canceller_system => Sk_system
  end.

Definition cancellation_wake_policy (c : canceller) : stimulus_wake_policy :=
  stimulus_wake_policy_of Ik_task_cancelled_or_rejected (sender_of_canceller c).

(** * 2. Adaptive spontaneous idle backoff stage machine *)

Inductive idle_backoff_stage : Type :=
| Stage_30m
| Stage_1h
| Stage_2h.

Definition all_idle_backoff_stages : list idle_backoff_stage :=
  [ Stage_30m; Stage_1h; Stage_2h ].

Inductive idle_activity : Type :=
| Act_quiet_since_self_wake
| Act_reacted_since_self_wake.

Definition all_idle_activities : list idle_activity :=
  [ Act_quiet_since_self_wake; Act_reacted_since_self_wake ].

Definition effective_idle_stage
    (has_first_reaction : bool) (boundary_stage : idle_backoff_stage)
    : idle_backoff_stage :=
  if has_first_reaction then Stage_30m else boundary_stage.

Definition next_self_wake_stage
    (act : idle_activity) (eff : idle_backoff_stage) : idle_backoff_stage :=
  match act with
  | Act_reacted_since_self_wake =>
    match eff with
    | Stage_30m => Stage_30m
    | Stage_1h => Stage_30m
    | Stage_2h => Stage_30m
    end
  | Act_quiet_since_self_wake =>
    match eff with
    | Stage_30m => Stage_1h
    | Stage_1h => Stage_2h
    | Stage_2h => Stage_2h
    end
  end.

(** * 3. Proof-only unbounded-[nat] heartbeat model *)

Inductive hb_turn_state : Type :=
| Hb_idle
| Hb_running.

Record hb_state : Type := mk_hb_state {
  hb_wakeup : bool;
  hb_turn : hb_turn_state;
  hb_unserved : nat;
}.

Definition init_hb_state : hb_state :=
  mk_hb_state false Hb_idle 0.

(** Signal counts range over all natural numbers. *)
Inductive hb_step : hb_state -> hb_state -> Prop :=
| Hb_wakeup_signal : forall w t u,
    hb_step
      (mk_hb_state w t u)
      (mk_hb_state true t (if w then u else S u))
| Hb_heartbeat_tick : forall u,
    hb_step
      (mk_hb_state true Hb_idle u)
      (mk_hb_state false Hb_running (Nat.pred u))
| Hb_turn_complete : forall w u,
    hb_step
      (mk_hb_state w Hb_running u)
      (mk_hb_state w Hb_idle u)
| Hb_done : forall u,
    hb_step
      (mk_hb_state false Hb_idle u)
      (mk_hb_state false Hb_idle u).

Inductive hb_reachable : hb_state -> hb_state -> Prop :=
| Hb_reach_refl : forall s, hb_reachable s s
| Hb_reach_step : forall s1 s2 s3,
    hb_reachable s1 s2 ->
    hb_step s2 s3 ->
    hb_reachable s1 s3.

(** The [MissedWakeup] counterexample clears [wakeup] while
    idle without starting a turn or decrementing [unserved]. *)
Definition bug_missed_wakeup_step (s s' : hb_state) : Prop :=
  hb_wakeup s = true /\
  hb_turn s = Hb_idle /\
  s' = mk_hb_state false Hb_idle (hb_unserved s).

Definition inv_no_missed_signals (s : hb_state) : Prop :=
  hb_unserved s <= 1.

Definition inv_quiescent_implies_served (s : hb_state) : Prop :=
  hb_wakeup s = false /\ hb_turn s = Hb_idle -> hb_unserved s = 0.

Definition hb_exact_accounting (s : hb_state) : Prop :=
  hb_unserved s = (if hb_wakeup s then 1 else 0).

Definition hb_reachable_states : list hb_state :=
  [ mk_hb_state false Hb_idle 0
  ; mk_hb_state true Hb_idle 1
  ; mk_hb_state false Hb_running 0
  ; mk_hb_state true Hb_running 1
  ].

(** * 4. Constructive theorems (15 closed theorems, zero axioms) *)

Ltac prove_nodup :=
  repeat (constructor; [ simpl; intuition discriminate | ]); constructor.

Theorem all_enumerations_complete_and_nodup :
  (forall sk, In sk all_sender_kinds) /\ NoDup all_sender_kinds /\
  (forall ik, In ik all_input_kinds) /\ NoDup all_input_kinds /\
  (forall wp, In wp all_stimulus_wake_policies) /\ NoDup all_stimulus_wake_policies /\
  (forall a, In a all_completion_authority_kinds) /\ NoDup all_completion_authority_kinds /\
  (forall st, In st all_idle_backoff_stages) /\ NoDup all_idle_backoff_stages /\
  (forall act, In act all_idle_activities) /\ NoDup all_idle_activities.
Proof.
  repeat split.
  - intro sk; destruct sk; simpl; auto 10.
  - prove_nodup.
  - intro ik; destruct ik; simpl; auto 15.
  - prove_nodup.
  - intro wp; destruct wp; simpl; auto 10.
  - prove_nodup.
  - intro a; destruct a; simpl; auto 10.
  - prove_nodup.
  - intro st; destruct st; simpl; auto 10.
  - prove_nodup.
  - intro act; destruct act; simpl; auto 10.
  - prove_nodup.
Qed.

Theorem ambient_and_approved_always_carry_iff :
  forall ik sk,
    stimulus_wake_policy_of ik sk = Wp_carry <->
    (ik = Ik_board_reaction_or_vote \/
     ik = Ik_board_attention_ambient \/
     ik = Ik_task_outcome_approved).
Proof.
  intros ik sk; destruct ik, sk; simpl; split; intro H;
    try reflexivity; try discriminate;
    repeat (destruct H as [H | H]; try discriminate);
    auto.
Qed.

Theorem own_async_and_scheduled_always_now :
  forall ik sk,
    (ik = Ik_own_async_completion \/ ik = Ik_scheduled_wake) ->
    stimulus_wake_policy_of ik sk = Wp_now.
Proof.
  intros ik sk [H | H]; subst ik; destruct sk; reflexivity.
Qed.

Theorem human_and_connector_never_coalesce_at_tick :
  forall ik sk,
    (sk = Sk_human \/ sk = Sk_connector) ->
    stimulus_wake_policy_of ik sk <> Wp_at_tick.
Proof.
  intros ik sk [H | H]; subst sk; destruct ik; discriminate.
Qed.

Theorem keeper_peer_inputs_coalesce_at_tick_iff :
  forall ik sk,
    stimulus_wake_policy_of ik sk = Wp_at_tick <->
    ((ik = Ik_direct_message /\ sk = Sk_keeper) \/
     ((ik = Ik_board_mention_or_reply \/
       ik = Ik_board_broadcast \/
       ik = Ik_workspace_broadcast \/
       ik = Ik_task_cancelled_or_rejected) /\
      (sk = Sk_keeper \/ sk = Sk_own_async \/ sk = Sk_system)) \/
     (ik = Ik_delegate_completion /\ (sk = Sk_keeper \/ sk = Sk_system))).
Proof.
  intros ik sk; destruct ik, sk; simpl; intuition discriminate.
Qed.

Theorem immediate_now_wake_exact_iff :
  forall ik sk,
    stimulus_wake_policy_of ik sk = Wp_now <->
    (ik = Ik_own_async_completion \/
     ik = Ik_scheduled_wake \/
     (ik = Ik_direct_message /\ sk <> Sk_keeper) \/
     ((ik = Ik_board_mention_or_reply \/
       ik = Ik_board_broadcast \/
       ik = Ik_workspace_broadcast \/
       ik = Ik_task_cancelled_or_rejected) /\
      (sk = Sk_human \/ sk = Sk_connector)) \/
     (ik = Ik_delegate_completion /\
      (sk = Sk_human \/ sk = Sk_connector \/ sk = Sk_own_async))).
Proof.
  intros ik sk; destruct ik, sk; simpl; intuition discriminate.
Qed.

Theorem task_verdict_wake_policy_laws :
  (forall auth, task_verdict_wake_policy Ik_task_outcome_approved auth = Wp_carry) /\
  task_verdict_wake_policy Ik_task_cancelled_or_rejected Auth_human_operator = Wp_now /\
  task_verdict_wake_policy Ik_task_cancelled_or_rejected Auth_system_llm_agent = Wp_at_tick.
Proof.
  repeat split; try reflexivity.
  intro auth; destruct auth; reflexivity.
Qed.

(** A person's cancellation wakes the author at once and nobody's cancellation
    waits for a turn that something else opens. *)
Theorem a_cancellation_wakes_at_once_iff_a_person_cancelled :
  forall c,
    cancellation_wake_policy c <> Wp_carry /\
    (cancellation_wake_policy c = Wp_now <->
     c = Canceller_operator \/ c = Canceller_agent false).
Proof.
  intro c; destruct c as [| [|] |]; cbn; intuition discriminate.
Qed.

Theorem effective_idle_stage_reaction_override_iff :
  (forall st, effective_idle_stage true st = Stage_30m) /\
  (forall st, effective_idle_stage false st = st).
Proof.
  split; intro st; reflexivity.
Qed.

Theorem self_wake_backoff_progression_and_fixed_point :
  next_self_wake_stage Act_quiet_since_self_wake Stage_30m = Stage_1h /\
  next_self_wake_stage Act_quiet_since_self_wake Stage_1h = Stage_2h /\
  next_self_wake_stage Act_quiet_since_self_wake Stage_2h = Stage_2h /\
  forall st,
    next_self_wake_stage Act_quiet_since_self_wake
      (next_self_wake_stage Act_quiet_since_self_wake st) = Stage_2h.
Proof.
  repeat split; try reflexivity.
  intro st; destruct st; reflexivity.
Qed.

Theorem self_wake_reaction_resets_to_30m_iff :
  forall act st,
    next_self_wake_stage act st = Stage_30m <-> act = Act_reacted_since_self_wake.
Proof.
  intros act st; destruct act, st; simpl; split; intro H;
    try reflexivity; discriminate.
Qed.

Lemma hb_step_preserves_exact_accounting :
  forall s s',
    hb_exact_accounting s ->
    hb_step s s' ->
    hb_exact_accounting s'.
Proof.
  intros s s' Hacc Hstep.
  destruct Hstep; unfold hb_exact_accounting in *; simpl in *.
  - destruct w; simpl in *; [ exact Hacc | rewrite Hacc; reflexivity ].
  - rewrite Hacc; reflexivity.
  - exact Hacc.
  - exact Hacc.
Qed.

Theorem hb_exact_signal_accounting_invariant :
  forall s,
    hb_reachable init_hb_state s ->
    hb_exact_accounting s.
Proof.
  intros s Hreach.
  remember init_hb_state as s0 eqn:Hs0.
  induction Hreach as [ s0' | s1 s2 s3 _ IH Hstep ]; subst.
  - unfold hb_exact_accounting; reflexivity.
  - exact (hb_step_preserves_exact_accounting s2 s3 (IH eq_refl) Hstep).
Qed.

Theorem hb_safety_invariants_unbounded :
  forall s,
    hb_reachable init_hb_state s ->
    inv_no_missed_signals s /\ inv_quiescent_implies_served s.
Proof.
  intros s Hreach.
  pose proof (hb_exact_signal_accounting_invariant s Hreach) as Hacc.
  unfold hb_exact_accounting, inv_no_missed_signals, inv_quiescent_implies_served in *.
  split.
  - rewrite Hacc. destruct (hb_wakeup s); [ exact (le_n 1) | exact (le_S 0 0 (le_n 0)) ].
  - intros [Hw _]. rewrite Hw in Hacc. exact Hacc.
Qed.

Theorem hb_reachable_exact_4_states_iff :
  forall s,
    hb_reachable init_hb_state s <-> In s hb_reachable_states.
Proof.
  intro s; split.
  - intro Hreach.
    pose proof (hb_exact_signal_accounting_invariant s Hreach) as Hacc.
    destruct s as [w t u]; unfold hb_exact_accounting in Hacc; simpl in Hacc.
    subst u. destruct w, t; simpl; auto 10.
  - assert (Hs1 : hb_reachable init_hb_state (mk_hb_state true Hb_idle 1)).
    { apply Hb_reach_step with (s2 := init_hb_state); [ apply Hb_reach_refl | ].
      exact (Hb_wakeup_signal false Hb_idle 0). }
    assert (Hs2 : hb_reachable init_hb_state (mk_hb_state false Hb_running 0)).
    { apply Hb_reach_step with (s2 := mk_hb_state true Hb_idle 1); [ exact Hs1 | ].
      exact (Hb_heartbeat_tick 1). }
    assert (Hs3 : hb_reachable init_hb_state (mk_hb_state true Hb_running 1)).
    { apply Hb_reach_step with (s2 := mk_hb_state false Hb_running 0); [ exact Hs2 | ].
      exact (Hb_wakeup_signal false Hb_running 0). }
    intro Hin; simpl in Hin.
    destruct Hin as [H | [H | [H | [H | []]]]]; subst s;
      [ apply Hb_reach_refl | exact Hs1 | exact Hs2 | exact Hs3 ].
Qed.

Theorem hb_wakeup_service_liveness :
  forall s,
    hb_reachable init_hb_state s ->
    hb_wakeup s = true ->
    (exists s1, hb_step s s1 /\ hb_wakeup s1 = false /\ hb_unserved s1 = 0) \/
    (exists s1 s2,
       hb_step s s1 /\
       hb_step s1 s2 /\
       hb_wakeup s2 = false /\
       hb_unserved s2 = 0).
Proof.
  intros s Hreach Hw.
  apply hb_reachable_exact_4_states_iff in Hreach.
  simpl in Hreach.
  destruct Hreach as [H | [H | [H | [H | []]]]]; subst s; simpl in Hw; try discriminate.
  - left.
    exists (mk_hb_state false Hb_running 0).
    split; [ exact (Hb_heartbeat_tick 1) | split; reflexivity ].
  - right.
    exists (mk_hb_state true Hb_idle 1), (mk_hb_state false Hb_running 0).
    split; [ exact (Hb_turn_complete true 1) | ].
    split; [ exact (Hb_heartbeat_tick 1) | split; reflexivity ].
Qed.

Theorem bug_missed_wakeup_violates_both_invariants :
  exists s_ok s_bad s_overflow,
    hb_reachable init_hb_state s_ok /\
    bug_missed_wakeup_step s_ok s_bad /\
    ~ inv_quiescent_implies_served s_bad /\
    hb_step s_bad s_overflow /\
    ~ inv_no_missed_signals s_overflow.
Proof.
  exists (mk_hb_state true Hb_idle 1),
         (mk_hb_state false Hb_idle 1),
         (mk_hb_state true Hb_idle 2).
  split.
  - apply hb_reachable_exact_4_states_iff. simpl; auto.
  - split.
    + unfold bug_missed_wakeup_step; simpl; repeat split.
    + split.
      * unfold inv_quiescent_implies_served; intro H.
        specialize (H (conj eq_refl eq_refl)). simpl in H. discriminate.
      * split.
        -- exact (Hb_wakeup_signal false Hb_idle 1).
        -- unfold inv_no_missed_signals; simpl; intro H.
           inversion H as [| m Hle Heq]. inversion Hle.
Qed.

(** * 4. Proof-only unbounded-[nat] queue model *)

Record keq_state : Type := mk_keq_state {
  keq_queue : nat;
  keq_enqueued : nat;
  keq_dequeued : nat;
  keq_wakeup : bool;
  keq_running : bool
}.

Definition init_keq_state : keq_state :=
  mk_keq_state 0 0 0 false false.

Inductive keq_step : keq_state -> keq_state -> Prop :=
| Keq_enqueue : forall q e d w r,
    keq_step
      (mk_keq_state q e d w r)
      (mk_keq_state (S q) (S e) d true r)
| Keq_directed_wake : forall q e d,
    keq_step
      (mk_keq_state q e d true false)
      (mk_keq_state q e d false true)
| Keq_cadence_cycle : forall q e d,
    keq_step
      (mk_keq_state q e d false false)
      (mk_keq_state q e d false true)
| Keq_turn_dequeue : forall q' e d w,
    keq_step
      (mk_keq_state (S q') e d w true)
      (mk_keq_state q' e (S d) (orb w (Nat.ltb 0 q')) false)
| Keq_turn_without_stimulus : forall e d w,
    keq_step
      (mk_keq_state 0 e d w true)
      (mk_keq_state 0 e d w false)
| Keq_done : forall e d,
    keq_step
      (mk_keq_state 0 e d false false)
      (mk_keq_state 0 e d false false).

Inductive keq_reachable : keq_state -> keq_state -> Prop :=
| Keq_reach_refl : forall s, keq_reachable s s
| Keq_reach_step : forall s1 s2 s3,
    keq_reachable s1 s2 ->
    keq_step s2 s3 ->
    keq_reachable s1 s3.

Definition keq_safety_invariant (s : keq_state) : Prop :=
  keq_enqueued s >= keq_dequeued s /\
  keq_queue s = keq_enqueued s - keq_dequeued s /\
  (keq_queue s > 0 -> keq_wakeup s = true \/ keq_running s = true).

Definition bug_missed_directed_wake_step (s s_next : keq_state) : Prop :=
  keq_running s = false /\
  keq_wakeup s = true /\
  keq_queue s > 0 /\
  s_next = mk_keq_state (keq_queue s) (keq_enqueued s) (keq_dequeued s) false false.

Lemma keq_strong_step :
  forall s1 s2,
    keq_enqueued s1 = keq_dequeued s1 + keq_queue s1 /\
    (keq_queue s1 > 0 -> keq_wakeup s1 = true \/ keq_running s1 = true) ->
    keq_step s1 s2 ->
    keq_enqueued s2 = keq_dequeued s2 + keq_queue s2 /\
    (keq_queue s2 > 0 -> keq_wakeup s2 = true \/ keq_running s2 = true).
Proof.
  intros s1 s2 [Hsum Hrout] Hstep.
  inversion Hstep; subst; simpl in *.
  - split; [ lia | intro; left; reflexivity ].
  - split; [ lia | intro; right; reflexivity ].
  - split; [ lia | intro; right; reflexivity ].
  - split; [ lia | ].
    intro Hq'. left.
    destruct w; [ reflexivity | simpl ].
    apply Nat.ltb_lt; lia.
  - split; [ lia | intro Hq; lia ].
  - split; [ lia | intro Hq; lia ].
Qed.

Theorem keq_safety_invariants_unbounded :
  forall s,
    keq_reachable init_keq_state s ->
    keq_safety_invariant s.
Proof.
  intros s Hreach.
  assert (Hstrong :
    keq_enqueued s = keq_dequeued s + keq_queue s /\
    (keq_queue s > 0 -> keq_wakeup s = true \/ keq_running s = true)).
  { remember init_keq_state as s0 eqn:Hs0.
    induction Hreach as [s_r | s1 s2 s3 Hreach IH Hstep]; subst.
    - simpl; split; [ lia | intro Hq; lia ].
    - exact (keq_strong_step s2 s3 (IH eq_refl) Hstep). }
  destruct Hstrong as [Hsum Hrout].
  unfold keq_safety_invariant; repeat split; [ lia | lia | exact Hrout ].
Qed.

Theorem bug_missed_directed_wake_violates_routable :
  exists s_ok s_bad,
    keq_reachable init_keq_state s_ok /\
    bug_missed_directed_wake_step s_ok s_bad /\
    ~ keq_safety_invariant s_bad.
Proof.
  exists (mk_keq_state 1 1 0 true false),
         (mk_keq_state 1 1 0 false false).
  split.
  - apply Keq_reach_step with (s2 := init_keq_state); [ apply Keq_reach_refl | ].
    exact (Keq_enqueue 0 0 0 false false).
  - split.
    + unfold bug_missed_directed_wake_step; simpl; repeat split; lia.
    + intros [_ [_ Hrout]]; simpl in Hrout.
      destruct (Hrout (Nat.lt_0_1)) as [Hw | Hr]; discriminate.
Qed.

(** * 5. Proof-only unbounded-fleet / unbounded-[nat] single-flight model *)

Record ktsf_lane : Type := mk_ktsf_lane {
  kl_running : nat;
  kl_waiting : nat;
  kl_arrivals : nat
}.

Definition ktsf_fleet : Type := nat -> ktsf_lane.

Definition init_ktsf_fleet : ktsf_fleet :=
  fun _ => mk_ktsf_lane 0 0 0.

Definition ktsf_update (f : ktsf_fleet) (k : nat) (ln : ktsf_lane) : ktsf_fleet :=
  fun k2 => if Nat.eqb k k2 then ln else f k2.

Inductive ktsf_step : ktsf_fleet -> ktsf_fleet -> Prop :=
| Ktsf_enqueue : forall f k,
    ktsf_step f
      (ktsf_update f k
         (mk_ktsf_lane
            (kl_running (f k))
            (S (kl_waiting (f k)))
            (S (kl_arrivals (f k)))))
| Ktsf_admit_head : forall f k w',
    kl_running (f k) = 0 ->
    kl_waiting (f k) = S w' ->
    ktsf_step f
      (ktsf_update f k (mk_ktsf_lane 1 w' (kl_arrivals (f k))))
| Ktsf_turn_complete : forall f k,
    kl_running (f k) = 1 ->
    ktsf_step f
      (ktsf_update f k (mk_ktsf_lane 0 (kl_waiting (f k)) (kl_arrivals (f k)))).

Inductive ktsf_reachable : ktsf_fleet -> ktsf_fleet -> Prop :=
| Ktsf_reach_refl : forall f, ktsf_reachable f f
| Ktsf_reach_step : forall f1 f2 f3,
    ktsf_reachable f1 f2 ->
    ktsf_step f2 f3 ->
    ktsf_reachable f1 f3.

Definition bug_bypass_lane_step (f f_next : ktsf_fleet) (k : nat) : Prop :=
  kl_running (f k) = 1 /\
  f_next = ktsf_update f k (mk_ktsf_lane 2 (kl_waiting (f k)) (kl_arrivals (f k))).

Theorem ktsf_single_flight_and_conservation_unbounded :
  (forall f,
     ktsf_reachable init_ktsf_fleet f ->
     forall k,
       kl_running (f k) <= 1 /\
       kl_running (f k) + kl_waiting (f k) <= kl_arrivals (f k)) /\
  (exists f_both,
     ktsf_reachable init_ktsf_fleet f_both /\
     kl_running (f_both 0) = 1 /\
     kl_running (f_both 1) = 1).
Proof.
  split.
  - intros f Hreach.
    remember init_ktsf_fleet as f0 eqn:Hf0.
    induction Hreach as [f_r | f1 f2 f3 Hreach IH Hstep]; subst.
    + intro k; unfold init_ktsf_fleet; simpl; lia.
    + specialize (IH eq_refl).
      intro k2.
      inversion Hstep; subst; unfold ktsf_update;
        destruct (Nat.eqb k k2) eqn:Heq;
        try (apply Nat.eqb_eq in Heq; subst k2; specialize (IH k); simpl in *; lia);
        exact (IH k2).
  - set (f1 := ktsf_update init_ktsf_fleet 0 (mk_ktsf_lane 0 1 1)).
    set (f2 := ktsf_update f1 0 (mk_ktsf_lane 1 0 1)).
    set (f3 := ktsf_update f2 1 (mk_ktsf_lane 0 1 1)).
    set (f4 := ktsf_update f3 1 (mk_ktsf_lane 1 0 1)).
    exists f4. repeat split.
    apply Ktsf_reach_step with (f2 := f3).
    + apply Ktsf_reach_step with (f2 := f2).
      * apply Ktsf_reach_step with (f2 := f1).
        -- apply Ktsf_reach_step with (f2 := init_ktsf_fleet); [ apply Ktsf_reach_refl | ].
           exact (Ktsf_enqueue init_ktsf_fleet 0).
        -- exact (Ktsf_admit_head f1 0 0 eq_refl eq_refl).
      * exact (Ktsf_enqueue f2 1).
    + exact (Ktsf_admit_head f3 1 0 eq_refl eq_refl).
Qed.

Theorem bug_bypass_lane_violates_single_flight :
  exists f_ok f_bad,
    ktsf_reachable init_ktsf_fleet f_ok /\
    bug_bypass_lane_step f_ok f_bad 0 /\
    ~ (kl_running (f_bad 0) <= 1).
Proof.
  set (f1 := ktsf_update init_ktsf_fleet 0 (mk_ktsf_lane 0 1 1)).
  set (f2 := ktsf_update f1 0 (mk_ktsf_lane 1 0 1)).
  set (f_bad := ktsf_update f2 0 (mk_ktsf_lane 2 0 1)).
  exists f2, f_bad.
  split.
  - apply Ktsf_reach_step with (f2 := f1).
    + apply Ktsf_reach_step with (f2 := init_ktsf_fleet); [ apply Ktsf_reach_refl | ].
      exact (Ktsf_enqueue init_ktsf_fleet 0).
    + exact (Ktsf_admit_head f1 0 0 eq_refl eq_refl).
  - split.
    + unfold bug_bypass_lane_step; split; reflexivity.
    + unfold f_bad, ktsf_update; simpl; lia.
Qed.
