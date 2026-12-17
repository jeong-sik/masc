(** Formally verified laws for MASC [Server_state_product] orthogonal
    composition (Lifecycle x LazyTaskQueue x Readiness) and the
    startup, shutdown, and readiness contracts.

    Scope of extracted OCaml code ([lib/server_state_product_laws/]):
    - Dimension 1 ([lifecycle_phase], [lifecycle_event], [lifecycle_transition],
      [lifecycle_apply_event], [lifecycle_apply_event_lossy])
    - Lazy tasks ([Inventory.may_start], [Inventory.outstanding], [Inventory.remove])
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
    - Server transition system ([ss_state], [init_ss_state],
      [ss_step], [ss_reachable], [bug_ready_while_booting_step])
      proving [SafetyInvariant] (I1 ReadyImpliesNotBooting,
      I2 StoppedImpliesNotReady, I3 PendingBlocksStop), [StoppedIsForever],
      constructive bounded [DrainingResolves] (1..3 steps to [Lp_stopped]),
      and the [BugAction] counterexample violating I1.
    - Unbounded concurrent audit cache installation model proving
      [CacheConsistency] ([ac_install_count s <= 1]) and refuting non-atomic
      [ProbeBug]/[InstallBug].
    - Unbounded concurrent audit append mutex model proving
      [MutexExclusion] ([length (ao_inside s) <= 1 /\ NoDup (ao_inside s)]) and
      refuting [AppendBypass].
    - Unbounded fsync-before-ack model proving
      [Durability] ([acked \subseteq on_disk]) and refuting [AckBeforeFlush].
    - Unbounded request identity model proving shared-token
      fail-closed refusal plus I1 [IdentityBindsToken], I2 [NoSilentRewrite],
      I3 [FailClosedDefault], and I4 [OneIdentityPerRequest], and refuting both
      [SilentRewrite] and mid-flight credential rotation + [LayerRereadsToken]. *)

From Stdlib Require Import Bool List Arith Lia.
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

(** A lazy task is accepted once per inventory. All releases below
    require name equality in the same batch. The caller owns the
    identity of a batch and serializes publication of a new inventory. *)
Module Inventory.
Section Names.
Context {A : Type}.
Variable eqb : A -> A -> bool.
Definition outstanding name (tasks : list A) := existsb (eqb name) tasks.
Fixpoint unique (tasks : list A) :=
  match tasks with
  | [] => true
  | task :: rest => negb (outstanding task rest) && unique rest
  end.

Definition may_start (pending incoming : list A) :=
  match pending with [] => unique incoming | _ :: _ => false end.

Definition remove name (tasks : list A) :=
  filter (fun task => negb (eqb name task)) tasks.

Variable exact : forall x y, eqb x y = true <-> x = y.

Theorem outstanding_iff name tasks :
  outstanding name tasks = true <-> In name tasks.
Proof.
  unfold outstanding. rewrite existsb_exists. split.
  - intros [x [Member Match]]. apply exact in Match. now subst.
  - intro Member. exists name. rewrite exact. auto.
Qed.

Theorem may_start_iff pending incoming :
  may_start pending incoming = true <-> pending = [] /\ NoDup incoming.
Proof.
  destruct pending as [|x xs]; [|split; [discriminate|intros [Eq _]; discriminate]].
  unfold may_start.
  induction incoming as [|x xs IH].
  - split; [intros; split; auto; constructor|reflexivity].
  - simpl. rewrite andb_true_iff, negb_true_iff, IH.
    assert (NotIn : outstanding x xs = false <-> ~ In x xs).
    { rewrite <- outstanding_iff. destruct (outstanding x xs); intuition discriminate. }
    rewrite NotIn. split.
    + intros [Not [Eq ND]]. split; [reflexivity|now constructor].
    + intros [_ ND]. inversion ND; subst. auto.
Qed.

Theorem remove_iff name other tasks :
  In other (remove name tasks) <-> In other tasks /\ name <> other.
Proof.
  unfold remove. rewrite filter_In, negb_true_iff, <- (exact name other).
  destruct (eqb name other); intuition discriminate.
Qed.

Theorem consume_once name tasks :
  outstanding name (remove name tasks) = false.
Proof.
  destruct (outstanding name (remove name tasks)) eqn:Left; [|reflexivity].
  apply outstanding_iff in Left. apply remove_iff in Left. tauto.
Qed.

Theorem remove_commutes a b tasks :
  remove a (remove b tasks) = remove b (remove a tasks).
Proof.
  unfold remove. induction tasks as [|x xs IH]; [reflexivity|].
  simpl. destruct (eqb a x) eqn:Ax, (eqb b x) eqn:Bx; simpl;
    rewrite ?Ax, ?Bx, IH; reflexivity.
Qed.
End Names.
End Inventory.

(** * 4. Proof-only rank and server transitions *)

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

(** Seven server lifecycle actions. *)
Inductive ss_step : ss_state -> ss_state -> Prop :=
| Ss_boot_complete : forall p r,
    ss_step
      (mk_ss_state Lp_booting p r)
      (mk_ss_state Lp_serving p r)
| Ss_start_draining : forall p r,
    ss_step
      (mk_ss_state Lp_serving p r)
      (mk_ss_state Lp_draining p r)
| Ss_stop :
    ss_step
      (mk_ss_state Lp_draining false Rp_not_ready)
      (mk_ss_state Lp_stopped false Rp_not_ready)
| Ss_lazy_appear : forall lc r,
    lc <> Lp_stopped ->
    ss_step
      (mk_ss_state lc false r)
      (mk_ss_state lc true r)
| Ss_lazy_complete : forall lc r,
    ss_step
      (mk_ss_state lc true r)
      (mk_ss_state lc false r)
| Ss_readiness_ready : forall lc p,
    (lc = Lp_serving \/ lc = Lp_draining) ->
    ss_step
      (mk_ss_state lc p Rp_not_ready)
      (mk_ss_state lc p Rp_ready)
| Ss_readiness_not_ready : forall lc p,
    (lc = Lp_serving \/ lc = Lp_draining) ->
    ss_step
      (mk_ss_state lc p Rp_ready)
      (mk_ss_state lc p Rp_not_ready).

Inductive ss_reachable : ss_state -> ss_state -> Prop :=
| Ss_reach_refl : forall s, ss_reachable s s
| Ss_reach_step : forall s1 s2 s3,
    ss_reachable s1 s2 ->
    ss_step s2 s3 ->
    ss_reachable s1 s3.

(** The counterexample sets readiness to [Rp_ready] while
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

Lemma ss_safety_step :
  forall s1 s2,
    ss_safety_invariant s1 ->
    ss_step s1 s2 ->
    ss_safety_invariant s2.
Proof.
  intros s1 s2 Hinv Hstep.
  inversion Hstep; subst;
    unfold ss_safety_invariant, ss_ready_implies_not_booting,
           ss_stopped_implies_not_ready, ss_pending_blocks_stop in *;
    simpl in *; intuition (subst; discriminate).
Qed.

Theorem ss_reachable_safety :
  forall s,
    ss_reachable init_ss_state s ->
    ss_safety_invariant s.
Proof.
  intros s Hreach.
  remember init_ss_state as s0 eqn:Hs0.
  induction Hreach as [s' | s1 s2 s3 Hreach IH Hstep]; subst.
  - unfold ss_safety_invariant, ss_ready_implies_not_booting,
           ss_stopped_implies_not_ready, ss_pending_blocks_stop, init_ss_state.
    simpl; repeat split; intro H; discriminate.
  - exact (ss_safety_step s2 s3 (IH eq_refl) Hstep).
Qed.

Theorem ss_stopped_forever_and_draining_resolves :
  (forall s s',
     ss_lifecycle s = Lp_stopped ->
     ss_step s s' ->
     ss_lifecycle s' = Lp_stopped) /\
  (forall s,
     ss_reachable init_ss_state s ->
     ss_lifecycle s = Lp_draining ->
     (exists s1, ss_step s s1 /\ ss_lifecycle s1 = Lp_stopped) \/
     (exists s1 s2,
        ss_step s s1 /\ ss_step s1 s2 /\ ss_lifecycle s2 = Lp_stopped) \/
     (exists s1 s2 s3,
        ss_step s s1 /\ ss_step s1 s2 /\ ss_step s2 s3 /\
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

(** * 5. Proof-only unbounded concurrent audit cache installation model *)

Inductive audit_cache_pc : Type :=
| Acp_idle
| Acp_probed
| Acp_done.

Record audit_cache_state : Type := mk_audit_cache_state {
  ac_cache : nat;
  ac_next_id : nat;
  ac_install_count : nat;
  ac_pc : nat -> audit_cache_pc
}.

Definition update_nat_fn {A : Type} (f : nat -> A) (k : nat) (v : A) : nat -> A :=
  fun x => if Nat.eqb x k then v else f x.

Definition init_audit_cache_state : audit_cache_state :=
  mk_audit_cache_state 0 1 0 (fun _ => Acp_idle).

Inductive audit_cache_step : audit_cache_state -> audit_cache_state -> Prop :=
| Ac_probe_and_install_hit : forall s f,
    ac_pc s f = Acp_idle ->
    ac_cache s <> 0 ->
    audit_cache_step s
      (mk_audit_cache_state
         (ac_cache s) (ac_next_id s) (ac_install_count s)
         (update_nat_fn (ac_pc s) f Acp_done))
| Ac_probe_and_install_miss : forall s f,
    ac_pc s f = Acp_idle ->
    ac_cache s = 0 ->
    audit_cache_step s
      (mk_audit_cache_state
         (ac_next_id s) (S (ac_next_id s)) (S (ac_install_count s))
         (update_nat_fn (ac_pc s) f Acp_done)).

Inductive audit_cache_reachable : audit_cache_state -> audit_cache_state -> Prop :=
| Ac_reach_refl : forall s, audit_cache_reachable s s
| Ac_reach_step : forall s1 s2 s3,
    audit_cache_reachable s1 s2 ->
    audit_cache_step s2 s3 ->
    audit_cache_reachable s1 s3.

Inductive audit_cache_buggy_step : audit_cache_state -> audit_cache_state -> Prop :=
| Ac_bug_clean : forall s s',
    audit_cache_step s s' ->
    audit_cache_buggy_step s s'
| Ac_probe_bug : forall s f,
    ac_pc s f = Acp_idle ->
    ac_cache s = 0 ->
    audit_cache_buggy_step s
      (mk_audit_cache_state
         (ac_cache s) (ac_next_id s) (ac_install_count s)
         (update_nat_fn (ac_pc s) f Acp_probed))
| Ac_install_bug : forall s f,
    ac_pc s f = Acp_probed ->
    audit_cache_buggy_step s
      (mk_audit_cache_state
         (ac_next_id s) (S (ac_next_id s)) (S (ac_install_count s))
         (update_nat_fn (ac_pc s) f Acp_done)).

Inductive audit_cache_buggy_reachable : audit_cache_state -> audit_cache_state -> Prop :=
| Acb_reach_refl : forall s, audit_cache_buggy_reachable s s
| Acb_reach_step : forall s1 s2 s3,
    audit_cache_buggy_reachable s1 s2 ->
    audit_cache_buggy_step s2 s3 ->
    audit_cache_buggy_reachable s1 s3.

Definition ac_coupled_inv (s : audit_cache_state) : Prop :=
  ac_install_count s <= 1 /\
  ac_next_id s >= 1 /\
  (ac_install_count s = 0 -> ac_cache s = 0) /\
  (ac_install_count s = 1 -> ac_cache s >= 1).

Theorem audit_cache_consistency :
  forall s,
    audit_cache_reachable init_audit_cache_state s ->
    ac_install_count s <= 1.
Proof.
  assert (Hinv : forall s,
    audit_cache_reachable init_audit_cache_state s -> ac_coupled_inv s).
  { intros s Hreach.
    remember init_audit_cache_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold ac_coupled_inv, init_audit_cache_state; simpl.
      split; [lia | split; [lia | split; intro H; lia]].
    - specialize (IH eq_refl).
      destruct IH as [Hle [Hnext [Hz Ho]]].
      inversion Hstep as [sh fh Hidle Hnz | sm fm Hidle Hz_c]; subst; unfold ac_coupled_inv; simpl.
      + split; [exact Hle | split; [exact Hnext | split; [exact Hz | exact Ho]]].
      + assert (Hic0 : ac_install_count s2 = 0).
        { assert (ac_install_count s2 = 0 \/ ac_install_count s2 = 1) as [Hc0 | Hc1] by lia.
          - exact Hc0.
          - specialize (Ho Hc1); lia. }
        rewrite Hic0.
        split; [lia | split; [lia | split; intro Hc; lia]]. }
  intros s Hreach.
  exact (proj1 (Hinv s Hreach)).
Qed.

Theorem bug_audit_cache_non_atomic_violates_consistency :
  exists s_bad,
    audit_cache_buggy_reachable init_audit_cache_state s_bad /\
    ~ (ac_install_count s_bad <= 1).
Proof.
  set (s1 := mk_audit_cache_state 0 1 0
               (update_nat_fn (ac_pc init_audit_cache_state) 0 Acp_probed)).
  set (s2 := mk_audit_cache_state 0 1 0
               (update_nat_fn (ac_pc s1) 1 Acp_probed)).
  set (s3 := mk_audit_cache_state 1 2 1
               (update_nat_fn (ac_pc s2) 0 Acp_done)).
  set (s4 := mk_audit_cache_state 2 3 2
               (update_nat_fn (ac_pc s3) 1 Acp_done)).
  exists s4.
  split.
  - eapply Acb_reach_step.
    + eapply Acb_reach_step.
      * eapply Acb_reach_step.
        -- eapply Acb_reach_step.
           ++ apply Acb_reach_refl.
           ++ apply (Ac_probe_bug init_audit_cache_state 0); reflexivity.
        -- apply (Ac_probe_bug s1 1); reflexivity.
      * apply (Ac_install_bug s2 0); reflexivity.
    + apply (Ac_install_bug s3 1); reflexivity.
  - simpl; lia.
Qed.

(** * 6. Proof-only unbounded concurrent audit append mutex model *)

Inductive audit_append_pc : Type :=
| Aap_idle
| Aap_holding
| Aap_done.

Record audit_append_state : Type := mk_audit_append_state {
  ao_mu_held : bool;
  ao_inside : list nat;
  ao_log_len : nat;
  ao_pc : nat -> audit_append_pc
}.

Definition init_audit_append_state : audit_append_state :=
  mk_audit_append_state false [] 0 (fun _ => Aap_idle).

Inductive audit_append_step : audit_append_state -> audit_append_state -> Prop :=
| Ao_acquire : forall s f,
    ao_pc s f = Aap_idle ->
    ao_mu_held s = false ->
    audit_append_step s
      (mk_audit_append_state
         true (f :: ao_inside s) (ao_log_len s)
         (update_nat_fn (ao_pc s) f Aap_holding))
| Ao_release_and_append : forall s f,
    ao_pc s f = Aap_holding ->
    audit_append_step s
      (mk_audit_append_state
         false (remove Nat.eq_dec f (ao_inside s)) (S (ao_log_len s))
         (update_nat_fn (ao_pc s) f Aap_done)).

Inductive audit_append_reachable : audit_append_state -> audit_append_state -> Prop :=
| Ao_reach_refl : forall s, audit_append_reachable s s
| Ao_reach_step : forall s1 s2 s3,
    audit_append_reachable s1 s2 ->
    audit_append_step s2 s3 ->
    audit_append_reachable s1 s3.

Inductive audit_append_buggy_step : audit_append_state -> audit_append_state -> Prop :=
| Ao_bug_clean : forall s s',
    audit_append_step s s' ->
    audit_append_buggy_step s s'
| Ao_append_bypass : forall s f,
    ao_pc s f = Aap_idle ->
    audit_append_buggy_step s
      (mk_audit_append_state
         (ao_mu_held s) (f :: ao_inside s) (ao_log_len s)
         (update_nat_fn (ao_pc s) f Aap_holding)).

Definition ao_coupled_inv (s : audit_append_state) : Prop :=
  (ao_mu_held s = false /\ ao_inside s = [] /\
   forall g, ao_pc s g <> Aap_holding) \/
  (exists holder,
     ao_mu_held s = true /\ ao_inside s = [holder] /\
     ao_pc s holder = Aap_holding /\
     forall g, g <> holder -> ao_pc s g <> Aap_holding).

Theorem audit_append_mutex_exclusion :
  forall s,
    audit_append_reachable init_audit_append_state s ->
    length (ao_inside s) <= 1 /\ NoDup (ao_inside s).
Proof.
  assert (Hinv : forall s,
    audit_append_reachable init_audit_append_state s -> ao_coupled_inv s).
  { intros s Hreach.
    remember init_audit_append_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - left; unfold init_audit_append_state; simpl.
      split; [reflexivity | split; [reflexivity | intros g Hc; discriminate]].
    - specialize (IH eq_refl).
      inversion Hstep as [s_a f Hidle Hfree | s_r f Hhold]; subst.
      + destruct IH as [[_ [Hin Hnone]] | [holder [Hmu _]]]; [| congruence].
        right; exists f; rewrite Hin; unfold update_nat_fn; simpl.
        split; [reflexivity | split; [reflexivity | split]].
        * rewrite Nat.eqb_refl; reflexivity.
        * intros g Hne.
          destruct (Nat.eqb g f) eqn:Heq.
          -- apply Nat.eqb_eq in Heq; contradiction.
          -- exact (Hnone g).
      + destruct IH as [[_ [_ Hnone]] | [holder [Hmu [Hin [Hh Hother]]]]].
        * exfalso; exact (Hnone f Hhold).
        * assert (Hf : f = holder).
          { destruct (Nat.eq_dec f holder) as [Heq | Hne]; [exact Heq |].
            exfalso; exact (Hother f Hne Hhold). }
          subst f.
          left; rewrite Hin; unfold update_nat_fn; simpl.
          destruct (Nat.eq_dec holder holder) as [_ | Hne]; [| contradiction].
          split; [reflexivity | split; [reflexivity |]].
          intros g.
          destruct (Nat.eqb g holder) eqn:Heq.
          -- intro Hc; discriminate.
          -- apply Nat.eqb_neq in Heq; exact (Hother g Heq). }
  intros s Hreach.
  destruct (Hinv s Hreach) as [[_ [Hin _]] | [holder [_ [Hin _]]]];
    rewrite Hin; simpl.
  - split; [lia | constructor].
  - split; [lia | constructor; [simpl; tauto | constructor]].
Qed.

Theorem bug_audit_append_bypass_violates_mutex :
  exists s1 s_bad,
    audit_append_buggy_step init_audit_append_state s1 /\
    audit_append_buggy_step s1 s_bad /\
    ~ (length (ao_inside s_bad) <= 1).
Proof.
  set (s1 := mk_audit_append_state true [0] 0
               (update_nat_fn (ao_pc init_audit_append_state) 0 Aap_holding)).
  set (s_bad := mk_audit_append_state true [1; 0] 0
                  (update_nat_fn (ao_pc s1) 1 Aap_holding)).
  exists s1, s_bad.
  split.
  - apply Ao_bug_clean.
    apply (Ao_acquire init_audit_append_state 0); reflexivity.
  - split.
    + apply (Ao_append_bypass s1 1); reflexivity.
    + simpl; lia.
Qed.

(** * 7. Proof-only unbounded fsync-before-ack model *)

Inductive audit_durable_pc : Type :=
| Adp_idle
| Adp_buffered
| Adp_flushed
| Adp_acked.

Record audit_durable_state : Type := mk_audit_durable_state {
  ad_on_disk : list nat;
  ad_acked : list nat;
  ad_next_id : nat;
  ad_fiber_entry : nat -> nat;
  ad_pc : nat -> audit_durable_pc
}.

Definition init_audit_durable_state : audit_durable_state :=
  mk_audit_durable_state [] [] 1 (fun _ => 0) (fun _ => Adp_idle).

Inductive audit_durable_step : audit_durable_state -> audit_durable_state -> Prop :=
| Ad_start : forall s f,
    ad_pc s f = Adp_idle ->
    audit_durable_step s
      (mk_audit_durable_state
         (ad_on_disk s) (ad_acked s) (S (ad_next_id s))
         (update_nat_fn (ad_fiber_entry s) f (ad_next_id s))
         (update_nat_fn (ad_pc s) f Adp_buffered))
| Ad_flush : forall s f,
    ad_pc s f = Adp_buffered ->
    audit_durable_step s
      (mk_audit_durable_state
         (ad_fiber_entry s f :: ad_on_disk s) (ad_acked s) (ad_next_id s)
         (ad_fiber_entry s)
         (update_nat_fn (ad_pc s) f Adp_flushed))
| Ad_ack : forall s f,
    ad_pc s f = Adp_flushed ->
    audit_durable_step s
      (mk_audit_durable_state
         (ad_on_disk s) (ad_fiber_entry s f :: ad_acked s) (ad_next_id s)
         (ad_fiber_entry s)
         (update_nat_fn (ad_pc s) f Adp_acked)).

Inductive audit_durable_reachable : audit_durable_state -> audit_durable_state -> Prop :=
| Ad_reach_refl : forall s, audit_durable_reachable s s
| Ad_reach_step : forall s1 s2 s3,
    audit_durable_reachable s1 s2 ->
    audit_durable_step s2 s3 ->
    audit_durable_reachable s1 s3.

Inductive audit_durable_buggy_step : audit_durable_state -> audit_durable_state -> Prop :=
| Ad_bug_clean : forall s s',
    audit_durable_step s s' ->
    audit_durable_buggy_step s s'
| Ad_ack_before_flush : forall s f,
    ad_pc s f = Adp_buffered ->
    audit_durable_buggy_step s
      (mk_audit_durable_state
         (ad_on_disk s) (ad_fiber_entry s f :: ad_acked s) (ad_next_id s)
         (ad_fiber_entry s)
         (update_nat_fn (ad_pc s) f Adp_acked)).

Theorem audit_durable_before_ack :
  forall s,
    audit_durable_reachable init_audit_durable_state s ->
    forall e, In e (ad_acked s) -> In e (ad_on_disk s).
Proof.
  assert (Hinv : forall s,
    audit_durable_reachable init_audit_durable_state s ->
    (forall e, In e (ad_acked s) -> In e (ad_on_disk s)) /\
    (forall f, ad_pc s f = Adp_flushed -> In (ad_fiber_entry s f) (ad_on_disk s))).
  { intros s Hreach.
    remember init_audit_durable_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold init_audit_durable_state; simpl.
      split; [intros e H; exact H | intros f H; discriminate].
    - destruct (IH eq_refl) as [Hsub Hfl].
      inversion Hstep as [st ft Hidle | sf ff Hbuf | sa fa Hflushed]; subst;
        unfold update_nat_fn; simpl.
      + split; [exact Hsub |].
        intros g.
        destruct (Nat.eqb g ft) eqn:Heq; [intro Hc; discriminate | exact (Hfl g)].
      + split.
        * intros e He; right; exact (Hsub e He).
        * intros g.
          destruct (Nat.eqb g ff) eqn:Heq.
          -- apply Nat.eqb_eq in Heq; subst g; intros _; left; reflexivity.
          -- intro Hg; right; exact (Hfl g Hg).
      + split.
        * intros e [Heq | Hin].
          -- subst e; exact (Hfl fa Hflushed).
          -- exact (Hsub e Hin).
        * intros g.
          destruct (Nat.eqb g fa) eqn:Heq; [intro Hc; discriminate | exact (Hfl g)]. }
  intros s Hreach.
  exact (proj1 (Hinv s Hreach)).
Qed.

Theorem bug_audit_ack_before_flush_violates_durability :
  exists s1 s_bad,
    audit_durable_buggy_step init_audit_durable_state s1 /\
    audit_durable_buggy_step s1 s_bad /\
    exists e, In e (ad_acked s_bad) /\ ~ In e (ad_on_disk s_bad).
Proof.
  set (s1 := mk_audit_durable_state [] [] 2
               (update_nat_fn (ad_fiber_entry init_audit_durable_state) 0 1)
               (update_nat_fn (ad_pc init_audit_durable_state) 0 Adp_buffered)).
  set (s_bad := mk_audit_durable_state [] [1] 2
                  (ad_fiber_entry s1)
                  (update_nat_fn (ad_pc s1) 0 Adp_acked)).
  exists s1, s_bad.
  split.
  - apply Ad_bug_clean.
    apply (Ad_start init_audit_durable_state 0); reflexivity.
  - split.
    + apply (Ad_ack_before_flush s1 0); reflexivity.
    + exists 1; simpl; split; [left; reflexivity | tauto].
Qed.

(** * 8. Proof-only unbounded request identity model *)

Definition auth_dashboard_agent : nat := 0.

Inductive auth_decision : Type :=
| Ad_pending
| Ad_allow
| Ad_deny.

Inductive auth_layer_seen : Type :=
| Als_unread
| Als_seen (who : option nat).

Fixpoint owners_of_token (creds : list (nat * nat)) (t : nat) : list nat :=
  match creds with
  | [] => []
  | (a, t') :: rest =>
    let tail := owners_of_token rest t in
    if Nat.eqb t' t then
      if existsb (Nat.eqb a) tail then tail else a :: tail
    else tail
  end.

Definition identify_in (creds : list (nat * nat)) (tok : option nat) : option nat :=
  match tok with
  | None => None
  | Some t =>
    match owners_of_token creds t with
    | [a] => Some a
    | [] | _ :: _ :: _ => None
    end
  end.

Definition replace_agent_cred
    (creds : list (nat * nat)) (a : nat) (new_tok : option nat) : list (nat * nat) :=
  let kept := filter (fun p => negb (Nat.eqb (fst p) a)) creds in
  match new_tok with
  | None => kept
  | Some t => (a, t) :: kept
  end.

Record auth_fsm_state : Type := mk_auth_fsm_state {
  af_credentials : list (nat * nat);
  af_door_credentials : list (nat * nat);
  af_request_token : option nat;
  af_resolved_agent : option nat;
  af_decision : auth_decision;
  af_seen : nat -> auth_layer_seen
}.

Definition init_auth_credentials : list (nat * nat) :=
  [ (1, 1); (2, 2); (auth_dashboard_agent, 3) ].

Definition init_auth_fsm_state : auth_fsm_state :=
  mk_auth_fsm_state
    init_auth_credentials
    init_auth_credentials
    None
    None
    Ad_pending
    (fun _ => Als_unread).

Inductive auth_fsm_step : auth_fsm_state -> auth_fsm_state -> Prop :=
| Af_receive_request : forall s tok,
    af_decision s = Ad_pending ->
    af_resolved_agent s = None ->
    auth_fsm_step s
      (mk_auth_fsm_state
         (af_credentials s)
         (af_credentials s)
         tok
         (identify_in (af_credentials s) tok)
         Ad_pending
         (af_seen s))
| Af_decide_policy : forall s,
    af_decision s = Ad_pending ->
    af_request_token s <> None ->
    auth_fsm_step s
      (mk_auth_fsm_state
         (af_credentials s)
         (af_door_credentials s)
         (af_request_token s)
         (af_resolved_agent s)
         (match af_resolved_agent s with
          | None => Ad_deny
          | Some _ => Ad_allow
          end)
         (af_seen s))
| Af_layer_reads_door : forall s l,
    af_decision s = Ad_allow ->
    af_seen s l = Als_unread ->
    auth_fsm_step s
      (mk_auth_fsm_state
         (af_credentials s)
         (af_door_credentials s)
         (af_request_token s)
         (af_resolved_agent s)
         Ad_allow
         (update_nat_fn (af_seen s) l (Als_seen (af_resolved_agent s))))
| Af_replace_credential : forall s a new_tok,
    auth_fsm_step s
      (mk_auth_fsm_state
         (replace_agent_cred (af_credentials s) a new_tok)
         (af_door_credentials s)
         (af_request_token s)
         (af_resolved_agent s)
         (af_decision s)
         (af_seen s))
| Af_reset : forall s,
    (af_decision s = Ad_allow \/ af_decision s = Ad_deny) ->
    auth_fsm_step s
      (mk_auth_fsm_state
         (af_credentials s)
         (af_credentials s)
         None
         None
         Ad_pending
         (fun _ => Als_unread))
| Af_done : forall s,
    (af_decision s = Ad_allow \/ af_decision s = Ad_deny) ->
    auth_fsm_step s s.

Inductive auth_fsm_reachable : auth_fsm_state -> auth_fsm_state -> Prop :=
| Af_reach_refl : forall s, auth_fsm_reachable s s
| Af_reach_step : forall s1 s2 s3,
    auth_fsm_reachable s1 s2 ->
    auth_fsm_step s2 s3 ->
    auth_fsm_reachable s1 s3.

Inductive auth_fsm_silent_rewrite_step : auth_fsm_state -> auth_fsm_state -> Prop :=
| Af_sr_clean : forall s s',
    auth_fsm_step s s' ->
    auth_fsm_silent_rewrite_step s s'
| Af_silent_rewrite : forall s,
    af_decision s = Ad_pending ->
    af_resolved_agent s = None ->
    af_request_token s <> None ->
    auth_fsm_silent_rewrite_step s
      (mk_auth_fsm_state
         (af_credentials s)
         (af_door_credentials s)
         (af_request_token s)
         (Some auth_dashboard_agent)
         Ad_pending
         (af_seen s)).

Inductive auth_fsm_reread_step : auth_fsm_state -> auth_fsm_state -> Prop :=
| Af_rr_clean : forall s s',
    auth_fsm_step s s' ->
    auth_fsm_reread_step s s'
| Af_layer_rereads_token : forall s l,
    af_decision s = Ad_allow ->
    af_seen s l = Als_unread ->
    auth_fsm_reread_step s
      (mk_auth_fsm_state
         (af_credentials s)
         (af_door_credentials s)
         (af_request_token s)
         (af_resolved_agent s)
         Ad_allow
         (update_nat_fn (af_seen s) l
            (Als_seen (identify_in (af_credentials s) (af_request_token s))))).

Definition af_identity_binds_token (s : auth_fsm_state) : Prop :=
  forall a,
    af_resolved_agent s = Some a ->
    exists t, af_request_token s = Some t /\ In (a, t) (af_door_credentials s).

Definition af_no_silent_rewrite (s : auth_fsm_state) : Prop :=
  forall a,
    af_resolved_agent s = Some a ->
    identify_in (af_door_credentials s) (af_request_token s) = Some a.

Definition af_fail_closed_default (s : auth_fsm_state) : Prop :=
  af_request_token s = None ->
  af_decision s = Ad_pending \/ af_decision s = Ad_deny.

Definition af_one_identity_per_request (s : auth_fsm_state) : Prop :=
  forall l who,
    af_seen s l = Als_seen who ->
    who = af_resolved_agent s.

Definition af_safety_invariant (s : auth_fsm_state) : Prop :=
  af_identity_binds_token s /\
  af_no_silent_rewrite s /\
  af_fail_closed_default s /\
  af_one_identity_per_request s.

Lemma owners_of_token_iff :
  forall creds t a,
    In a (owners_of_token creds t) <-> In (a, t) creds.
Proof.
  induction creds as [| [a0 t0] rest IH]; intros t a; simpl.
  - tauto.
  - destruct (Nat.eqb t0 t) eqn:Ht.
    + apply Nat.eqb_eq in Ht; subst t0.
      destruct (existsb (Nat.eqb a0) (owners_of_token rest t)) eqn:Hex.
      * split.
        -- intro Hin; right; exact (proj1 (IH t a) Hin).
        -- intros [Heq | Hin].
           ++ inversion Heq; subst a0.
              apply existsb_exists in Hex.
              destruct Hex as [x [Hx Heqx]].
              apply Nat.eqb_eq in Heqx; subst x; exact Hx.
           ++ exact (proj2 (IH t a) Hin).
      * simpl; split.
        -- intros [Heq | Hin]; [subst a0; left; reflexivity | right; exact (proj1 (IH t a) Hin)].
        -- intros [Heq | Hin]; [inversion Heq; left; reflexivity | right; exact (proj2 (IH t a) Hin)].
    + apply Nat.eqb_neq in Ht.
      split.
      * intro Hin; right; exact (proj1 (IH t a) Hin).
      * intros [Heq | Hin]; [inversion Heq; contradiction | exact (proj2 (IH t a) Hin)].
Qed.

Lemma identify_in_shared_token_none :
  forall creds t a1 a2,
    a1 <> a2 ->
    In (a1, t) creds ->
    In (a2, t) creds ->
    identify_in creds (Some t) = None.
Proof.
  intros creds t a1 a2 Hne Hin1 Hin2.
  apply (proj2 (owners_of_token_iff creds t a1)) in Hin1.
  apply (proj2 (owners_of_token_iff creds t a2)) in Hin2.
  unfold identify_in.
  destruct (owners_of_token creds t) as [| x [| y ys]].
  - inversion Hin1.
  - simpl in Hin1, Hin2.
    destruct Hin1 as [Hx1 | []]; destruct Hin2 as [Hx2 | []].
    subst; contradiction.
  - reflexivity.
Qed.

Theorem auth_identity_fsm_safety :
  (forall creds t a1 a2,
     a1 <> a2 -> In (a1, t) creds -> In (a2, t) creds ->
     identify_in creds (Some t) = None) /\
  (forall s,
     auth_fsm_reachable init_auth_fsm_state s ->
     af_safety_invariant s).
Proof.
  split; [exact identify_in_shared_token_none |].
  assert (Hinv : forall s,
    auth_fsm_reachable init_auth_fsm_state s ->
    af_safety_invariant s /\
    (af_decision s = Ad_pending -> forall l, af_seen s l = Als_unread)).
  { intros s Hreach.
    remember init_auth_fsm_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold af_safety_invariant, af_identity_binds_token, af_no_silent_rewrite,
             af_fail_closed_default, af_one_identity_per_request, init_auth_fsm_state; simpl.
      split.
      + split; [intros a H; discriminate |
        split; [intros a H; discriminate |
        split; [intros _; left; reflexivity |
                intros l who H; discriminate]]].
      + intros _ l; reflexivity.
    - destruct (IH eq_refl) as [[Hi1 [Hi2 [Hi3 Hi4]]] Hpend].
      inversion Hstep as [sr tok Hdp Hrn | sp Hdp Htn | sl l Hda Hlu | sc a nt | sres Hfin | sdone Hfin];
        subst;
        unfold af_safety_invariant, af_identity_binds_token, af_no_silent_rewrite,
               af_fail_closed_default, af_one_identity_per_request in *; simpl.
      + (* Af_receive_request *)
        split.
        * split.
          -- intros a Hid.
             destruct tok as [t |] eqn:Htok; [| simpl in Hid; discriminate].
             exists t; split; [reflexivity |].
             unfold identify_in in Hid.
             destruct (owners_of_token (af_credentials s2) t) as [| x [| y ys]] eqn:Hown;
               try discriminate.
             inversion Hid; subst x.
             apply (proj1 (owners_of_token_iff (af_credentials s2) t a)).
             rewrite Hown; left; reflexivity.
          -- split; [intros a Hid; exact Hid | split].
             ++ intros _; left; reflexivity.
             ++ intros l who Hs.
                pose proof (Hpend Hdp l) as Hunr.
                congruence.
        * intros _ l; exact (Hpend Hdp l).
      + (* Af_decide_policy *)
        split.
        * split; [exact Hi1 | split; [exact Hi2 | split; [| exact Hi4]]].
          intro Htok; contradiction.
        * destruct (af_resolved_agent s2); intro Hc; discriminate.
      + (* Af_layer_reads_door *)
        split.
        * split; [exact Hi1 | split; [exact Hi2 | split]].
          -- intro Htok.
             destruct (Hi3 Htok) as [Hp | Hd]; congruence.
          -- intros l0 who.
             unfold update_nat_fn.
             destruct (Nat.eqb l0 l) eqn:Heq.
             ++ intro Hs; inversion Hs; reflexivity.
             ++ exact (Hi4 l0 who).
        * intro Hc; discriminate.
      + (* Af_replace_credential *)
        split; [split; [exact Hi1 | split; [exact Hi2 | split; [exact Hi3 | exact Hi4]]] | exact Hpend].
      + (* Af_reset *)
        split.
        * split; [intros a Hc; discriminate |
          split; [intros a Hc; discriminate |
          split; [intros _; left; reflexivity |
                  intros l who Hc; discriminate]]].
        * intros _ l; reflexivity.
      + (* Af_done *)
        split; [split; [exact Hi1 | split; [exact Hi2 | split; [exact Hi3 | exact Hi4]]] | exact Hpend]. }
  intros s Hreach.
  exact (proj1 (Hinv s Hreach)).
Qed.

Theorem bug_auth_silent_rewrite_and_reread_violate_safety :
  (exists s1 s_bad,
     auth_fsm_silent_rewrite_step init_auth_fsm_state s1 /\
     auth_fsm_silent_rewrite_step s1 s_bad /\
     ~ af_identity_binds_token s_bad /\
     ~ af_no_silent_rewrite s_bad) /\
  (exists s1 s2 s3 s_bad,
     auth_fsm_reread_step init_auth_fsm_state s1 /\
     auth_fsm_reread_step s1 s2 /\
     auth_fsm_reread_step s2 s3 /\
     auth_fsm_reread_step s3 s_bad /\
     ~ af_one_identity_per_request s_bad).
Proof.
  split.
  - set (s1 := mk_auth_fsm_state
                 init_auth_credentials init_auth_credentials
                 (Some 99) None Ad_pending (fun _ => Als_unread)).
    set (s_bad := mk_auth_fsm_state
                    init_auth_credentials init_auth_credentials
                    (Some 99) (Some auth_dashboard_agent) Ad_pending (fun _ => Als_unread)).
    exists s1, s_bad.
    split; [apply Af_sr_clean; exact (Af_receive_request init_auth_fsm_state (Some 99) eq_refl eq_refl) |].
    split; [apply Af_silent_rewrite; [reflexivity | reflexivity | discriminate] |].
    split.
    + unfold af_identity_binds_token; simpl; intro H.
      destruct (H auth_dashboard_agent eq_refl) as [t [Ht Hin]].
      inversion Ht; subst t.
      simpl in Hin.
      destruct Hin as [H1 | [H2 | [H3 | []]]]; [inversion H1 | inversion H2 | inversion H3].
    + unfold af_no_silent_rewrite; simpl; intro H.
      specialize (H auth_dashboard_agent eq_refl); discriminate.
  - set (s1 := mk_auth_fsm_state
                 init_auth_credentials init_auth_credentials
                 (Some 1) (Some 1) Ad_pending (fun _ => Als_unread)).
    set (s2 := mk_auth_fsm_state
                 init_auth_credentials init_auth_credentials
                 (Some 1) (Some 1) Ad_allow (fun _ => Als_unread)).
    set (s3 := mk_auth_fsm_state
                 (replace_agent_cred init_auth_credentials 1 None)
                 init_auth_credentials
                 (Some 1) (Some 1) Ad_allow (fun _ => Als_unread)).
    set (s_bad := mk_auth_fsm_state
                    (replace_agent_cred init_auth_credentials 1 None)
                    init_auth_credentials
                    (Some 1) (Some 1) Ad_allow
                    (update_nat_fn (fun _ => Als_unread) 0 (Als_seen None))).
    exists s1, s2, s3, s_bad.
    split; [apply Af_rr_clean; exact (Af_receive_request init_auth_fsm_state (Some 1) eq_refl eq_refl) |].
    split; [apply Af_rr_clean; apply (Af_decide_policy s1 eq_refl); discriminate |].
    split; [apply Af_rr_clean; exact (Af_replace_credential s2 1 None) |].
    split; [exact (Af_layer_rereads_token s3 0 eq_refl eq_refl) |].
    unfold af_one_identity_per_request; simpl; intro H.
    specialize (H 0 None eq_refl); discriminate.
Qed.
