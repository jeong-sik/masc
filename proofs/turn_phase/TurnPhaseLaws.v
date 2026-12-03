(** Mechanized laws for MASC's 2-axis Keeper per-turn observation state
    machines ([Keeper_registry_types_turn_phase] and
    [Keeper_registry_types_decision]).

    Formal contracts:
    - [specs/keeper-state-machine/KeeperTurnCycle.tla]
    - [specs/keeper-state-machine/KeeperDecisionPipeline.tla]
    - [lib/keeper_registry/keeper_registry_types_turn_phase.mli]
    - [lib/keeper_registry/keeper_registry_types_decision.mli]

    Design principles:
    - All constructors are pairwise disjoint so OCaml extraction via
      [ExtrOcamlBasic] emits flat zero-dependency types with zero [Coq__1]
      wrapper modules and zero [Obj.magic].
    - All extracted functions avoid wildcards over multi-constructor inductives
      so the extracted module compiles cleanly under MASC's strict warning
      policy ([-w +4+32+69 -w +33+37 -warn-error +a]).
    - Every cell of the 6x6 [resolve_turn_phase_transition] matrix (6 idempotent
      self-loops + 19 GADT edges + 11 spec violations), both [turn_phase] and
      [decision_stage] classifications, [decision_active_to_stage] embedding,
      the unified 8-action TLA+ composite model of [KeeperTurnCycle.tla] and
      [KeeperDecisionPipeline.tla], both TLA+ bug models
      ([BugExecutingWithoutToolPolicy], [BugSelectWithoutMeasurement]), and the
      exact 8-state reachable state graph are proved constructively with zero
      axioms.
    - Scope boundary vs TLA+ specs: [KeeperTurnCycle.tla] intentionally leaves
      action-level [routing]/[exhausted] transitions to
      [KeeperRuntimeAttemptFSM.tla] (B-2 gap) and omits the terminal-error
      [prompting -> finalizing] edge ([KeeperTurnCycle.tla:112-117]), while the
      OCaml GADT resolver models all 36 [(from, target)] pairs explicitly. *)

From Coq Require Import List.
Import ListNotations.

(* ── Extracted domain types ────────────────────────────────────────── *)

Inductive turn_phase : Type :=
| Tp_idle
| Tp_prompting
| Tp_routing
| Tp_executing
| Tp_finalizing
| Tp_exhausted.

Inductive turn_phase_edge : Type :=
| Edge_idle_to_prompting
| Edge_prompting_to_routing
| Edge_prompting_to_executing
| Edge_prompting_to_finalizing
| Edge_prompting_to_exhausted
| Edge_routing_to_prompting
| Edge_routing_to_executing
| Edge_routing_to_exhausted
| Edge_executing_to_prompting
| Edge_executing_to_routing
| Edge_executing_to_finalizing
| Edge_executing_to_exhausted
| Edge_finalizing_to_prompting
| Edge_finalizing_to_routing
| Edge_finalizing_to_executing
| Edge_finalizing_to_exhausted
| Edge_exhausted_to_prompting
| Edge_exhausted_to_routing
| Edge_exhausted_to_executing.

Inductive turn_phase_violation : Type :=
| Viol_idle_to_routing
| Viol_idle_to_executing
| Viol_idle_to_finalizing
| Viol_idle_to_exhausted
| Viol_prompting_to_idle
| Viol_routing_to_idle
| Viol_routing_to_finalizing
| Viol_executing_to_idle
| Viol_finalizing_to_idle
| Viol_exhausted_to_idle
| Viol_exhausted_to_finalizing.

Inductive turn_phase_resolve_outcome : Type :=
| Out_transition : turn_phase_edge -> turn_phase_resolve_outcome
| Out_idempotent
| Out_violation : turn_phase_violation -> turn_phase_resolve_outcome.

Inductive decision_stage : Type :=
| Ds_undecided
| Ds_guard_ok
| Ds_tool_policy_selected.

Inductive decision_stage_active : Type :=
| Da_guard_ok
| Da_tool_policy_selected.

(* ── Extracted pure enumerations, classifications, and transitions ─── *)

Definition all_turn_phases : list turn_phase :=
  [ Tp_idle
  ; Tp_prompting
  ; Tp_routing
  ; Tp_executing
  ; Tp_finalizing
  ; Tp_exhausted
  ].

Definition is_turn_idle (p : turn_phase) : bool :=
  match p with
  | Tp_idle => true
  | Tp_prompting | Tp_routing | Tp_executing | Tp_finalizing | Tp_exhausted => false
  end.

Definition is_turn_active (p : turn_phase) : bool :=
  match p with
  | Tp_prompting | Tp_routing | Tp_executing | Tp_finalizing => true
  | Tp_idle | Tp_exhausted => false
  end.

Definition is_turn_terminal (p : turn_phase) : bool :=
  match p with
  | Tp_exhausted => true
  | Tp_idle | Tp_prompting | Tp_routing | Tp_executing | Tp_finalizing => false
  end.

Definition resolve_turn_phase_transition
    (src dst : turn_phase) : turn_phase_resolve_outcome :=
  match src with
  | Tp_idle =>
      match dst with
      | Tp_idle => Out_idempotent
      | Tp_prompting => Out_transition Edge_idle_to_prompting
      | Tp_routing => Out_violation Viol_idle_to_routing
      | Tp_executing => Out_violation Viol_idle_to_executing
      | Tp_finalizing => Out_violation Viol_idle_to_finalizing
      | Tp_exhausted => Out_violation Viol_idle_to_exhausted
      end
  | Tp_prompting =>
      match dst with
      | Tp_idle => Out_violation Viol_prompting_to_idle
      | Tp_prompting => Out_idempotent
      | Tp_routing => Out_transition Edge_prompting_to_routing
      | Tp_executing => Out_transition Edge_prompting_to_executing
      | Tp_finalizing => Out_transition Edge_prompting_to_finalizing
      | Tp_exhausted => Out_transition Edge_prompting_to_exhausted
      end
  | Tp_routing =>
      match dst with
      | Tp_idle => Out_violation Viol_routing_to_idle
      | Tp_prompting => Out_transition Edge_routing_to_prompting
      | Tp_routing => Out_idempotent
      | Tp_executing => Out_transition Edge_routing_to_executing
      | Tp_finalizing => Out_violation Viol_routing_to_finalizing
      | Tp_exhausted => Out_transition Edge_routing_to_exhausted
      end
  | Tp_executing =>
      match dst with
      | Tp_idle => Out_violation Viol_executing_to_idle
      | Tp_prompting => Out_transition Edge_executing_to_prompting
      | Tp_routing => Out_transition Edge_executing_to_routing
      | Tp_executing => Out_idempotent
      | Tp_finalizing => Out_transition Edge_executing_to_finalizing
      | Tp_exhausted => Out_transition Edge_executing_to_exhausted
      end
  | Tp_finalizing =>
      match dst with
      | Tp_idle => Out_violation Viol_finalizing_to_idle
      | Tp_prompting => Out_transition Edge_finalizing_to_prompting
      | Tp_routing => Out_transition Edge_finalizing_to_routing
      | Tp_executing => Out_transition Edge_finalizing_to_executing
      | Tp_finalizing => Out_idempotent
      | Tp_exhausted => Out_transition Edge_finalizing_to_exhausted
      end
  | Tp_exhausted =>
      match dst with
      | Tp_idle => Out_violation Viol_exhausted_to_idle
      | Tp_prompting => Out_transition Edge_exhausted_to_prompting
      | Tp_routing => Out_transition Edge_exhausted_to_routing
      | Tp_executing => Out_transition Edge_exhausted_to_executing
      | Tp_finalizing => Out_violation Viol_exhausted_to_finalizing
      | Tp_exhausted => Out_idempotent
      end
  end.

Definition all_decision_stages : list decision_stage :=
  [ Ds_undecided
  ; Ds_guard_ok
  ; Ds_tool_policy_selected
  ].

Definition is_decision_idle (d : decision_stage) : bool :=
  match d with
  | Ds_undecided => true
  | Ds_guard_ok | Ds_tool_policy_selected => false
  end.

Definition is_decision_active (d : decision_stage) : bool :=
  match d with
  | Ds_guard_ok | Ds_tool_policy_selected => true
  | Ds_undecided => false
  end.

Definition is_decision_terminal (d : decision_stage) : bool :=
  match d with
  | Ds_undecided | Ds_guard_ok | Ds_tool_policy_selected => false
  end.

Definition decision_active_to_stage (a : decision_stage_active) : decision_stage :=
  match a with
  | Da_guard_ok => Ds_guard_ok
  | Da_tool_policy_selected => Ds_tool_policy_selected
  end.

(* ── Proof-only enumerations, endpoint maps, and TLA+ composite model ─ *)

Definition all_turn_phase_edges : list turn_phase_edge :=
  [ Edge_idle_to_prompting
  ; Edge_prompting_to_routing
  ; Edge_prompting_to_executing
  ; Edge_prompting_to_finalizing
  ; Edge_prompting_to_exhausted
  ; Edge_routing_to_prompting
  ; Edge_routing_to_executing
  ; Edge_routing_to_exhausted
  ; Edge_executing_to_prompting
  ; Edge_executing_to_routing
  ; Edge_executing_to_finalizing
  ; Edge_executing_to_exhausted
  ; Edge_finalizing_to_prompting
  ; Edge_finalizing_to_routing
  ; Edge_finalizing_to_executing
  ; Edge_finalizing_to_exhausted
  ; Edge_exhausted_to_prompting
  ; Edge_exhausted_to_routing
  ; Edge_exhausted_to_executing
  ].

Definition all_turn_phase_violations : list turn_phase_violation :=
  [ Viol_idle_to_routing
  ; Viol_idle_to_executing
  ; Viol_idle_to_finalizing
  ; Viol_idle_to_exhausted
  ; Viol_prompting_to_idle
  ; Viol_routing_to_idle
  ; Viol_routing_to_finalizing
  ; Viol_executing_to_idle
  ; Viol_finalizing_to_idle
  ; Viol_exhausted_to_idle
  ; Viol_exhausted_to_finalizing
  ].

Definition all_decision_actives : list decision_stage_active :=
  [ Da_guard_ok; Da_tool_policy_selected ].

Definition edge_endpoints (e : turn_phase_edge) : turn_phase * turn_phase :=
  match e with
  | Edge_idle_to_prompting => (Tp_idle, Tp_prompting)
  | Edge_prompting_to_routing => (Tp_prompting, Tp_routing)
  | Edge_prompting_to_executing => (Tp_prompting, Tp_executing)
  | Edge_prompting_to_finalizing => (Tp_prompting, Tp_finalizing)
  | Edge_prompting_to_exhausted => (Tp_prompting, Tp_exhausted)
  | Edge_routing_to_prompting => (Tp_routing, Tp_prompting)
  | Edge_routing_to_executing => (Tp_routing, Tp_executing)
  | Edge_routing_to_exhausted => (Tp_routing, Tp_exhausted)
  | Edge_executing_to_prompting => (Tp_executing, Tp_prompting)
  | Edge_executing_to_routing => (Tp_executing, Tp_routing)
  | Edge_executing_to_finalizing => (Tp_executing, Tp_finalizing)
  | Edge_executing_to_exhausted => (Tp_executing, Tp_exhausted)
  | Edge_finalizing_to_prompting => (Tp_finalizing, Tp_prompting)
  | Edge_finalizing_to_routing => (Tp_finalizing, Tp_routing)
  | Edge_finalizing_to_executing => (Tp_finalizing, Tp_executing)
  | Edge_finalizing_to_exhausted => (Tp_finalizing, Tp_exhausted)
  | Edge_exhausted_to_prompting => (Tp_exhausted, Tp_prompting)
  | Edge_exhausted_to_routing => (Tp_exhausted, Tp_routing)
  | Edge_exhausted_to_executing => (Tp_exhausted, Tp_executing)
  end.

Definition violation_endpoints (v : turn_phase_violation) : turn_phase * turn_phase :=
  match v with
  | Viol_idle_to_routing => (Tp_idle, Tp_routing)
  | Viol_idle_to_executing => (Tp_idle, Tp_executing)
  | Viol_idle_to_finalizing => (Tp_idle, Tp_finalizing)
  | Viol_idle_to_exhausted => (Tp_idle, Tp_exhausted)
  | Viol_prompting_to_idle => (Tp_prompting, Tp_idle)
  | Viol_routing_to_idle => (Tp_routing, Tp_idle)
  | Viol_routing_to_finalizing => (Tp_routing, Tp_finalizing)
  | Viol_executing_to_idle => (Tp_executing, Tp_idle)
  | Viol_finalizing_to_idle => (Tp_finalizing, Tp_idle)
  | Viol_exhausted_to_idle => (Tp_exhausted, Tp_idle)
  | Viol_exhausted_to_finalizing => (Tp_exhausted, Tp_finalizing)
  end.

(* Unified 5-variable state of [KeeperTurnCycle.tla] (whose first 4 variables
   are identically [KeeperDecisionPipeline.tla]). *)
Record ktc_state : Type := mk_ktc_state {
  ktc_turn_live : bool;
  ktc_turn_phase : turn_phase;
  ktc_decision_stage : decision_stage;
  ktc_measurement_bound : bool;
  ktc_selected_model_bound : bool;
}.

Definition init_ktc_state : ktc_state :=
  mk_ktc_state false Tp_idle Ds_undecided false false.

Definition inv_no_live_turn_clears_state (s : ktc_state) : Prop :=
  ktc_turn_live s = false ->
  ktc_turn_phase s = Tp_idle /\
  ktc_decision_stage s = Ds_undecided /\
  ktc_measurement_bound s = false /\
  ktc_selected_model_bound s = false.

Definition inv_idle_requires_not_live (s : ktc_state) : Prop :=
  ktc_turn_phase s = Tp_idle -> ktc_turn_live s = false.

Definition inv_idle_requires_undecided (s : ktc_state) : Prop :=
  ktc_turn_phase s = Tp_idle -> ktc_decision_stage s = Ds_undecided.

Definition inv_guard_ok_requires_measurement (s : ktc_state) : Prop :=
  ktc_decision_stage s = Ds_guard_ok ->
  ktc_turn_live s = true /\
  ktc_turn_phase s = Tp_prompting /\
  ktc_measurement_bound s = true.

Definition inv_decision_boundary_requires_measurement (s : ktc_state) : Prop :=
  is_decision_active (ktc_decision_stage s) = true ->
  ktc_turn_live s = true /\
  ktc_measurement_bound s = true.

Definition inv_executing_requires_tool_policy (s : ktc_state) : Prop :=
  ktc_turn_phase s = Tp_executing ->
  ktc_turn_live s = true /\
  ktc_decision_stage s = Ds_tool_policy_selected.

Definition inv_selected_model_requires_finalizing (s : ktc_state) : Prop :=
  ktc_selected_model_bound s = true ->
  ktc_turn_live s = true /\
  ktc_turn_phase s = Tp_finalizing /\
  ktc_decision_stage s = Ds_tool_policy_selected.

Definition inv_ktc_reachable_phases (s : ktc_state) : Prop :=
  ktc_turn_phase s = Tp_idle \/
  ktc_turn_phase s = Tp_prompting \/
  ktc_turn_phase s = Tp_executing \/
  ktc_turn_phase s = Tp_finalizing.

Definition tla_ktc_safety_inv (s : ktc_state) : Prop :=
  inv_no_live_turn_clears_state s /\
  inv_idle_requires_not_live s /\
  inv_idle_requires_undecided s /\
  inv_guard_ok_requires_measurement s /\
  inv_decision_boundary_requires_measurement s /\
  inv_executing_requires_tool_policy s /\
  inv_selected_model_requires_finalizing s /\
  inv_ktc_reachable_phases s.

(* Action-driven transition relation modeling all 8 actions of
   [KeeperTurnCycle.tla] (and its 6-action projection
   [KeeperDecisionPipeline.tla]). Phase moves dispatch directly through
   [resolve_turn_phase_transition], decision elevations through
   [decision_active_to_stage], and [FinishTurn] through [is_turn_idle]. *)
Inductive tla_ktc_step : ktc_state -> ktc_state -> Prop :=
| Ktc_start_turn : forall s,
    ktc_turn_live s = false ->
    resolve_turn_phase_transition (ktc_turn_phase s) Tp_prompting =
      Out_transition Edge_idle_to_prompting ->
    tla_ktc_step s (mk_ktc_state true Tp_prompting Ds_undecided false false)
| Ktc_bind_measurement : forall s,
    ktc_turn_live s = true ->
    ktc_turn_phase s = Tp_prompting ->
    ktc_decision_stage s = Ds_undecided ->
    ktc_measurement_bound s = false ->
    tla_ktc_step s
      (mk_ktc_state true Tp_prompting Ds_undecided true (ktc_selected_model_bound s))
| Ktc_guard_ok : forall s,
    ktc_turn_live s = true ->
    ktc_turn_phase s = Tp_prompting ->
    ktc_measurement_bound s = true ->
    ktc_decision_stage s = Ds_undecided ->
    tla_ktc_step s
      (mk_ktc_state true Tp_prompting (decision_active_to_stage Da_guard_ok)
         true (ktc_selected_model_bound s))
| Ktc_select_tool_policy : forall s,
    ktc_turn_live s = true ->
    ktc_turn_phase s = Tp_prompting ->
    ktc_measurement_bound s = true ->
    (ktc_decision_stage s = Ds_undecided \/ ktc_decision_stage s = Ds_guard_ok) ->
    tla_ktc_step s
      (mk_ktc_state true Tp_prompting
         (decision_active_to_stage Da_tool_policy_selected)
         true (ktc_selected_model_bound s))
| Ktc_enter_executing : forall s,
    ktc_turn_live s = true ->
    ktc_turn_phase s = Tp_prompting ->
    ktc_decision_stage s = Ds_tool_policy_selected ->
    resolve_turn_phase_transition (ktc_turn_phase s) Tp_executing =
      Out_transition Edge_prompting_to_executing ->
    tla_ktc_step s
      (mk_ktc_state true Tp_executing Ds_tool_policy_selected
         (ktc_measurement_bound s) (ktc_selected_model_bound s))
| Ktc_runtime_done : forall s,
    ktc_turn_live s = true ->
    ktc_turn_phase s = Tp_executing ->
    resolve_turn_phase_transition (ktc_turn_phase s) Tp_finalizing =
      Out_transition Edge_executing_to_finalizing ->
    tla_ktc_step s
      (mk_ktc_state true Tp_finalizing (ktc_decision_stage s)
         (ktc_measurement_bound s) true)
| Ktc_runtime_exhausted : forall s,
    ktc_turn_live s = true ->
    ktc_turn_phase s = Tp_executing ->
    resolve_turn_phase_transition (ktc_turn_phase s) Tp_finalizing =
      Out_transition Edge_executing_to_finalizing ->
    tla_ktc_step s
      (mk_ktc_state true Tp_finalizing (ktc_decision_stage s)
         (ktc_measurement_bound s) (ktc_selected_model_bound s))
| Ktc_finish_turn : forall s,
    ktc_turn_live s = true ->
    is_turn_idle (ktc_turn_phase s) = false ->
    tla_ktc_step s init_ktc_state.

Inductive tla_ktc_reachable : ktc_state -> ktc_state -> Prop :=
| Ktc_reach_refl : forall s, tla_ktc_reachable s s
| Ktc_reach_step : forall s1 s2 s3,
    tla_ktc_step s1 s2 ->
    tla_ktc_reachable s2 s3 ->
    tla_ktc_reachable s1 s3.

(* Relational bug models from [KeeperTurnCycle.tla:276-283] and
   [KeeperDecisionPipeline.tla:202-209]. *)
Definition bug_executing_without_tool_policy (s s' : ktc_state) : Prop :=
  ktc_turn_live s = true /\
  ktc_turn_phase s = Tp_prompting /\
  ktc_decision_stage s = Ds_guard_ok /\
  s' = mk_ktc_state (ktc_turn_live s) Tp_executing (ktc_decision_stage s)
         (ktc_measurement_bound s) (ktc_selected_model_bound s).

Definition bug_select_without_measurement (s s' : ktc_state) : Prop :=
  ktc_turn_live s = true /\
  ktc_turn_phase s = Tp_prompting /\
  ktc_decision_stage s = Ds_undecided /\
  ktc_measurement_bound s = false /\
  s' = mk_ktc_state (ktc_turn_live s) (ktc_turn_phase s) Ds_tool_policy_selected
         (ktc_measurement_bound s) (ktc_selected_model_bound s).

(* Exact 8 distinct reachable states of [KeeperTurnCycle.tla:87-88]. *)
Definition ktc_s_idle : ktc_state := init_ktc_state.
Definition ktc_s_started : ktc_state :=
  mk_ktc_state true Tp_prompting Ds_undecided false false.
Definition ktc_s_measured : ktc_state :=
  mk_ktc_state true Tp_prompting Ds_undecided true false.
Definition ktc_s_guard_ok : ktc_state :=
  mk_ktc_state true Tp_prompting Ds_guard_ok true false.
Definition ktc_s_policy_selected : ktc_state :=
  mk_ktc_state true Tp_prompting Ds_tool_policy_selected true false.
Definition ktc_s_executing : ktc_state :=
  mk_ktc_state true Tp_executing Ds_tool_policy_selected true false.
Definition ktc_s_finalizing_done : ktc_state :=
  mk_ktc_state true Tp_finalizing Ds_tool_policy_selected true true.
Definition ktc_s_finalizing_exhausted : ktc_state :=
  mk_ktc_state true Tp_finalizing Ds_tool_policy_selected true false.

Definition ktc_reachable_states : list ktc_state :=
  [ ktc_s_idle
  ; ktc_s_started
  ; ktc_s_measured
  ; ktc_s_guard_ok
  ; ktc_s_policy_selected
  ; ktc_s_executing
  ; ktc_s_finalizing_done
  ; ktc_s_finalizing_exhausted
  ].

(* ── Reusable finite-domain tactics ────────────────────────────────── *)

Ltac solve_nodup :=
  repeat (apply NoDup_cons;
          [ let H := fresh "Hin" in intro H; simpl in H; intuition discriminate | ]);
  apply NoDup_nil.

Ltac split8 :=
  split; [| split; [| split; [| split; [| split; [| split; [| split]]]]]].

Ltac ktc_step_tac ctor :=
  eapply Ktc_reach_step;
  [ eapply ctor;
    (reflexivity || (left; reflexivity) || (right; reflexivity))
  | simpl ].

(* ── Theorem 1: All finite enumerations complete, NoDup, exact size ── *)

Theorem all_enumerations_complete_and_nodup :
  (forall p, In p all_turn_phases) /\
  NoDup all_turn_phases /\
  length all_turn_phases = 6 /\
  (forall e, In e all_turn_phase_edges) /\
  NoDup all_turn_phase_edges /\
  length all_turn_phase_edges = 19 /\
  (forall v, In v all_turn_phase_violations) /\
  NoDup all_turn_phase_violations /\
  length all_turn_phase_violations = 11 /\
  length all_turn_phases + length all_turn_phase_edges + length all_turn_phase_violations = 36 /\
  (forall d, In d all_decision_stages) /\
  NoDup all_decision_stages /\
  length all_decision_stages = 3 /\
  (forall a, In a all_decision_actives) /\
  NoDup all_decision_actives /\
  length all_decision_actives = 2.
Proof.
  repeat split.
  - intro p; destruct p; simpl; tauto.
  - solve_nodup.
  - intro e; destruct e; simpl; tauto.
  - solve_nodup.
  - intro v; destruct v; simpl; tauto.
  - solve_nodup.
  - intro d; destruct d; simpl; tauto.
  - solve_nodup.
  - intro a; destruct a; simpl; tauto.
  - solve_nodup.
Qed.

(* ── Theorem 2: turn_phase classification 3-way partition ──────────── *)

Theorem turn_phase_classification_partition_iff :
  (forall p, is_turn_idle p = true <-> p = Tp_idle) /\
  (forall p,
     is_turn_active p = true <->
     (p = Tp_prompting \/ p = Tp_routing \/ p = Tp_executing \/ p = Tp_finalizing)) /\
  (forall p, is_turn_terminal p = true <-> p = Tp_exhausted) /\
  (forall p,
     (is_turn_idle p = true /\ is_turn_active p = false /\ is_turn_terminal p = false) \/
     (is_turn_idle p = false /\ is_turn_active p = true /\ is_turn_terminal p = false) \/
     (is_turn_idle p = false /\ is_turn_active p = false /\ is_turn_terminal p = true)).
Proof.
  split; [| split; [| split]].
  - intro p; destruct p; simpl; split; intro H; try discriminate; reflexivity.
  - intro p; destruct p; simpl;
      (split;
       [ intro H; try discriminate;
         first [ left; reflexivity
               | right; left; reflexivity
               | right; right; left; reflexivity
               | right; right; right; reflexivity ]
       | intros [H | [H | [H | H]]]; try discriminate; reflexivity ]).
  - intro p; destruct p; simpl; split; intro H; try discriminate; reflexivity.
  - intro p; destruct p; simpl;
      first [ left; repeat split; reflexivity
            | right; left; repeat split; reflexivity
            | right; right; repeat split; reflexivity ].
Qed.

(* ── Theorem 3: decision_stage classification & active embedding ───── *)

Theorem decision_stage_classification_and_active_embedding_iff :
  (forall d, is_decision_idle d = true <-> d = Ds_undecided) /\
  (forall d,
     is_decision_active d = true <->
     (d = Ds_guard_ok \/ d = Ds_tool_policy_selected)) /\
  (forall d, is_decision_terminal d = false) /\
  (forall a1 a2, decision_active_to_stage a1 = decision_active_to_stage a2 -> a1 = a2) /\
  (forall a, decision_active_to_stage a <> Ds_undecided) /\
  (forall d, is_decision_active d = true <-> exists a, decision_active_to_stage a = d).
Proof.
  split; [| split; [| split; [| split; [| split]]]].
  - intro d; destruct d; simpl; split; intro H; try discriminate; reflexivity.
  - intro d; destruct d; simpl;
      (split;
       [ intro H; try discriminate; first [ left; reflexivity | right; reflexivity ]
       | intros [H | H]; try discriminate; reflexivity ]).
  - intro d; destruct d; reflexivity.
  - intros a1 a2 H; destruct a1, a2; simpl in H; try discriminate; reflexivity.
  - intros a H; destruct a; simpl in H; discriminate.
  - intro d; destruct d; simpl; split.
    + intro H; discriminate.
    + intros [a Ha]; destruct a; simpl in Ha; discriminate.
    + intros _; exists Da_guard_ok; reflexivity.
    + intros _; reflexivity.
    + intros _; exists Da_tool_policy_selected; reflexivity.
    + intros _; reflexivity.
Qed.

(* ── Theorem 4: Idempotent diagonal iff src = dst ──────────────────── *)

Theorem idempotent_diagonal_iff :
  forall src dst,
    resolve_turn_phase_transition src dst = Out_idempotent <-> src = dst.
Proof.
  intros src dst; destruct src, dst; simpl;
    split; intro H; try discriminate; reflexivity.
Qed.

(* ── Theorem 5: Edge soundness, injectivity, and bijection ─────────── *)

Theorem edge_soundness_completeness_and_bijection_iff :
  (forall e, fst (edge_endpoints e) <> snd (edge_endpoints e)) /\
  (forall e1 e2, edge_endpoints e1 = edge_endpoints e2 -> e1 = e2) /\
  (forall src dst e,
     resolve_turn_phase_transition src dst = Out_transition e <->
     edge_endpoints e = (src, dst)).
Proof.
  split; [| split].
  - intros e H; destruct e; simpl in H; discriminate.
  - intros e1 e2 H; destruct e1, e2; simpl in H; try discriminate; reflexivity.
  - intros src dst e; split.
    + destruct src, dst; simpl; intro H; try discriminate;
        inversion H; subst; reflexivity.
    + destruct e; simpl; intro H; inversion H; subst; reflexivity.
Qed.

(* ── Theorem 6: Violation soundness, injectivity, and bijection ────── *)

Theorem violation_soundness_completeness_and_bijection_iff :
  (forall v, fst (violation_endpoints v) <> snd (violation_endpoints v)) /\
  (forall v1 v2, violation_endpoints v1 = violation_endpoints v2 -> v1 = v2) /\
  (forall src dst v,
     resolve_turn_phase_transition src dst = Out_violation v <->
     violation_endpoints v = (src, dst)).
Proof.
  split; [| split].
  - intros v H; destruct v; simpl in H; discriminate.
  - intros v1 v2 H; destruct v1, v2; simpl in H; try discriminate; reflexivity.
  - intros src dst v; split.
    + destruct src, dst; simpl; intro H; try discriminate;
        inversion H; subst; reflexivity.
    + destruct v; simpl; intro H; inversion H; subst; reflexivity.
Qed.

(* ── Theorem 7: Turn_idle entry & exit gates ───────────────────────── *)

Theorem idle_entry_and_exit_gate_iff :
  (forall src,
     src <> Tp_idle ->
     exists v, resolve_turn_phase_transition src Tp_idle = Out_violation v) /\
  (forall dst,
     dst <> Tp_idle ->
     (resolve_turn_phase_transition Tp_idle dst = Out_transition Edge_idle_to_prompting <->
      dst = Tp_prompting) /\
     (dst <> Tp_prompting ->
      exists v, resolve_turn_phase_transition Tp_idle dst = Out_violation v)).
Proof.
  split.
  - intros src Hne; destruct src; simpl.
    + exfalso; apply Hne; reflexivity.
    + exists Viol_prompting_to_idle; reflexivity.
    + exists Viol_routing_to_idle; reflexivity.
    + exists Viol_executing_to_idle; reflexivity.
    + exists Viol_finalizing_to_idle; reflexivity.
    + exists Viol_exhausted_to_idle; reflexivity.
  - intros dst Hne; destruct dst; simpl.
    + exfalso; apply Hne; reflexivity.
    + split; [ split; intros _; reflexivity | intro H; exfalso; apply H; reflexivity ].
    + split; [ split; intro H; discriminate | intros _; exists Viol_idle_to_routing; reflexivity ].
    + split; [ split; intro H; discriminate | intros _; exists Viol_idle_to_executing; reflexivity ].
    + split; [ split; intro H; discriminate | intros _; exists Viol_idle_to_finalizing; reflexivity ].
    + split; [ split; intro H; discriminate | intros _; exists Viol_idle_to_exhausted; reflexivity ].
Qed.

(* ── Theorem 8: Finalizing entry requires Prompting or Executing ───── *)

Theorem finalizing_entry_requires_prompting_or_executing_iff :
  forall src,
    (exists e, resolve_turn_phase_transition src Tp_finalizing = Out_transition e) <->
    (src = Tp_prompting \/ src = Tp_executing).
Proof.
  intro src; destruct src; simpl; split.
  - intros [e He]; discriminate.
  - intros [H | H]; discriminate.
  - intros _; left; reflexivity.
  - intros _; exists Edge_prompting_to_finalizing; reflexivity.
  - intros [e He]; discriminate.
  - intros [H | H]; discriminate.
  - intros _; right; reflexivity.
  - intros _; exists Edge_executing_to_finalizing; reflexivity.
  - intros [e He]; discriminate.
  - intros [H | H]; discriminate.
  - intros [e He]; discriminate.
  - intros [H | H]; discriminate.
Qed.

(* ── Theorem 9: Exact outgoing valid targets for all 5 non-idle phases ─ *)

Theorem non_idle_outgoing_transitions_iff :
  (forall dst,
     (exists e, resolve_turn_phase_transition Tp_prompting dst = Out_transition e) <->
     (dst = Tp_routing \/ dst = Tp_executing \/ dst = Tp_finalizing \/ dst = Tp_exhausted)) /\
  (forall dst,
     (exists e, resolve_turn_phase_transition Tp_routing dst = Out_transition e) <->
     (dst = Tp_prompting \/ dst = Tp_executing \/ dst = Tp_exhausted)) /\
  (forall dst,
     (exists e, resolve_turn_phase_transition Tp_executing dst = Out_transition e) <->
     (dst = Tp_prompting \/ dst = Tp_routing \/ dst = Tp_finalizing \/ dst = Tp_exhausted)) /\
  (forall dst,
     (exists e, resolve_turn_phase_transition Tp_finalizing dst = Out_transition e) <->
     (dst = Tp_prompting \/ dst = Tp_routing \/ dst = Tp_executing \/ dst = Tp_exhausted)) /\
  (forall dst,
     (exists e, resolve_turn_phase_transition Tp_exhausted dst = Out_transition e) <->
     (dst = Tp_prompting \/ dst = Tp_routing \/ dst = Tp_executing)).
Proof.
  split; [| split; [| split; [| split]]].
  - intro dst; destruct dst; simpl; split;
      try (intros [e He]; discriminate);
      try (intros [H | [H | [H | H]]]; discriminate);
      try (intros _; first [ left; reflexivity | right; left; reflexivity | right; right; left; reflexivity | right; right; right; reflexivity ]);
      intros _; eexists; reflexivity.
  - intro dst; destruct dst; simpl; split;
      try (intros [e He]; discriminate);
      try (intros [H | [H | H]]; discriminate);
      try (intros _; first [ left; reflexivity | right; left; reflexivity | right; right; reflexivity ]);
      intros _; eexists; reflexivity.
  - intro dst; destruct dst; simpl; split;
      try (intros [e He]; discriminate);
      try (intros [H | [H | [H | H]]]; discriminate);
      try (intros _; first [ left; reflexivity | right; left; reflexivity | right; right; left; reflexivity | right; right; right; reflexivity ]);
      intros _; eexists; reflexivity.
  - intro dst; destruct dst; simpl; split;
      try (intros [e He]; discriminate);
      try (intros [H | [H | [H | H]]]; discriminate);
      try (intros _; first [ left; reflexivity | right; left; reflexivity | right; right; left; reflexivity | right; right; right; reflexivity ]);
      intros _; eexists; reflexivity.
  - intro dst; destruct dst; simpl; split;
      try (intros [e He]; discriminate);
      try (intros [H | [H | H]]; discriminate);
      try (intros _; first [ left; reflexivity | right; left; reflexivity | right; right; reflexivity ]);
      intros _; eexists; reflexivity.
Qed.

(* ── Theorem 10: Exhausted re-entry & TLA+ terminal boundary ───────── *)

Theorem exhausted_reentry_and_tla_terminal_boundary :
  is_turn_terminal Tp_exhausted = true /\
  resolve_turn_phase_transition Tp_exhausted Tp_prompting =
    Out_transition Edge_exhausted_to_prompting /\
  resolve_turn_phase_transition Tp_exhausted Tp_routing =
    Out_transition Edge_exhausted_to_routing /\
  resolve_turn_phase_transition Tp_exhausted Tp_executing =
    Out_transition Edge_exhausted_to_executing /\
  resolve_turn_phase_transition Tp_exhausted Tp_idle =
    Out_violation Viol_exhausted_to_idle /\
  resolve_turn_phase_transition Tp_exhausted Tp_finalizing =
    Out_violation Viol_exhausted_to_finalizing /\
  resolve_turn_phase_transition Tp_exhausted Tp_exhausted = Out_idempotent.
Proof.
  repeat split; reflexivity.
Qed.

(* ── Theorem 11: Unified KeeperTurnCycle + KeeperDecisionPipeline safety ─ *)

Theorem tla_turn_cycle_and_decision_pipeline_safety :
  tla_ktc_safety_inv init_ktc_state /\
  (forall s s',
     tla_ktc_safety_inv s ->
     tla_ktc_step s s' ->
     tla_ktc_safety_inv s') /\
  (forall s,
     tla_ktc_reachable init_ktc_state s ->
     tla_ktc_safety_inv s).
Proof.
  assert (Hinit : tla_ktc_safety_inv init_ktc_state).
  { unfold tla_ktc_safety_inv, inv_no_live_turn_clears_state,
      inv_idle_requires_not_live, inv_idle_requires_undecided,
      inv_guard_ok_requires_measurement,
      inv_decision_boundary_requires_measurement,
      inv_executing_requires_tool_policy,
      inv_selected_model_requires_finalizing, inv_ktc_reachable_phases,
      init_ktc_state; simpl.
    split8.
    - intros _; repeat split; reflexivity.
    - intros _; reflexivity.
    - intros _; reflexivity.
    - intro H; discriminate.
    - intro H; discriminate.
    - intro H; discriminate.
    - intro H; discriminate.
    - left; reflexivity. }
  assert (Hpres : forall s s', tla_ktc_safety_inv s -> tla_ktc_step s s' -> tla_ktc_safety_inv s').
  { intros s s' Hinv Hstep.
    destruct Hinv as [Hnl [Hidle_nl [Hidle_und [Hgok [Hdec_meas [Hexec [Hsel Hph]]]]]]].
    inversion Hstep; subst;
      destruct s as [lv ph ds mb sm];
      unfold inv_no_live_turn_clears_state, inv_idle_requires_not_live,
        inv_idle_requires_undecided, inv_guard_ok_requires_measurement,
        inv_decision_boundary_requires_measurement,
        inv_executing_requires_tool_policy,
        inv_selected_model_requires_finalizing, inv_ktc_reachable_phases in *;
      simpl in *.
    - (* Ktc_start_turn *)
      unfold tla_ktc_safety_inv, inv_no_live_turn_clears_state,
        inv_idle_requires_not_live, inv_idle_requires_undecided,
        inv_guard_ok_requires_measurement,
        inv_decision_boundary_requires_measurement,
        inv_executing_requires_tool_policy,
        inv_selected_model_requires_finalizing, inv_ktc_reachable_phases; simpl.
      split8; try (intro Hx; discriminate).
      right; left; reflexivity.
    - (* Ktc_bind_measurement *)
      subst lv ph ds mb.
      unfold tla_ktc_safety_inv, inv_no_live_turn_clears_state,
        inv_idle_requires_not_live, inv_idle_requires_undecided,
        inv_guard_ok_requires_measurement,
        inv_decision_boundary_requires_measurement,
        inv_executing_requires_tool_policy,
        inv_selected_model_requires_finalizing, inv_ktc_reachable_phases; simpl.
      split8; try (intro Hx; discriminate).
      + intro Hsm. destruct (Hsel Hsm) as [_ [Hp _]]. discriminate.
      + right; left; reflexivity.
    - (* Ktc_guard_ok *)
      subst lv ph mb ds.
      unfold tla_ktc_safety_inv, inv_no_live_turn_clears_state,
        inv_idle_requires_not_live, inv_idle_requires_undecided,
        inv_guard_ok_requires_measurement,
        inv_decision_boundary_requires_measurement,
        inv_executing_requires_tool_policy,
        inv_selected_model_requires_finalizing, inv_ktc_reachable_phases; simpl.
      split8; try (intro Hx; discriminate).
      + intros _; repeat split; reflexivity.
      + intros _; split; reflexivity.
      + intro Hsm. destruct (Hsel Hsm) as [_ [Hp _]]. discriminate.
      + right; left; reflexivity.
    - (* Ktc_select_tool_policy *)
      subst lv ph mb.
      unfold tla_ktc_safety_inv, inv_no_live_turn_clears_state,
        inv_idle_requires_not_live, inv_idle_requires_undecided,
        inv_guard_ok_requires_measurement,
        inv_decision_boundary_requires_measurement,
        inv_executing_requires_tool_policy,
        inv_selected_model_requires_finalizing, inv_ktc_reachable_phases; simpl.
      split8; try (intro Hx; discriminate).
      + intros _; split; reflexivity.
      + intro Hsm. destruct (Hsel Hsm) as [_ [Hp _]]. discriminate.
      + right; left; reflexivity.
    - (* Ktc_enter_executing *)
      subst lv ph ds.
      unfold tla_ktc_safety_inv, inv_no_live_turn_clears_state,
        inv_idle_requires_not_live, inv_idle_requires_undecided,
        inv_guard_ok_requires_measurement,
        inv_decision_boundary_requires_measurement,
        inv_executing_requires_tool_policy,
        inv_selected_model_requires_finalizing, inv_ktc_reachable_phases; simpl.
      split8; try (intro Hx; discriminate).
      + intros _; exact (Hdec_meas eq_refl).
      + intros _; split; reflexivity.
      + intro Hsm. destruct (Hsel Hsm) as [_ [Hp _]]. discriminate.
      + right; right; left; reflexivity.
    - (* Ktc_runtime_done *)
      subst lv ph.
      destruct (Hexec eq_refl) as [_ Hds].
      subst ds.
      unfold tla_ktc_safety_inv, inv_no_live_turn_clears_state,
        inv_idle_requires_not_live, inv_idle_requires_undecided,
        inv_guard_ok_requires_measurement,
        inv_decision_boundary_requires_measurement,
        inv_executing_requires_tool_policy,
        inv_selected_model_requires_finalizing, inv_ktc_reachable_phases; simpl.
      split8; try (intro Hx; discriminate).
      + intros _; exact (Hdec_meas eq_refl).
      + intros _; repeat split; reflexivity.
      + right; right; right; reflexivity.
    - (* Ktc_runtime_exhausted *)
      subst lv ph.
      destruct (Hexec eq_refl) as [_ Hds].
      subst ds.
      unfold tla_ktc_safety_inv, inv_no_live_turn_clears_state,
        inv_idle_requires_not_live, inv_idle_requires_undecided,
        inv_guard_ok_requires_measurement,
        inv_decision_boundary_requires_measurement,
        inv_executing_requires_tool_policy,
        inv_selected_model_requires_finalizing, inv_ktc_reachable_phases; simpl.
      split8; try (intro Hx; discriminate).
      + intros _; exact (Hdec_meas eq_refl).
      + intro Hsm. destruct (Hsel Hsm) as [_ [Hp _]]. discriminate.
      + right; right; right; reflexivity.
    - (* Ktc_finish_turn *)
      exact Hinit. }
  split; [ exact Hinit | split; [ exact Hpres | ] ].
  assert (Hgen : forall s1 s2,
    tla_ktc_reachable s1 s2 -> tla_ktc_safety_inv s1 -> tla_ktc_safety_inv s2).
  { intros s1 s2 Hreach.
    induction Hreach as [ x | x y z Hxy Hyz IH ].
    - intro Hx; exact Hx.
    - intro Hx; apply IH; exact (Hpres x y Hx Hxy). }
  intros s Hreach; exact (Hgen init_ktc_state s Hreach Hinit).
Qed.

(* ── Theorem 12: BugExecutingWithoutToolPolicy (KeeperTurnCycle.tla) ─ *)

Theorem bug_executing_without_tool_policy_refuted :
  let s := ktc_s_guard_ok in
  let s' := mk_ktc_state true Tp_executing Ds_guard_ok true false in
  tla_ktc_reachable init_ktc_state s /\
  tla_ktc_safety_inv s /\
  bug_executing_without_tool_policy s s' /\
  ~ tla_ktc_step s s' /\
  ~ inv_executing_requires_tool_policy s'.
Proof.
  destruct tla_turn_cycle_and_decision_pipeline_safety as [_ [_ Hreach_inv]].
  assert (Hreach : tla_ktc_reachable init_ktc_state ktc_s_guard_ok).
  { ktc_step_tac Ktc_start_turn.
    ktc_step_tac Ktc_bind_measurement.
    ktc_step_tac Ktc_guard_ok.
    apply Ktc_reach_refl. }
  split; [ exact Hreach | split; [ exact (Hreach_inv _ Hreach) | split; [| split]]].
  - unfold bug_executing_without_tool_policy, ktc_s_guard_ok; repeat split; reflexivity.
  - intro Hstep; inversion Hstep; simpl in *; try discriminate.
  - intro Hinv; destruct (Hinv eq_refl) as [_ Hds]; simpl in Hds; discriminate.
Qed.

(* ── Theorem 13: BugSelectWithoutMeasurement (KeeperDecisionPipeline.tla) ─ *)

Theorem bug_select_without_measurement_refuted :
  let s := ktc_s_started in
  let s' := mk_ktc_state true Tp_prompting Ds_tool_policy_selected false false in
  tla_ktc_reachable init_ktc_state s /\
  tla_ktc_safety_inv s /\
  bug_select_without_measurement s s' /\
  ~ tla_ktc_step s s' /\
  ~ inv_decision_boundary_requires_measurement s'.
Proof.
  destruct tla_turn_cycle_and_decision_pipeline_safety as [_ [_ Hreach_inv]].
  assert (Hreach : tla_ktc_reachable init_ktc_state ktc_s_started).
  { ktc_step_tac Ktc_start_turn.
    apply Ktc_reach_refl. }
  split; [ exact Hreach | split; [ exact (Hreach_inv _ Hreach) | split; [| split]]].
  - unfold bug_select_without_measurement, ktc_s_started; repeat split; reflexivity.
  - intro Hstep; inversion Hstep; simpl in *; try discriminate.
  - intro Hinv; destruct (Hinv eq_refl) as [_ Hmb]; simpl in Hmb; discriminate.
Qed.

(* ── Theorem 14: All 11 forbidden GADT shortcuts rejected ──────────── *)

Theorem forbidden_gadt_shortcuts_rejected :
  resolve_turn_phase_transition Tp_idle Tp_routing = Out_violation Viol_idle_to_routing /\
  resolve_turn_phase_transition Tp_idle Tp_executing = Out_violation Viol_idle_to_executing /\
  resolve_turn_phase_transition Tp_idle Tp_finalizing = Out_violation Viol_idle_to_finalizing /\
  resolve_turn_phase_transition Tp_idle Tp_exhausted = Out_violation Viol_idle_to_exhausted /\
  resolve_turn_phase_transition Tp_prompting Tp_idle = Out_violation Viol_prompting_to_idle /\
  resolve_turn_phase_transition Tp_routing Tp_idle = Out_violation Viol_routing_to_idle /\
  resolve_turn_phase_transition Tp_executing Tp_idle = Out_violation Viol_executing_to_idle /\
  resolve_turn_phase_transition Tp_finalizing Tp_idle = Out_violation Viol_finalizing_to_idle /\
  resolve_turn_phase_transition Tp_exhausted Tp_idle = Out_violation Viol_exhausted_to_idle /\
  resolve_turn_phase_transition Tp_routing Tp_finalizing = Out_violation Viol_routing_to_finalizing /\
  resolve_turn_phase_transition Tp_exhausted Tp_finalizing = Out_violation Viol_exhausted_to_finalizing.
Proof.
  repeat split; reflexivity.
Qed.

(* ── Theorem 15: Exact 8-state KTC reachability graph & 1-step FinishTurn ─ *)

Theorem ktc_exact_8_reachable_states_iff_and_1step_finish :
  NoDup ktc_reachable_states /\
  length ktc_reachable_states = 8 /\
  (forall s, tla_ktc_reachable init_ktc_state s <-> In s ktc_reachable_states) /\
  (forall s,
     tla_ktc_reachable init_ktc_state s ->
     ktc_turn_live s = true ->
     tla_ktc_step s init_ktc_state).
Proof.
  assert (Hclosed : forall s1 s2,
    In s1 ktc_reachable_states -> tla_ktc_step s1 s2 -> In s2 ktc_reachable_states).
  { intros s1 s2 Hin Hstep.
    simpl in Hin.
    destruct Hin as [H | [H | [H | [H | [H | [H | [H | [H | []]]]]]]]];
      subst s1;
      inversion Hstep; simpl in *; try discriminate;
      unfold ktc_reachable_states, ktc_s_idle, ktc_s_started, ktc_s_measured,
        ktc_s_guard_ok, ktc_s_policy_selected, ktc_s_executing,
        ktc_s_finalizing_done, ktc_s_finalizing_exhausted, init_ktc_state;
      simpl; tauto. }
  assert (Hto : forall s, tla_ktc_reachable init_ktc_state s -> In s ktc_reachable_states).
  { assert (Hgen : forall s1 s2,
      tla_ktc_reachable s1 s2 -> In s1 ktc_reachable_states -> In s2 ktc_reachable_states).
    { intros s1 s2 Hreach.
      induction Hreach as [ x | x y z Hxy Hyz IH ].
      - intro Hx; exact Hx.
      - intro Hx; apply IH; exact (Hclosed x y Hx Hxy). }
    intros s Hreach.
    apply (Hgen init_ktc_state s Hreach).
    simpl; left; reflexivity. }
  assert (Hfrom : forall s, In s ktc_reachable_states -> tla_ktc_reachable init_ktc_state s).
  { intros s Hin.
    simpl in Hin.
    destruct Hin as [H | [H | [H | [H | [H | [H | [H | [H | []]]]]]]]]; subst s.
    - (* ktc_s_idle *)
      apply Ktc_reach_refl.
    - (* ktc_s_started *)
      ktc_step_tac Ktc_start_turn.
      apply Ktc_reach_refl.
    - (* ktc_s_measured *)
      ktc_step_tac Ktc_start_turn.
      ktc_step_tac Ktc_bind_measurement.
      apply Ktc_reach_refl.
    - (* ktc_s_guard_ok *)
      ktc_step_tac Ktc_start_turn.
      ktc_step_tac Ktc_bind_measurement.
      ktc_step_tac Ktc_guard_ok.
      apply Ktc_reach_refl.
    - (* ktc_s_policy_selected *)
      ktc_step_tac Ktc_start_turn.
      ktc_step_tac Ktc_bind_measurement.
      ktc_step_tac Ktc_select_tool_policy.
      apply Ktc_reach_refl.
    - (* ktc_s_executing *)
      ktc_step_tac Ktc_start_turn.
      ktc_step_tac Ktc_bind_measurement.
      ktc_step_tac Ktc_select_tool_policy.
      ktc_step_tac Ktc_enter_executing.
      apply Ktc_reach_refl.
    - (* ktc_s_finalizing_done *)
      ktc_step_tac Ktc_start_turn.
      ktc_step_tac Ktc_bind_measurement.
      ktc_step_tac Ktc_select_tool_policy.
      ktc_step_tac Ktc_enter_executing.
      ktc_step_tac Ktc_runtime_done.
      apply Ktc_reach_refl.
    - (* ktc_s_finalizing_exhausted *)
      ktc_step_tac Ktc_start_turn.
      ktc_step_tac Ktc_bind_measurement.
      ktc_step_tac Ktc_select_tool_policy.
      ktc_step_tac Ktc_enter_executing.
      ktc_step_tac Ktc_runtime_exhausted.
      apply Ktc_reach_refl. }
  split; [| split; [| split]].
  - unfold ktc_reachable_states, ktc_s_idle, ktc_s_started, ktc_s_measured,
      ktc_s_guard_ok, ktc_s_policy_selected, ktc_s_executing,
      ktc_s_finalizing_done, ktc_s_finalizing_exhausted, init_ktc_state.
    solve_nodup.
  - reflexivity.
  - intro s; split; [ exact (Hto s) | exact (Hfrom s) ].
  - intros s Hreach Hlive.
    specialize (Hto s Hreach).
    simpl in Hto.
    destruct Hto as [H | [H | [H | [H | [H | [H | [H | [H | []]]]]]]]]; subst s;
      simpl in Hlive; try discriminate;
      eapply Ktc_finish_turn; reflexivity.
Qed.
