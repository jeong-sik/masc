(** Formally verified laws for MASC Keeper wake timing, adaptive idle backoff,
    and the heartbeat signal protocol ([specs/keeper-state-machine/KeeperHeartbeat.tla]).

    Scope of extracted OCaml code ([lib/keeper_heartbeat_laws/keeper_heartbeat_laws.{ml,mli}]):
    - [sender_kind] (5), [input_kind] (11), [stimulus_wake_policy] (3),
      [completion_authority_kind] (2), and their canonical finite enumerations.
    - [sender_of_authority], total 11x5 = 55-cell [stimulus_wake_policy_of],
      and [task_verdict_wake_policy] (wired into [Keeper_stimulus_wake_policy]).
    - [idle_backoff_stage] (3), [idle_activity] (2), [effective_idle_stage],
      and [next_self_wake_stage] (wired into [Keeper_keepalive_signal]).

    Proof-only mechanization (not extracted):
    - Unbounded-[nat] mechanization of [KeeperHeartbeat.tla] ([hb_turn_state],
      [hb_state], [tla_hb_step], [tla_hb_reachable]) removing TLC's finite
      [MaxSignals] cap: proves exact signal accounting
      ([hb_unserved = if hb_wakeup then 1 else 0]), [NoMissedSignals],
      [QuiescentImpliesServed], exact 4-state reachability [<->], 2-step
      service liveness, and constructive refutation of [MissedWakeup] violating
      both invariants. *)

From Coq Require Import Bool List Arith.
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

(** * 3. Proof-only unbounded-[nat] model of [KeeperHeartbeat.tla] *)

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

(** Unbounded-[nat] transition relation matching [KeeperHeartbeat.tla] [Next]
    without TLC's finite [MaxSignals] truncation. *)
Inductive tla_hb_step : hb_state -> hb_state -> Prop :=
| Hb_wakeup_signal : forall w t u,
    tla_hb_step
      (mk_hb_state w t u)
      (mk_hb_state true t (if w then u else S u))
| Hb_heartbeat_tick : forall u,
    tla_hb_step
      (mk_hb_state true Hb_idle u)
      (mk_hb_state false Hb_running (Nat.pred u))
| Hb_turn_complete : forall w u,
    tla_hb_step
      (mk_hb_state w Hb_running u)
      (mk_hb_state w Hb_idle u)
| Hb_done : forall u,
    tla_hb_step
      (mk_hb_state false Hb_idle u)
      (mk_hb_state false Hb_idle u).

Inductive tla_hb_reachable : hb_state -> hb_state -> Prop :=
| Hb_reach_refl : forall s, tla_hb_reachable s s
| Hb_reach_step : forall s1 s2 s3,
    tla_hb_reachable s1 s2 ->
    tla_hb_step s2 s3 ->
    tla_hb_reachable s1 s3.

(** Bug action [MissedWakeup] from [KeeperHeartbeat.tla]: clears [wakeup] while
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

Lemma tla_hb_step_preserves_exact_accounting :
  forall s s',
    hb_exact_accounting s ->
    tla_hb_step s s' ->
    hb_exact_accounting s'.
Proof.
  intros s s' Hacc Hstep.
  destruct Hstep; unfold hb_exact_accounting in *; simpl in *.
  - destruct w; simpl in *; [ exact Hacc | rewrite Hacc; reflexivity ].
  - rewrite Hacc; reflexivity.
  - exact Hacc.
  - exact Hacc.
Qed.

Theorem tla_hb_exact_signal_accounting_invariant :
  forall s,
    tla_hb_reachable init_hb_state s ->
    hb_exact_accounting s.
Proof.
  intros s Hreach.
  remember init_hb_state as s0 eqn:Hs0.
  induction Hreach as [ s0' | s1 s2 s3 _ IH Hstep ]; subst.
  - unfold hb_exact_accounting; reflexivity.
  - exact (tla_hb_step_preserves_exact_accounting s2 s3 (IH eq_refl) Hstep).
Qed.

Theorem tla_hb_safety_invariants_unbounded :
  forall s,
    tla_hb_reachable init_hb_state s ->
    inv_no_missed_signals s /\ inv_quiescent_implies_served s.
Proof.
  intros s Hreach.
  pose proof (tla_hb_exact_signal_accounting_invariant s Hreach) as Hacc.
  unfold hb_exact_accounting, inv_no_missed_signals, inv_quiescent_implies_served in *.
  split.
  - rewrite Hacc. destruct (hb_wakeup s); [ exact (le_n 1) | exact (le_S 0 0 (le_n 0)) ].
  - intros [Hw _]. rewrite Hw in Hacc. exact Hacc.
Qed.

Theorem tla_hb_reachable_exact_4_states_iff :
  forall s,
    tla_hb_reachable init_hb_state s <-> In s hb_reachable_states.
Proof.
  intro s; split.
  - intro Hreach.
    pose proof (tla_hb_exact_signal_accounting_invariant s Hreach) as Hacc.
    destruct s as [w t u]; unfold hb_exact_accounting in Hacc; simpl in Hacc.
    subst u. destruct w, t; simpl; auto 10.
  - assert (Hs1 : tla_hb_reachable init_hb_state (mk_hb_state true Hb_idle 1)).
    { apply Hb_reach_step with (s2 := init_hb_state); [ apply Hb_reach_refl | ].
      exact (Hb_wakeup_signal false Hb_idle 0). }
    assert (Hs2 : tla_hb_reachable init_hb_state (mk_hb_state false Hb_running 0)).
    { apply Hb_reach_step with (s2 := mk_hb_state true Hb_idle 1); [ exact Hs1 | ].
      exact (Hb_heartbeat_tick 1). }
    assert (Hs3 : tla_hb_reachable init_hb_state (mk_hb_state true Hb_running 1)).
    { apply Hb_reach_step with (s2 := mk_hb_state false Hb_running 0); [ exact Hs2 | ].
      exact (Hb_wakeup_signal false Hb_running 0). }
    intro Hin; simpl in Hin.
    destruct Hin as [H | [H | [H | [H | []]]]]; subst s;
      [ apply Hb_reach_refl | exact Hs1 | exact Hs2 | exact Hs3 ].
Qed.

Theorem tla_hb_wakeup_service_liveness :
  forall s,
    tla_hb_reachable init_hb_state s ->
    hb_wakeup s = true ->
    (exists s1, tla_hb_step s s1 /\ hb_wakeup s1 = false /\ hb_unserved s1 = 0) \/
    (exists s1 s2,
       tla_hb_step s s1 /\
       tla_hb_step s1 s2 /\
       hb_wakeup s2 = false /\
       hb_unserved s2 = 0).
Proof.
  intros s Hreach Hw.
  apply tla_hb_reachable_exact_4_states_iff in Hreach.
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
    tla_hb_reachable init_hb_state s_ok /\
    bug_missed_wakeup_step s_ok s_bad /\
    ~ inv_quiescent_implies_served s_bad /\
    tla_hb_step s_bad s_overflow /\
    ~ inv_no_missed_signals s_overflow.
Proof.
  exists (mk_hb_state true Hb_idle 1),
         (mk_hb_state false Hb_idle 1),
         (mk_hb_state true Hb_idle 2).
  split.
  - apply tla_hb_reachable_exact_4_states_iff. simpl; auto.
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
