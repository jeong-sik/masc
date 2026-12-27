(** Formally verified laws for MASC runtime switch, pool, cache, lock and
    stream concurrency boundaries.

    Scope of extracted OCaml code ([lib/runtime_concurrency_laws/]):
    - Fiber-local turn-switch vs root-switch resolution ([Eio_context.get_switch_opt]):
      [switch_resolution], [all_switch_resolutions], [resolve_switch_source],
      and lazy [resolve_switch_lazy]
    - A worker's result replaces the published one only while that worker is
      current ([Server_rocq_source_events]):
      [publish_while_current]

    Proof-only unbounded models (not extracted):
    1. Global switch-swap hierarchy and concurrent server-fork race refutation
    2. Fiber-local turn-switch binding and server-binding leak refutation
    3. HTTP connection pool single-owner lifecycle and double-release refutation
    4. Cooperative drain yield and spin-without-yield starvation refutation
    5. Per-path mutex table pruning and unguarded prune duplicate-mutex refutation
    6. JSON body serialization/transmission integrity and truncation refutation
    7. Non-blocking SSE broadcast fanout and blocking-push stall refutation
    8. Audit store cache installed once, and non-atomic probe and install refutation
    9. Audit append under one mutex, and bypass refutation
    10. Audit record on disk before its acknowledgement, and early
        acknowledgement refutation
    11. Request identity: a token that two agents share names nobody, the
        resolved agent owns the token (I1), nothing rewrites it (I2), a request
        without a token is not allowed (I3) and every layer sees the identity
        of the door (I4); silent rewrite and token reread refutations *)

From Stdlib Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Extracted Cores: Eio_context Switch Resolution and Publication *)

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

(** Several workers can finish work for one published value. Only the current
    one replaces it, so a superseded worker changes nothing. *)
Definition publish_while_current {A : Type} (current : bool) (value : A)
    : option A :=
  if current then Some value else None.

Theorem publish_while_current_iff {A : Type} current (value published : A) :
  publish_while_current current value = Some published <->
  current = true /\ published = value.
Proof. destruct current; simpl; intuition congruence. Qed.

Theorem all_enumerations_complete_and_nodup :
  (forall x, In x all_switch_resolutions) /\ NoDup all_switch_resolutions.
Proof.
  split.
  - intros []; simpl; tauto.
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

(** ** 3b. Per-path mutex table pruning model *)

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

(** ** 3c. JSON body serialization and transmission integrity model *)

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

(** ** 3d. Non-blocking SSE broadcast fanout model *)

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

(** * 4. Proof-Only Models — Audit Records and Request Identity *)

(** ** 4a. Audit store cache installation model *)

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

Definition init_audit_cache_state : audit_cache_state :=
  mk_audit_cache_state 0 1 0 (fun _ => Acp_idle).

Inductive audit_cache_step : audit_cache_state -> audit_cache_state -> Prop :=
| Ac_probe_and_install_hit : forall s f,
    ac_pc s f = Acp_idle ->
    ac_cache s <> 0 ->
    audit_cache_step s
      (mk_audit_cache_state
         (ac_cache s) (ac_next_id s) (ac_install_count s)
         (update_nat (ac_pc s) f Acp_done))
| Ac_probe_and_install_miss : forall s f,
    ac_pc s f = Acp_idle ->
    ac_cache s = 0 ->
    audit_cache_step s
      (mk_audit_cache_state
         (ac_next_id s) (S (ac_next_id s)) (S (ac_install_count s))
         (update_nat (ac_pc s) f Acp_done)).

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
         (update_nat (ac_pc s) f Acp_probed))
| Ac_install_bug : forall s f,
    ac_pc s f = Acp_probed ->
    audit_cache_buggy_step s
      (mk_audit_cache_state
         (ac_next_id s) (S (ac_next_id s)) (S (ac_install_count s))
         (update_nat (ac_pc s) f Acp_done)).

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
               (update_nat (ac_pc init_audit_cache_state) 0 Acp_probed)).
  set (s2 := mk_audit_cache_state 0 1 0
               (update_nat (ac_pc s1) 1 Acp_probed)).
  set (s3 := mk_audit_cache_state 1 2 1
               (update_nat (ac_pc s2) 0 Acp_done)).
  set (s4 := mk_audit_cache_state 2 3 2
               (update_nat (ac_pc s3) 1 Acp_done)).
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

(** ** 4b. Audit append mutex model *)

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
         (update_nat (ao_pc s) f Aap_holding))
| Ao_release_and_append : forall s f,
    ao_pc s f = Aap_holding ->
    audit_append_step s
      (mk_audit_append_state
         false (remove Nat.eq_dec f (ao_inside s)) (S (ao_log_len s))
         (update_nat (ao_pc s) f Aap_done)).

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
         (update_nat (ao_pc s) f Aap_holding)).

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
        right; exists f; rewrite Hin; unfold update_nat; simpl.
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
          left; rewrite Hin; unfold update_nat; simpl.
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
               (update_nat (ao_pc init_audit_append_state) 0 Aap_holding)).
  set (s_bad := mk_audit_append_state true [1; 0] 0
                  (update_nat (ao_pc s1) 1 Aap_holding)).
  exists s1, s_bad.
  split.
  - apply Ao_bug_clean.
    apply (Ao_acquire init_audit_append_state 0); reflexivity.
  - split.
    + apply (Ao_append_bypass s1 1); reflexivity.
    + simpl; lia.
Qed.

(** ** 4c. Audit fsync-before-ack model *)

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
         (update_nat (ad_fiber_entry s) f (ad_next_id s))
         (update_nat (ad_pc s) f Adp_buffered))
| Ad_flush : forall s f,
    ad_pc s f = Adp_buffered ->
    audit_durable_step s
      (mk_audit_durable_state
         (ad_fiber_entry s f :: ad_on_disk s) (ad_acked s) (ad_next_id s)
         (ad_fiber_entry s)
         (update_nat (ad_pc s) f Adp_flushed))
| Ad_ack : forall s f,
    ad_pc s f = Adp_flushed ->
    audit_durable_step s
      (mk_audit_durable_state
         (ad_on_disk s) (ad_fiber_entry s f :: ad_acked s) (ad_next_id s)
         (ad_fiber_entry s)
         (update_nat (ad_pc s) f Adp_acked)).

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
         (update_nat (ad_pc s) f Adp_acked)).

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
        unfold update_nat; simpl.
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
               (update_nat (ad_fiber_entry init_audit_durable_state) 0 1)
               (update_nat (ad_pc init_audit_durable_state) 0 Adp_buffered)).
  set (s_bad := mk_audit_durable_state [] [1] 2
                  (ad_fiber_entry s1)
                  (update_nat (ad_pc s1) 0 Adp_acked)).
  exists s1, s_bad.
  split.
  - apply Ad_bug_clean.
    apply (Ad_start init_audit_durable_state 0); reflexivity.
  - split.
    + apply (Ad_ack_before_flush s1 0); reflexivity.
    + exists 1; simpl; split; [left; reflexivity | tauto].
Qed.

(** ** 4d. Request identity model *)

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
         (update_nat (af_seen s) l (Als_seen (af_resolved_agent s))))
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
         (update_nat (af_seen s) l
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
             unfold update_nat.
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
                    (update_nat (fun _ => Als_unread) 0 (Als_seen None))).
    exists s1, s2, s3, s_bad.
    split; [apply Af_rr_clean; exact (Af_receive_request init_auth_fsm_state (Some 1) eq_refl eq_refl) |].
    split; [apply Af_rr_clean; apply (Af_decide_policy s1 eq_refl); discriminate |].
    split; [apply Af_rr_clean; exact (Af_replace_credential s2 1 None) |].
    split; [exact (Af_layer_rereads_token s3 0 eq_refl eq_refl) |].
    unfold af_one_identity_per_request; simpl; intro H.
    specialize (H 0 None eq_refl); discriminate.
Qed.
