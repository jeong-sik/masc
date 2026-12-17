(** Formally verified laws for MASC runtime switch, pool, cache, lock, stream,
    and slot concurrency boundaries.

    Scope of extracted OCaml code ([lib/runtime_concurrency_laws/]):
    - Fiber-local turn-switch vs root-switch resolution ([Eio_context.get_switch_opt]):
      [switch_resolution], [all_switch_resolutions], [resolve_switch_source],
      and lazy [resolve_switch_lazy]
    - Dashboard cache claim-holder and unfinished stale-restore matrix
      ([Dashboard_cache]): [claim_holder], [claim_actor], [holder_of_actor],
      [try_claim_holder], [abandon_decision], [decide_owner_abandon],
      [stale_origin], polymorphic [unfinished_kind], polymorphic
      [stale_restore_action], [decide_stale_restore], [claim_at], [claim_raised],
      [settle_slot], and [check_wait]

    Proof-only unbounded models (not extracted):
    1. Global switch-swap hierarchy and concurrent server-fork race refutation
    2. Fiber-local turn-switch binding and server-binding leak refutation
    3. HTTP connection pool single-owner lifecycle and double-release refutation
    4. Cooperative drain yield and spin-without-yield starvation refutation
    5. Dashboard cache SWR slot lifecycle and background-cancel zombie refutation
    6. Per-path mutex table pruning and unguarded prune duplicate-mutex refutation
    7. JSON body serialization/transmission integrity and truncation refutation
    8. Non-blocking SSE broadcast fanout and blocking-push stall refutation
    9. FIFO single-slot scheduler and timeout-without-release stuck refutation
    10. Cache claim contention, abandonment, settlement and owner progress *)

From Stdlib Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Extracted Cores: Eio_context Switch Resolution & Dashboard_cache Laws *)

Inductive switch_resolution : Type :=
| Sr_turn_switch
| Sr_root_switch
| Sr_no_switch.

Definition all_switch_resolutions : list switch_resolution :=
  [ Sr_turn_switch; Sr_root_switch; Sr_no_switch ].

Definition resolve_switch_source
    (has_turn_binding : bool) (has_live_root : bool) : switch_resolution :=
  match has_turn_binding with
  | true => Sr_turn_switch
  | false =>
    match has_live_root with
    | true => Sr_root_switch
    | false => Sr_no_switch
    end
  end.

Definition resolve_switch_lazy {A : Type}
    (from_fiber : option A) (read_root : unit -> option A) : option A :=
  match from_fiber with
  | Some sw => Some sw
  | None => read_root tt
  end.

(** A local turn owns its lifetime even while it closes. The fallback
    reads the server switch and its domain from one binding. A worker
    must never inspect or fork into a foreign root. *)
Definition fork_switch {A : Type} (live : A -> bool) (turn : option A)
    (root : unit -> option (bool * A)) : option A :=
  let local := fun _ : unit =>
    match root tt with
    | Some (true, sw) => Some sw
    | Some (false, _) | None => None
    end in
  match resolve_switch_lazy turn local with
  | Some sw => if live sw then Some sw else None
  | None => None
  end.

Theorem fork_switch_iff {A : Type} live turn root (sw : A) :
  fork_switch live turn root = Some sw <->
  live sw = true /\ (turn = Some sw \/ (turn = None /\ root tt = Some (true,sw))).
Proof.
  unfold fork_switch, resolve_switch_lazy.
  destruct turn as [t|].
  - destruct (live t) eqn:L; intuition congruence.
  - destruct (root tt) as [[[|] r]|]; try (intuition congruence).
    destruct (live r) eqn:L; intuition congruence.
Qed.

Inductive claim_holder : Type :=
| Ch_unclaimed
| Ch_owner_job
| Ch_waiting_job
| Ch_abandoned.

Definition all_claim_holders : list claim_holder :=
  [ Ch_unclaimed; Ch_owner_job; Ch_waiting_job; Ch_abandoned ].

Inductive claim_actor : Type :=
| Ca_owner
| Ca_waiter.

Definition all_claim_actors : list claim_actor :=
  [ Ca_owner; Ca_waiter ].

Definition holder_of_actor (actor : claim_actor) : claim_holder :=
  match actor with
  | Ca_owner => Ch_owner_job
  | Ca_waiter => Ch_waiting_job
  end.

Definition try_claim_holder
    (cur : claim_holder) (actor : claim_actor) : option claim_holder :=
  match cur with
  | Ch_unclaimed => Some (holder_of_actor actor)
  | Ch_owner_job => None
  | Ch_waiting_job => None
  | Ch_abandoned => None
  end.

Inductive abandon_decision : Type :=
| Ad_abandoned_and_clear
| Ad_keep_for_runner.

Definition all_abandon_decisions : list abandon_decision :=
  [ Ad_abandoned_and_clear; Ad_keep_for_runner ].

Definition decide_owner_abandon (cur : claim_holder) : abandon_decision :=
  match cur with
  | Ch_unclaimed => Ad_abandoned_and_clear
  | Ch_owner_job => Ad_keep_for_runner
  | Ch_waiting_job => Ad_keep_for_runner
  | Ch_abandoned => Ad_keep_for_runner
  end.

Inductive stale_origin : Type :=
| So_seeded
| So_computed
| So_timeout.

Definition all_stale_origins : list stale_origin :=
  [ So_seeded; So_computed; So_timeout ].

#[universes(template=no)]
Inductive unfinished_kind (A : Type) : Type :=
| Uk_gave_up
| Uk_timed_out (payload : A)
| Uk_raised.
Arguments Uk_gave_up {A}.
Arguments Uk_timed_out {A} payload.
Arguments Uk_raised {A}.

Definition all_unfinished_unit : list (unfinished_kind unit) :=
  [ Uk_gave_up; Uk_timed_out tt; Uk_raised ].

#[universes(template=no)]
Inductive stale_restore_action (A : Type) : Type :=
| Sra_keep_with_backoff
| Sra_replace_with_timeout (payload : A)
| Sra_expire_immediately.
Arguments Sra_keep_with_backoff {A}.
Arguments Sra_replace_with_timeout {A} payload.
Arguments Sra_expire_immediately {A}.

Definition all_stale_restore_unit : list (stale_restore_action unit) :=
  [ Sra_keep_with_backoff; Sra_replace_with_timeout tt; Sra_expire_immediately ].

Definition decide_stale_restore {A : Type}
    (origin : stale_origin) (unfinished : unfinished_kind A)
  : stale_restore_action A :=
  match origin with
  | So_computed => Sra_keep_with_backoff
  | So_timeout => Sra_keep_with_backoff
  | So_seeded =>
    match unfinished with
    | Uk_gave_up => Sra_keep_with_backoff
    | Uk_timed_out payload => Sra_replace_with_timeout payload
    | Uk_raised => Sra_expire_immediately
    end
  end.

Theorem all_enumerations_complete_and_nodup :
  (forall x, In x all_switch_resolutions) /\ NoDup all_switch_resolutions /\
  (forall x, In x all_claim_holders) /\ NoDup all_claim_holders /\
  (forall x, In x all_claim_actors) /\ NoDup all_claim_actors /\
  (forall x, In x all_abandon_decisions) /\ NoDup all_abandon_decisions /\
  (forall x, In x all_stale_origins) /\ NoDup all_stale_origins /\
  (forall x : unfinished_kind unit, In x all_unfinished_unit) /\ NoDup all_unfinished_unit /\
  (forall x : stale_restore_action unit, In x all_stale_restore_unit) /\ NoDup all_stale_restore_unit.
Proof.
  repeat split.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros [| [] |]; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros [| [] |]; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
Qed.

Theorem resolve_switch_laws :
  (forall tb lr,
     resolve_switch_source tb lr = Sr_turn_switch <-> tb = true) /\
  (forall lr,
     resolve_switch_source false lr <> Sr_turn_switch) /\
  (forall A (sw : A) (read_root : unit -> option A),
     resolve_switch_lazy (Some sw) read_root = Some sw) /\
  (forall A (read_root : unit -> option A),
     resolve_switch_lazy None read_root = read_root tt).
Proof.
  split; [| split; [| split]].
  - intros [] []; simpl; split; intro H; try reflexivity; discriminate.
  - intros []; simpl; discriminate.
  - intros; reflexivity.
  - intros; reflexivity.
Qed.

Theorem claim_holder_single_winner_and_abandon_safe :
  (forall cur actor next,
     try_claim_holder cur actor = Some next <->
     cur = Ch_unclaimed /\ next = holder_of_actor actor) /\
  (forall a1 a2 h1,
     try_claim_holder Ch_unclaimed a1 = Some h1 ->
     try_claim_holder h1 a2 = None /\
     decide_owner_abandon h1 = Ad_keep_for_runner).
Proof.
  split.
  - intros [] [] next; simpl; split; intro H.
    + inversion H; split; reflexivity.
    + destruct H as [_ Heq]; subst; reflexivity.
    + inversion H; split; reflexivity.
    + destruct H as [_ Heq]; subst; reflexivity.
    + discriminate.
    + destruct H as [Hc _]; discriminate.
    + discriminate.
    + destruct H as [Hc _]; discriminate.
    + discriminate.
    + destruct H as [Hc _]; discriminate.
    + discriminate.
    + destruct H as [Hc _]; discriminate.
    + discriminate.
    + destruct H as [Hc _]; discriminate.
    + discriminate.
    + destruct H as [Hc _]; discriminate.
  - intros [] [] h1 H; simpl in H; inversion H; subst; simpl; split; reflexivity.
Qed.

Theorem decide_stale_restore_laws :
  (forall A (origin : stale_origin) (unfinished : unfinished_kind A),
     decide_stale_restore origin unfinished = Sra_expire_immediately <->
     origin = So_seeded /\ unfinished = Uk_raised) /\
  (forall A (origin : stale_origin) (unfinished : unfinished_kind A) (p : A),
     decide_stale_restore origin unfinished = Sra_replace_with_timeout p <->
     origin = So_seeded /\ unfinished = Uk_timed_out p) /\
  (forall A (unfinished : unfinished_kind A),
     decide_stale_restore So_computed unfinished = Sra_keep_with_backoff /\
     decide_stale_restore So_timeout unfinished = Sra_keep_with_backoff).
Proof.
  split; [| split].
  - intros A [] []; simpl; split; intro H;
      try (split; reflexivity); try discriminate;
      destruct H as [Ho Hu]; discriminate.
  - intros A [] [] p; simpl; split; intro H;
      try (inversion H; subst; split; reflexivity);
      try discriminate;
      destruct H as [Ho Hu]; try discriminate; inversion Hu; subst; reflexivity.
  - intros A []; simpl; split; reflexivity.
Qed.

(** * 2. Proof-Only Models — Switch Hierarchy and HTTP Pool Lifecycle *)

Definition update_nat {A : Type} (f : nat -> A) (k : nat) (v : A) : nat -> A :=
  fun x => if Nat.eqb x k then v else f x.

Inductive sw_id : Type := Sw_root | Sw_turn.
Inductive sw_liveness : Type := Sw_alive | Sw_closed.
Inductive fiber_role : Type := Role_server | Role_keeper.
Inductive sw_turn_phase : Type := Stp_idle | Stp_in_turn.
Inductive sw_binding : Type := Sb_none | Sb_turn.

Record sw_resource : Type := mk_sw_resource {
  sr_id : nat;
  sr_role : fiber_role;
  sr_attached : sw_id;
  sr_released : bool
}.

Definition release_turn_resources (rs : list sw_resource) : list sw_resource :=
  map (fun r =>
    match sr_attached r with
    | Sw_turn => mk_sw_resource (sr_id r) (sr_role r) Sw_turn true
    | Sw_root => r
    end) rs.

Definition release_resource_id (id : nat) (rs : list sw_resource) : list sw_resource :=
  map (fun r =>
    if Nat.eqb (sr_id r) id then
      mk_sw_resource (sr_id r) (sr_role r) (sr_attached r) true
    else r) rs.

(** ** 2a. Global switch-swap hierarchy model *)

Record ksh_state : Type := mk_ksh_state {
  ksh_root_state : sw_liveness;
  ksh_turn_state : sw_liveness;
  ksh_current_sw : sw_id;
  ksh_turn_phase : sw_turn_phase;
  ksh_turns_used : nat;
  ksh_resources : list sw_resource
}.

Definition ksh_sw_state (s : ksh_state) (id : sw_id) : sw_liveness :=
  match id with
  | Sw_root => ksh_root_state s
  | Sw_turn => ksh_turn_state s
  end.

Definition init_ksh_state : ksh_state :=
  mk_ksh_state Sw_alive Sw_closed Sw_root Stp_idle 0 [].

Inductive ksh_step : ksh_state -> ksh_state -> Prop :=
| Ksh_server_fork : forall s,
    ksh_turn_phase s = Stp_idle ->
    ksh_step s
      (mk_ksh_state (ksh_root_state s) (ksh_turn_state s) (ksh_current_sw s)
         (ksh_turn_phase s) (ksh_turns_used s)
         (mk_sw_resource (length (ksh_resources s)) Role_server (ksh_current_sw s) false
          :: ksh_resources s))
| Ksh_keeper_start_turn : forall s,
    ksh_turn_phase s = Stp_idle ->
    ksh_step s
      (mk_ksh_state (ksh_root_state s) Sw_alive Sw_turn
         Stp_in_turn (ksh_turns_used s) (ksh_resources s))
| Ksh_keeper_fork : forall s,
    ksh_turn_phase s = Stp_in_turn ->
    ksh_step s
      (mk_ksh_state (ksh_root_state s) (ksh_turn_state s) (ksh_current_sw s)
         (ksh_turn_phase s) (ksh_turns_used s)
         (mk_sw_resource (length (ksh_resources s)) Role_keeper (ksh_current_sw s) false
          :: ksh_resources s))
| Ksh_keeper_end_turn : forall s,
    ksh_turn_phase s = Stp_in_turn ->
    ksh_step s
      (mk_ksh_state (ksh_root_state s) Sw_closed Sw_root
         Stp_idle (S (ksh_turns_used s))
         (release_turn_resources (ksh_resources s)))
| Ksh_resource_release : forall s id,
    ksh_step s
      (mk_ksh_state (ksh_root_state s) (ksh_turn_state s) (ksh_current_sw s)
         (ksh_turn_phase s) (ksh_turns_used s)
         (release_resource_id id (ksh_resources s))).

Inductive ksh_reachable : ksh_state -> ksh_state -> Prop :=
| Ksh_refl : forall s, ksh_reachable s s
| Ksh_trans : forall s1 s2 s3, ksh_reachable s1 s2 -> ksh_step s2 s3 -> ksh_reachable s1 s3.

Inductive ksh_buggy_step : ksh_state -> ksh_state -> Prop :=
| Ksh_bug_clean : forall s s', ksh_step s s' -> ksh_buggy_step s s'
| Ksh_server_fork_during_turn : forall s,
    ksh_turn_phase s = Stp_in_turn ->
    ksh_buggy_step s
      (mk_ksh_state (ksh_root_state s) (ksh_turn_state s) (ksh_current_sw s)
         Stp_in_turn (ksh_turns_used s)
         (mk_sw_resource (length (ksh_resources s)) Role_server (ksh_current_sw s) false
          :: ksh_resources s)).

Definition ksh_safety (s : ksh_state) : Prop :=
  (forall r, In r (ksh_resources s) -> sr_role r = Role_server -> sr_attached r = Sw_root) /\
  (forall r, In r (ksh_resources s) -> sr_released r = false -> ksh_sw_state s (sr_attached r) = Sw_alive).

Theorem ksh_safety_invariant :
  forall s, ksh_reachable init_ksh_state s -> ksh_safety s.
Proof.
  assert (Hinv : forall s,
    ksh_reachable init_ksh_state s ->
    ksh_safety s /\
    ksh_root_state s = Sw_alive /\
    (ksh_turn_phase s = Stp_idle -> ksh_current_sw s = Sw_root) /\
    (ksh_turn_phase s = Stp_in_turn -> ksh_turn_state s = Sw_alive)).
  { intros s Hreach.
    remember init_ksh_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold ksh_safety, init_ksh_state; simpl.
      split; [split; intros r [] | split; [reflexivity | split; [intros _; reflexivity | intro Hc; discriminate]]].
    - destruct (IH eq_refl) as [[Hsroot Hlive] [Hralive [Hidle Hturn]]].
      inversion Hstep; subst; unfold ksh_safety in *; simpl.
      + split.
        * split.
          -- intros r [Heq | Hin] Hr; [subst r; simpl; exact (Hidle H) | exact (Hsroot r Hin Hr)].
          -- intros r [Heq | Hin] Hrel; [subst r; rewrite (Hidle H); simpl; exact Hralive | exact (Hlive r Hin Hrel)].
        * split; [exact Hralive | split; [exact Hidle | exact Hturn]].
      + split.
        * split; [exact Hsroot |].
          intros r Hin Hrel.
          destruct (sr_attached r) eqn:Hatt; simpl; [exact Hralive | reflexivity].
        * split; [exact Hralive | split; [intro Hc; discriminate | intros _; reflexivity]].
      + split.
        * split.
          -- intros r [Heq | Hin] Hr; [subst r; simpl in Hr; discriminate | exact (Hsroot r Hin Hr)].
          -- intros r [Heq | Hin] Hrel.
             ++ subst r; simpl in *.
                destruct (ksh_current_sw s2); simpl; [exact Hralive | exact (Hturn H)].
             ++ exact (Hlive r Hin Hrel).
        * split; [exact Hralive | split; [exact Hidle | exact Hturn]].
      + split.
        * split.
          -- intros r Hin Hr.
             unfold release_turn_resources in Hin.
             apply in_map_iff in Hin.
             destruct Hin as [r0 [Heq Hin0]].
             destruct (sr_attached r0) eqn:Hatt; subst r; simpl in *;
               [exact Hatt |
                pose proof (Hsroot r0 Hin0 Hr) as Hc; congruence].
          -- intros r Hin Hrel.
             unfold release_turn_resources in Hin.
             apply in_map_iff in Hin.
             destruct Hin as [r0 [Heq Hin0]].
             destruct (sr_attached r0) eqn:Hatt; subst r; simpl in *;
               [rewrite Hatt; simpl; exact Hralive | discriminate].
        * split; [exact Hralive | split; [intros _; reflexivity | intro Hc; discriminate]].
      + split.
        * split.
          -- intros r Hin Hr.
             unfold release_resource_id in Hin; apply in_map_iff in Hin.
             destruct Hin as [r0 [Heq Hin0]].
             destruct (Nat.eqb (sr_id r0) id); subst r; simpl in *; exact (Hsroot r0 Hin0 Hr).
          -- intros r Hin Hrel.
             unfold release_resource_id in Hin; apply in_map_iff in Hin.
             destruct Hin as [r0 [Heq Hin0]].
             destruct (Nat.eqb (sr_id r0) id); subst r; simpl in *;
               [discriminate | exact (Hlive r0 Hin0 Hrel)].
        * split; [exact Hralive | split; [exact Hidle | exact Hturn]]. }
  intros s Hreach; exact (proj1 (Hinv s Hreach)).
Qed.

Theorem bug_ksh_server_fork_during_turn_violates_safety :
  exists s1 s_bad,
    ksh_buggy_step init_ksh_state s1 /\
    ksh_buggy_step s1 s_bad /\
    ~ ksh_safety s_bad.
Proof.
  set (s1 := mk_ksh_state Sw_alive Sw_alive Sw_turn Stp_in_turn 0 []).
  set (s_bad := mk_ksh_state Sw_alive Sw_alive Sw_turn Stp_in_turn 0
                  [mk_sw_resource 0 Role_server Sw_turn false]).
  exists s1, s_bad.
  split; [apply Ksh_bug_clean; exact (Ksh_keeper_start_turn init_ksh_state eq_refl) |].
  split; [exact (Ksh_server_fork_during_turn s1 eq_refl) |].
  unfold ksh_safety; simpl; intros [Hsroot _].
  specialize (Hsroot (mk_sw_resource 0 Role_server Sw_turn false) (or_introl eq_refl) eq_refl).
  discriminate.
Qed.

(** ** 2b. Fiber-local turn-switch binding model *)

Record kfls_state : Type := mk_kfls_state {
  kf_root_state : sw_liveness;
  kf_turn_state : sw_liveness;
  kf_atomic : sw_id;
  kf_keeper_binding : sw_binding;
  kf_server_binding : sw_binding;
  kf_turn_phase : sw_turn_phase;
  kf_turns_used : nat;
  kf_resources : list sw_resource
}.

Definition kf_resolve_switch (atomic : sw_id) (b : sw_binding) : sw_id :=
  match b with
  | Sb_none => atomic
  | Sb_turn => Sw_turn
  end.

Definition kf_sw_state (s : kfls_state) (id : sw_id) : sw_liveness :=
  match id with
  | Sw_root => kf_root_state s
  | Sw_turn => kf_turn_state s
  end.

Definition init_kfls_state : kfls_state :=
  mk_kfls_state Sw_alive Sw_closed Sw_root Sb_none Sb_none Stp_idle 0 [].

Inductive kfls_step : kfls_state -> kfls_state -> Prop :=
| Kfls_server_fork : forall s,
    kfls_step s
      (mk_kfls_state (kf_root_state s) (kf_turn_state s) (kf_atomic s)
         (kf_keeper_binding s) (kf_server_binding s) (kf_turn_phase s) (kf_turns_used s)
         (mk_sw_resource (length (kf_resources s)) Role_server
            (kf_resolve_switch (kf_atomic s) (kf_server_binding s)) false
          :: kf_resources s))
| Kfls_keeper_start_turn : forall s,
    kf_turn_phase s = Stp_idle ->
    kfls_step s
      (mk_kfls_state (kf_root_state s) Sw_alive (kf_atomic s)
         Sb_turn (kf_server_binding s) Stp_in_turn (kf_turns_used s) (kf_resources s))
| Kfls_keeper_fork : forall s,
    kf_turn_phase s = Stp_in_turn ->
    kfls_step s
      (mk_kfls_state (kf_root_state s) (kf_turn_state s) (kf_atomic s)
         (kf_keeper_binding s) (kf_server_binding s) (kf_turn_phase s) (kf_turns_used s)
         (mk_sw_resource (length (kf_resources s)) Role_keeper
            (kf_resolve_switch (kf_atomic s) (kf_keeper_binding s)) false
          :: kf_resources s))
| Kfls_keeper_end_turn : forall s,
    kf_turn_phase s = Stp_in_turn ->
    kfls_step s
      (mk_kfls_state (kf_root_state s) Sw_closed (kf_atomic s)
         Sb_none (kf_server_binding s) Stp_idle (S (kf_turns_used s))
         (release_turn_resources (kf_resources s)))
| Kfls_resource_release : forall s id,
    kfls_step s
      (mk_kfls_state (kf_root_state s) (kf_turn_state s) (kf_atomic s)
         (kf_keeper_binding s) (kf_server_binding s) (kf_turn_phase s) (kf_turns_used s)
         (release_resource_id id (kf_resources s)))
| Kfls_server_fork_during_turn : forall s,
    kf_turn_phase s = Stp_in_turn ->
    kfls_step s
      (mk_kfls_state (kf_root_state s) (kf_turn_state s) (kf_atomic s)
         (kf_keeper_binding s) (kf_server_binding s) (kf_turn_phase s) (kf_turns_used s)
         (mk_sw_resource (length (kf_resources s)) Role_server
            (kf_resolve_switch (kf_atomic s) (kf_server_binding s)) false
          :: kf_resources s)).

Inductive kfls_reachable : kfls_state -> kfls_state -> Prop :=
| Kfls_refl : forall s, kfls_reachable s s
| Kfls_trans : forall s1 s2 s3, kfls_reachable s1 s2 -> kfls_step s2 s3 -> kfls_reachable s1 s3.

Inductive kfls_buggy_step : kfls_state -> kfls_state -> Prop :=
| Kfls_bug_clean : forall s s', kfls_step s s' -> kfls_buggy_step s s'
| Kfls_server_binding_leak : forall s,
    kf_turn_phase s = Stp_in_turn ->
    kf_server_binding s = Sb_none ->
    kfls_buggy_step s
      (mk_kfls_state (kf_root_state s) (kf_turn_state s) (kf_atomic s)
         (kf_keeper_binding s) Sb_turn Stp_in_turn (kf_turns_used s) (kf_resources s)).

Definition kfls_safety (s : kfls_state) : Prop :=
  kf_server_binding s = Sb_none /\
  kf_atomic s = Sw_root /\
  (forall r, In r (kf_resources s) -> sr_role r = Role_server -> sr_attached r = Sw_root) /\
  (forall r, In r (kf_resources s) -> sr_released r = false -> kf_sw_state s (sr_attached r) = Sw_alive).

Theorem kfls_safety_under_server_fork_race :
  forall s, kfls_reachable init_kfls_state s -> kfls_safety s.
Proof.
  assert (Hinv : forall s,
    kfls_reachable init_kfls_state s ->
    kfls_safety s /\
    kf_root_state s = Sw_alive /\
    (kf_turn_phase s = Stp_in_turn -> kf_turn_state s = Sw_alive)).
  { intros s Hreach.
    remember init_kfls_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold kfls_safety, init_kfls_state; simpl.
      split.
      + split; [reflexivity | split; [reflexivity | split; intros r []]].
      + split; [reflexivity | intro Hc; discriminate].
    - destruct (IH eq_refl) as [[Hsb [Hat [Hsroot Hlive]]] [Hralive Hturn]].
      inversion Hstep; subst; unfold kfls_safety in *; simpl.
      + rewrite Hsb, Hat; simpl.
        split.
        * split; [reflexivity | split; [reflexivity | split]].
          -- intros r [Heq | Hin] Hr; [subst r; reflexivity | exact (Hsroot r Hin Hr)].
          -- intros r [Heq | Hin] Hrel; [subst r; simpl; exact Hralive | exact (Hlive r Hin Hrel)].
        * split; [exact Hralive | exact Hturn].
      + split.
        * split; [exact Hsb | split; [exact Hat | split; [exact Hsroot |]]].
          intros r Hin Hrel; destruct (sr_attached r); simpl; [exact Hralive | reflexivity].
        * split; [exact Hralive | intros _; reflexivity].
      + split.
        * split; [exact Hsb | split; [exact Hat | split]].
          -- intros r [Heq | Hin] Hr; [subst r; simpl in Hr; discriminate | exact (Hsroot r Hin Hr)].
          -- intros r [Heq | Hin] Hrel.
             ++ subst r; simpl in *.
                destruct (kf_keeper_binding s2); rewrite ?Hat; simpl; [exact Hralive | exact (Hturn H)].
             ++ exact (Hlive r Hin Hrel).
        * split; [exact Hralive | exact Hturn].
      + split.
        * split; [exact Hsb | split; [exact Hat | split]].
          -- intros r Hin Hr.
             unfold release_turn_resources in Hin; apply in_map_iff in Hin.
             destruct Hin as [r0 [Heq Hin0]].
             destruct (sr_attached r0) eqn:Hatt; subst r; simpl in *;
               [exact Hatt |
                pose proof (Hsroot r0 Hin0 Hr) as Hc; congruence].
          -- intros r Hin Hrel.
             unfold release_turn_resources in Hin; apply in_map_iff in Hin.
             destruct Hin as [r0 [Heq Hin0]].
             destruct (sr_attached r0) eqn:Hatt; subst r; simpl in *;
               [rewrite Hatt; simpl; exact Hralive | discriminate].
        * split; [exact Hralive | intro Hc; discriminate].
      + split.
        * split; [exact Hsb | split; [exact Hat | split]].
          -- intros r Hin Hr.
             unfold release_resource_id in Hin; apply in_map_iff in Hin.
             destruct Hin as [r0 [Heq Hin0]].
             destruct (Nat.eqb (sr_id r0) id); subst r; simpl in *; exact (Hsroot r0 Hin0 Hr).
          -- intros r Hin Hrel.
             unfold release_resource_id in Hin; apply in_map_iff in Hin.
             destruct Hin as [r0 [Heq Hin0]].
             destruct (Nat.eqb (sr_id r0) id); subst r; simpl in *;
               [discriminate | exact (Hlive r0 Hin0 Hrel)].
        * split; [exact Hralive | exact Hturn].
      + rewrite Hsb, Hat; simpl.
        split.
        * split; [reflexivity | split; [reflexivity | split]].
          -- intros r [Heq | Hin] Hr; [subst r; reflexivity | exact (Hsroot r Hin Hr)].
          -- intros r [Heq | Hin] Hrel; [subst r; simpl; exact Hralive | exact (Hlive r Hin Hrel)].
        * split; [exact Hralive | exact Hturn]. }
  intros s Hreach; exact (proj1 (Hinv s Hreach)).
Qed.

Theorem bug_kfls_server_binding_leak_violates_safety :
  exists s1 s2 s_bad,
    kfls_buggy_step init_kfls_state s1 /\
    kfls_buggy_step s1 s2 /\
    kfls_buggy_step s2 s_bad /\
    ~ (forall r, In r (kf_resources s_bad) -> sr_role r = Role_server -> sr_attached r = Sw_root).
Proof.
  set (s1 := mk_kfls_state Sw_alive Sw_alive Sw_root Sb_turn Sb_none Stp_in_turn 0 []).
  set (s2 := mk_kfls_state Sw_alive Sw_alive Sw_root Sb_turn Sb_turn Stp_in_turn 0 []).
  set (s_bad := mk_kfls_state Sw_alive Sw_alive Sw_root Sb_turn Sb_turn Stp_in_turn 0
                  [mk_sw_resource 0 Role_server Sw_turn false]).
  exists s1, s2, s_bad.
  split; [apply Kfls_bug_clean; exact (Kfls_keeper_start_turn init_kfls_state eq_refl) |].
  split; [exact (Kfls_server_binding_leak s1 eq_refl eq_refl) |].
  split; [apply Kfls_bug_clean; exact (Kfls_server_fork_during_turn s2 eq_refl) |].
  simpl; intro H.
  specialize (H (mk_sw_resource 0 Role_server Sw_turn false) (or_introl eq_refl) eq_refl).
  discriminate.
Qed.

(** ** 2c. HTTP connection pool single-owner lifecycle model (Eio #244) *)

Inductive pool_conn_state : Type :=
| Pc_fresh
| Pc_idle
| Pc_in_flight
| Pc_closed.

Record pool_state : Type := mk_pool_state {
  ps_conns : nat -> pool_conn_state;
  ps_requests_done : nat;
  ps_close_count : nat -> nat
}.

Definition init_pool_state : pool_state :=
  mk_pool_state (fun _ => Pc_closed) 0 (fun _ => 0).

Inductive pool_step : pool_state -> pool_state -> Prop :=
| Pool_create_fresh : forall s c,
    ps_conns s c = Pc_closed ->
    pool_step s
      (mk_pool_state
         (update_nat (ps_conns s) c Pc_fresh)
         (ps_requests_done s)
         (update_nat (ps_close_count s) c 0))
| Pool_start_request : forall s c,
    (ps_conns s c = Pc_fresh \/ ps_conns s c = Pc_idle) ->
    pool_step s
      (mk_pool_state
         (update_nat (ps_conns s) c Pc_in_flight)
         (S (ps_requests_done s))
         (ps_close_count s))
| Pool_release_to_idle : forall s c,
    ps_conns s c = Pc_in_flight ->
    pool_step s
      (mk_pool_state
         (update_nat (ps_conns s) c Pc_idle)
         (ps_requests_done s)
         (ps_close_count s))
| Pool_release_and_close : forall s c,
    ps_conns s c = Pc_in_flight ->
    pool_step s
      (mk_pool_state
         (update_nat (ps_conns s) c Pc_closed)
         (ps_requests_done s)
         (update_nat (ps_close_count s) c (S (ps_close_count s c))))
| Pool_evict_idle : forall s c,
    ps_conns s c = Pc_idle ->
    pool_step s
      (mk_pool_state
         (update_nat (ps_conns s) c Pc_closed)
         (ps_requests_done s)
         (update_nat (ps_close_count s) c (S (ps_close_count s c)))).

Inductive pool_reachable : pool_state -> pool_state -> Prop :=
| Pool_refl : forall s, pool_reachable s s
| Pool_trans : forall s1 s2 s3, pool_reachable s1 s2 -> pool_step s2 s3 -> pool_reachable s1 s3.

Inductive pool_buggy_step : pool_state -> pool_state -> Prop :=
| Pool_bug_clean : forall s s', pool_step s s' -> pool_buggy_step s s'
| Pool_naive_double_release : forall s c,
    ps_conns s c = Pc_closed ->
    ps_close_count s c >= 1 ->
    pool_buggy_step s
      (mk_pool_state
         (ps_conns s)
         (ps_requests_done s)
         (update_nat (ps_close_count s) c (S (ps_close_count s c)))).

Theorem pool_no_double_close :
  forall s,
    pool_reachable init_pool_state s ->
    forall c, ps_close_count s c <= 1 /\
              (ps_conns s c <> Pc_closed -> ps_close_count s c = 0).
Proof.
  intros s Hreach.
  remember init_pool_state as s0 eqn:Hs0.
  induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
  - intro c; unfold init_pool_state; simpl; split; [lia | intro Hc; contradiction].
  - specialize (IH eq_refl).
    inversion Hstep as [sc c Hcl | ss c Hfi | sri c Hinf | src c Hinf | sei c Hid];
      subst; intro k; unfold update_nat; simpl;
      destruct (Nat.eqb k c) eqn:Heq.
    + split; [lia | intros _; reflexivity].
    + exact (IH k).
    + apply Nat.eqb_eq in Heq; subst k.
      destruct (IH c) as [Hle Hz].
      assert (Hc0 : ps_close_count s2 c = 0) by (apply Hz; destruct Hfi; congruence).
      rewrite Hc0; split; [lia | intros _; reflexivity].
    + exact (IH k).
    + apply Nat.eqb_eq in Heq; subst k.
      destruct (IH c) as [Hle Hz].
      assert (Hc0 : ps_close_count s2 c = 0) by (apply Hz; congruence).
      rewrite Hc0; split; [lia | intros _; reflexivity].
    + exact (IH k).
    + apply Nat.eqb_eq in Heq; subst k.
      destruct (IH c) as [_ Hz].
      assert (Hc0 : ps_close_count s2 c = 0) by (apply Hz; congruence).
      rewrite Hc0; split; [lia | intro Hc; contradiction].
    + exact (IH k).
    + apply Nat.eqb_eq in Heq; subst k.
      destruct (IH c) as [_ Hz].
      assert (Hc0 : ps_close_count s2 c = 0) by (apply Hz; congruence).
      rewrite Hc0; split; [lia | intro Hc; contradiction].
    + exact (IH k).
Qed.

Theorem bug_pool_naive_double_release_violates_no_double_close :
  exists s1 s2 s3 s_bad,
    pool_buggy_step init_pool_state s1 /\
    pool_buggy_step s1 s2 /\
    pool_buggy_step s2 s3 /\
    pool_buggy_step s3 s_bad /\
    ~ (ps_close_count s_bad 0 <= 1).
Proof.
  set (s1 := mk_pool_state (update_nat (ps_conns init_pool_state) 0 Pc_fresh) 0
               (update_nat (ps_close_count init_pool_state) 0 0)).
  set (s2 := mk_pool_state (update_nat (ps_conns s1) 0 Pc_in_flight) 1 (ps_close_count s1)).
  set (s3 := mk_pool_state (update_nat (ps_conns s2) 0 Pc_closed) 1
               (update_nat (ps_close_count s2) 0 1)).
  set (s_bad := mk_pool_state (ps_conns s3) 1
                  (update_nat (ps_close_count s3) 0 2)).
  exists s1, s2, s3, s_bad.
  split; [apply Pool_bug_clean; exact (Pool_create_fresh init_pool_state 0 eq_refl) |].
  split; [apply Pool_bug_clean; exact (Pool_start_request s1 0 (or_introl eq_refl)) |].
  split; [apply Pool_bug_clean; exact (Pool_release_and_close s2 0 eq_refl) |].
  split; [apply (Pool_naive_double_release s3 0 eq_refl); unfold s3, update_nat; simpl; lia |].
  unfold s_bad, update_nat; simpl; lia.
Qed.

(** * 3. Proof-Only Models — Runtime Concurrency Invariants *)

(** ** 3a. Cooperative drain yield model *)

Inductive drain_phase : Type := Dp_running | Dp_yielded.

Record drain_state_rec : Type := mk_drain_state {
  ds_phase : drain_phase;
  ds_co_progress : nat;
  ds_iters : nat
}.

Definition init_drain_state : drain_state_rec := mk_drain_state Dp_running 0 0.

Inductive drain_clean_step (target : nat) : drain_state_rec -> drain_state_rec -> Prop :=
| Dc_iter_and_yield : forall s,
    ds_phase s = Dp_running ->
    drain_clean_step target s (mk_drain_state Dp_yielded (ds_co_progress s) (S (ds_iters s)))
| Dc_resume : forall s,
    ds_phase s = Dp_yielded ->
    ds_co_progress s > 0 ->
    drain_clean_step target s (mk_drain_state Dp_running (ds_co_progress s) (ds_iters s))
| Dc_cofiber_step : forall s,
    ds_phase s = Dp_yielded ->
    ds_co_progress s < target ->
    drain_clean_step target s (mk_drain_state Dp_yielded (S (ds_co_progress s)) (ds_iters s))
| Dc_cofiber_done : forall s,
    ds_co_progress s = target ->
    drain_clean_step target s s.

Inductive drain_clean_reachable (target : nat) : drain_state_rec -> drain_state_rec -> Prop :=
| Dc_refl : forall s, drain_clean_reachable target s s
| Dc_trans : forall s1 s2 s3,
    drain_clean_reachable target s1 s2 -> drain_clean_step target s2 s3 ->
    drain_clean_reachable target s1 s3.

Inductive drain_buggy_step (target : nat) : drain_state_rec -> drain_state_rec -> Prop :=
| Db_spin_no_yield : forall s,
    ds_phase s = Dp_running ->
    drain_buggy_step target s (mk_drain_state Dp_running (ds_co_progress s) (S (ds_iters s)))
| Db_cofiber_step : forall s,
    ds_phase s = Dp_yielded ->
    ds_co_progress s < target ->
    drain_buggy_step target s (mk_drain_state Dp_yielded (S (ds_co_progress s)) (ds_iters s))
| Db_cofiber_done : forall s,
    ds_co_progress s = target ->
    drain_buggy_step target s s.

Inductive drain_buggy_reachable (target : nat) : drain_state_rec -> drain_state_rec -> Prop :=
| Db_refl : forall s, drain_buggy_reachable target s s
| Db_trans : forall s1 s2 s3,
    drain_buggy_reachable target s1 s2 -> drain_buggy_step target s2 s3 ->
    drain_buggy_reachable target s1 s3.

Theorem cooperative_drain_no_starvation :
  forall target safety_bound s,
    safety_bound >= 1 ->
    drain_clean_reachable target init_drain_state s ->
    ~ (ds_iters s > safety_bound /\ ds_co_progress s = 0).
Proof.
  assert (Hinv : forall target s,
    drain_clean_reachable target init_drain_state s ->
    ds_co_progress s = 0 ->
    (ds_phase s = Dp_running /\ ds_iters s = 0) \/
    (ds_phase s = Dp_yielded /\ ds_iters s = 1)).
  { intros target s Hreach.
    remember init_drain_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - intros _; left; split; reflexivity.
    - specialize (IH eq_refl).
      inversion Hstep; subst; simpl; intro Hz.
      + destruct (IH Hz) as [[_ Hi] | [Hp _]]; [right; rewrite Hi; split; reflexivity | congruence].
      + lia.
      + lia.
      + exact (IH Hz). }
  intros target safety_bound s Hb Hreach [Hgt Hz].
  destruct (Hinv target s Hreach Hz) as [[_ Hi] | [_ Hi]]; lia.
Qed.

Theorem bug_cooperative_drain_spin_violates_no_starvation :
  forall target safety_bound,
    exists s_bad,
      drain_buggy_reachable target init_drain_state s_bad /\
      ds_iters s_bad > safety_bound /\
      ds_co_progress s_bad = 0.
Proof.
  intros target safety_bound.
  exists (mk_drain_state Dp_running 0 (S safety_bound)).
  assert (Hreach : forall n,
    drain_buggy_reachable target init_drain_state (mk_drain_state Dp_running 0 n)).
  { induction n as [| n IH].
    - exact (Db_refl target init_drain_state).
    - eapply Db_trans; [exact IH | exact (Db_spin_no_yield target (mk_drain_state Dp_running 0 n) eq_refl)]. }
  split; [exact (Hreach (S safety_bound)) | simpl; split; lia].
Qed.

(** ** 3b. Dashboard cache SWR slot lifecycle model *)

Inductive dcs_slot : Type :=
| Dcs_absent
| Dcs_fresh
| Dcs_stale
| Dcs_expired
| Dcs_computing_fg
| Dcs_computing_bg
| Dcs_computing_zombie.

Record dcs_state : Type := mk_dcs_state {
  dcs_cur_slot : dcs_slot;
  dcs_active_fibers : nat;
  dcs_stale_reads : nat
}.

Definition init_dcs_state : dcs_state := mk_dcs_state Dcs_absent 0 0.

Inductive dcs_clean_step : dcs_state -> dcs_state -> Prop :=
| Dcs_req_miss : forall s,
    (dcs_cur_slot s = Dcs_absent \/ dcs_cur_slot s = Dcs_expired) ->
    dcs_clean_step s (mk_dcs_state Dcs_computing_fg (S (dcs_active_fibers s)) (dcs_stale_reads s))
| Dcs_req_fresh : forall s,
    dcs_cur_slot s = Dcs_fresh -> dcs_clean_step s s
| Dcs_req_stale : forall s,
    dcs_cur_slot s = Dcs_stale ->
    dcs_clean_step s (mk_dcs_state Dcs_computing_bg (S (dcs_active_fibers s)) (dcs_stale_reads s))
| Dcs_req_during_bg : forall s,
    (dcs_cur_slot s = Dcs_computing_bg \/ dcs_cur_slot s = Dcs_computing_zombie) ->
    dcs_clean_step s (mk_dcs_state (dcs_cur_slot s) (dcs_active_fibers s) (S (dcs_stale_reads s)))
| Dcs_req_during_fg : forall s,
    dcs_cur_slot s = Dcs_computing_fg -> dcs_clean_step s s
| Dcs_fg_ok : forall s,
    dcs_cur_slot s = Dcs_computing_fg ->
    dcs_clean_step s (mk_dcs_state Dcs_fresh (dcs_active_fibers s - 1) (dcs_stale_reads s))
| Dcs_fg_fail : forall s,
    dcs_cur_slot s = Dcs_computing_fg ->
    dcs_clean_step s (mk_dcs_state Dcs_absent (dcs_active_fibers s - 1) (dcs_stale_reads s))
| Dcs_fg_cancel : forall s,
    dcs_cur_slot s = Dcs_computing_fg ->
    dcs_clean_step s (mk_dcs_state Dcs_absent (dcs_active_fibers s - 1) (dcs_stale_reads s))
| Dcs_bg_ok : forall s,
    dcs_cur_slot s = Dcs_computing_bg ->
    dcs_clean_step s (mk_dcs_state Dcs_fresh (dcs_active_fibers s - 1) (dcs_stale_reads s))
| Dcs_bg_fail : forall s,
    dcs_cur_slot s = Dcs_computing_bg ->
    dcs_clean_step s (mk_dcs_state Dcs_stale (dcs_active_fibers s - 1) (dcs_stale_reads s))
| Dcs_expire_fresh : forall s,
    dcs_cur_slot s = Dcs_fresh ->
    dcs_clean_step s (mk_dcs_state Dcs_stale (dcs_active_fibers s) (dcs_stale_reads s))
| Dcs_expire_stale : forall s,
    dcs_cur_slot s = Dcs_stale ->
    dcs_clean_step s (mk_dcs_state Dcs_expired (dcs_active_fibers s) (dcs_stale_reads s))
| Dcs_poll_evict_fg : forall s,
    dcs_cur_slot s = Dcs_computing_fg ->
    dcs_clean_step s (mk_dcs_state Dcs_fresh (dcs_active_fibers s - 1) (dcs_stale_reads s)).

Inductive dcs_clean_reachable : dcs_state -> dcs_state -> Prop :=
| Dcs_refl : forall s, dcs_clean_reachable s s
| Dcs_trans : forall s1 s2 s3, dcs_clean_reachable s1 s2 -> dcs_clean_step s2 s3 -> dcs_clean_reachable s1 s3.

Inductive dcs_buggy_step : dcs_state -> dcs_state -> Prop :=
| Dcs_bug_clean : forall s s', dcs_clean_step s s' -> dcs_buggy_step s s'
| Dcs_bg_cancel : forall s,
    dcs_cur_slot s = Dcs_computing_bg ->
    dcs_buggy_step s (mk_dcs_state Dcs_computing_zombie (dcs_active_fibers s - 1) (dcs_stale_reads s)).

Inductive dcs_buggy_reachable : dcs_state -> dcs_state -> Prop :=
| Dcsb_refl : forall s, dcs_buggy_reachable s s
| Dcsb_trans : forall s1 s2 s3, dcs_buggy_reachable s1 s2 -> dcs_buggy_step s2 s3 -> dcs_buggy_reachable s1 s3.

Theorem dcs_no_zombie_slot :
  forall s,
    dcs_clean_reachable init_dcs_state s ->
    dcs_cur_slot s <> Dcs_computing_zombie /\
    ((dcs_cur_slot s = Dcs_computing_fg \/ dcs_cur_slot s = Dcs_computing_bg) ->
     dcs_active_fibers s >= 1).
Proof.
  intros s Hreach.
  remember init_dcs_state as s0 eqn:Hs0.
  induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
  - unfold init_dcs_state; simpl; split; [discriminate | intros [Hc | Hc]; discriminate].
  - destruct (IH eq_refl) as [Hnz Hact].
    inversion Hstep; subst; simpl.
    + split; [discriminate | intros _; lia].
    + exact (conj Hnz Hact).
    + split; [discriminate | intros _; lia].
    + split; [exact Hnz | exact Hact].
    + exact (conj Hnz Hact).
    + split; [discriminate | intros [Hc | Hc]; discriminate].
    + split; [discriminate | intros [Hc | Hc]; discriminate].
    + split; [discriminate | intros [Hc | Hc]; discriminate].
    + split; [discriminate | intros [Hc | Hc]; discriminate].
    + split; [discriminate | intros [Hc | Hc]; discriminate].
    + split; [discriminate | intros [Hc | Hc]; discriminate].
    + split; [discriminate | intros [Hc | Hc]; discriminate].
    + split; [discriminate | intros [Hc | Hc]; discriminate].
Qed.

Theorem bug_dcs_bg_cancel_creates_zombie_slot :
  exists s_bad,
    dcs_buggy_reachable init_dcs_state s_bad /\
    dcs_cur_slot s_bad = Dcs_computing_zombie.
Proof.
  set (s1 := mk_dcs_state Dcs_computing_fg 1 0).
  set (s2 := mk_dcs_state Dcs_fresh 0 0).
  set (s3 := mk_dcs_state Dcs_stale 0 0).
  set (s4 := mk_dcs_state Dcs_computing_bg 1 0).
  set (s5 := mk_dcs_state Dcs_computing_zombie 0 0).
  exists s5; split; [| reflexivity].
  eapply Dcsb_trans.
  - eapply Dcsb_trans.
    + eapply Dcsb_trans.
      * eapply Dcsb_trans.
        -- eapply Dcsb_trans; [apply Dcsb_refl | apply Dcs_bug_clean; exact (Dcs_req_miss init_dcs_state (or_introl eq_refl))].
        -- apply Dcs_bug_clean; exact (Dcs_fg_ok s1 eq_refl).
      * apply Dcs_bug_clean; exact (Dcs_expire_fresh s2 eq_refl).
    + apply Dcs_bug_clean; exact (Dcs_req_stale s3 eq_refl).
  - exact (Dcs_bg_cancel s4 eq_refl).
Qed.

(** ** 3c. Per-path mutex table pruning model *)

Inductive fls_fiber_state : Type := Fls_idle | Fls_has_mu | Fls_has_flock | Fls_done.
Inductive fls_freshness : Type := Fls_fresh | Fls_stale.

Record fls_state : Type := mk_fls_state {
  fls_fstate : nat -> fls_fiber_state;
  fls_fmu : nat -> nat;
  fls_table_mu : nat;
  fls_last_used : fls_freshness;
  fls_next_mu : nat;
  fls_flock_holder : option nat
}.

Definition init_fls_state : fls_state :=
  mk_fls_state (fun _ => Fls_idle) (fun _ => 0) 0 Fls_fresh 1 None.

Definition fls_holds_mu (st : fls_fiber_state) : Prop :=
  st = Fls_has_mu \/ st = Fls_has_flock.

Inductive fls_clean_step : fls_state -> fls_state -> Prop :=
| Fls_acquire_mu_create : forall s i,
    fls_fstate s i = Fls_idle ->
    fls_table_mu s = 0 ->
    fls_clean_step s
      (mk_fls_state
         (update_nat (fls_fstate s) i Fls_has_mu)
         (update_nat (fls_fmu s) i (fls_next_mu s))
         (fls_next_mu s) Fls_fresh (S (fls_next_mu s)) (fls_flock_holder s))
| Fls_acquire_mu_reuse : forall s i,
    fls_fstate s i = Fls_idle ->
    fls_table_mu s <> 0 ->
    fls_clean_step s
      (mk_fls_state
         (update_nat (fls_fstate s) i Fls_has_mu)
         (update_nat (fls_fmu s) i (fls_table_mu s))
         (fls_table_mu s) Fls_fresh (fls_next_mu s) (fls_flock_holder s))
| Fls_acquire_flock : forall s i,
    fls_fstate s i = Fls_has_mu ->
    fls_flock_holder s = None ->
    fls_clean_step s
      (mk_fls_state
         (update_nat (fls_fstate s) i Fls_has_flock)
         (fls_fmu s) (fls_table_mu s) (fls_last_used s) (fls_next_mu s) (Some i))
| Fls_release : forall s i,
    fls_fstate s i = Fls_has_flock ->
    fls_flock_holder s = Some i ->
    fls_clean_step s
      (mk_fls_state
         (update_nat (fls_fstate s) i Fls_done)
         (fls_fmu s) (fls_table_mu s) (fls_last_used s) (fls_next_mu s) None)
| Fls_reset : forall s i,
    fls_fstate s i = Fls_done ->
    fls_clean_step s
      (mk_fls_state
         (update_nat (fls_fstate s) i Fls_idle)
         (update_nat (fls_fmu s) i 0)
         (fls_table_mu s) (fls_last_used s) (fls_next_mu s) (fls_flock_holder s))
| Fls_time_advance : forall s,
    fls_last_used s = Fls_fresh ->
    fls_clean_step s
      (mk_fls_state
         (fls_fstate s) (fls_fmu s) (fls_table_mu s) Fls_stale (fls_next_mu s) (fls_flock_holder s))
| Fls_prune_clean : forall s,
    fls_last_used s = Fls_stale ->
    fls_table_mu s > 0 ->
    (forall i, fls_fstate s i = Fls_idle \/ fls_fstate s i = Fls_done) ->
    fls_clean_step s
      (mk_fls_state
         (fls_fstate s) (fls_fmu s) 0 Fls_stale (fls_next_mu s) (fls_flock_holder s)).

Inductive fls_clean_reachable : fls_state -> fls_state -> Prop :=
| Fls_refl : forall s, fls_clean_reachable s s
| Fls_trans : forall s1 s2 s3, fls_clean_reachable s1 s2 -> fls_clean_step s2 s3 -> fls_clean_reachable s1 s3.

Inductive fls_buggy_step : fls_state -> fls_state -> Prop :=
| Fls_bug_clean : forall s s', fls_clean_step s s' -> fls_buggy_step s s'
| Fls_prune_unguarded : forall s,
    fls_last_used s = Fls_stale ->
    fls_table_mu s > 0 ->
    fls_buggy_step s
      (mk_fls_state
         (fls_fstate s) (fls_fmu s) 0 Fls_stale (fls_next_mu s) (fls_flock_holder s)).

Theorem fls_single_mutex_per_path :
  forall s,
    fls_clean_reachable init_fls_state s ->
    (forall i j, fls_flock_holder s = Some i -> fls_flock_holder s = Some j -> i = j) /\
    (forall i j,
       fls_holds_mu (fls_fstate s i) ->
       fls_holds_mu (fls_fstate s j) ->
       fls_fmu s i = fls_fmu s j).
Proof.
  assert (Hinv : forall s,
    fls_clean_reachable init_fls_state s ->
    fls_next_mu s >= 1 /\
    (forall i, fls_holds_mu (fls_fstate s i) ->
       fls_table_mu s > 0 /\ fls_fmu s i = fls_table_mu s)).
  { intros s Hreach.
    remember init_fls_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold init_fls_state, fls_holds_mu; simpl.
      split; [lia | intros i [Hc | Hc]; discriminate].
    - destruct (IH eq_refl) as [Hnext Hhold].
      inversion Hstep as
        [sc i Hidle Ht0 | sr i Hidle Htnz | sf i Hmu Hfn | srel i Hfl Hfh | sres i Hdn | sta Hfr | spr Hst Hpos Hall];
        subst; unfold update_nat, fls_holds_mu in *; simpl.
      + split; [lia |].
        intros k.
        destruct (Nat.eqb k i) eqn:Heq.
        * intros _; split; [lia | reflexivity].
        * intro Hk; destruct (Hhold k Hk) as [Hpos _]; lia.
      + split; [exact Hnext |].
        intros k.
        destruct (Nat.eqb k i) eqn:Heq.
        * intros _; split; [lia | reflexivity].
        * exact (Hhold k).
      + split; [exact Hnext |].
        intros k.
        destruct (Nat.eqb k i) eqn:Heq.
        * apply Nat.eqb_eq in Heq; subst k; intros _; exact (Hhold i (or_introl Hmu)).
        * exact (Hhold k).
      + split; [exact Hnext |].
        intros k.
        destruct (Nat.eqb k i) eqn:Heq; [intros [Hc | Hc]; discriminate | exact (Hhold k)].
      + split; [exact Hnext |].
        intros k.
        destruct (Nat.eqb k i) eqn:Heq; [intros [Hc | Hc]; discriminate | exact (Hhold k)].
      + split; [exact Hnext | exact Hhold].
      + split; [exact Hnext |].
        intros k [Hc | Hc]; destruct (Hall k) as [Hi | Hd]; congruence. }
  intros s Hreach.
  destruct (Hinv s Hreach) as [_ Hhold].
  split.
  - intros i j Hi Hj; congruence.
  - intros i j Hi Hj.
    destruct (Hhold i Hi) as [_ E1].
    destruct (Hhold j Hj) as [_ E2].
    congruence.
Qed.

Theorem bug_fls_prune_while_held_creates_duplicate_mutex :
  exists s1 s2 s3 s_bad,
    fls_buggy_step init_fls_state s1 /\
    fls_buggy_step s1 s2 /\
    fls_buggy_step s2 s3 /\
    fls_buggy_step s3 s_bad /\
    fls_holds_mu (fls_fstate s_bad 1) /\
    fls_holds_mu (fls_fstate s_bad 2) /\
    fls_fmu s_bad 1 <> fls_fmu s_bad 2.
Proof.
  set (s1 := mk_fls_state (update_nat (fls_fstate init_fls_state) 1 Fls_has_mu)
               (update_nat (fls_fmu init_fls_state) 1 1) 1 Fls_fresh 2 None).
  set (s2 := mk_fls_state (fls_fstate s1) (fls_fmu s1) 1 Fls_stale 2 None).
  set (s3 := mk_fls_state (fls_fstate s1) (fls_fmu s1) 0 Fls_stale 2 None).
  set (s_bad := mk_fls_state (update_nat (fls_fstate s3) 2 Fls_has_mu)
                  (update_nat (fls_fmu s3) 2 2) 2 Fls_fresh 3 None).
  exists s1, s2, s3, s_bad.
  split; [apply Fls_bug_clean; exact (Fls_acquire_mu_create init_fls_state 1 eq_refl eq_refl) |].
  split; [apply Fls_bug_clean; exact (Fls_time_advance s1 eq_refl) |].
  split; [apply (Fls_prune_unguarded s2 eq_refl); unfold s2; simpl; lia |].
  split; [apply Fls_bug_clean; exact (Fls_acquire_mu_create s3 2 eq_refl eq_refl) |].
  unfold s_bad, s3, s1, update_nat, fls_holds_mu; simpl.
  split; [left; reflexivity | split; [left; reflexivity | lia]].
Qed.

(** ** 3d. JSON body serialization and transmission integrity model *)

Inductive obi_ser_state : Type := Obi_ser_pending | Obi_ser_done.
Inductive obi_tx_state : Type := Obi_tx_pending | Obi_tx_sent.
Inductive obi_rx_state : Type := Obi_rx_pending | Obi_rx_received | Obi_rx_parse_error.

Record obi_state : Type := mk_obi_state {
  obi_ser : obi_ser_state;
  obi_body_balanced : bool;
  obi_body_len : nat;
  obi_tx : obi_tx_state;
  obi_rx : obi_rx_state;
  obi_rx_balanced : bool
}.

Definition init_obi_state : obi_state :=
  mk_obi_state Obi_ser_pending false 0 Obi_tx_pending Obi_rx_pending false.

Inductive obi_clean_step : obi_state -> obi_state -> Prop :=
| Obi_serialize : forall s len,
    obi_ser s = Obi_ser_pending ->
    (len = 1 \/ len = 2) ->
    obi_clean_step s
      (mk_obi_state Obi_ser_done true len (obi_tx s) (obi_rx s) (obi_rx_balanced s))
| Obi_transmit_complete : forall s,
    obi_ser s = Obi_ser_done ->
    obi_tx s = Obi_tx_pending ->
    obi_clean_step s
      (mk_obi_state Obi_ser_done (obi_body_balanced s) (obi_body_len s)
         Obi_tx_sent (obi_rx s) (obi_body_balanced s))
| Obi_receive_and_parse : forall s,
    obi_tx s = Obi_tx_sent ->
    obi_rx s = Obi_rx_pending ->
    obi_clean_step s
      (mk_obi_state (obi_ser s) (obi_body_balanced s) (obi_body_len s)
         Obi_tx_sent
         (if obi_rx_balanced s then Obi_rx_received else Obi_rx_parse_error)
         (obi_rx_balanced s)).

Inductive obi_clean_reachable : obi_state -> obi_state -> Prop :=
| Obi_refl : forall s, obi_clean_reachable s s
| Obi_trans : forall s1 s2 s3, obi_clean_reachable s1 s2 -> obi_clean_step s2 s3 -> obi_clean_reachable s1 s3.

Inductive obi_buggy_step : obi_state -> obi_state -> Prop :=
| Obi_bug_clean : forall s s', obi_clean_step s s' -> obi_buggy_step s s'
| Obi_buggy_truncate : forall s,
    obi_ser s = Obi_ser_done ->
    obi_tx s = Obi_tx_pending ->
    obi_body_len s = 2 ->
    obi_buggy_step s
      (mk_obi_state Obi_ser_done (obi_body_balanced s) 2
         Obi_tx_sent (obi_rx s) false).

Theorem obi_balanced_never_fails :
  forall s,
    obi_clean_reachable init_obi_state s ->
    ~ (obi_body_balanced s = true /\ obi_rx s = Obi_rx_parse_error) /\
    (obi_rx s = Obi_rx_parse_error -> obi_rx_balanced s = false).
Proof.
  assert (Hinv : forall s,
    obi_clean_reachable init_obi_state s ->
    (obi_ser s = Obi_ser_pending -> obi_tx s = Obi_tx_pending /\ obi_rx s = Obi_rx_pending) /\
    (obi_ser s = Obi_ser_done -> obi_body_balanced s = true) /\
    (obi_tx s = Obi_tx_sent -> obi_rx_balanced s = true) /\
    (obi_rx s <> Obi_rx_parse_error)).
  { intros s Hreach.
    remember init_obi_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold init_obi_state; simpl.
      split; [intros _; split; reflexivity |
      split; [intro Hc; discriminate |
      split; [intro Hc; discriminate | discriminate]]].
    - destruct (IH eq_refl) as [Hp [Hd [Ht Hrx]]].
      inversion Hstep; subst; simpl.
      + destruct (Hp H) as [Htx Hrx0].
        split; [intro Hc; discriminate |
        split; [intros _; reflexivity |
        split; [rewrite Htx; intro Hc; discriminate | rewrite Hrx0; discriminate]]].
      + split; [intro Hc; discriminate |
        split; [intros _; exact (Hd H) |
        split; [intros _; exact (Hd H) | exact Hrx]]].
      + rewrite (Ht H); simpl.
        split; [intro Hsp; destruct (Hp Hsp) as [Htx _]; congruence |
        split; [exact Hd |
        split; [intros _; reflexivity | discriminate]]]. }
  intros s Hreach.
  destruct (Hinv s Hreach) as [_ [_ [_ Hrx]]].
  split; [intros [_ Hpe]; exact (Hrx Hpe) | intro Hpe; exfalso; exact (Hrx Hpe)].
Qed.

Theorem bug_obi_truncation_causes_parse_error :
  exists s1 s2 s_bad,
    obi_buggy_step init_obi_state s1 /\
    obi_buggy_step s1 s2 /\
    obi_buggy_step s2 s_bad /\
    obi_body_balanced s_bad = true /\
    obi_rx s_bad = Obi_rx_parse_error.
Proof.
  set (s1 := mk_obi_state Obi_ser_done true 2 Obi_tx_pending Obi_rx_pending false).
  set (s2 := mk_obi_state Obi_ser_done true 2 Obi_tx_sent Obi_rx_pending false).
  set (s_bad := mk_obi_state Obi_ser_done true 2 Obi_tx_sent Obi_rx_parse_error false).
  exists s1, s2, s_bad.
  split; [apply Obi_bug_clean; exact (Obi_serialize init_obi_state 2 eq_refl (or_intror eq_refl)) |].
  split; [exact (Obi_buggy_truncate s1 eq_refl eq_refl eq_refl) |].
  split; [apply Obi_bug_clean; exact (Obi_receive_and_parse s2 eq_refl eq_refl) |].
  split; reflexivity.
Qed.

(** ** 3e. Non-blocking SSE broadcast fanout model *)

Record sse_state : Type := mk_sse_state {
  sse_depth : nat -> nat;
  sse_alive : nat -> bool;
  sse_idx : nat;
  sse_blocked : bool
}.

Definition init_sse_state : sse_state :=
  mk_sse_state (fun _ => 0) (fun _ => true) 0 false.

Inductive sse_clean_step (num_clients cap : nat) : sse_state -> sse_state -> Prop :=
| Sse_start : forall s,
    sse_idx s = 0 ->
    sse_blocked s = false ->
    sse_clean_step num_clients cap s
      (mk_sse_state (sse_depth s) (sse_alive s) 1 false)
| Sse_push_nonblocking : forall s,
    sse_idx s > 0 ->
    sse_idx s <= num_clients ->
    sse_blocked s = false ->
    sse_clean_step num_clients cap s
      (mk_sse_state
         (if Nat.ltb (sse_depth s (sse_idx s)) cap
          then update_nat (sse_depth s) (sse_idx s) (S (sse_depth s (sse_idx s)))
          else sse_depth s)
         (sse_alive s)
         (if Nat.eqb (sse_idx s) num_clients then 0 else S (sse_idx s))
         false)
| Sse_client_drain : forall s i,
    i >= 1 -> i <= num_clients ->
    sse_alive s i = true ->
    sse_depth s i > 0 ->
    ~ (sse_blocked s = true /\ sse_idx s = i) ->
    sse_clean_step num_clients cap s
      (mk_sse_state (update_nat (sse_depth s) i (sse_depth s i - 1))
         (sse_alive s) (sse_idx s) (sse_blocked s))
| Sse_client_disconnect : forall s i,
    i >= 1 -> i <= num_clients ->
    sse_alive s i = true ->
    sse_clean_step num_clients cap s
      (mk_sse_state (sse_depth s) (update_nat (sse_alive s) i false)
         (sse_idx s) (sse_blocked s)).

Inductive sse_clean_reachable (n cap : nat) : sse_state -> sse_state -> Prop :=
| Sse_refl : forall s, sse_clean_reachable n cap s s
| Sse_trans : forall s1 s2 s3,
    sse_clean_reachable n cap s1 s2 -> sse_clean_step n cap s2 s3 ->
    sse_clean_reachable n cap s1 s3.

Inductive sse_buggy_step (num_clients cap : nat) : sse_state -> sse_state -> Prop :=
| Sse_bug_start : forall s,
    sse_idx s = 0 -> sse_blocked s = false ->
    sse_buggy_step num_clients cap s (mk_sse_state (sse_depth s) (sse_alive s) 1 false)
| Sse_bug_push_space : forall s,
    sse_idx s > 0 -> sse_idx s <= num_clients -> sse_blocked s = false ->
    sse_depth s (sse_idx s) < cap ->
    sse_buggy_step num_clients cap s
      (mk_sse_state
         (update_nat (sse_depth s) (sse_idx s) (S (sse_depth s (sse_idx s))))
         (sse_alive s)
         (if Nat.eqb (sse_idx s) num_clients then 0 else S (sse_idx s))
         false)
| Sse_bug_push_blocked : forall s,
    sse_idx s > 0 -> sse_idx s <= num_clients -> sse_blocked s = false ->
    sse_depth s (sse_idx s) = cap ->
    sse_buggy_step num_clients cap s
      (mk_sse_state (sse_depth s) (sse_alive s) (sse_idx s) true)
| Sse_bug_disconnect : forall s i,
    i >= 1 -> i <= num_clients -> sse_alive s i = true ->
    sse_buggy_step num_clients cap s
      (mk_sse_state (sse_depth s) (update_nat (sse_alive s) i false)
         (sse_idx s) (sse_blocked s)).

Definition sse_no_permanent_block (cap : nat) (s : sse_state) : Prop :=
  ~ (sse_blocked s = true /\
     sse_idx s > 0 /\
     sse_alive s (sse_idx s) = false /\
     sse_depth s (sse_idx s) = cap).

Theorem sse_clean_no_permanent_block :
  forall num_clients cap s,
    sse_clean_reachable num_clients cap init_sse_state s ->
    sse_blocked s = false /\
    (forall i, sse_depth s i <= cap) /\
    sse_no_permanent_block cap s.
Proof.
  intros num_clients cap s Hreach.
  remember init_sse_state as s0 eqn:Hs0.
  induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
  - unfold init_sse_state, sse_no_permanent_block; simpl.
    split; [reflexivity | split; [intro i; lia | intros [Hc _]; discriminate]].
  - destruct (IH eq_refl) as [Hnb [Hcap _]].
    inversion Hstep; subst; simpl.
    + split; [reflexivity | split; [exact Hcap | intros [Hc _]; discriminate]].
    + split; [reflexivity | split; [| intros [Hc _]; discriminate]].
      intro i.
      destruct (Nat.ltb (sse_depth s2 (sse_idx s2)) cap) eqn:Hlt.
      * apply Nat.ltb_lt in Hlt.
        unfold update_nat; destruct (Nat.eqb i (sse_idx s2)); [lia | exact (Hcap i)].
      * exact (Hcap i).
    + split; [exact Hnb | split; [| rewrite Hnb; intros [Hc _]; discriminate]].
      intro k; unfold update_nat; destruct (Nat.eqb k i).
      * pose proof (Hcap i); lia.
      * exact (Hcap k).
    + split; [exact Hnb | split; [exact Hcap | rewrite Hnb; intros [Hc _]; discriminate]].
Qed.

Theorem bug_sse_blocking_push_causes_permanent_block :
  exists s1 s2 s3 s4 s_bad,
    sse_buggy_step 1 1 init_sse_state s1 /\
    sse_buggy_step 1 1 s1 s2 /\
    sse_buggy_step 1 1 s2 s3 /\
    sse_buggy_step 1 1 s3 s4 /\
    sse_buggy_step 1 1 s4 s_bad /\
    ~ sse_no_permanent_block 1 s_bad.
Proof.
  set (s1 := mk_sse_state (sse_depth init_sse_state) (sse_alive init_sse_state) 1 false).
  set (s2 := mk_sse_state (update_nat (sse_depth s1) 1 1) (sse_alive s1) 0 false).
  set (s3 := mk_sse_state (sse_depth s2) (sse_alive s2) 1 false).
  set (s4 := mk_sse_state (sse_depth s3) (sse_alive s3) 1 true).
  set (s_bad := mk_sse_state (sse_depth s4) (update_nat (sse_alive s4) 1 false) 1 true).
  exists s1, s2, s3, s4, s_bad.
  split; [exact (Sse_bug_start 1 1 init_sse_state eq_refl eq_refl) |].
  split; [apply (Sse_bug_push_space 1 1 s1); unfold s1, init_sse_state; simpl; try lia; reflexivity |].
  split; [exact (Sse_bug_start 1 1 s2 eq_refl eq_refl) |].
  split; [apply (Sse_bug_push_blocked 1 1 s3); unfold s3, s2, s1, init_sse_state, update_nat; simpl; try lia; reflexivity |].
  split; [apply (Sse_bug_disconnect 1 1 s4 1); unfold s4, s3, s2, s1, init_sse_state, update_nat; simpl; try lia; reflexivity |].
  unfold sse_no_permanent_block, s_bad, s4, s3, s2, update_nat; simpl.
  intro H; apply H; repeat split; lia.
Qed.

(** ** 3f. FIFO single-slot scheduler model *)

Record slot_sched_state : Type := mk_slot_sched_state {
  ss_queue : list nat;
  ss_active : nat;
  ss_completed : list nat;
  ss_slot_stuck : bool
}.

Definition init_slot_sched_state : slot_sched_state :=
  mk_slot_sched_state [] 0 [] false.

Inductive slot_sched_step : slot_sched_state -> slot_sched_state -> Prop :=
| Ssched_enqueue : forall s k,
    k > 0 ->
    ~ In k (ss_queue s) ->
    k <> ss_active s ->
    slot_sched_step s
      (mk_slot_sched_state (ss_queue s ++ [k]) (ss_active s) (ss_completed s) (ss_slot_stuck s))
| Ssched_dequeue : forall s k rest,
    ss_active s = 0 ->
    ss_queue s = k :: rest ->
    slot_sched_step s
      (mk_slot_sched_state rest k (ss_completed s) (ss_slot_stuck s))
| Ssched_release : forall s,
    ss_active s <> 0 ->
    ss_slot_stuck s = false ->
    slot_sched_step s
      (mk_slot_sched_state (ss_queue s) 0 (ss_active s :: ss_completed s) false).

Inductive slot_sched_reachable : slot_sched_state -> slot_sched_state -> Prop :=
| Ssched_refl : forall s, slot_sched_reachable s s
| Ssched_trans : forall s1 s2 s3,
    slot_sched_reachable s1 s2 -> slot_sched_step s2 s3 -> slot_sched_reachable s1 s3.

Inductive slot_sched_buggy_step : slot_sched_state -> slot_sched_state -> Prop :=
| Ssched_bug_clean : forall s s', slot_sched_step s s' -> slot_sched_buggy_step s s'
| Ssched_buggy_timeout : forall s k,
    k > 0 ->
    ss_active s = k ->
    slot_sched_buggy_step s
      (mk_slot_sched_state (ss_queue s) (ss_active s) (ss_completed s) true).

Theorem slot_sched_never_stuck_and_fifo_nodup :
  forall s,
    slot_sched_reachable init_slot_sched_state s ->
    ss_slot_stuck s = false /\
    NoDup (ss_queue s) /\
    (forall x, In x (ss_queue s) -> x > 0) /\
    (ss_active s <> 0 -> ~ In (ss_active s) (ss_queue s)).
Proof.
  intros s Hreach.
  remember init_slot_sched_state as s0 eqn:Hs0.
  induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
  - unfold init_slot_sched_state; simpl.
    split; [reflexivity | split; [constructor | split; [intros x [] | intros Hc; lia]]].
  - destruct (IH eq_refl) as [Hns [Hnd [Hpos Hdisj]]].
    inversion Hstep as [se k Hk Hnin Hne | sd k rest Ha0 Hq | sr Hanz Hns0]; subst; simpl.
    + split; [exact Hns | split; [| split]].
      * assert (Hnd_snoc : forall q, NoDup q -> ~ In k q -> NoDup (q ++ [k])).
        { induction q as [| h t IHq]; intros Hndq Hninq; simpl.
          - constructor; [simpl; tauto | constructor].
          - inversion Hndq as [| x l Hnotin Hndt]; subst.
            constructor.
            + intro Hin; apply in_app_or in Hin; destruct Hin as [Hin | [Heq | []]];
                [exact (Hnotin Hin) | subst; apply Hninq; left; reflexivity].
            + apply IHq; [exact Hndt | intro Hk_in; apply Hninq; right; exact Hk_in]. }
        exact (Hnd_snoc (ss_queue s2) Hnd Hnin).
      * intros x Hin; apply in_app_or in Hin; destruct Hin as [Hin | [Heq | []]];
          [exact (Hpos x Hin) | subst; exact Hk].
      * intros Hact Hin; apply in_app_or in Hin; destruct Hin as [Hin | [Heq | []]].
        -- exact (Hdisj Hact Hin).
        -- subst; exact (Hne eq_refl).
    + rewrite Hq in Hnd, Hpos.
      inversion Hnd as [| x l Hnotin Hndt]; subst.
      split; [exact Hns | split; [exact Hndt | split]].
      * intros x Hin; apply Hpos; right; exact Hin.
      * intros _ Hin; exact (Hnotin Hin).
    + split; [reflexivity | split; [exact Hnd | split; [exact Hpos | intro Hc; lia]]].
Qed.

Theorem bug_slot_sched_timeout_causes_permanent_stuck :
  exists s1 s2 s_bad,
    slot_sched_buggy_step init_slot_sched_state s1 /\
    slot_sched_buggy_step s1 s2 /\
    slot_sched_buggy_step s2 s_bad /\
    ss_slot_stuck s_bad = true /\
    ~ (exists s_next,
         slot_sched_step s_bad s_next /\ ss_active s_next = 0).
Proof.
  set (s1 := mk_slot_sched_state [1] 0 [] false).
  set (s2 := mk_slot_sched_state [] 1 [] false).
  set (s_bad := mk_slot_sched_state [] 1 [] true).
  exists s1, s2, s_bad.
  split; [apply Ssched_bug_clean; apply (Ssched_enqueue init_slot_sched_state 1); simpl; try lia; tauto |].
  split; [apply Ssched_bug_clean; exact (Ssched_dequeue s1 1 [] eq_refl eq_refl) |].
  split; [apply (Ssched_buggy_timeout s2 1); unfold s2; simpl; [lia | reflexivity] |].
  split; [reflexivity |].
  intros [s_next [Hstep Ha0]].
  inversion Hstep; subst; simpl in *; try lia; discriminate.
Qed.

(** * A claimable Dashboard_cache miss, from installation to settlement.

    [claim_at] is evaluated against the value observed immediately before
    CAS. The CAS, not the earlier map lookup, linearizes the claim. A caller
    outside the pool does not hold a worker and must not take a waiting job. *)
Inductive claim_source := Owner_start | Worker_lookup | Fiber_lookup.

Definition claim_at (source : claim_source) (cur : claim_holder) :=
  match source with
  | Owner_start => try_claim_holder cur Ca_owner
  | Worker_lookup => try_claim_holder cur Ca_waiter
  | Fiber_lookup => None
  end.

Inductive claim_outcome (A E : Type) :=
| Published (entry : A)
| Failed (error : E)
| Released.
Arguments Published {A E} entry.
Arguments Failed {A E} error.
Arguments Released {A E}.

Definition claim_raised {A E : Type} (cancelled : bool) (error : E)
    : claim_outcome A E := if cancelled then Released else Failed error.

Inductive slot_effect (A : Type) := Install (entry : A) | Evict | Preserve.
Arguments Install {A} entry.
Arguments Evict {A}.
Arguments Preserve {A}.

(** A superseded runner still settles its own promise. Its answer cannot
    replace a fresh slot or evict the new epoch, even on an exception. *)
Definition settle_slot {A E : Type} (current : bool) (outcome : claim_outcome A E)
    : slot_effect A :=
  if current then
    match outcome with
    | Published value => Install value
    | Failed _ | Released => Evict
    end
  else Preserve.

Theorem cache_claim_sources :
  (forall h, claim_at Fiber_lookup h = None) /\
  (forall h, claim_at Worker_lookup h = Some Ch_waiting_job <-> h = Ch_unclaimed) /\
  (forall h, claim_at Owner_start h = Some Ch_owner_job <-> h = Ch_unclaimed).
Proof. repeat split; intros; destruct h; simpl in *; congruence. Qed.

Theorem cache_settlement :
  forall A E (value : A) (e : E) (o : claim_outcome A E),
    settle_slot false o = Preserve /\
    settle_slot true (E := E) (Published value) = Install value /\
    settle_slot true (A := A) (Failed e) = Evict /\
    settle_slot true (A := A) (E := E) Released = Evict /\
    claim_raised (A := A) true e = Released /\
    claim_raised (A := A) false e = Failed e.
Proof. intros; repeat split. Qed.

Module CacheClaim.

(** Project one epoch after the miss installs a fresh promise. Pool jobs
    awaiting their CAS are distinct from sleeping workers. A lookup can
    lose to a claim or abandonment, even after the map has changed. A
    completed runner frees a worker. Unrelated work and a losing owner
    start stutter. The capacity argument covers CPU jobs of weight one
    at any positive pool size, with no FIFO assumption. It does not model
    multiplexed I/O weights. The theorem about [slot]
    concerns the current epoch. External invalidation detaches it from the
    map, as covered separately by [cache_settlement]. *)
Inductive job := Owner | Waiter (id : nat).
Definition actor j := match j with Owner => Ca_owner | Waiter _ => Ca_waiter end.
Definition answer := claim_outcome unit unit.
Inductive phase := Offered | Running (who : job) | Settled (who : job) (o : answer) | Aborted.
Inductive slot := Computing | Ready | Absent.

Record state := State {
  status : phase;
  cell : slot;
  runners : list job;
  looking : nat;
  polling : nat;
  owner_waits : bool
}.

Definition holder p :=
  match p with
  | Offered => Ch_unclaimed
  | Running j | Settled j _ => holder_of_actor (actor j)
  | Aborted => Ch_abandoned
  end.

Definition publish (o : answer) :=
  match settle_slot true o with
  | Install _ => Ready
  | Evict => Absent
  | Preserve => Computing
  end.

Definition initial := State Offered Computing [] 0 0 true.
Definition safe n s :=
  looking s + polling s + length (runners s) <= n /\
  match status s with
  | Offered => cell s = Computing /\ runners s = [] /\ polling s = 0 /\ owner_waits s = true
  | Running j => cell s = Computing /\ runners s = [j]
  | Settled _ o => cell s = publish o /\ runners s = [] /\ looking s + polling s < n
  | Aborted => cell s = Absent /\ runners s = [] /\ owner_waits s = false
  end.

Inductive action := Lookup | Start | Finish (j : job) | Observe | GiveUp | Poll | Wake | Idle.
Inductive step (n : nat) : state -> action -> state -> Prop :=
| ReadSlot p r l k b :
    l + k + length r < n ->
    step n (State p Computing r l k b) Lookup (State p Computing r (S l) k b)
| OwnerTakes p c r l k b :
    l + k + length r < n ->
    claim_at Owner_start (holder p) = Some Ch_owner_job ->
    step n (State p c r l k b) Start (State (Running Owner) c (Owner :: r) l k b)
| WaiterTakes p c r l k b id :
    claim_at Worker_lookup (holder p) = Some Ch_waiting_job ->
    step n (State p c r (S l) k b) Start
      (State (Running (Waiter id)) c (Waiter id :: r) l k b)
| Park p c r l k b :
    claim_at Worker_lookup (holder p) = None ->
    step n (State p c r (S l) k b) Poll (State p c r l (S k) b)
| ReturnWorker p c r l k b :
    step n (State p c r l (S k) b) Wake (State p c r l k b)
| Complete j c l k b o :
    step n (State (Running j) c [j] l k b) (Finish j)
      (State (Settled j o) (publish o) [] l k b)
| Abandon p c r l k :
    decide_owner_abandon (holder p) = Ad_abandoned_and_clear ->
    step n (State p c r l k true) GiveUp (State Aborted Absent r l k false)
| OwnerLeaves p c r l k :
    decide_owner_abandon (holder p) = Ad_keep_for_runner ->
    step n (State p c r l k true) GiveUp (State p c r l k false)
| ReadOutcome j o c r l k :
    step n (State (Settled j o) c r l k true) Observe (State (Settled j o) c r l k false)
| Stutter s : step n s Idle s.

Lemma safe_step n s a t : safe n s -> step n s a t -> safe n t.
Proof.
  intros H T. destruct T; unfold safe in *; simpl in *.
  - destruct p as [|j|j []|]; cbn [publish settle_slot] in *; intuition (congruence || lia).
  - destruct p as [|[]|[] o|]; simpl in *; try discriminate; intuition (congruence || lia).
  - destruct p as [|[]|[] o|]; simpl in *; try discriminate; intuition (congruence || lia).
  - destruct p; simpl in *; try discriminate; intuition lia.
  - destruct p; simpl in *; intuition lia.
  - intuition lia.
  - destruct p as [|[]|[] o|]; simpl in *; try discriminate; intuition.
  - destruct p; simpl in *; try discriminate; intuition congruence.
  - intuition.
  - assumption.
Qed.

Inductive reachable n : state -> Prop :=
| Begin : reachable n initial
| Next s a t : reachable n s -> step n s a t -> reachable n t.

Theorem invariant n s : 0 < n -> reachable n s -> safe n s.
Proof.
  intros B R. induction R.
  - unfold initial, safe; simpl; intuition lia.
  - eapply safe_step; eauto.
Qed.

Theorem no_inversion_single_runner n s :
  0 < n -> reachable n s ->
  (owner_waits s = true -> polling s < n) /\ length (runners s) <= 1 /\
  (forall j, status s = Running j -> In j (runners s) /\ cell s = Computing).
Proof.
  intros B R. pose proof (invariant n s B R) as H.
  destruct s as [[|j|j o|] c r l k b]; unfold safe in H; simpl in *;
    destruct H as [L [C D]]; decompose [and] D; subst; simpl in *;
    repeat split; intros; try lia; try discriminate; intuition congruence.
Qed.

(** Weak fairness is on the scheduler, the particular runner and the
    observer. Cancellation is optional. A finite suffix of polling, work
    ahead of the owner, lost CAS attempts or other stuttering is allowed.
    A runner that never returns, raises, or exits its window violates the
    runner fairness premise. *)
Definition enabled n s a := exists t, step n s a t.
Definition fair n (trace : nat -> state) (events : nat -> action) a :=
  forall i, exists k, i <= k /\ (~ enabled n (trace k) a \/ events k = a).

Section Trace.
  Variable n : nat.
  Variable x : nat -> state.
  Variable ev : nat -> action.
  Hypothesis workers : 0 < n.
  Hypothesis init : x 0 = initial.
  Hypothesis valid : forall k, step n (x k) (ev k) (x (S k)).
  Hypothesis dispatch : fair n x ev Start.
  Hypothesis exits : forall j, fair n x ev (Finish j).
  Hypothesis observes : fair n x ev Observe.

  Lemma legal k : safe n (x k).
  Proof.
    induction k; [rewrite init; apply invariant; [assumption|constructor]|].
    eapply safe_step; eauto.
  Qed.

  Lemma until_change (P : state -> Prop) a i :
    fair n x ev a ->
    (forall s, safe n s -> P s -> enabled n s a) ->
    (forall s t, step n s a t -> ~ P t) ->
    exists k, i <= k /\ ~ P (x k).
  Proof.
    intros F E D. destruct (F i) as [k [L [N|A]]].
    - exists k. split; [assumption|]. intro Pk. apply N, E; auto using legal.
    - exists (S k). split; [lia|]. eapply D. rewrite <- A. apply valid.
  Qed.

  Lemma stable (P : state -> Prop) i k :
    P (x i) -> i <= k -> (forall s a t, P s -> step n s a t -> P t) -> P (x k).
  Proof.
    intros H L T. induction L; [assumption|]. eapply T; eauto.
  Qed.

  Theorem claim_settles i j :
    status (x i) = Running j ->
    exists k o, i <= k /\ status (x k) = Settled j o.
  Proof.
    intro R.
    destruct (until_change (fun s => status s = Running j) (Finish j) i (exits j))
      as [k [L K]].
    - intros [p c r l q b] H J. simpl in J; subst p.
      unfold safe in H; simpl in H. destruct H as [_ [_ E]]; subst r.
      eexists. apply (Complete _ _ _ _ _ _ Released).
    - intros s t H. inversion H; discriminate.
    - assert (H : status (x k) = Running j \/ exists o, status (x k) = Settled j o).
      { apply (stable (fun s => status s = Running j \/ exists o, status s = Settled j o) i k);
          [auto|assumption|].
        intros s a t P T. destruct T; simpl in *; try assumption;
          destruct P as [P|[o' P]]; try discriminate; try rewrite P in *;
          try (destruct j; discriminate); try (destruct j, j0; discriminate);
          try (inversion P; subst; eauto). }
      destruct H as [H|[o H]]; [contradiction|]. exists k, o; auto.
  Qed.

  Lemma observer_returns i j o :
    status (x i) = Settled j o ->
    exists k, i <= k /\ owner_waits (x k) = false.
  Proof.
    intro R.
    destruct (until_change
      (fun s => status s = Settled j o /\ owner_waits s = true)
      Observe i observes) as [k [L K]].
    - intros [p c r l q b] _ [J W]. simpl in *; subst.
      eexists; apply ReadOutcome.
    - intros s t H. inversion H; simpl; intuition congruence.
    - exists k. split; [assumption|].
      assert (H : status (x k) = Settled j o).
      { apply (stable (fun s => status s = Settled j o) i k); [assumption|assumption|].
        intros s a t P T. destruct T; simpl in *; try assumption; try discriminate;
          rewrite P in *; destruct j; try (destruct j0); discriminate. }
      destruct (owner_waits (x k)); intuition.
  Qed.

  Theorem owner_returns i :
    exists k, i <= k /\ owner_waits (x k) = false.
  Proof.
    destruct (until_change (fun s => status s = Offered) Start i dispatch)
      as [k [L K]].
    - intros [p c r l q b] H J. simpl in J; subst p.
      unfold safe in H; simpl in H. destruct H as [_ [_ [E [K _]]]]; subst.
      destruct l.
      + eexists. apply OwnerTakes; [exact workers|reflexivity].
      + eexists. apply (WaiterTakes _ _ _ _ _ _ _ 0); reflexivity.
    - intros s t H. inversion H; discriminate.
    - destruct (status (x k)) as [|j|j o|] eqn:P; [contradiction| | |].
      + destruct (claim_settles k j P) as [l [o [L' S]]].
        destruct (observer_returns l j o S) as [t [L'' E]]. exists t; split; [lia|assumption].
      + destruct (observer_returns k j o P) as [t [L' E]]. exists t; split; [lia|assumption].
      + exists k. pose proof (legal k) as H. unfold safe in H. rewrite P in H. tauto.
  Qed.
End Trace.

(** The four faults have concrete counterexamples, starting at a miss or
    after the worker wins. The monitors are independent of the step guards. *)
Definition looked := State Offered Computing [] 1 0 true.
Definition won := State (Running (Waiter 0)) Computing [Waiter 0] 0 0 true.

Lemma read_slot n : 0 < n -> reachable n looked.
Proof. intro B. eapply Next; [constructor|]. apply ReadSlot. exact B. Qed.

Theorem waiter_can_win n : 0 < n -> reachable n won.
Proof.
  intro B. eapply Next; [apply read_slot; assumption|].
  apply WaiterTakes; reflexivity.
Qed.

(** A late waiter can occupy the only worker after abandonment. The
    queued owner has already left, so this is not an inversion. *)
Theorem late_poll_after_abandon :
  reachable 1 (State Aborted Absent [] 0 1 false).
Proof.
  eapply Next; [|apply Park; reflexivity].
  eapply Next; [apply read_slot; lia|]. apply Abandon; reflexivity.
Qed.

Theorem polling_without_claim_inverts :
  reachable 1 looked /\ ~ safe 1 (State Offered Computing [] 0 1 true).
Proof. split; [apply read_slot; lia|]. unfold safe; simpl; lia. Qed.

Theorem ignoring_claim_doubles_runners :
  reachable 2 won /\
  ~ safe 2 (State (status won) Computing (Owner :: runners won) 0 0 true).
Proof. split; [apply waiter_can_win; lia|]. unfold safe, won; simpl; intuition congruence. Qed.

Theorem failed_runner_must_settle :
  reachable 1 won /\
  ~ safe 1 (State (status won) Computing [] 0 0 true).
Proof. split; [apply waiter_can_win; lia|]. unfold safe, won; simpl; intuition congruence. Qed.

Theorem owner_cannot_evict_claimant :
  reachable 1 won /\
  ~ safe 1 (State (status won) Absent (runners won) 0 0 false).
Proof. split; [apply waiter_can_win; lia|]. unfold safe, won; simpl; intuition congruence. Qed.
End CacheClaim.

(** On every lookup the request supplies the same deadline. Only the
    currently observed slot supplies age, even when the request has already
    waited through other epochs. A closed waiter never evicts the slot. *)
Inductive wait_action (A : Type) :=
| Wait_expired (closed : A)
| Evict_stuck
| Wait_current.
Arguments Wait_expired {A} closed.
Arguments Evict_stuck {A}.
Arguments Wait_current {A}.

Definition check_wait {A : Type} (expired : option A) (slot_overdue : bool) :=
  match expired with
  | Some reason => Wait_expired reason
  | None => if slot_overdue then Evict_stuck else Wait_current
  end.

Theorem waiter_and_slot_are_independent :
  forall A (expired : option A) (reason : A) overdue,
    check_wait (Some reason) overdue = Wait_expired reason /\
    (check_wait expired overdue = Evict_stuck <-> expired = None /\ overdue = true) /\
    (check_wait expired overdue = Wait_current <-> expired = None /\ overdue = false).
Proof. intros A [e|] reason []; simpl; intuition congruence. Qed.
