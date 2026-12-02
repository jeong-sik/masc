(** Keeper_state_machine lifecycle laws, pure RFC-0002 transition core, and
    mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to
    [lib/keeper_registry/keeper_state_machine_laws.{ml,mli}].

    Outside the Rocq proof boundary (in
    [lib/keeper_registry/keeper_state_machine_types.ml] and
    [lib/keeper_registry/keeper_state_machine.ml]):
    - String rendering ([phase_to_string], [phase_of_string], [event_to_string],
      [transition_error_to_string], [Log_lifecycle] string literals, and
      [Invalid_transition] reason formatting).
    - Wall-clock [timestamp : float] passthrough on [transition_result].
    - [Attribution.t] / [Yojson.Safe.t] envelope rendering
      ([attribution_of_transition]).
    - Observational event payloads ([consecutive], [attempt], [context_ratio],
      [message_count], [token_count], [outcome], [preserve_system], [reason]),
      which are deliberately excluded from [event] below so the deterministic
      core structurally obeys [docs/constitution.xml] (<forbidden id="magic_number">
      and <forbidden id="budget_gate">).
    - [ExtrOcamlBasic] mapping Rocq [bool], [list], and [prod] to OCaml's
      built-in types. *)

From Coq Require Import List Bool Arith Lia.
Import ListNotations.

(** * Lifecycle phases and predicates *)

Inductive phase : Type :=
| Offline
| Running
| Failing
| Draining
| Paused
| Stopped
| Crashed
| Restarting.

Definition all_phases : list phase :=
  [ Offline; Running; Failing; Draining; Paused; Stopped; Crashed; Restarting ].

Definition phase_eqb (a b : phase) : bool :=
  match a with
  | Offline =>
      match b with
      | Offline => true
      | Running => false
      | Failing => false
      | Draining => false
      | Paused => false
      | Stopped => false
      | Crashed => false
      | Restarting => false
      end
  | Running =>
      match b with
      | Offline => false
      | Running => true
      | Failing => false
      | Draining => false
      | Paused => false
      | Stopped => false
      | Crashed => false
      | Restarting => false
      end
  | Failing =>
      match b with
      | Offline => false
      | Running => false
      | Failing => true
      | Draining => false
      | Paused => false
      | Stopped => false
      | Crashed => false
      | Restarting => false
      end
  | Draining =>
      match b with
      | Offline => false
      | Running => false
      | Failing => false
      | Draining => true
      | Paused => false
      | Stopped => false
      | Crashed => false
      | Restarting => false
      end
  | Paused =>
      match b with
      | Offline => false
      | Running => false
      | Failing => false
      | Draining => false
      | Paused => true
      | Stopped => false
      | Crashed => false
      | Restarting => false
      end
  | Stopped =>
      match b with
      | Offline => false
      | Running => false
      | Failing => false
      | Draining => false
      | Paused => false
      | Stopped => true
      | Crashed => false
      | Restarting => false
      end
  | Crashed =>
      match b with
      | Offline => false
      | Running => false
      | Failing => false
      | Draining => false
      | Paused => false
      | Stopped => false
      | Crashed => true
      | Restarting => false
      end
  | Restarting =>
      match b with
      | Offline => false
      | Running => false
      | Failing => false
      | Draining => false
      | Paused => false
      | Stopped => false
      | Crashed => false
      | Restarting => true
      end
  end.

Definition is_terminal (p : phase) : bool :=
  match p with
  | Stopped => true
  | Offline => false
  | Running => false
  | Failing => false
  | Draining => false
  | Paused => false
  | Crashed => false
  | Restarting => false
  end.

Definition can_execute_turn (p : phase) : bool :=
  match p with
  | Running => true
  | Failing => true
  | Offline => false
  | Draining => false
  | Paused => false
  | Stopped => false
  | Crashed => false
  | Restarting => false
  end.

Definition can_transition (from_phase to_phase : phase) : bool :=
  match from_phase with
  | Stopped => false
  | Offline =>
      match to_phase with
      | Running => true
      | Stopped => true
      | Draining => true
      | Offline => false
      | Failing => false
      | Paused => false
      | Crashed => false
      | Restarting => false
      end
  | Running =>
      match to_phase with
      | Failing => true
      | Draining => true
      | Paused => true
      | Stopped => true
      | Crashed => true
      | Offline => false
      | Running => false
      | Restarting => false
      end
  | Failing =>
      match to_phase with
      | Running => true
      | Crashed => true
      | Draining => true
      | Paused => true
      | Offline => false
      | Failing => false
      | Stopped => false
      | Restarting => false
      end
  | Draining =>
      match to_phase with
      | Stopped => true
      | Crashed => true
      | Offline => false
      | Running => false
      | Failing => false
      | Draining => false
      | Paused => false
      | Restarting => false
      end
  | Paused =>
      match to_phase with
      | Running => true
      | Failing => true
      | Draining => true
      | Stopped => true
      | Crashed => true
      | Offline => true
      | Restarting => true
      | Paused => false
      end
  | Crashed =>
      match to_phase with
      | Restarting => true
      | Offline => false
      | Running => false
      | Failing => false
      | Draining => false
      | Paused => false
      | Stopped => false
      | Crashed => false
      end
  | Restarting =>
      match to_phase with
      | Running => true
      | Crashed => true
      | Draining => true
      | Paused => true
      | Offline => false
      | Failing => false
      | Stopped => false
      | Restarting => false
      end
  end.

(** * Observable conditions and priority-ordered phase derivation *)

Record conditions : Type := mk_conditions {
  launch_pending : bool;
  fiber_alive : bool;
  heartbeat_healthy : bool;
  turn_healthy : bool;
  context_handoff_needed : bool;
  operator_paused : bool;
  stop_requested : bool;
  restart_requested : bool;
  drain_complete : bool
}.

Definition default_conditions : conditions :=
  mk_conditions false false true true false false false false false.

Definition derive_phase (c : conditions) : phase :=
  if (if c.(stop_requested) then c.(drain_complete) else false)
  then Stopped
  else if (if c.(launch_pending) then (if c.(fiber_alive) then false else true) else false)
  then Offline
  else if (if c.(fiber_alive) then false else c.(restart_requested))
  then Restarting
  else if (if c.(fiber_alive) then false else true)
  then Crashed
  else if c.(stop_requested)
  then Draining
  else if c.(operator_paused)
  then Paused
  else if (if c.(heartbeat_healthy) then (if c.(turn_healthy) then false else true) else true)
  then Failing
  else Running.

(** * Typed lifecycle events and condition updates *)

Inductive event : Type :=
| Heartbeat_ok
| Heartbeat_failed
| Turn_succeeded
| Turn_failed
| Context_measured (handoff : bool)
| Operator_pause
| Operator_resume
| Stop_requested
| Drain_complete
| Fiber_started
| Fiber_terminated
| Supervisor_restart_attempt
| Operator_clear_requested.

Definition update_conditions (c : conditions) (ev : event) : conditions :=
  match ev with
  | Heartbeat_ok =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        true
        c.(turn_healthy)
        c.(context_handoff_needed)
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Heartbeat_failed =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        false
        c.(turn_healthy)
        c.(context_handoff_needed)
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Turn_succeeded =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(heartbeat_healthy)
        true
        c.(context_handoff_needed)
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Turn_failed =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(heartbeat_healthy)
        false
        c.(context_handoff_needed)
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Context_measured handoff =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(heartbeat_healthy)
        c.(turn_healthy)
        handoff
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Operator_pause =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(heartbeat_healthy)
        c.(turn_healthy)
        c.(context_handoff_needed)
        true
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Operator_resume =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(heartbeat_healthy)
        c.(turn_healthy)
        c.(context_handoff_needed)
        false
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Stop_requested =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(heartbeat_healthy)
        c.(turn_healthy)
        c.(context_handoff_needed)
        c.(operator_paused)
        true
        c.(restart_requested)
        c.(drain_complete)
  | Drain_complete =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(heartbeat_healthy)
        c.(turn_healthy)
        c.(context_handoff_needed)
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        true
  | Fiber_started =>
      mk_conditions
        false
        true
        true
        true
        c.(context_handoff_needed)
        c.(operator_paused)
        false
        false
        false
  | Fiber_terminated =>
      mk_conditions
        c.(launch_pending)
        false
        c.(heartbeat_healthy)
        c.(turn_healthy)
        c.(context_handoff_needed)
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Supervisor_restart_attempt =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(heartbeat_healthy)
        c.(turn_healthy)
        c.(context_handoff_needed)
        c.(operator_paused)
        c.(stop_requested)
        true
        c.(drain_complete)
  | Operator_clear_requested => c
  end.

(** * Symbolic entry actions and pure transition evaluation *)

Inductive entry_event_kind : Type :=
| Lifecycle_draining
| Lifecycle_stopped
| Lifecycle_failing
| Lifecycle_paused
| Lifecycle_restarting
| Lifecycle_restarted
| Lifecycle_recovered
| Lifecycle_resumed.

Inductive entry_detail_kind : Type :=
| Detail_empty
| Detail_drain_complete
| Detail_operator_request
| Detail_supervisor_restart_requested
| Detail_fiber_launched
| Detail_failure_counters_reset
| Detail_fiber_recovered
| Detail_event_name.

Definition entry_actions_for
    (prev_p new_p : phase) (ev : event) : list (entry_event_kind * entry_detail_kind) :=
  match new_p with
  | Draining => [ (Lifecycle_draining, Detail_empty) ]
  | Stopped =>
      let detail :=
        match ev with
        | Drain_complete => Detail_drain_complete
        | Heartbeat_ok => Detail_event_name
        | Heartbeat_failed => Detail_event_name
        | Turn_succeeded => Detail_event_name
        | Turn_failed => Detail_event_name
        | Context_measured _ => Detail_event_name
        | Operator_pause => Detail_event_name
        | Operator_resume => Detail_event_name
        | Stop_requested => Detail_event_name
        | Fiber_started => Detail_event_name
        | Fiber_terminated => Detail_event_name
        | Supervisor_restart_attempt => Detail_event_name
        | Operator_clear_requested => Detail_event_name
        end
      in
      [ (Lifecycle_stopped, detail) ]
  | Failing => [ (Lifecycle_failing, Detail_event_name) ]
  | Paused =>
      let detail :=
        match ev with
        | Operator_pause => Detail_operator_request
        | Heartbeat_ok => Detail_event_name
        | Heartbeat_failed => Detail_event_name
        | Turn_succeeded => Detail_event_name
        | Turn_failed => Detail_event_name
        | Context_measured _ => Detail_event_name
        | Operator_resume => Detail_event_name
        | Stop_requested => Detail_event_name
        | Drain_complete => Detail_event_name
        | Fiber_started => Detail_event_name
        | Fiber_terminated => Detail_event_name
        | Supervisor_restart_attempt => Detail_event_name
        | Operator_clear_requested => Detail_event_name
        end
      in
      [ (Lifecycle_paused, detail) ]
  | Restarting =>
      match prev_p with
      | Crashed => [ (Lifecycle_restarting, Detail_supervisor_restart_requested) ]
      | Offline => []
      | Running => []
      | Failing => []
      | Draining => []
      | Paused => []
      | Stopped => []
      | Restarting => []
      end
  | Running =>
      match prev_p with
      | Restarting => [ (Lifecycle_restarted, Detail_fiber_launched) ]
      | Failing => [ (Lifecycle_recovered, Detail_failure_counters_reset) ]
      | Paused =>
          let detail :=
            match ev with
            | Operator_resume => Detail_operator_request
            | Fiber_terminated => Detail_fiber_recovered
            | Heartbeat_ok => Detail_event_name
            | Heartbeat_failed => Detail_event_name
            | Turn_succeeded => Detail_event_name
            | Turn_failed => Detail_event_name
            | Context_measured _ => Detail_event_name
            | Operator_pause => Detail_event_name
            | Stop_requested => Detail_event_name
            | Drain_complete => Detail_event_name
            | Fiber_started => Detail_event_name
            | Supervisor_restart_attempt => Detail_event_name
            | Operator_clear_requested => Detail_event_name
            end
          in
          [ (Lifecycle_resumed, detail) ]
      | Offline => []
      | Running => []
      | Draining => []
      | Stopped => []
      | Crashed => []
      end
  | Offline => []
  | Crashed => []
  end.

Record transition_step : Type := mk_transition_step {
  prev_phase : phase;
  new_phase : phase;
  updated_conditions : conditions;
  entry_actions : list (entry_event_kind * entry_detail_kind)
}.

Inductive transition_error : Type :=
| Terminal_state_err (current : phase)
| Invalid_transition_err (from_p : phase) (to_p : phase).

Inductive transition_outcome : Type :=
| Ok_tr (step : transition_step)
| Err_tr (err : transition_error).

Definition apply_event
    (current_p : phase) (c : conditions) (ev : event) : transition_outcome :=
  match current_p with
  | Stopped => Err_tr (Terminal_state_err Stopped)
  | Offline =>
      let c' := update_conditions c ev in
      let new_p := derive_phase c' in
      if phase_eqb new_p Offline
      then Ok_tr (mk_transition_step Offline new_p c' [])
      else if can_transition Offline new_p
      then Ok_tr (mk_transition_step Offline new_p c' (entry_actions_for Offline new_p ev))
      else Err_tr (Invalid_transition_err Offline new_p)
  | Running =>
      let c' := update_conditions c ev in
      let new_p := derive_phase c' in
      if phase_eqb new_p Running
      then Ok_tr (mk_transition_step Running new_p c' [])
      else if can_transition Running new_p
      then Ok_tr (mk_transition_step Running new_p c' (entry_actions_for Running new_p ev))
      else Err_tr (Invalid_transition_err Running new_p)
  | Failing =>
      let c' := update_conditions c ev in
      let new_p := derive_phase c' in
      if phase_eqb new_p Failing
      then Ok_tr (mk_transition_step Failing new_p c' [])
      else if can_transition Failing new_p
      then Ok_tr (mk_transition_step Failing new_p c' (entry_actions_for Failing new_p ev))
      else Err_tr (Invalid_transition_err Failing new_p)
  | Draining =>
      let c' := update_conditions c ev in
      let new_p := derive_phase c' in
      if phase_eqb new_p Draining
      then Ok_tr (mk_transition_step Draining new_p c' [])
      else if can_transition Draining new_p
      then Ok_tr (mk_transition_step Draining new_p c' (entry_actions_for Draining new_p ev))
      else Err_tr (Invalid_transition_err Draining new_p)
  | Paused =>
      let c' := update_conditions c ev in
      let new_p := derive_phase c' in
      if phase_eqb new_p Paused
      then Ok_tr (mk_transition_step Paused new_p c' [])
      else if can_transition Paused new_p
      then Ok_tr (mk_transition_step Paused new_p c' (entry_actions_for Paused new_p ev))
      else Err_tr (Invalid_transition_err Paused new_p)
  | Crashed =>
      let c' := update_conditions c ev in
      let new_p := derive_phase c' in
      if phase_eqb new_p Crashed
      then Ok_tr (mk_transition_step Crashed new_p c' [])
      else if can_transition Crashed new_p
      then Ok_tr (mk_transition_step Crashed new_p c' (entry_actions_for Crashed new_p ev))
      else Err_tr (Invalid_transition_err Crashed new_p)
  | Restarting =>
      let c' := update_conditions c ev in
      let new_p := derive_phase c' in
      if phase_eqb new_p Restarting
      then Ok_tr (mk_transition_step Restarting new_p c' [])
      else if can_transition Restarting new_p
      then Ok_tr (mk_transition_step Restarting new_p c' (entry_actions_for Restarting new_p ev))
      else Err_tr (Invalid_transition_err Restarting new_p)
  end.

(** * Proof-only trace & enumeration helpers (not extracted to OCaml) *)

Fixpoint apply_events
    (p : phase) (c : conditions) (evs : list event) : option (phase * conditions) :=
  match evs with
  | [] => Some (p, c)
  | ev :: rest =>
      match apply_event p c ev with
      | Ok_tr step => apply_events step.(new_phase) step.(updated_conditions) rest
      | Err_tr _ => None
      end
  end.

Definition all_events : list event :=
  [ Heartbeat_ok
  ; Heartbeat_failed
  ; Turn_succeeded
  ; Turn_failed
  ; Context_measured true
  ; Context_measured false
  ; Operator_pause
  ; Operator_resume
  ; Stop_requested
  ; Drain_complete
  ; Fiber_started
  ; Fiber_terminated
  ; Supervisor_restart_attempt
  ; Operator_clear_requested
  ].

Definition is_observation_event (ev : event) : bool :=
  match ev with
  | Heartbeat_ok => true
  | Heartbeat_failed => true
  | Turn_succeeded => true
  | Turn_failed => true
  | Context_measured _ => true
  | Operator_clear_requested => true
  | Operator_pause => false
  | Operator_resume => false
  | Stop_requested => false
  | Drain_complete => false
  | Fiber_started => false
  | Fiber_terminated => false
  | Supervisor_restart_attempt => false
  end.

Definition recovery_or_close_trace (c : conditions) : list event :=
  match derive_phase c with
  | Stopped => []
  | Running => []
  | Failing => [ Heartbeat_ok; Turn_succeeded ]
  | Draining => [ Drain_complete ]
  | Paused => [ Operator_resume; Heartbeat_ok; Turn_succeeded ]
  | Offline => [ Operator_resume; Fiber_started ]
  | Crashed => [ Supervisor_restart_attempt; Fiber_started; Operator_resume ]
  | Restarting => [ Fiber_started; Operator_resume ]
  end.

(** * Internal helper lemmas *)

Lemma phase_eqb_refl : forall p, phase_eqb p p = true.
Proof. destruct p; reflexivity. Qed.

Lemma phase_eqb_eq : forall a b, phase_eqb a b = true <-> a = b.
Proof.
  destruct a, b; simpl; split; intro H; try reflexivity; try discriminate; assumption.
Qed.

Lemma phase_eqb_neq : forall a b, phase_eqb a b = false <-> a <> b.
Proof.
  destruct a, b; simpl; split; intro H; try discriminate; try reflexivity;
    try (intro Heq; discriminate); exfalso; apply H; reflexivity.
Qed.

Lemma entry_actions_for_length_le_1 :
  forall prev_p new_p ev, length (entry_actions_for prev_p new_p ev) <= 1.
Proof.
  intros prev_p new_p ev.
  destruct new_p, prev_p, ev; simpl; lia.
Qed.

Lemma apply_event_non_stopped_unfold :
  forall p c ev,
    p <> Stopped ->
    apply_event p c ev =
      let c' := update_conditions c ev in
      let new_p := derive_phase c' in
      if phase_eqb new_p p
      then Ok_tr (mk_transition_step p new_p c' [])
      else if can_transition p new_p
      then Ok_tr (mk_transition_step p new_p c' (entry_actions_for p new_p ev))
      else Err_tr (Invalid_transition_err p new_p).
Proof.
  intros p c ev Hne.
  destruct p; try reflexivity.
  contradiction.
Qed.

(** * Mechanized Theorems (14/14 Qed, 0 Axioms) *)

(** Theorem 1: Stopped is the unique terminal phase, has zero outgoing matrix
    edges, rejects every event with [Terminal_state_err Stopped], [can_transition]
    is irreflexive, and [all_phases] is complete without duplicates. *)
Theorem stopped_is_terminal_and_forever :
  (forall p, is_terminal p = true <-> p = Stopped) /\
  (forall to_p, can_transition Stopped to_p = false) /\
  (forall c ev, apply_event Stopped c ev = Err_tr (Terminal_state_err Stopped)) /\
  (forall p, can_transition p p = false) /\
  (forall p, In p all_phases) /\
  NoDup all_phases.
Proof.
  split; [| split; [| split; [| split; [| split]]]].
  - intro p; destruct p; simpl; split; intro H; try discriminate; reflexivity.
  - intro to_p; destruct to_p; reflexivity.
  - intros c ev; reflexivity.
  - intro p; destruct p; reflexivity.
  - intro p; destruct p; unfold all_phases; simpl; tauto.
  - unfold all_phases.
    repeat constructor; simpl; intro H; repeat destruct H as [H | H];
      try discriminate; exact H.
Qed.

(** Theorem 2: Work-capable turn execution is strictly restricted to
    [Running] and [Failing]. *)
Theorem work_capable_iff_running_or_failing :
  forall p, can_execute_turn p = true <-> (p = Running \/ p = Failing).
Proof.
  intro p; destruct p; simpl; split; intro H.
  - discriminate.
  - destruct H; discriminate.
  - left; reflexivity.
  - reflexivity.
  - right; reflexivity.
  - reflexivity.
  - discriminate.
  - destruct H; discriminate.
  - discriminate.
  - destruct H; discriminate.
  - discriminate.
  - destruct H; discriminate.
  - discriminate.
  - destruct H; discriminate.
  - discriminate.
  - destruct H; discriminate.
Qed.

(** Theorem 3: Exact characterization of [Running] (implies [RunningRequiresFiber]
    and absence of stop/pause/health faults). *)
Theorem derive_phase_running_iff :
  forall c,
    derive_phase c = Running <->
    (c.(fiber_alive) = true /\
     c.(stop_requested) = false /\
     c.(operator_paused) = false /\
     c.(heartbeat_healthy) = true /\
     c.(turn_healthy) = true).
Proof.
  intros [lp fa hb tn hn op st rs dr]; unfold derive_phase; simpl.
  destruct st, dr, lp, fa, rs, op, hb, tn; simpl; split; intro H;
    try discriminate;
    try (repeat split; reflexivity);
    try (destruct H as [H1 [H2 [H3 [H4 H5]]]]; discriminate);
    reflexivity.
Qed.

(** Theorem 4: Exact priority & authority characterizations of [derive_phase]
    across all 7 non-Running phases (Stopped, Paused, Draining, Failing,
    Restarting, Offline, Crashed — completing all 8 phases with Theorem 3). *)
Theorem derive_phase_authority_invariants :
  forall c,
    (derive_phase c = Stopped <->
      c.(stop_requested) = true /\ c.(drain_complete) = true) /\
    (derive_phase c = Paused <->
      c.(operator_paused) = true /\ c.(fiber_alive) = true /\ c.(stop_requested) = false) /\
    (derive_phase c = Draining <->
      c.(stop_requested) = true /\ c.(drain_complete) = false /\ c.(fiber_alive) = true) /\
    (derive_phase c = Failing <->
      c.(fiber_alive) = true /\ c.(stop_requested) = false /\ c.(operator_paused) = false /\
      (c.(heartbeat_healthy) = false \/ c.(turn_healthy) = false)) /\
    (derive_phase c = Restarting <->
      c.(fiber_alive) = false /\ c.(restart_requested) = true /\ c.(launch_pending) = false /\
      (c.(stop_requested) = false \/ c.(drain_complete) = false)) /\
    (derive_phase c = Offline <->
      c.(launch_pending) = true /\ c.(fiber_alive) = false /\
      (c.(stop_requested) = false \/ c.(drain_complete) = false)) /\
    (derive_phase c = Crashed <->
      c.(fiber_alive) = false /\ c.(restart_requested) = false /\ c.(launch_pending) = false /\
      (c.(stop_requested) = false \/ c.(drain_complete) = false)).
Proof.
  intros [lp fa hb tn hn op st rs dr]; unfold derive_phase; simpl.
  destruct st, dr, lp, fa, rs, op, hb, tn; simpl;
    repeat match goal with
    | |- _ /\ _ => split
    | |- _ <-> _ => split
    | |- _ -> _ =>
        intro H; try discriminate;
        repeat match type of H with
        | _ /\ _ => destruct H as [? H]
        | _ \/ _ => destruct H as [H | H]
        end; try discriminate
    end;
    try reflexivity;
    try (left; reflexivity);
    try (right; reflexivity).
Qed.

(** Theorem 5: Complete characterization of [apply_event] — every accepted step
    satisfies [DerivePhaseAgreement], [TransitionMatrixAgreement], stutter no-op
    entry actions, and bounded entry action emission (<= 1); every rejected step
    is either [Terminal_state_err Stopped] on [Stopped] or an
    [Invalid_transition_err] strictly for a disallowed non-stutter edge. *)
Theorem apply_event_ok_step_invariants :
  (forall p c ev tr,
     apply_event p c ev = Ok_tr tr ->
     tr.(prev_phase) = p /\
     p <> Stopped /\
     tr.(updated_conditions) = update_conditions c ev /\
     tr.(new_phase) = derive_phase tr.(updated_conditions) /\
     (tr.(new_phase) = p \/ can_transition p tr.(new_phase) = true) /\
     (tr.(new_phase) = p -> tr.(entry_actions) = []) /\
     length tr.(entry_actions) <= 1) /\
  (forall p c ev err,
     apply_event p c ev = Err_tr err ->
     (err = Terminal_state_err Stopped /\ p = Stopped) \/
     (exists np,
        err = Invalid_transition_err p np /\
        p <> Stopped /\
        np = derive_phase (update_conditions c ev) /\
        np <> p /\
        can_transition p np = false)).
Proof.
  split.
  - intros p c ev tr H.
    assert (Hne : p <> Stopped).
    { intro Hp; subst; simpl in H; discriminate. }
    rewrite apply_event_non_stopped_unfold in H by exact Hne.
    cbv zeta in H.
    set (c' := update_conditions c ev) in *.
    set (np := derive_phase c') in *.
    destruct (phase_eqb np p) eqn:Heq.
    + inversion H; subst; simpl.
      apply phase_eqb_eq in Heq.
      repeat split; try reflexivity.
      * exact Hne.
      * left; exact Heq.
      * simpl; lia.
    + destruct (can_transition p np) eqn:Hct; [| discriminate ].
      inversion H; subst; simpl.
      apply phase_eqb_neq in Heq.
      repeat split; try reflexivity.
      * exact Hne.
      * right; exact Hct.
      * intro Hcontra; contradiction.
      * apply entry_actions_for_length_le_1.
  - intros p c ev err H.
    destruct (phase_eqb p Stopped) eqn:Hpstop.
    + apply phase_eqb_eq in Hpstop; subst p.
      simpl in H. inversion H; subst.
      left; split; reflexivity.
    + apply phase_eqb_neq in Hpstop.
      rewrite apply_event_non_stopped_unfold in H by exact Hpstop.
      cbv zeta in H.
      set (c' := update_conditions c ev) in *.
      set (np := derive_phase c') in *.
      destruct (phase_eqb np p) eqn:Heq; [ discriminate |].
      destruct (can_transition p np) eqn:Hct; [ discriminate |].
      inversion H; subst.
      apply phase_eqb_neq in Heq.
      right; exists np.
      repeat split; try reflexivity; assumption.
Qed.

(** Theorem 6: Health/context/clear observations never synthesize operator pause,
    stop, crash, or restart intent; any finite trace of observation events from a
    work-capable coherent state remains work-capable ([Running] or [Failing]). *)
Lemma observation_event_preserves_authority_flags :
  forall c ev,
    is_observation_event ev = true ->
    let c' := update_conditions c ev in
    c'.(launch_pending) = c.(launch_pending) /\
    c'.(fiber_alive) = c.(fiber_alive) /\
    c'.(operator_paused) = c.(operator_paused) /\
    c'.(stop_requested) = c.(stop_requested) /\
    c'.(restart_requested) = c.(restart_requested) /\
    c'.(drain_complete) = c.(drain_complete).
Proof.
  intros [lp fa hb tn hn op st rs dr] ev Hobs.
  destruct ev; simpl in Hobs; try discriminate; simpl; repeat split; reflexivity.
Qed.

Lemma work_capable_derive_flags :
  forall c,
    can_execute_turn (derive_phase c) = true ->
    c.(fiber_alive) = true /\ c.(stop_requested) = false /\ c.(operator_paused) = false.
Proof.
  intros [lp fa hb tn hn op st rs dr] H.
  destruct st, dr, lp, fa, rs, op, hb, tn; simpl in H; try discriminate;
    repeat split; reflexivity.
Qed.

Lemma flags_imply_work_capable :
  forall c,
    c.(fiber_alive) = true ->
    c.(stop_requested) = false ->
    c.(operator_paused) = false ->
    can_execute_turn (derive_phase c) = true.
Proof.
  intros [lp fa hb tn hn op st rs dr] Hfa Hst Hop.
  simpl in Hfa, Hst, Hop. subst.
  destruct dr, lp, rs, hb, tn; reflexivity.
Qed.

Theorem failure_observations_never_pause_stop_or_kill :
  (forall c ev,
     is_observation_event ev = true ->
     let c' := update_conditions c ev in
     c'.(launch_pending) = c.(launch_pending) /\
     c'.(fiber_alive) = c.(fiber_alive) /\
     c'.(operator_paused) = c.(operator_paused) /\
     c'.(stop_requested) = c.(stop_requested) /\
     c'.(restart_requested) = c.(restart_requested) /\
     c'.(drain_complete) = c.(drain_complete)) /\
  (forall evs p c,
     Forall (fun ev => is_observation_event ev = true) evs ->
     derive_phase c = p ->
     can_execute_turn p = true ->
     exists p' c',
       apply_events p c evs = Some (p', c') /\
       derive_phase c' = p' /\
       can_execute_turn p' = true).
Proof.
  split.
  - exact observation_event_preserves_authority_flags.
  - induction evs as [| ev rest IH]; intros p c Hall Hder Hwc.
    + exists p, c. simpl. repeat split; assumption.
    + inversion Hall as [| ? ? Hobs Hrest]; clear Hall.
      assert (Hflags : c.(fiber_alive) = true /\ c.(stop_requested) = false /\ c.(operator_paused) = false).
      { apply work_capable_derive_flags. rewrite Hder. assumption. }
      destruct Hflags as [Hfa [Hst Hop]].
      pose proof (observation_event_preserves_authority_flags c ev Hobs) as Hpres.
      destruct Hpres as [_ [Hfa' [Hop' [Hst' _]]]].
      set (c1 := update_conditions c ev).
      assert (Hwc1 : can_execute_turn (derive_phase c1) = true).
      { apply flags_imply_work_capable; unfold c1; congruence. }
      assert (Hstep : apply_event p c ev =
                        Ok_tr (mk_transition_step p (derive_phase c1) c1
                                 (if phase_eqb (derive_phase c1) p then []
                                  else entry_actions_for p (derive_phase c1) ev))).
      { apply work_capable_iff_running_or_failing in Hwc.
        apply work_capable_iff_running_or_failing in Hwc1.
        destruct Hwc as [Hp | Hp]; rewrite Hp;
          destruct Hwc1 as [Hp1 | Hp1];
          simpl; fold c1; rewrite Hp1; reflexivity. }
      simpl. rewrite Hstep. simpl.
      apply IH; [ exact Hrest | reflexivity | exact Hwc1 ].
Qed.

(** Theorem 7: [Context_measured] and [Operator_clear_requested] never alter the
    derived phase and succeed as no-op stutters from every non-Stopped coherent state. *)
Theorem context_and_clear_preserve_phase :
  (forall c h, derive_phase (update_conditions c (Context_measured h)) = derive_phase c) /\
  (forall c, update_conditions c Operator_clear_requested = c) /\
  (forall p c h,
     p <> Stopped ->
     derive_phase c = p ->
     apply_event p c (Context_measured h) =
       Ok_tr (mk_transition_step p p (update_conditions c (Context_measured h)) []) /\
     apply_event p c Operator_clear_requested =
       Ok_tr (mk_transition_step p p c [])).
Proof.
  split; [| split].
  - intros [lp fa hb tn hn op st rs dr] h; reflexivity.
  - intros [lp fa hb tn hn op st rs dr]; reflexivity.
  - intros p c h Hne Hder; split.
    + rewrite apply_event_non_stopped_unfold by exact Hne.
      cbv zeta.
      assert (Hctx : derive_phase (update_conditions c (Context_measured h)) = p).
      { destruct c; simpl; exact Hder. }
      rewrite Hctx, phase_eqb_refl. reflexivity.
    + rewrite apply_event_non_stopped_unfold by exact Hne.
      cbv zeta.
      simpl. rewrite Hder, phase_eqb_refl. reflexivity.
Qed.

(** Theorem 8: [Fiber_started] exhaustively resets all 7 per-fiber conditions
    while preserving [operator_paused] and [context_handoff_needed], preventing
    cross-life heartbeat, turn, backoff, or stop leakage. *)
Theorem fiber_started_resets_per_fiber_and_preserves_pause :
  forall c,
    let c' := update_conditions c Fiber_started in
    c'.(launch_pending) = false /\
    c'.(fiber_alive) = true /\
    c'.(heartbeat_healthy) = true /\
    c'.(turn_healthy) = true /\
    c'.(restart_requested) = false /\
    c'.(drain_complete) = false /\
    c'.(stop_requested) = false /\
    c'.(operator_paused) = c.(operator_paused) /\
    c'.(context_handoff_needed) = c.(context_handoff_needed) /\
    derive_phase c' = (if c.(operator_paused) then Paused else Running).
Proof.
  intros [lp fa hb tn hn op st rs dr].
  destruct op; simpl; repeat split; reflexivity.
Qed.

(** Theorem 9: [stop_requested] is monotonic within a fiber life — only
    [Fiber_started] can clear it. *)
Theorem stop_requested_monotonic_within_fiber_life :
  forall c ev,
    c.(stop_requested) = true ->
    ev <> Fiber_started ->
    (update_conditions c ev).(stop_requested) = true.
Proof.
  intros [lp fa hb tn hn op st rs dr] ev Hst Hne.
  simpl in Hst. subst st.
  destruct ev; simpl; try reflexivity.
  contradiction.
Qed.

(** Theorem 10: A [Crashed] keeper can never jump directly to [Running], [Paused],
    [Draining], or [Stopped]; every accepted step from [Crashed] either stays
    [Crashed] or enters [Restarting]. *)
Theorem crashed_must_traverse_restarting :
  forall c ev tr,
    apply_event Crashed c ev = Ok_tr tr ->
    tr.(new_phase) = Crashed \/ tr.(new_phase) = Restarting.
Proof.
  intros c ev tr H.
  apply (proj1 apply_event_ok_step_invariants) in H.
  destruct H as [_ [_ [_ [_ [[Hstay | Hct] _]]]]].
  - left; exact Hstay.
  - destruct tr.(new_phase); simpl in Hct; try discriminate.
    right; reflexivity.
Qed.

(** Theorem 11: [Draining] can only stay [Draining], finish cleanly to [Stopped],
    or fail to [Crashed]; once [drain_complete = true], fiber exit yields [Stopped]
    rather than [Crashed], whereas mid-drain fiber exit yields [Crashed]. *)
Theorem draining_exit_dichotomy :
  (forall c ev tr,
     apply_event Draining c ev = Ok_tr tr ->
     tr.(new_phase) = Draining \/ tr.(new_phase) = Stopped \/ tr.(new_phase) = Crashed) /\
  (forall c,
     c.(stop_requested) = true ->
     c.(drain_complete) = true ->
     derive_phase (update_conditions c Fiber_terminated) = Stopped) /\
  (forall c,
     c.(stop_requested) = true ->
     c.(drain_complete) = false ->
     c.(launch_pending) = false ->
     c.(restart_requested) = false ->
     derive_phase (update_conditions c Fiber_terminated) = Crashed).
Proof.
  split; [| split].
  - intros c ev tr H.
    apply (proj1 apply_event_ok_step_invariants) in H.
    destruct H as [_ [_ [_ [_ [[Hstay | Hct] _]]]]].
    + left; exact Hstay.
    + destruct tr.(new_phase); simpl in Hct; try discriminate.
      * right; left; reflexivity.
      * right; right; reflexivity.
  - intros [lp fa hb tn hn op st rs dr] Hst Hdr.
    simpl in *. subst. reflexivity.
  - intros [lp fa hb tn hn op st rs dr] Hst Hdr Hlp Hrs.
    simpl in *. subst. reflexivity.
Qed.

(** Theorem 12: [Operator_resume] from [Paused] universally succeeds across all
    512 condition states, clears [operator_paused], and exposes any latent blocker
    phase rather than trapping the keeper in [Paused]. *)
Theorem paused_resume_exposes_latent_blockers :
  forall c,
    exists tr,
      apply_event Paused c Operator_resume = Ok_tr tr /\
      tr.(updated_conditions).(operator_paused) = false /\
      tr.(new_phase) = derive_phase tr.(updated_conditions) /\
      tr.(new_phase) <> Paused.
Proof.
  intros [lp fa hb tn hn op st rs dr].
  set (c' := update_conditions (mk_conditions lp fa hb tn hn op st rs dr) Operator_resume).
  assert (Hnot_paused : derive_phase c' <> Paused).
  { destruct st, dr, lp, fa, rs, op, hb, tn; discriminate. }
  assert (Hct : can_transition Paused (derive_phase c') = true).
  { destruct (derive_phase c') eqn:Hnp; try reflexivity; contradiction. }
  assert (Heqb : phase_eqb (derive_phase c') Paused = false).
  { apply phase_eqb_neq. exact Hnot_paused. }
  exists (mk_transition_step Paused (derive_phase c') c'
            (entry_actions_for Paused (derive_phase c') Operator_resume)).
  split; [| split; [| split ]].
  - unfold apply_event. fold c'. rewrite Heqb, Hct. reflexivity.
  - reflexivity.
  - reflexivity.
  - exact Hnot_paused.
Qed.

(** Theorem 13: Universal set/clear completeness across all 9 boolean condition
    fields and all 512 condition states — [all_events] covers every event
    constructor, every field has a universal clearer in [all_events], every
    runtime-settable field has a universal setter in [all_events], and
    [launch_pending = false] is invariant under all lifecycle events. *)
Theorem set_clear_completeness :
  (forall ev, In ev all_events) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(launch_pending) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(fiber_alive) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(heartbeat_healthy) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(turn_healthy) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(context_handoff_needed) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(operator_paused) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(stop_requested) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(restart_requested) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(drain_complete) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(fiber_alive) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(heartbeat_healthy) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(turn_healthy) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(context_handoff_needed) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(operator_paused) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(stop_requested) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(restart_requested) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(drain_complete) = true) /\
  (forall c ev, c.(launch_pending) = false -> (update_conditions c ev).(launch_pending) = false).
Proof.
  repeat split.
  - intro ev; destruct ev as [| | | | [] | | | | | | | |]; unfold all_events; simpl; tauto.
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_terminated; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Heartbeat_failed; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Turn_failed; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists (Context_measured false); split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Operator_resume; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Heartbeat_ok; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Turn_succeeded; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists (Context_measured true); split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Operator_pause; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Stop_requested; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Supervisor_restart_attempt; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Drain_complete; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - intros [lp fa hb tn hn op st rs dr] ev Hlp.
    simpl in Hlp. subst lp. destruct ev; reflexivity.
Qed.

(** Theorem 14: Universal recovery-or-close reachability (INV-11, issue #25859) —
    for every one of the 2^9 = 512 boolean condition states, the coherent state
    [(derive_phase c, c)] reaches [Running] or [Stopped] in at most 3 valid
    [apply_event] steps. *)
Definition recovery_or_close_check (c : conditions) : bool :=
  let evs := recovery_or_close_trace c in
  Nat.leb (length evs) 3 &&
  match apply_events (derive_phase c) c evs with
  | Some (final_p, _) => phase_eqb final_p Running || phase_eqb final_p Stopped
  | None => false
  end.

Lemma recovery_or_close_check_all :
  forall c, recovery_or_close_check c = true.
Proof.
  intros [[] [] [] [] [] [] [] [] []]; reflexivity.
Qed.

Theorem universal_recovery_or_close_reachability :
  forall c,
    exists evs final_p final_c,
      length evs <= 3 /\
      apply_events (derive_phase c) c evs = Some (final_p, final_c) /\
      (final_p = Running \/ final_p = Stopped).
Proof.
  intro c.
  pose proof (recovery_or_close_check_all c) as Hchk.
  unfold recovery_or_close_check in Hchk.
  apply andb_prop in Hchk.
  destruct Hchk as [Hlen Hres].
  apply Nat.leb_le in Hlen.
  destruct (apply_events (derive_phase c) c (recovery_or_close_trace c))
    as [[final_p final_c] |] eqn:Hevs; [| discriminate ].
  exists (recovery_or_close_trace c), final_p, final_c.
  split; [ exact Hlen | split; [ exact Hevs | ] ].
  apply orb_prop in Hres.
  destruct Hres as [Hrun | Hstop];
    [ left; apply phase_eqb_eq; exact Hrun
    | right; apply phase_eqb_eq; exact Hstop ].
Qed.
