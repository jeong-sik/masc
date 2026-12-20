(** Formally verified laws for MASC [Keeper_types_profile_sandbox] and its
    sandbox routing, ShellIR dispatch, and Keeper worktree containment models.

    Scope of extracted OCaml code:
    - [sandbox_profile] (3 profiles) and [all_sandbox_profiles]
    - [network_mode] (3 modes), [all_network_modes], and
      [default_network_mode_for_profile]
    - [observation_run] (2 boxes), [all_observation_runs],
      [default_observation_run], [obs_rejection], and
      [observation_run_rejection]
    - [net_rejection] and [network_mode_rejection]
    - [runs_in_disposable_guest]
    - [tree_location] (2 locations), [tree_location_of_profile], and [Evidence.select]

    Proof-only models (not extracted):
    - Cross-axis configuration validity over all 27 [(profile, network_mode,
      option observation_run)] combinations (proving exact 14 valid configs).
    - Exact mechanization of the sandbox dispatch routing model ([sd_state],
      [sd_step], [sd_reachable]) whose backend-vs-SSH lane partition is
      driven directly by the extracted [runs_in_disposable_guest], proving
      [BackendImpliesBackendVia], [RemoteSshImpliesSshVia], universal
      host-fallback exclusion, mid-flight [EffectiveResolve] blocking, exact
      11-of-30 reachable state characterization [<->], universal liveness and
      reconfiguration, and non-vacuous refutations of [ExecuteHostFallback]
      (for all 3 profiles) and cross-lane dispatch swaps.
    - Unbounded-command mechanization of the ShellIR dispatch lifecycle proving
      [SafetyInvariant] (dispatch requires validated structure and bound
      sandbox) and refuting [DispatchWithoutSandbox].
    - Unbounded-keeper mechanization of the Keeper worktree containment model
      proving both independent invariants ([KeeperWorktreeKind] and
      [KeeperWorktreeOwner]), refuting [CreateAtServerRoot] and
      [CreateInOtherPlayground], and proving their independence (cross-keeper
      playground leak satisfies [KeeperWorktreeKind] while violating
      [KeeperWorktreeOwner]). *)

From Stdlib Require Import Bool List Arith.
Import ListNotations.

(** * 1. Core domain types and extracted policy functions *)

Inductive sandbox_profile : Type :=
| Prof_docker
| Prof_micro_vm
| Prof_remote_ssh.

Definition all_sandbox_profiles : list sandbox_profile :=
  [ Prof_docker; Prof_micro_vm; Prof_remote_ssh ].

Inductive network_mode : Type :=
| Net_none
| Net_inherit
| Net_policy.

Definition all_network_modes : list network_mode :=
  [ Net_none; Net_inherit; Net_policy ].

Definition default_network_mode_for_profile (p : sandbox_profile) : network_mode :=
  match p with
  | Prof_docker => Net_none
  | Prof_micro_vm => Net_none
  | Prof_remote_ssh => Net_inherit
  end.

Inductive observation_run : Type :=
| Obs_observe
| Obs_guest_local.

Definition all_observation_runs : list observation_run :=
  [ Obs_observe; Obs_guest_local ].

Definition default_observation_run : observation_run := Obs_observe.

Inductive obs_rejection : Set :=
| Rej_docker_no_observation_run.

(** Explicit match on both axes so extracted OCaml has zero fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)
Definition observation_run_rejection
    (p : sandbox_profile) (r : observation_run) : option obs_rejection :=
  match p with
  | Prof_docker =>
    match r with
    | Obs_observe => Some Rej_docker_no_observation_run
    | Obs_guest_local => Some Rej_docker_no_observation_run
    end
  | Prof_micro_vm =>
    match r with
    | Obs_observe => None
    | Obs_guest_local => None
    end
  | Prof_remote_ssh =>
    match r with
    | Obs_observe => None
    | Obs_guest_local => None
    end
  end.

Inductive net_rejection : Type :=
| Rej_remote_ssh_no_network_none
| Rej_remote_ssh_no_network_policy
| Rej_docker_no_network_policy.

Definition network_mode_rejection
    (p : sandbox_profile) (m : network_mode) : option net_rejection :=
  match p with
  | Prof_docker =>
    match m with
    | Net_none => None
    | Net_inherit => None
    | Net_policy => Some Rej_docker_no_network_policy
    end
  | Prof_micro_vm =>
    match m with
    | Net_none => None
    | Net_inherit => None
    | Net_policy => None
    end
  | Prof_remote_ssh =>
    match m with
    | Net_none => Some Rej_remote_ssh_no_network_none
    | Net_inherit => None
    | Net_policy => Some Rej_remote_ssh_no_network_policy
    end
  end.

(** Only an admitted network setting can establish that a command runs
    offline. In particular, a stale [Net_none] on an SSH profile cannot. *)
Definition command_is_offline (p : sandbox_profile) (m : network_mode) : bool :=
  match m with
  | Net_none =>
    match network_mode_rejection p m with
    | None => true
    | Some _ => false
    end
  | Net_inherit | Net_policy => false
  end.

Theorem command_offline_exact : forall p m,
  command_is_offline p m = true <-> network_mode_rejection p m = None /\ m = Net_none.
Proof.
  intros p m. destruct m; simpl.
  - destruct (network_mode_rejection p Net_none); intuition discriminate.
  - intuition discriminate.
  - intuition discriminate.
Qed.

Definition runs_in_disposable_guest (p : sandbox_profile) : bool :=
  match p with
  | Prof_docker => true
  | Prof_micro_vm => true
  | Prof_remote_ssh => false
  end.

Inductive tree_location : Type :=
| Loc_shared_mount
| Loc_endpoint_owned.

Definition tree_location_of_profile (p : sandbox_profile) : tree_location :=
  match p with
  | Prof_docker => Loc_shared_mount
  | Prof_micro_vm => Loc_endpoint_owned
  | Prof_remote_ssh => Loc_endpoint_owned
  end.

(** Capture chooses one root before reading any artifact. A declared
    endpoint without a corresponding live snapshot cannot be read through
    a host copy. [owns] compares the stored producer with the assignee. *)
Module Evidence.
Inductive origin (P M E : Type) :=
| Ordinary
| Declared (profile : P)
| Current (meta : M)
| Unresolved (error : E).
Arguments Ordinary {P M E}.
Arguments Declared {P M E} _.
Arguments Current {P M E} _.
Arguments Unresolved {P M E} _.

Inductive refusal (E : Type) :=
| Missing_snapshot
| Wrong_producer
| Unknown_profile (error : E).
Arguments Missing_snapshot {E}.
Arguments Wrong_producer {E}.
Arguments Unknown_profile {E} _.

Inductive source (M E : Type) :=
| Agent_tree
| Shared_tree
| Endpoint_tree (meta : M)
| Refused (reason : refusal E).
Arguments Agent_tree {M E}.
Arguments Shared_tree {M E}.
Arguments Endpoint_tree {M E} _.
Arguments Refused {M E} _.

Section Route.
Context {P M E : Type}.
Variable endpoint : P -> bool.
Variable profile : M -> P.
Variable owns : M -> bool.

Definition select (producer : origin P M E) : source M E :=
  match producer with
  | Ordinary => Agent_tree
  | Declared p => if endpoint p then Refused Missing_snapshot else Shared_tree
  | Current m =>
      if owns m then
        if endpoint (profile m) then Endpoint_tree m else Shared_tree
      else Refused Wrong_producer
  | Unresolved e => Refused (Unknown_profile e)
  end.

Theorem host_exact producer :
  select producer = Agent_tree \/ select producer = Shared_tree <->
    producer = Ordinary \/
    (exists p, producer = Declared p /\ endpoint p = false) \/
    (exists m, producer = Current m /\ owns m = true /\ endpoint (profile m) = false).
Proof.
  split.
  - destruct producer as [|p|m|e]; simpl; [auto| | |intros [H|H]; discriminate].
    + destruct (endpoint p) eqn:End; [intros [H|H]; discriminate|].
      intros _. right; left. exists p; auto.
    + destruct (owns m) eqn:Own; [|intros [H|H]; discriminate].
      destruct (endpoint (profile m)) eqn:End; [intros [H|H]; discriminate|].
      intros _. right; right. exists m; auto.
  - intros [->|[[p [-> End]]|[m [-> [Own End]]]]]; simpl; auto.
    + rewrite End; auto.
    + rewrite Own, End; auto.
Qed.

Theorem endpoint_exact producer m :
  select producer = Endpoint_tree m <->
    producer = Current m /\ owns m = true /\ endpoint (profile m) = true.
Proof.
  split.
  - destruct producer as [|p|m'|e]; simpl; try discriminate.
    + destruct (endpoint p); discriminate.
    + destruct (owns m') eqn:Own; [|discriminate].
      destruct (endpoint (profile m')) eqn:End; [|discriminate].
      intro Eql. inversion Eql; subst; auto.
  - intros [-> [Own End]]. simpl. now rewrite Own, End.
Qed.
End Route.
(** The immutable request header has already been checked. A failed tree
    resolution may still leave notes and exact collaboration records to
    inspect. That review has no file capability. *)
Inductive item := Note | Collaboration | File_item | Invalid_reference.

Definition recorded (i : item) :=
  match i with
  | Note | Collaboration => true
  | File_item | Invalid_reference => false
  end.

Inductive access (Route Error : Type) :=
| Live (route : Route)
| Evidence_only
| Unavailable (reason : Error).
Arguments Live {Route Error} _.
Arguments Evidence_only {Route Error}.
Arguments Unavailable {Route Error} _.

Definition choose_review {R E : Type} (resolved : R + E) (items : list item)
  : access R E :=
  match resolved with
  | inl route => Live route
  | inr e =>
    match items with
    | [] => Unavailable e
    | _ :: _ => if forallb recorded items then Evidence_only else Unavailable e
    end
  end.

Theorem live_exact {R E : Type} (resolution : R + E) items route :
  choose_review resolution items = Live route <-> resolution = inl route.
Proof.
  destruct resolution as [r|e]; [simpl; split; intro Eq; inversion Eq; reflexivity|].
  destruct items as [|i items]; [split; discriminate|].
  unfold choose_review. destruct (forallb recorded (i :: items)); split; discriminate.
Qed.

Theorem recorded_only_iff {R E : Type} items (e : E) :
  @choose_review R E (inr e) items = Evidence_only <->
  items <> [] /\ Forall (fun i => i = Note \/ i = Collaboration) items.
Proof.
  assert (Recorded : forall xs, forallb recorded xs = true <->
    Forall (fun i => i = Note \/ i = Collaboration) xs).
  { intro xs. rewrite forallb_forall, Forall_forall.
    split; intros All i Member; specialize (All i Member); destruct i; simpl in *;
      intuition discriminate. }
  destruct items as [|i items].
  - simpl; intuition discriminate.
  - unfold choose_review. rewrite <- Recorded.
    destruct (forallb recorded (i :: items)); intuition discriminate.
Qed.

End Evidence.

(** * 2. Proof-only enumerations, cross-axis validity, and sandbox dispatch model *)

Definition all_tree_locations : list tree_location :=
  [ Loc_shared_mount; Loc_endpoint_owned ].

Definition all_obs_rejections : list obs_rejection :=
  [ Rej_docker_no_observation_run ].

Definition all_net_rejections : list net_rejection :=
  [ Rej_remote_ssh_no_network_none
  ; Rej_remote_ssh_no_network_policy
  ; Rej_docker_no_network_policy
  ].

Inductive sd_via : Type :=
| Via_none
| Via_host
| Via_docker_reuse
| Via_docker_coldstart
| Via_ssh.

Definition all_sd_vias : list sd_via :=
  [ Via_none; Via_host; Via_docker_reuse; Via_docker_coldstart; Via_ssh ].

Definition valid_config_triple
    (p : sandbox_profile) (m : network_mode) (opt_r : option observation_run)
    : bool :=
  match network_mode_rejection p m with
  | Some _ => false
  | None =>
    match opt_r with
    | None => true
    | Some r =>
      match observation_run_rejection p r with
      | None => true
      | Some _ => false
      end
    end
  end.

Definition all_opt_observation_runs : list (option observation_run) :=
  [ None; Some Obs_observe; Some Obs_guest_local ].

Definition all_config_triples : list (sandbox_profile * network_mode * option observation_run) :=
  flat_map
    (fun p =>
      flat_map
        (fun m =>
          map (fun r => (p, m, r)) all_opt_observation_runs)
        all_network_modes)
    all_sandbox_profiles.

Record sd_state : Type := mk_sd_state {
  sd_profile : sandbox_profile;
  sd_pending : bool;
  sd_dispatched_via : sd_via
}.

Definition sd_init (p : sandbox_profile) : sd_state :=
  mk_sd_state p false Via_none.

(** Clean transition relation for sandbox dispatch routing, driven
    directly by the extracted [runs_in_disposable_guest] classification. *)
Inductive sd_step : sd_state -> sd_state -> Prop :=
| Sd_effective_resolve : forall s p',
    sd_pending s = false ->
    sd_step s (mk_sd_state p' false Via_none)
| Sd_submit_execute : forall s,
    sd_pending s = false ->
    sd_step s (mk_sd_state (sd_profile s) true Via_none)
| Sd_dispatch_clean : forall s via,
    sd_pending s = true ->
    sd_dispatched_via s = Via_none ->
    ((runs_in_disposable_guest (sd_profile s) = true /\
      (via = Via_docker_reuse \/ via = Via_docker_coldstart)) \/
     (runs_in_disposable_guest (sd_profile s) = false /\
      via = Via_ssh)) ->
    sd_step s (mk_sd_state (sd_profile s) false via).

Inductive sd_reachable : sd_state -> sd_state -> Prop :=
| Sd_reach_refl : forall s, sd_reachable s s
| Sd_reach_step : forall s1 s2 s3,
    sd_step s1 s2 ->
    sd_reachable s2 s3 ->
    sd_reachable s1 s3.

(** Safety invariants for the sandbox dispatch model. *)
Definition sd_backend_implies_backend_via (s : sd_state) : Prop :=
  runs_in_disposable_guest (sd_profile s) = true ->
  sd_pending s = false ->
  sd_dispatched_via s = Via_none \/
  sd_dispatched_via s = Via_docker_reuse \/
  sd_dispatched_via s = Via_docker_coldstart.

Definition sd_remote_ssh_implies_ssh_via (s : sd_state) : Prop :=
  sd_profile s = Prof_remote_ssh ->
  sd_pending s = false ->
  sd_dispatched_via s = Via_none \/
  sd_dispatched_via s = Via_ssh.

Definition sd_host_never_dispatched (s : sd_state) : Prop :=
  sd_dispatched_via s <> Via_host.

Definition sd_pending_always_via_none (s : sd_state) : Prop :=
  sd_pending s = true -> sd_dispatched_via s = Via_none.

(** Exact 11-state reachable characterization predicate. *)
Definition sd_valid_state (s : sd_state) : Prop :=
  (sd_pending s = true /\ sd_dispatched_via s = Via_none) \/
  (sd_pending s = false /\
   (sd_dispatched_via s = Via_none \/
    (runs_in_disposable_guest (sd_profile s) = true /\
     (sd_dispatched_via s = Via_docker_reuse \/
      sd_dispatched_via s = Via_docker_coldstart)) \/
    (runs_in_disposable_guest (sd_profile s) = false /\
     sd_dispatched_via s = Via_ssh))).

Definition sd_valid_state_b (s : sd_state) : bool :=
  match sd_pending s, sd_dispatched_via s with
  | true, Via_none => true
  | true, _ => false
  | false, Via_none => true
  | false, Via_host => false
  | false, Via_docker_reuse => runs_in_disposable_guest (sd_profile s)
  | false, Via_docker_coldstart => runs_in_disposable_guest (sd_profile s)
  | false, Via_ssh => negb (runs_in_disposable_guest (sd_profile s))
  end.

Definition all_sd_states : list sd_state :=
  flat_map
    (fun p =>
      flat_map
        (fun pend =>
          map (fun v => mk_sd_state p pend v) all_sd_vias)
        [ false; true ])
    all_sandbox_profiles.

(** Bug model 1: [ExecuteHostFallback] (host fallback while pending). *)
Inductive sd_step_host_fallback : sd_state -> sd_state -> Prop :=
| Sd_execute_host_fallback : forall s,
    sd_pending s = true ->
    sd_dispatched_via s = Via_none ->
    sd_step_host_fallback s (mk_sd_state (sd_profile s) false Via_host).

(** Bug model 2: Cross-lane dispatch swap (disposable guest -> SSH, or
    Remote_ssh -> Docker). *)
Inductive sd_step_cross_lane : sd_state -> sd_state -> Prop :=
| Sd_cross_lane_swap : forall s via,
    sd_pending s = true ->
    sd_dispatched_via s = Via_none ->
    ((runs_in_disposable_guest (sd_profile s) = true /\ via = Via_ssh) \/
     (runs_in_disposable_guest (sd_profile s) = false /\
      (via = Via_docker_reuse \/ via = Via_docker_coldstart))) ->
    sd_step_cross_lane s (mk_sd_state (sd_profile s) false via).

Ltac prove_nodup :=
  repeat (constructor; [ simpl; intuition discriminate | ]); constructor.

(** * 3. Policy matrix & sandbox dispatch theorems (15 closed theorems) *)

Theorem all_enumerations_complete_and_nodup :
  (forall p, In p all_sandbox_profiles) /\ NoDup all_sandbox_profiles /\ length all_sandbox_profiles = 3 /\
  (forall m, In m all_network_modes) /\ NoDup all_network_modes /\ length all_network_modes = 3 /\
  (forall r, In r all_observation_runs) /\ NoDup all_observation_runs /\ length all_observation_runs = 2 /\
  (forall l, In l all_tree_locations) /\ NoDup all_tree_locations /\ length all_tree_locations = 2 /\
  (forall e, In e all_obs_rejections) /\ NoDup all_obs_rejections /\ length all_obs_rejections = 1 /\
  (forall e, In e all_net_rejections) /\ NoDup all_net_rejections /\ length all_net_rejections = 3 /\
  (forall v, In v all_sd_vias) /\ NoDup all_sd_vias /\ length all_sd_vias = 5 /\
  length all_sandbox_profiles * length all_network_modes = 9 /\
  length all_sandbox_profiles * length all_observation_runs = 6 /\
  length all_sd_states = 30.
Proof.
  repeat split; try reflexivity.
  - intros []; simpl; tauto.
  - prove_nodup.
  - intros []; simpl; tauto.
  - prove_nodup.
  - intros []; simpl; tauto.
  - prove_nodup.
  - intros []; simpl; tauto.
  - prove_nodup.
  - intros []; simpl; tauto.
  - prove_nodup.
  - intros []; simpl; tauto.
  - prove_nodup.
  - intros []; simpl; tauto.
  - prove_nodup.
Qed.

Theorem default_network_mode_characterization_and_self_consistency :
  (forall p,
     default_network_mode_for_profile p = Net_none <->
     (p = Prof_docker \/ p = Prof_micro_vm)) /\
  (forall p,
     default_network_mode_for_profile p = Net_inherit <->
     p = Prof_remote_ssh) /\
  (forall p, default_network_mode_for_profile p <> Net_policy) /\
  (forall p, network_mode_rejection p (default_network_mode_for_profile p) = None).
Proof.
  split; [| split; [| split]].
  - intros []; simpl; split; intros H; try discriminate;
      try (left; reflexivity); try (right; reflexivity); try reflexivity;
      destruct H; discriminate.
  - intros []; simpl; split; intros H; try discriminate; reflexivity.
  - intros []; simpl; discriminate.
  - intros []; reflexivity.
Qed.

Theorem network_mode_acceptance_exact_iff :
  forall p m,
    network_mode_rejection p m = None <->
    ((p = Prof_docker /\ (m = Net_none \/ m = Net_inherit)) \/
     p = Prof_micro_vm \/
     (p = Prof_remote_ssh /\ m = Net_inherit)).
Proof.
  intros [] []; simpl; split; intros H;
    try discriminate; try reflexivity;
    try (left; split; [reflexivity | left; reflexivity]);
    try (left; split; [reflexivity | right; reflexivity]);
    try (right; left; reflexivity);
    try (right; right; split; reflexivity);
    destruct H as [[Hp [Hm | Hm]] | [Hp | [Hp Hm]]]; discriminate.
Qed.

Theorem network_mode_rejection_causes_exact_iff :
  (forall p m,
     network_mode_rejection p m = Some Rej_remote_ssh_no_network_none <->
     (p = Prof_remote_ssh /\ m = Net_none)) /\
  (forall p m,
     network_mode_rejection p m = Some Rej_remote_ssh_no_network_policy <->
     (p = Prof_remote_ssh /\ m = Net_policy)) /\
  (forall p m,
     network_mode_rejection p m = Some Rej_docker_no_network_policy <->
     (p = Prof_docker /\ m = Net_policy)).
Proof.
  split; [| split]; intros [] []; simpl; split; intros H;
    try discriminate; try reflexivity;
    try (split; reflexivity);
    destruct H as [Hp Hm]; discriminate.
Qed.

Theorem remote_ssh_transport_only_isolation_laws :
  (forall m, network_mode_rejection Prof_remote_ssh m = None <-> m = Net_inherit) /\
  default_network_mode_for_profile Prof_remote_ssh = Net_inherit /\
  runs_in_disposable_guest Prof_remote_ssh = false /\
  tree_location_of_profile Prof_remote_ssh = Loc_endpoint_owned.
Proof.
  split; [| split; [| split]]; try reflexivity.
  intros []; simpl; split; intros H; try discriminate; reflexivity.
Qed.

Theorem network_policy_requires_micro_vm_iff :
  (forall p, network_mode_rejection p Net_policy = None <-> p = Prof_micro_vm) /\
  (forall p,
     network_mode_rejection p Net_policy = None ->
     runs_in_disposable_guest p = true /\
     tree_location_of_profile p = Loc_endpoint_owned).
Proof.
  split.
  - intros []; simpl; split; intros H; try discriminate; reflexivity.
  - intros [] H; simpl in *; try discriminate; split; reflexivity.
Qed.

Theorem observation_run_rejection_exact_iff :
  default_observation_run = Obs_observe /\
  (forall p r,
     observation_run_rejection p r = None <-> p <> Prof_docker) /\
  (forall p r,
     observation_run_rejection p r = Some Rej_docker_no_observation_run <->
     p = Prof_docker) /\
  (forall p,
     observation_run_rejection p default_observation_run = None <->
     p <> Prof_docker).
Proof.
  split; [reflexivity | split; [| split]].
  - intros [] []; simpl; split; intros H; try discriminate; try reflexivity;
      exfalso; apply H; reflexivity.
  - intros [] []; simpl; split; intros H; try discriminate; reflexivity.
  - intros []; simpl; split; intros H; try discriminate; try reflexivity;
      exfalso; apply H; reflexivity.
Qed.

Theorem disposable_guest_and_tree_location_characterization_iff :
  (forall p,
     runs_in_disposable_guest p = true <-> (p = Prof_docker \/ p = Prof_micro_vm)) /\
  (forall p,
     runs_in_disposable_guest p = false <-> p = Prof_remote_ssh) /\
  (forall p,
     tree_location_of_profile p = Loc_shared_mount <-> p = Prof_docker) /\
  (forall p,
     tree_location_of_profile p = Loc_endpoint_owned <->
     (p = Prof_micro_vm \/ p = Prof_remote_ssh)) /\
  (forall p r,
     tree_location_of_profile p = Loc_shared_mount ->
     runs_in_disposable_guest p = true /\
     observation_run_rejection p r = Some Rej_docker_no_observation_run).
Proof.
  split; [| split; [| split; [| split]]].
  - intros []; simpl; split; intros H; try discriminate;
      try (left; reflexivity); try (right; reflexivity); try reflexivity;
      destruct H; discriminate.
  - intros []; simpl; split; intros H; try discriminate; reflexivity.
  - intros []; simpl; split; intros H; try discriminate; reflexivity.
  - intros []; simpl; split; intros H; try discriminate;
      try (left; reflexivity); try (right; reflexivity); try reflexivity;
      destruct H; discriminate.
  - intros [] [] H; simpl in *; try discriminate; split; reflexivity.
Qed.

Theorem cross_axis_valid_configuration_characterization :
  (forall p m opt_r,
     valid_config_triple p m opt_r = true <->
     ((p = Prof_docker /\ (m = Net_none \/ m = Net_inherit) /\ opt_r = None) \/
      p = Prof_micro_vm \/
      (p = Prof_remote_ssh /\ m = Net_inherit))) /\
  length all_config_triples = 27 /\
  length (filter (fun t => match t with (p, m, r) => valid_config_triple p m r end)
                 all_config_triples) = 14.
Proof.
  split; [| split]; try reflexivity.
  intros [] [] [ [] | ]; simpl; split; intros H;
    try discriminate; try reflexivity;
    try (left; split; [reflexivity | split; [left; reflexivity | reflexivity]]);
    try (left; split; [reflexivity | split; [right; reflexivity | reflexivity]]);
    try (right; left; reflexivity);
    try (right; right; split; reflexivity);
    destruct H as [[Hp [[Hm | Hm] Hr]] | [Hp | [Hp Hm]]]; discriminate.
Qed.

Lemma sd_valid_state_init : forall p0, sd_valid_state (sd_init p0).
Proof.
  intros p0. unfold sd_valid_state, sd_init; simpl.
  right; split; [reflexivity | left; reflexivity].
Qed.

Lemma sd_valid_state_step : forall s1 s2,
  sd_valid_state s1 ->
  sd_step s1 s2 ->
  sd_valid_state s2.
Proof.
  intros s1 s2 _ Hstep.
  destruct Hstep.
  - (* Sd_effective_resolve *)
    right; simpl; split; [reflexivity | left; reflexivity].
  - (* Sd_submit_execute *)
    left; simpl; split; reflexivity.
  - (* Sd_dispatch_clean *)
    right; simpl; split; [reflexivity | right; exact H1].
Qed.

Lemma sd_valid_state_reachable : forall s1 s2,
  sd_valid_state s1 ->
  sd_reachable s1 s2 ->
  sd_valid_state s2.
Proof.
  intros s1 s2 Hv Hr.
  induction Hr as [s | s1 s2 s3 Hstep _ IH].
  - exact Hv.
  - exact (IH (sd_valid_state_step _ _ Hv Hstep)).
Qed.

Theorem sandbox_dispatch_safety_invariants :
  forall p0 s,
    sd_reachable (sd_init p0) s ->
    sd_backend_implies_backend_via s /\
    sd_remote_ssh_implies_ssh_via s /\
    sd_host_never_dispatched s /\
    sd_pending_always_via_none s.
Proof.
  intros p0 s Hreach.
  assert (Hv : sd_valid_state s).
  { exact (sd_valid_state_reachable _ _ (sd_valid_state_init p0) Hreach). }
  destruct s as [[] [] []];
    unfold sd_valid_state, sd_backend_implies_backend_via,
           sd_remote_ssh_implies_ssh_via, sd_host_never_dispatched,
           sd_pending_always_via_none in *; simpl in *;
    try (destruct Hv as [[Hp Hv0] | [Hp [Hv0 | [[Hd [Hv0 | Hv0]] | [Hd Hv0]]]]]; discriminate);
    (split; [| split; [| split]]);
    intros; try discriminate; try reflexivity;
    try (left; reflexivity); try (right; left; reflexivity);
    try (right; right; reflexivity); right; reflexivity.
Qed.

Theorem effective_resolve_blocked_while_pending :
  forall s s',
    sd_pending s = true ->
    sd_step s s' ->
    sd_profile s' = sd_profile s /\
    sd_pending s' = false /\
    sd_dispatched_via s' <> Via_none /\
    sd_dispatched_via s' <> Via_host.
Proof.
  intros s s' Hpend Hstep.
  destruct Hstep; simpl in *.
  - rewrite H in Hpend; discriminate.
  - rewrite H in Hpend; discriminate.
  - split; [reflexivity | split; [reflexivity | ]].
    destruct H1 as [[_ [Hv | Hv]] | [_ Hv]]; subst via; split; discriminate.
Qed.

Theorem bug_execute_host_fallback_refuted_for_all_profiles :
  (forall p,
     exists s_pre s_bad,
       sd_reachable (sd_init p) s_pre /\
       sd_step_host_fallback s_pre s_bad /\
       ~ (sd_backend_implies_backend_via s_bad /\
          sd_remote_ssh_implies_ssh_via s_bad) /\
       ~ sd_host_never_dispatched s_bad) /\
  (forall p0 s,
     sd_reachable (sd_init p0) s ->
     sd_backend_implies_backend_via s /\
     sd_remote_ssh_implies_ssh_via s /\
     sd_host_never_dispatched s).
Proof.
  split.
  - intros p.
    set (s_pre := mk_sd_state p true Via_none).
    set (s_bad := mk_sd_state p false Via_host).
    exists s_pre, s_bad.
    split; [| split; [| split]].
    + eapply Sd_reach_step.
      * eapply Sd_submit_execute; reflexivity.
      * apply Sd_reach_refl.
    + eapply Sd_execute_host_fallback; reflexivity.
    + intros [Hbe Hssh].
      destruct p.
      * destruct (Hbe eq_refl eq_refl) as [H | [H | H]]; simpl in H; discriminate.
      * destruct (Hbe eq_refl eq_refl) as [H | [H | H]]; simpl in H; discriminate.
      * destruct (Hssh eq_refl eq_refl) as [H | H]; simpl in H; discriminate.
    + intros Hnh; apply Hnh; reflexivity.
  - intros p0 s Hr.
    destruct (sandbox_dispatch_safety_invariants p0 s Hr) as [H1 [H2 [H3 _]]].
    exact (conj H1 (conj H2 H3)).
Qed.

Theorem bug_cross_lane_swap_refuted :
  (exists s_pre s_bad,
     sd_reachable (sd_init Prof_remote_ssh) s_pre /\
     sd_step_cross_lane s_pre s_bad /\
     ~ sd_remote_ssh_implies_ssh_via s_bad) /\
  (exists s_pre s_bad,
     sd_reachable (sd_init Prof_docker) s_pre /\
     sd_step_cross_lane s_pre s_bad /\
     ~ sd_backend_implies_backend_via s_bad) /\
  (forall p0 s,
     sd_reachable (sd_init p0) s ->
     sd_backend_implies_backend_via s /\ sd_remote_ssh_implies_ssh_via s).
Proof.
  split; [| split].
  - set (s_pre := mk_sd_state Prof_remote_ssh true Via_none).
    set (s_bad := mk_sd_state Prof_remote_ssh false Via_docker_reuse).
    exists s_pre, s_bad.
    split; [| split].
    + eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | apply Sd_reach_refl ].
    + eapply (Sd_cross_lane_swap s_pre Via_docker_reuse); try reflexivity.
      right; split; [reflexivity | left; reflexivity].
    + intros Hssh.
      destruct (Hssh eq_refl eq_refl) as [H | H]; simpl in H; discriminate.
  - set (s_pre := mk_sd_state Prof_docker true Via_none).
    set (s_bad := mk_sd_state Prof_docker false Via_ssh).
    exists s_pre, s_bad.
    split; [| split].
    + eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | apply Sd_reach_refl ].
    + eapply (Sd_cross_lane_swap s_pre Via_ssh); try reflexivity.
      left; split; reflexivity.
    + intros Hbe.
      destruct (Hbe eq_refl eq_refl) as [H | [H | H]]; simpl in H; discriminate.
  - intros p0 s Hr.
    destruct (sandbox_dispatch_safety_invariants p0 s Hr) as [H1 [H2 _]].
    exact (conj H1 H2).
Qed.

Theorem sd_reachable_exact_characterization_iff :
  (forall p0 s, sd_reachable (sd_init p0) s <-> sd_valid_state s) /\
  (forall s, sd_valid_state_b s = true <-> sd_valid_state s) /\
  length (filter sd_valid_state_b all_sd_states) = 11.
Proof.
  split; [| split]; try reflexivity.
  - intros p0 [p pend via]. split.
    + exact (sd_valid_state_reachable _ _ (sd_valid_state_init p0)).
    + intros Hv.
      unfold sd_valid_state in Hv; simpl in Hv.
      destruct Hv as [[Hpend Hvia] | [Hpend [Hvia | [[Hdisp [Hvia | Hvia]] | [Hdisp Hvia]]]]];
        subst.
      * eapply Sd_reach_step; [ eapply (Sd_effective_resolve _ p); reflexivity | ].
        eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | ].
        apply Sd_reach_refl.
      * eapply Sd_reach_step; [ eapply (Sd_effective_resolve _ p); reflexivity | ].
        apply Sd_reach_refl.
      * eapply Sd_reach_step; [ eapply (Sd_effective_resolve _ p); reflexivity | ].
        eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | ].
        eapply Sd_reach_step;
          [ eapply (Sd_dispatch_clean _ Via_docker_reuse); try reflexivity;
            left; split; [exact Hdisp | left; reflexivity]
          | apply Sd_reach_refl ].
      * eapply Sd_reach_step; [ eapply (Sd_effective_resolve _ p); reflexivity | ].
        eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | ].
        eapply Sd_reach_step;
          [ eapply (Sd_dispatch_clean _ Via_docker_coldstart); try reflexivity;
            left; split; [exact Hdisp | right; reflexivity]
          | apply Sd_reach_refl ].
      * eapply Sd_reach_step; [ eapply (Sd_effective_resolve _ p); reflexivity | ].
        eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | ].
        eapply Sd_reach_step;
          [ eapply (Sd_dispatch_clean _ Via_ssh); try reflexivity;
            right; split; [exact Hdisp | reflexivity]
          | apply Sd_reach_refl ].
  - intros [[] [] []]; unfold sd_valid_state, sd_valid_state_b; simpl;
      split; intros H;
      try discriminate; try reflexivity;
      try (left; split; reflexivity);
      try (right; split; [reflexivity | left; reflexivity]);
      try (right; split; [reflexivity | right; left; split; [reflexivity | left; reflexivity]]);
      try (right; split; [reflexivity | right; left; split; [reflexivity | right; reflexivity]]);
      try (right; split; [reflexivity | right; right; split; reflexivity]);
      destruct H as [[Hp Hv] | [Hp [Hv | [[Hd [Hv | Hv]] | [Hd Hv]]]]]; discriminate.
Qed.

Theorem sd_universal_liveness_and_reconfiguration :
  forall p0 s p_target,
    sd_reachable (sd_init p0) s ->
    exists via,
      sd_reachable s (mk_sd_state p_target false via) /\
      via <> Via_none /\
      via <> Via_host /\
      ((runs_in_disposable_guest p_target = true /\
        (via = Via_docker_reuse \/ via = Via_docker_coldstart)) \/
       (runs_in_disposable_guest p_target = false /\
        via = Via_ssh)).
Proof.
  intros p0 s p_target Hreach.
  assert (Hpend_none : sd_pending s = true -> sd_dispatched_via s = Via_none).
  { destruct (sandbox_dispatch_safety_invariants p0 s Hreach) as [_ [_ [_ Hpn]]].
    exact Hpn. }
  assert (Hdrain : exists s_idle, sd_reachable s s_idle /\ sd_pending s_idle = false).
  { destruct (sd_pending s) eqn:Hp.
    - destruct (sd_profile s) eqn:Hprof.
      + exists (mk_sd_state (sd_profile s) false Via_docker_reuse).
        split; [| reflexivity].
        eapply Sd_reach_step;
          [ eapply (Sd_dispatch_clean s Via_docker_reuse); try assumption;
            [ exact (Hpend_none eq_refl)
            | left; rewrite Hprof; split; [reflexivity | left; reflexivity] ]
          | apply Sd_reach_refl ].
      + exists (mk_sd_state (sd_profile s) false Via_docker_reuse).
        split; [| reflexivity].
        eapply Sd_reach_step;
          [ eapply (Sd_dispatch_clean s Via_docker_reuse); try assumption;
            [ exact (Hpend_none eq_refl)
            | left; rewrite Hprof; split; [reflexivity | left; reflexivity] ]
          | apply Sd_reach_refl ].
      + exists (mk_sd_state (sd_profile s) false Via_ssh).
        split; [| reflexivity].
        eapply Sd_reach_step;
          [ eapply (Sd_dispatch_clean s Via_ssh); try assumption;
            [ exact (Hpend_none eq_refl)
            | right; rewrite Hprof; split; reflexivity ]
          | apply Sd_reach_refl ].
    - exists s; split; [apply Sd_reach_refl | exact Hp]. }
  assert (Htrans : forall a b c,
            sd_reachable a b -> sd_reachable b c -> sd_reachable a c).
  { intros a b c Hab Hbc; induction Hab; [exact Hbc | eapply Sd_reach_step; eauto]. }
  destruct Hdrain as [s_idle [Hto_idle Hidle]].
  destruct p_target.
  - exists Via_docker_reuse.
    split; [| split; [discriminate | split; [discriminate | left; split; [reflexivity | left; reflexivity]]]].
    eapply Htrans; [exact Hto_idle | ].
    eapply Sd_reach_step; [ eapply (Sd_effective_resolve s_idle Prof_docker); exact Hidle | ].
    eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | ].
    eapply Sd_reach_step;
      [ eapply (Sd_dispatch_clean _ Via_docker_reuse); try reflexivity;
        left; split; [reflexivity | left; reflexivity]
      | apply Sd_reach_refl ].
  - exists Via_docker_reuse.
    split; [| split; [discriminate | split; [discriminate | left; split; [reflexivity | left; reflexivity]]]].
    eapply Htrans; [exact Hto_idle | ].
    eapply Sd_reach_step; [ eapply (Sd_effective_resolve s_idle Prof_micro_vm); exact Hidle | ].
    eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | ].
    eapply Sd_reach_step;
      [ eapply (Sd_dispatch_clean _ Via_docker_reuse); try reflexivity;
        left; split; [reflexivity | left; reflexivity]
      | apply Sd_reach_refl ].
  - exists Via_ssh.
    split; [| split; [discriminate | split; [discriminate | right; split; reflexivity]]].
    eapply Htrans; [exact Hto_idle | ].
    eapply Sd_reach_step; [ eapply (Sd_effective_resolve s_idle Prof_remote_ssh); exact Hidle | ].
    eapply Sd_reach_step; [ eapply Sd_submit_execute; reflexivity | ].
    eapply Sd_reach_step;
      [ eapply (Sd_dispatch_clean _ Via_ssh); try reflexivity;
        right; split; reflexivity
      | apply Sd_reach_refl ].
Qed.


(** * 4. Proof-only unbounded ShellIR dispatch and Keeper worktree containment *)

Inductive sir_cmd_state : Type :=
| Sir_raw
| Sir_parsed
| Sir_structure_validated
| Sir_sandbox_bound
| Sir_dispatched.

Definition sir_update {A : Type} (f : nat -> A) (c : nat) (v : A) (x : nat) : A :=
  if Nat.eqb x c then v else f x.

Record sir_state : Type := mk_sir_state {
  sir_cmd : nat -> sir_cmd_state;
  sir_structure_valid : nat -> bool;
  sir_sandbox_bound : nat -> bool
}.

Definition sir_init : sir_state :=
  mk_sir_state (fun _ => Sir_raw) (fun _ => false) (fun _ => false).

Inductive sir_step : sir_state -> sir_state -> Prop :=
| Sir_parse : forall s c,
    sir_cmd s c = Sir_raw ->
    sir_step s
      (mk_sir_state (sir_update (sir_cmd s) c Sir_parsed)
                    (sir_structure_valid s) (sir_sandbox_bound s))
| Sir_validate_structure : forall s c,
    sir_cmd s c = Sir_parsed ->
    sir_step s
      (mk_sir_state (sir_update (sir_cmd s) c Sir_structure_validated)
                    (sir_update (sir_structure_valid s) c true)
                    (sir_sandbox_bound s))
| Sir_bind_sandbox : forall s c,
    sir_cmd s c = Sir_structure_validated ->
    sir_structure_valid s c = true ->
    sir_step s
      (mk_sir_state (sir_update (sir_cmd s) c Sir_sandbox_bound)
                    (sir_structure_valid s)
                    (sir_update (sir_sandbox_bound s) c true))
| Sir_dispatch : forall s c,
    sir_cmd s c = Sir_sandbox_bound ->
    sir_structure_valid s c = true ->
    sir_sandbox_bound s c = true ->
    sir_step s
      (mk_sir_state (sir_update (sir_cmd s) c Sir_dispatched)
                    (sir_structure_valid s) (sir_sandbox_bound s))
| Sir_done : forall s,
    sir_step s s.

Inductive sir_reachable : sir_state -> sir_state -> Prop :=
| Sir_reach_refl : forall s, sir_reachable s s
| Sir_reach_step : forall s1 s2 s3,
    sir_step s1 s2 ->
    sir_reachable s2 s3 ->
    sir_reachable s1 s3.

Inductive sir_buggy_step : sir_state -> sir_state -> Prop :=
| Sir_dispatch_without_sandbox : forall s c,
    sir_cmd s c = Sir_structure_validated ->
    sir_structure_valid s c = true ->
    sir_sandbox_bound s c = false ->
    sir_buggy_step s
      (mk_sir_state (sir_update (sir_cmd s) c Sir_dispatched)
                    (sir_structure_valid s) (sir_sandbox_bound s)).

Definition sir_inv (s : sir_state) : Prop :=
  forall c,
    (sir_cmd s c = Sir_structure_validated -> sir_structure_valid s c = true) /\
    (sir_cmd s c = Sir_sandbox_bound ->
     sir_structure_valid s c = true /\ sir_sandbox_bound s c = true) /\
    (sir_cmd s c = Sir_dispatched ->
     sir_structure_valid s c = true /\ sir_sandbox_bound s c = true) /\
    (sir_sandbox_bound s c = true -> sir_structure_valid s c = true).

Lemma sir_inv_step : forall s1 s2,
  sir_inv s1 ->
  sir_step s1 s2 ->
  sir_inv s2.
Proof.
  intros s1 s2 Hinv Hstep c0.
  destruct (Hinv c0) as [Hsv [Hsb [Hdisp Himp]]].
  destruct Hstep; simpl in *;
    try exact (conj Hsv (conj Hsb (conj Hdisp Himp)));
    unfold sir_update in *;
    destruct (Nat.eqb c0 c) eqn:Heq.
  - apply Nat.eqb_eq in Heq; subst c0.
    split; [intros Hbad; discriminate | split; [intros Hbad; discriminate | split; [intros Hbad; discriminate | exact Himp]]].
  - exact (conj Hsv (conj Hsb (conj Hdisp Himp))).
  - split; [intros _; reflexivity | split; [intros Hbad; discriminate | split; [intros Hbad; discriminate | intros _; reflexivity]]].
  - exact (conj Hsv (conj Hsb (conj Hdisp Himp))).
  - apply Nat.eqb_eq in Heq; subst c0.
    split; [intros Hbad; discriminate | split; [intros _; split; [exact H0 | reflexivity] | split; [intros Hbad; discriminate | intros _; exact H0]]].
  - exact (conj Hsv (conj Hsb (conj Hdisp Himp))).
  - apply Nat.eqb_eq in Heq; subst c0.
    split; [intros Hbad; discriminate | split; [intros Hbad; discriminate | split; [intros _; split; [exact H0 | exact H1] | intros _; exact H0]]].
  - exact (conj Hsv (conj Hsb (conj Hdisp Himp))).
Qed.

Theorem shell_ir_safety_invariant_unbounded :
  forall s c,
    sir_reachable sir_init s ->
    (sir_cmd s c = Sir_dispatched ->
     sir_structure_valid s c = true /\ sir_sandbox_bound s c = true) /\
    (sir_sandbox_bound s c = true -> sir_structure_valid s c = true).
Proof.
  intros s c Hreach.
  assert (Hinv : sir_inv s).
  { remember sir_init as s0 eqn:Hs0.
    assert (Hinv0 : sir_inv s0).
    { subst s0; intros u; unfold sir_init; simpl.
      split; [intros Hbad; discriminate | split; [intros Hbad; discriminate | split; [intros Hbad; discriminate | intros Hbad; discriminate]]]. }
    clear Hs0.
    induction Hreach as [x | x y z Hst _ IH]; [exact Hinv0 | exact (IH (sir_inv_step _ _ Hinv0 Hst))]. }
  destruct (Hinv c) as [_ [_ [Hdisp Himp]]].
  exact (conj Hdisp Himp).
Qed.

Theorem bug_shell_ir_dispatch_without_sandbox_refuted :
  exists s_pre s_bad,
    sir_reachable sir_init s_pre /\
    sir_buggy_step s_pre s_bad /\
    sir_cmd s_bad 0 = Sir_dispatched /\
    sir_sandbox_bound s_bad 0 = false.
Proof.
  set (s1 := mk_sir_state (sir_update (fun _ => Sir_raw) 0 Sir_parsed)
                          (fun _ => false) (fun _ => false)).
  set (s_pre := mk_sir_state (sir_update (sir_cmd s1) 0 Sir_structure_validated)
                             (sir_update (fun _ => false) 0 true)
                             (fun _ => false)).
  set (s_bad := mk_sir_state (sir_update (sir_cmd s_pre) 0 Sir_dispatched)
                             (sir_structure_valid s_pre)
                             (fun _ => false)).
  exists s_pre, s_bad.
  split; [| split; [| split; reflexivity]].
  - eapply Sir_reach_step; [apply (Sir_parse _ 0); reflexivity |].
    eapply Sir_reach_step; [apply (Sir_validate_structure _ 0); reflexivity |].
    apply Sir_reach_refl.
  - apply (Sir_dispatch_without_sandbox s_pre 0); reflexivity.
Qed.

Inductive wt_kind : Type :=
| Wt_playground
| Wt_server.

Record wt_entry : Type := mk_wt_entry {
  wt_keeper : nat;
  wt_loc_kind : wt_kind;
  wt_loc_owner : option nat
}.

Inductive wt_step : list wt_entry -> list wt_entry -> Prop :=
| Wt_create_in_own_playground : forall wts k,
    wt_step wts (mk_wt_entry k Wt_playground (Some k) :: wts).

Inductive wt_reachable : list wt_entry -> list wt_entry -> Prop :=
| Wt_reach_refl : forall wts, wt_reachable wts wts
| Wt_reach_step : forall w1 w2 w3,
    wt_step w1 w2 ->
    wt_reachable w2 w3 ->
    wt_reachable w1 w3.

Inductive wt_buggy_step : list wt_entry -> list wt_entry -> Prop :=
| Wt_create_at_server_root : forall wts k,
    wt_buggy_step wts (mk_wt_entry k Wt_server None :: wts)
| Wt_create_in_other_playground : forall wts k victim,
    k <> victim ->
    wt_buggy_step wts (mk_wt_entry k Wt_playground (Some victim) :: wts).

Definition wt_kind_inv (wts : list wt_entry) : Prop :=
  forall wt, In wt wts -> wt_loc_kind wt = Wt_playground.

Definition wt_owner_inv (wts : list wt_entry) : Prop :=
  forall wt, In wt wts -> wt_loc_owner wt = Some (wt_keeper wt).

Definition wt_containment_inv (wts : list wt_entry) : Prop :=
  wt_kind_inv wts /\ wt_owner_inv wts.

Theorem worktree_containment_invariants_unbounded :
  forall wts,
    wt_reachable [] wts ->
    wt_containment_inv wts.
Proof.
  intros wts Hreach.
  assert (Hstep_pres : forall w1 w2, wt_containment_inv w1 -> wt_step w1 w2 -> wt_containment_inv w2).
  { intros w1 w2 [Hk Ho] Hst.
    destruct Hst as [w k]; split; intros wt [Heq | Hin]; subst.
    - reflexivity.
    - exact (Hk wt Hin).
    - reflexivity.
    - exact (Ho wt Hin). }
  remember (@nil wt_entry) as w0 eqn:Hw0.
  assert (Hinv0 : wt_containment_inv w0).
  { subst w0; split; intros wt []. }
  clear Hw0.
  induction Hreach as [x | x y z Hst _ IH]; [exact Hinv0 | exact (IH (Hstep_pres _ _ Hinv0 Hst))].
Qed.

Theorem bug_worktree_server_root_and_other_playground_refuted :
  (forall (k : nat),
     exists w_bad,
       wt_buggy_step [] w_bad /\
       ~ wt_kind_inv w_bad /\
       ~ wt_containment_inv w_bad) /\
  (forall (k victim : nat),
     k <> victim ->
     exists w_other,
       wt_buggy_step [] w_other /\
       wt_kind_inv w_other /\
       ~ wt_owner_inv w_other /\
       ~ wt_containment_inv w_other).
Proof.
  split.
  - intros k.
    set (e := mk_wt_entry k Wt_server None).
    exists [e].
    split; [apply Wt_create_at_server_root |].
    assert (Hnk : ~ wt_kind_inv [e]).
    { intros Hk; specialize (Hk e (or_introl eq_refl)); simpl in Hk; discriminate. }
    split; [exact Hnk | intros [Hk _]; exact (Hnk Hk)].
  - intros k victim Hne.
    set (e := mk_wt_entry k Wt_playground (Some victim)).
    exists [e].
    split; [apply Wt_create_in_other_playground; exact Hne |].
    assert (Hk : wt_kind_inv [e]).
    { intros wt [Heq | []]; subst wt; reflexivity. }
    assert (Hno : ~ wt_owner_inv [e]).
    { intros Ho; specialize (Ho e (or_introl eq_refl)); simpl in Ho.
      injection Ho as Heq; apply Hne; symmetry; exact Heq. }
    split; [exact Hk | split; [exact Hno | intros [_ Ho]; exact (Hno Ho)]].
Qed.
