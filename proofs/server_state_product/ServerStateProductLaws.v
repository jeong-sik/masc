(** Formally verified laws for MASC [Server_state_product] orthogonal
    composition (Lifecycle x LazyTaskQueue x Readiness) and the
    [specs/server-state/ServerState.tla] safety/liveness contract.

    Scope of extracted OCaml code ([lib/server_state_product_laws/]):
    - Dimension 1 ([lifecycle_phase], [lifecycle_event], [lifecycle_transition],
      [lifecycle_apply_event], [lifecycle_apply_event_lossy])
    - Dimension 3 ([readiness_phase], [readiness_event], [readiness_transition],
      [readiness_apply_event], [readiness_apply_event_lossy])
    - Cross-dimension invariants ([invariant_violation], [product_core],
      [initial_product_core], [check_product_violations],
      [product_invariants_ok], [core_step_result], [core_step_is_ok],
      [validate_product_core], [step_lifecycle_core], [step_lazy_core],
      [step_readiness_core])
    - Derived startup phase ([startup_phase], [derive_startup_phase])
    - Exhaustive enumeration lists ([all_lifecycle_phases],
      [all_lifecycle_events], [all_readiness_phases], [all_readiness_events],
      [all_invariant_violations], [all_startup_phases])

    Proof-only model (not extracted):
    - Exact [ServerState.tla] transition system ([ss_state], [init_ss_state],
      [tla_ss_step], [tla_ss_reachable], [bug_ready_while_booting_step])
      proving [SafetyInvariant] (I1 ReadyImpliesNotBooting,
      I2 StoppedImpliesNotReady, I3 PendingBlocksStop), [StoppedIsForever],
      constructive bounded [DrainingResolves] (1..3 steps to [Lp_stopped]),
      and the [BugAction] counterexample violating I1. *)

From Coq Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Dimension 1: Lifecycle *)

Inductive lifecycle_phase : Type :=
| Lp_booting
| Lp_serving
| Lp_draining
| Lp_stopped.

Definition all_lifecycle_phases : list lifecycle_phase :=
  [ Lp_booting; Lp_serving; Lp_draining; Lp_stopped ].

Inductive lifecycle_event : Type :=
| Le_boot_complete
| Le_start_draining
| Le_stop.

Definition all_lifecycle_events : list lifecycle_event :=
  [ Le_boot_complete; Le_start_draining; Le_stop ].

Inductive lifecycle_transition : Type :=
| Lt_applied (next : lifecycle_phase)
| Lt_ignored (cur : lifecycle_phase) (ev : lifecycle_event).

Definition lifecycle_apply_event (cur : lifecycle_phase) (ev : lifecycle_event)
    : lifecycle_transition :=
  match cur with
  | Lp_booting =>
    match ev with
    | Le_boot_complete => Lt_applied Lp_serving
    | Le_start_draining => Lt_ignored Lp_booting Le_start_draining
    | Le_stop => Lt_ignored Lp_booting Le_stop
    end
  | Lp_serving =>
    match ev with
    | Le_boot_complete => Lt_ignored Lp_serving Le_boot_complete
    | Le_start_draining => Lt_applied Lp_draining
    | Le_stop => Lt_ignored Lp_serving Le_stop
    end
  | Lp_draining =>
    match ev with
    | Le_boot_complete => Lt_ignored Lp_draining Le_boot_complete
    | Le_start_draining => Lt_ignored Lp_draining Le_start_draining
    | Le_stop => Lt_applied Lp_stopped
    end
  | Lp_stopped =>
    match ev with
    | Le_boot_complete => Lt_ignored Lp_stopped Le_boot_complete
    | Le_start_draining => Lt_ignored Lp_stopped Le_start_draining
    | Le_stop => Lt_ignored Lp_stopped Le_stop
    end
  end.

Definition lifecycle_apply_event_lossy (cur : lifecycle_phase) (ev : lifecycle_event)
    : lifecycle_phase :=
  match lifecycle_apply_event cur ev with
  | Lt_applied p => p
  | Lt_ignored p _ => p
  end.

(** * 2. Dimension 3: Readiness *)

Inductive readiness_phase : Type :=
| Rp_not_ready
| Rp_ready.

Definition all_readiness_phases : list readiness_phase :=
  [ Rp_not_ready; Rp_ready ].

Inductive readiness_event : Type :=
| Re_set_ready
| Re_set_not_ready.

Definition all_readiness_events : list readiness_event :=
  [ Re_set_ready; Re_set_not_ready ].

Inductive readiness_transition : Type :=
| Rt_applied (next : readiness_phase)
| Rt_ignored (cur : readiness_phase) (ev : readiness_event).

Definition readiness_apply_event (cur : readiness_phase) (ev : readiness_event)
    : readiness_transition :=
  match cur with
  | Rp_not_ready =>
    match ev with
    | Re_set_ready => Rt_applied Rp_ready
    | Re_set_not_ready => Rt_ignored Rp_not_ready Re_set_not_ready
    end
  | Rp_ready =>
    match ev with
    | Re_set_ready => Rt_ignored Rp_ready Re_set_ready
    | Re_set_not_ready => Rt_applied Rp_not_ready
    end
  end.

Definition readiness_apply_event_lossy (cur : readiness_phase) (ev : readiness_event)
    : readiness_phase :=
  match readiness_apply_event cur ev with
  | Rt_applied p => p
  | Rt_ignored p _ => p
  end.

(** * 3. Cross-Dimension Product State, Invariants, and Startup Phase *)

Inductive invariant_violation : Type :=
| Iv_ready_while_booting
| Iv_stopped_while_ready
| Iv_pending_while_stopped.

Definition all_invariant_violations : list invariant_violation :=
  [ Iv_ready_while_booting; Iv_stopped_while_ready; Iv_pending_while_stopped ].

Record product_core : Type := mk_product_core {
  pc_lifecycle : lifecycle_phase;
  pc_has_pending : bool;
  pc_readiness : readiness_phase;
  pc_has_error : bool
}.

Definition initial_product_core : product_core :=
  mk_product_core Lp_booting false Rp_not_ready false.

Definition check_product_violations (s : product_core) : list invariant_violation :=
  let v3 :=
    match pc_has_pending s with
    | true =>
      match pc_lifecycle s with
      | Lp_stopped => Iv_pending_while_stopped :: nil
      | Lp_booting => nil
      | Lp_serving => nil
      | Lp_draining => nil
      end
    | false => nil
    end
  in
  let v2 :=
    match pc_lifecycle s with
    | Lp_stopped =>
      match pc_readiness s with
      | Rp_ready => Iv_stopped_while_ready :: v3
      | Rp_not_ready => v3
      end
    | Lp_booting => v3
    | Lp_serving => v3
    | Lp_draining => v3
    end
  in
  match pc_readiness s with
  | Rp_ready =>
    match pc_lifecycle s with
    | Lp_booting => Iv_ready_while_booting :: v2
    | Lp_serving => v2
    | Lp_draining => v2
    | Lp_stopped => v2
    end
  | Rp_not_ready => v2
  end.

Definition product_invariants_ok (s : product_core) : bool :=
  match check_product_violations s with
  | nil => true
  | _ :: _ => false
  end.

Inductive core_step_result : Type :=
| Csr_ok (next : product_core)
| Csr_err (violations : list invariant_violation).

Definition core_step_is_ok (r : core_step_result) : bool :=
  match r with
  | Csr_ok _ => true
  | Csr_err _ => false
  end.

Definition validate_product_core (cand : product_core) : core_step_result :=
  match check_product_violations cand with
  | nil => Csr_ok cand
  | v :: vs => Csr_err (v :: vs)
  end.

Definition step_lifecycle_core (s : product_core) (ev : lifecycle_event)
    : core_step_result :=
  let new_lc := lifecycle_apply_event_lossy (pc_lifecycle s) ev in
  validate_product_core
    (mk_product_core new_lc (pc_has_pending s) (pc_readiness s) (pc_has_error s)).

Definition step_lazy_core (s : product_core) (new_has_pending : bool)
    : core_step_result :=
  validate_product_core
    (mk_product_core (pc_lifecycle s) new_has_pending (pc_readiness s) (pc_has_error s)).

Definition step_readiness_core (s : product_core) (ev : readiness_event)
    : core_step_result :=
  let new_rd := readiness_apply_event_lossy (pc_readiness s) ev in
  validate_product_core
    (mk_product_core (pc_lifecycle s) (pc_has_pending s) new_rd (pc_has_error s)).

Inductive startup_phase : Type :=
| Sp_blocking
| Sp_lazy
| Sp_ready
| Sp_degraded.

Definition all_startup_phases : list startup_phase :=
  [ Sp_blocking; Sp_lazy; Sp_ready; Sp_degraded ].

Definition derive_startup_phase (s : product_core) : startup_phase :=
  match pc_lifecycle s with
  | Lp_booting => Sp_blocking
  | Lp_serving =>
    match pc_readiness s with
    | Rp_not_ready => Sp_blocking
    | Rp_ready =>
      match pc_has_error s with
      | true => Sp_degraded
      | false =>
        match pc_has_pending s with
        | true => Sp_lazy
        | false => Sp_ready
        end
      end
    end
  | Lp_draining =>
    match pc_readiness s with
    | Rp_ready => Sp_ready
    | Rp_not_ready => Sp_blocking
    end
  | Lp_stopped => Sp_blocking
  end.

(** * 4. Proof-only rank helper & [ServerState.tla] model *)

Definition lifecycle_rank (p : lifecycle_phase) : nat :=
  match p with
  | Lp_booting => 0
  | Lp_serving => 1
  | Lp_draining => 2
  | Lp_stopped => 3
  end.

Record ss_state : Type := mk_ss_state {
  ss_lifecycle : lifecycle_phase;
  ss_lazy_pending : bool;
  ss_readiness : readiness_phase
}.

Definition init_ss_state : ss_state :=
  mk_ss_state Lp_booting false Rp_not_ready.

Definition ss_ready_implies_not_booting (s : ss_state) : Prop :=
  ss_readiness s = Rp_ready ->
  ss_lifecycle s = Lp_serving \/ ss_lifecycle s = Lp_draining.

Definition ss_stopped_implies_not_ready (s : ss_state) : Prop :=
  ss_lifecycle s = Lp_stopped ->
  ss_readiness s = Rp_not_ready.

Definition ss_pending_blocks_stop (s : ss_state) : Prop :=
  ss_lazy_pending s = true ->
  ss_lifecycle s <> Lp_stopped.

Definition ss_safety_invariant (s : ss_state) : Prop :=
  ss_ready_implies_not_booting s /\
  ss_stopped_implies_not_ready s /\
  ss_pending_blocks_stop s.

(** Exact 7 actions of [ServerState.tla] [Next]. *)
Inductive tla_ss_step : ss_state -> ss_state -> Prop :=
| Ss_boot_complete : forall p r,
    tla_ss_step
      (mk_ss_state Lp_booting p r)
      (mk_ss_state Lp_serving p r)
| Ss_start_draining : forall p r,
    tla_ss_step
      (mk_ss_state Lp_serving p r)
      (mk_ss_state Lp_draining p r)
| Ss_stop :
    tla_ss_step
      (mk_ss_state Lp_draining false Rp_not_ready)
      (mk_ss_state Lp_stopped false Rp_not_ready)
| Ss_lazy_appear : forall lc r,
    lc <> Lp_stopped ->
    tla_ss_step
      (mk_ss_state lc false r)
      (mk_ss_state lc true r)
| Ss_lazy_complete : forall lc r,
    tla_ss_step
      (mk_ss_state lc true r)
      (mk_ss_state lc false r)
| Ss_readiness_ready : forall lc p,
    (lc = Lp_serving \/ lc = Lp_draining) ->
    tla_ss_step
      (mk_ss_state lc p Rp_not_ready)
      (mk_ss_state lc p Rp_ready)
| Ss_readiness_not_ready : forall lc p,
    (lc = Lp_serving \/ lc = Lp_draining) ->
    tla_ss_step
      (mk_ss_state lc p Rp_ready)
      (mk_ss_state lc p Rp_not_ready).

Inductive tla_ss_reachable : ss_state -> ss_state -> Prop :=
| Ss_reach_refl : forall s, tla_ss_reachable s s
| Ss_reach_step : forall s1 s2 s3,
    tla_ss_reachable s1 s2 ->
    tla_ss_step s2 s3 ->
    tla_ss_reachable s1 s3.

(** [BugAction] from [ServerState.tla]: sets readiness to [Rp_ready] while
    still in [Lp_booting], violating [ReadyImpliesNotBooting] (I1). *)
Definition bug_ready_while_booting_step (s s' : ss_state) : Prop :=
  ss_lifecycle s = Lp_booting /\
  ss_readiness s = Rp_not_ready /\
  s' = mk_ss_state Lp_booting (ss_lazy_pending s) Rp_ready.

(** * 5. Constructive Closed Theorems (15 total) *)

Ltac solve_nodup :=
  repeat (constructor; [ simpl; intuition discriminate | ]); constructor.

Theorem all_enumerations_complete_and_nodup :
  (forall x, In x all_lifecycle_phases) /\ NoDup all_lifecycle_phases /\
  (forall x, In x all_lifecycle_events) /\ NoDup all_lifecycle_events /\
  (forall x, In x all_readiness_phases) /\ NoDup all_readiness_phases /\
  (forall x, In x all_readiness_events) /\ NoDup all_readiness_events /\
  (forall x, In x all_invariant_violations) /\ NoDup all_invariant_violations /\
  (forall x, In x all_startup_phases) /\ NoDup all_startup_phases.
Proof.
  repeat split.
  - intros []; simpl; auto 10.
  - solve_nodup.
  - intros []; simpl; auto 10.
  - solve_nodup.
  - intros []; simpl; auto 10.
  - solve_nodup.
  - intros []; simpl; auto 10.
  - solve_nodup.
  - intros []; simpl; auto 10.
  - solve_nodup.
  - intros []; simpl; auto 10.
  - solve_nodup.
Qed.

Theorem lifecycle_stopped_absorbing :
  forall ev, lifecycle_apply_event Lp_stopped ev = Lt_ignored Lp_stopped ev.
Proof.
  intros []; reflexivity.
Qed.

Theorem lifecycle_monotone_rank :
  forall p ev, lifecycle_rank p <= lifecycle_rank (lifecycle_apply_event_lossy p ev).
Proof.
  intros [] []; simpl; lia.
Qed.

Theorem lifecycle_applied_iff_exact_3_edges :
  forall cur ev nxt,
    lifecycle_apply_event cur ev = Lt_applied nxt <->
    (cur = Lp_booting /\ ev = Le_boot_complete /\ nxt = Lp_serving) \/
    (cur = Lp_serving /\ ev = Le_start_draining /\ nxt = Lp_draining) \/
    (cur = Lp_draining /\ ev = Le_stop /\ nxt = Lp_stopped).
Proof.
  intros [] [] []; simpl; split; intro H;
    try (inversion H; subst; auto 10);
    try (destruct H as [[H1 [H2 H3]] | [[H1 [H2 H3]] | [H1 [H2 H3]]]];
         discriminate || reflexivity).
Qed.

Theorem readiness_applied_iff_toggle :
  forall cur ev nxt,
    readiness_apply_event cur ev = Rt_applied nxt <->
    (cur = Rp_not_ready /\ ev = Re_set_ready /\ nxt = Rp_ready) \/
    (cur = Rp_ready /\ ev = Re_set_not_ready /\ nxt = Rp_not_ready).
Proof.
  intros [] [] []; simpl; split; intro H;
    try (inversion H; subst; auto 10);
    try (destruct H as [[H1 [H2 H3]] | [H1 [H2 H3]]];
         discriminate || reflexivity).
Qed.

Theorem initial_product_invariants_ok :
  check_product_violations initial_product_core = nil /\
  product_invariants_ok initial_product_core = true.
Proof.
  split; reflexivity.
Qed.

Theorem product_invariants_ok_iff_three_clauses :
  forall s,
    product_invariants_ok s = true <->
    (pc_readiness s = Rp_ready ->
       pc_lifecycle s = Lp_serving \/ pc_lifecycle s = Lp_draining) /\
    (pc_lifecycle s = Lp_stopped -> pc_readiness s = Rp_not_ready) /\
    (pc_has_pending s = true -> pc_lifecycle s <> Lp_stopped).
Proof.
  intros [lc pend rd err].
  destruct lc, pend, rd; simpl; unfold product_invariants_ok; simpl;
    split; intro H;
    try (repeat split; intro Hc; try discriminate; auto);
    try (destruct H as [H1 [H2 H3]];
         first [ exfalso; specialize (H1 eq_refl); destruct H1; discriminate
               | exfalso; specialize (H2 eq_refl); discriminate
               | exfalso; specialize (H3 eq_refl); apply H3; reflexivity
               | reflexivity ]).
Qed.

Lemma validate_product_core_ok :
  forall cand s',
    validate_product_core cand = Csr_ok s' ->
    product_invariants_ok s' = true.
Proof.
  intros cand s' H.
  unfold validate_product_core, product_invariants_ok in *.
  destruct (check_product_violations cand) eqn:Hchk.
  - inversion H; subst; rewrite Hchk; reflexivity.
  - discriminate.
Qed.

Theorem step_lifecycle_preserves_invariants :
  forall s ev s',
    step_lifecycle_core s ev = Csr_ok s' ->
    product_invariants_ok s' = true.
Proof.
  intros s ev s' H.
  eapply validate_product_core_ok; exact H.
Qed.

Theorem step_lazy_preserves_invariants :
  forall s p s',
    step_lazy_core s p = Csr_ok s' ->
    product_invariants_ok s' = true.
Proof.
  intros s p s' H.
  eapply validate_product_core_ok; exact H.
Qed.

Theorem step_readiness_preserves_invariants :
  forall s ev s',
    step_readiness_core s ev = Csr_ok s' ->
    product_invariants_ok s' = true.
Proof.
  intros s ev s' H.
  eapply validate_product_core_ok; exact H.
Qed.

Theorem derive_startup_phase_non_blocking_iff :
  forall s,
    derive_startup_phase s <> Sp_blocking <->
    pc_readiness s = Rp_ready /\
    (pc_lifecycle s = Lp_serving \/ pc_lifecycle s = Lp_draining).
Proof.
  intros [lc pend rd err].
  destruct lc, pend, rd, err; simpl; split; intro H;
    try (exfalso; apply H; reflexivity);
    try (split; [ reflexivity | auto ]);
    try (destruct H as [Hr [Hl | Hl]]; discriminate);
    discriminate.
Qed.

Theorem derive_startup_phase_degraded_and_lazy_iff :
  forall s,
    (derive_startup_phase s = Sp_degraded <->
       pc_lifecycle s = Lp_serving /\
       pc_readiness s = Rp_ready /\
       pc_has_error s = true) /\
    (derive_startup_phase s = Sp_lazy <->
       pc_lifecycle s = Lp_serving /\
       pc_readiness s = Rp_ready /\
       pc_has_error s = false /\
       pc_has_pending s = true).
Proof.
  intros [lc pend rd err]; destruct lc, pend, rd, err; simpl; intuition discriminate.
Qed.

Lemma tla_ss_safety_step :
  forall s1 s2,
    ss_safety_invariant s1 ->
    tla_ss_step s1 s2 ->
    ss_safety_invariant s2.
Proof.
  intros s1 s2 Hinv Hstep.
  inversion Hstep; subst;
    unfold ss_safety_invariant, ss_ready_implies_not_booting,
           ss_stopped_implies_not_ready, ss_pending_blocks_stop in *;
    simpl in *; intuition (subst; discriminate).
Qed.

Theorem tla_ss_safety_invariant :
  forall s,
    tla_ss_reachable init_ss_state s ->
    ss_safety_invariant s.
Proof.
  intros s Hreach.
  remember init_ss_state as s0 eqn:Hs0.
  induction Hreach as [s' | s1 s2 s3 Hreach IH Hstep]; subst.
  - unfold ss_safety_invariant, ss_ready_implies_not_booting,
           ss_stopped_implies_not_ready, ss_pending_blocks_stop, init_ss_state.
    simpl; repeat split; intro H; discriminate.
  - exact (tla_ss_safety_step s2 s3 (IH eq_refl) Hstep).
Qed.

Theorem tla_ss_stopped_forever_and_draining_resolves :
  (forall s s',
     ss_lifecycle s = Lp_stopped ->
     tla_ss_step s s' ->
     ss_lifecycle s' = Lp_stopped) /\
  (forall s,
     tla_ss_reachable init_ss_state s ->
     ss_lifecycle s = Lp_draining ->
     (exists s1, tla_ss_step s s1 /\ ss_lifecycle s1 = Lp_stopped) \/
     (exists s1 s2,
        tla_ss_step s s1 /\ tla_ss_step s1 s2 /\ ss_lifecycle s2 = Lp_stopped) \/
     (exists s1 s2 s3,
        tla_ss_step s s1 /\ tla_ss_step s1 s2 /\ tla_ss_step s2 s3 /\
        ss_lifecycle s3 = Lp_stopped)).
Proof.
  split.
  - intros s s' Hstop Hstep.
    inversion Hstep; subst; simpl in *; subst; try discriminate; reflexivity.
  - intros [lc pend rd] Hreach Hdrain.
    simpl in Hdrain; subst lc.
    destruct pend, rd.
    + (* Draining, pending=true, NotReady -> complete -> stop *)
      right; left.
      exists (mk_ss_state Lp_draining false Rp_not_ready),
             (mk_ss_state Lp_stopped false Rp_not_ready).
      repeat split.
      * exact (Ss_lazy_complete Lp_draining Rp_not_ready).
      * exact Ss_stop.
    + (* Draining, pending=true, Ready -> complete -> not_ready -> stop *)
      right; right.
      exists (mk_ss_state Lp_draining false Rp_ready),
             (mk_ss_state Lp_draining false Rp_not_ready),
             (mk_ss_state Lp_stopped false Rp_not_ready).
      repeat split.
      * exact (Ss_lazy_complete Lp_draining Rp_ready).
      * exact (Ss_readiness_not_ready Lp_draining false (or_intror eq_refl)).
      * exact Ss_stop.
    + (* Draining, pending=false, NotReady -> stop *)
      left.
      exists (mk_ss_state Lp_stopped false Rp_not_ready).
      split; [ exact Ss_stop | reflexivity ].
    + (* Draining, pending=false, Ready -> not_ready -> stop *)
      right; left.
      exists (mk_ss_state Lp_draining false Rp_not_ready),
             (mk_ss_state Lp_stopped false Rp_not_ready).
      repeat split.
      * exact (Ss_readiness_not_ready Lp_draining false (or_intror eq_refl)).
      * exact Ss_stop.
Qed.

Theorem bug_ready_while_booting_violates_i1 :
  exists s_bad,
    bug_ready_while_booting_step init_ss_state s_bad /\
    ~ ss_ready_implies_not_booting s_bad.
Proof.
  exists (mk_ss_state Lp_booting false Rp_ready).
  split.
  - unfold bug_ready_while_booting_step, init_ss_state; simpl; repeat split.
  - unfold ss_ready_implies_not_booting; simpl; intro H.
    destruct (H eq_refl) as [Heq | Heq]; discriminate.
Qed.
