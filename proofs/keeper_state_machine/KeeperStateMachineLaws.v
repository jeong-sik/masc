(** Keeper_state_machine lifecycle laws, pure RFC-0002 transition core, and
    mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to
    [lib/keeper_registry/keeper_state_machine_laws.{ml,mli}].

    The lifecycle carries only operator intent (pause, resume, stop, clear)
    and fiber life (started, terminated, restart). Turn and heartbeat failures
    are observations the registry keeps outside this machine; they never move
    a phase.

    Outside the Rocq proof boundary (in
    [lib/keeper_registry/keeper_state_machine_types.ml] and
    [lib/keeper_registry/keeper_state_machine.ml]):
    - String rendering ([phase_to_string], [phase_of_string], [event_to_string],
      [transition_error_to_string], [Log_lifecycle] string literals, and
      [Invalid_transition] reason formatting).
    - Wall-clock [timestamp : float] passthrough on [transition_result].
    - [Attribution.t] / [Yojson.Safe.t] envelope rendering
      ([attribution_of_transition]).
    - Observational event payloads ([outcome], [attempt], [preserve_system],
      [reason]), which are deliberately excluded from [event] below so the
      deterministic core structurally obeys [docs/constitution.xml]
      (<forbidden id="magic_number"> and <forbidden id="budget_gate">).
    - [ExtrOcamlBasic] mapping Rocq [bool], [list], and [prod] to OCaml's
      built-in types. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** * Lifecycle phases and predicates *)

Inductive phase : Type :=
| Offline
| Running
| Draining
| Paused
| Stopped
| Crashed
| Restarting.

Definition all_phases : list phase :=
  [ Offline; Running; Draining; Paused; Stopped; Crashed; Restarting ].

Definition phase_eqb (a b : phase) : bool :=
  match a with
  | Offline =>
      match b with
      | Offline => true
      | Running => false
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
  | Draining => false
  | Paused => false
  | Crashed => false
  | Restarting => false
  end.

Definition can_execute_turn (p : phase) : bool :=
  match p with
  | Running => true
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
      | Paused => false
      | Crashed => false
      | Restarting => false
      end
  | Running =>
      match to_phase with
      | Draining => true
      | Paused => true
      | Stopped => true
      | Crashed => true
      | Offline => false
      | Running => false
      | Restarting => false
      end
  | Draining =>
      match to_phase with
      | Stopped => true
      | Crashed => true
      | Offline => false
      | Running => false
      | Draining => false
      | Paused => false
      | Restarting => false
      end
  | Paused =>
      match to_phase with
      | Running => true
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
      | Stopped => false
      | Restarting => false
      end
  end.

(** * Observable conditions and priority-ordered phase derivation *)

Record conditions : Type := mk_conditions {
  launch_pending : bool;
  fiber_alive : bool;
  operator_paused : bool;
  stop_requested : bool;
  restart_requested : bool;
  drain_complete : bool
}.

Definition default_conditions : conditions :=
  mk_conditions false false false false false false.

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
  else Running.

(** * Typed lifecycle events and condition updates *)

Inductive event : Type :=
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
  | Operator_pause =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        true
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Operator_resume =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        false
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Stop_requested =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(operator_paused)
        true
        c.(restart_requested)
        c.(drain_complete)
  | Drain_complete =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        true
  | Fiber_started =>
      mk_conditions
        false
        true
        c.(operator_paused)
        false
        false
        false
  | Fiber_terminated =>
      mk_conditions
        c.(launch_pending)
        false
        c.(operator_paused)
        c.(stop_requested)
        c.(restart_requested)
        c.(drain_complete)
  | Supervisor_restart_attempt =>
      mk_conditions
        c.(launch_pending)
        c.(fiber_alive)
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
| Lifecycle_paused
| Lifecycle_restarting
| Lifecycle_restarted
| Lifecycle_resumed.

Inductive entry_detail_kind : Type :=
| Detail_empty
| Detail_drain_complete
| Detail_operator_request
| Detail_supervisor_restart_requested
| Detail_fiber_launched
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
  | Paused =>
      let detail :=
        match ev with
        | Operator_pause => Detail_operator_request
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
      | Draining => []
      | Paused => []
      | Stopped => []
      | Restarting => []
      end
  | Running =>
      match prev_p with
      | Restarting => [ (Lifecycle_restarted, Detail_fiber_launched) ]
      | Paused =>
          let detail :=
            match ev with
            | Operator_resume => Detail_operator_request
            | Fiber_terminated => Detail_fiber_recovered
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
  [ Operator_pause
  ; Operator_resume
  ; Stop_requested
  ; Drain_complete
  ; Fiber_started
  ; Fiber_terminated
  ; Supervisor_restart_attempt
  ; Operator_clear_requested
  ].

Definition recovery_or_close_trace (c : conditions) : list event :=
  match derive_phase c with
  | Stopped => []
  | Running => []
  | Draining => [ Drain_complete ]
  | Paused => [ Operator_resume ]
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

(** * Mechanized Theorems (13/13 Qed, 0 Axioms) *)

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

(** Theorem 2: Turn execution is restricted to [Running]. *)
Theorem work_capable_iff_running :
  forall p, can_execute_turn p = true <-> p = Running.
Proof.
  intro p; destruct p; simpl; split; intro H; try discriminate; reflexivity.
Qed.

(** Theorem 3: Exact characterization of [Running] (implies
    [RunningRequiresFiber] and the absence of stop and pause intent). No turn
    or heartbeat observation takes part. *)
Theorem derive_phase_running_iff :
  forall c,
    derive_phase c = Running <->
    (c.(fiber_alive) = true /\
     c.(stop_requested) = false /\
     c.(operator_paused) = false).
Proof.
  intros [lp fa op st rs dr]; unfold derive_phase; simpl.
  destruct st, dr, lp, fa, rs, op; simpl; split; intro H;
    try discriminate;
    try (repeat split; reflexivity);
    try (destruct H as [H1 [H2 H3]]; discriminate);
    reflexivity.
Qed.

(** Theorem 4: Exact priority & authority characterizations of [derive_phase]
    across all 6 non-Running phases (Stopped, Paused, Draining, Restarting,
    Offline, Crashed — completing all 7 phases with Theorem 3). *)
Theorem derive_phase_authority_invariants :
  forall c,
    (derive_phase c = Stopped <->
      c.(stop_requested) = true /\ c.(drain_complete) = true) /\
    (derive_phase c = Paused <->
      c.(operator_paused) = true /\ c.(fiber_alive) = true /\ c.(stop_requested) = false) /\
    (derive_phase c = Draining <->
      c.(stop_requested) = true /\ c.(drain_complete) = false /\ c.(fiber_alive) = true) /\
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
  intros [lp fa op st rs dr]; unfold derive_phase; simpl.
  destruct st, dr, lp, fa, rs, op; simpl;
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

(** Theorem 6: [Operator_clear_requested] never alters conditions and succeeds
    as a no-op stutter from every non-Stopped coherent state. *)
Theorem clear_preserves_phase :
  (forall c, update_conditions c Operator_clear_requested = c) /\
  (forall p c,
     p <> Stopped ->
     derive_phase c = p ->
     apply_event p c Operator_clear_requested =
       Ok_tr (mk_transition_step p p c [])).
Proof.
  split.
  - intros [lp fa op st rs dr]; reflexivity.
  - intros p c Hne Hder.
    rewrite apply_event_non_stopped_unfold by exact Hne.
    cbv zeta.
    simpl. rewrite Hder, phase_eqb_refl. reflexivity.
Qed.

(** Theorem 7: [Fiber_started] resets every per-fiber condition while
    preserving [operator_paused], preventing cross-life backoff or stop
    leakage. *)
Theorem fiber_started_resets_per_fiber_and_preserves_pause :
  forall c,
    let c' := update_conditions c Fiber_started in
    c'.(launch_pending) = false /\
    c'.(fiber_alive) = true /\
    c'.(restart_requested) = false /\
    c'.(drain_complete) = false /\
    c'.(stop_requested) = false /\
    c'.(operator_paused) = c.(operator_paused) /\
    derive_phase c' = (if c.(operator_paused) then Paused else Running).
Proof.
  intros [lp fa op st rs dr].
  destruct op; simpl; repeat split; reflexivity.
Qed.

(** Theorem 8: [stop_requested] is monotonic within a fiber life — only
    [Fiber_started] can clear it. *)
Theorem stop_requested_monotonic_within_fiber_life :
  forall c ev,
    c.(stop_requested) = true ->
    ev <> Fiber_started ->
    (update_conditions c ev).(stop_requested) = true.
Proof.
  intros [lp fa op st rs dr] ev Hst Hne.
  simpl in Hst. subst st.
  destruct ev; simpl; try reflexivity.
  contradiction.
Qed.

(** Theorem 9: A [Crashed] keeper can never jump directly to [Running], [Paused],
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

(** Theorem 10: [Draining] can only stay [Draining], finish cleanly to [Stopped],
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
  - intros [lp fa op st rs dr] Hst Hdr.
    simpl in *. subst. reflexivity.
  - intros [lp fa op st rs dr] Hst Hdr Hlp Hrs.
    simpl in *. subst. reflexivity.
Qed.

(** Theorem 11: [Operator_resume] from [Paused] universally succeeds across all
    64 condition states, clears [operator_paused], and exposes any latent blocker
    phase rather than trapping the keeper in [Paused]. *)
Theorem paused_resume_exposes_latent_blockers :
  forall c,
    exists tr,
      apply_event Paused c Operator_resume = Ok_tr tr /\
      tr.(updated_conditions).(operator_paused) = false /\
      tr.(new_phase) = derive_phase tr.(updated_conditions) /\
      tr.(new_phase) <> Paused.
Proof.
  intros [lp fa op st rs dr].
  set (c' := update_conditions (mk_conditions lp fa op st rs dr) Operator_resume).
  assert (Hnot_paused : derive_phase c' <> Paused).
  { destruct st, dr, lp, fa, rs, op; discriminate. }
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

(** Theorem 12: Universal set/clear completeness across all 6 boolean condition
    fields and all 64 condition states — [all_events] covers every event
    constructor, every field has a universal clearer in [all_events], every
    runtime-settable field has a universal setter in [all_events], and
    [launch_pending = false] is invariant under all lifecycle events. *)
Theorem set_clear_completeness :
  (forall ev, In ev all_events) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(launch_pending) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(fiber_alive) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(operator_paused) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(stop_requested) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(restart_requested) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(drain_complete) = false) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(fiber_alive) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(operator_paused) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(stop_requested) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(restart_requested) = true) /\
  (exists ev, In ev all_events /\ forall c, (update_conditions c ev).(drain_complete) = true) /\
  (forall c ev, c.(launch_pending) = false -> (update_conditions c ev).(launch_pending) = false).
Proof.
  repeat split.
  - intro ev; destruct ev; unfold all_events; simpl; tauto.
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_terminated; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Operator_resume; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Fiber_started; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Operator_pause; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Stop_requested; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Supervisor_restart_attempt; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - exists Drain_complete; split; [ unfold all_events; simpl; tauto | intros []; reflexivity ].
  - intros [lp fa op st rs dr] ev Hlp.
    simpl in Hlp. subst lp. destruct ev; reflexivity.
Qed.

(** Theorem 13: Universal recovery-or-close reachability (INV-11, issue #25859) —
    for every one of the 2^6 = 64 boolean condition states, the coherent state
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
  intros [[] [] [] [] [] []]; reflexivity.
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

(** A registry lookup returns one entry. The projections of its stop
    cell and phase must refer to that entry. A stopped entry does not
    require the phase projection. No equality on entries is needed. *)
Inductive turn_plan (P : Type) :=
| Supervisor_stopped
| Registry_phase_missing
| Phase_not_executable (observed : P)
| Phase_executable (observed : P).
Arguments Supervisor_stopped {P}.
Arguments Registry_phase_missing {P}.
Arguments Phase_not_executable {P} _.
Arguments Phase_executable {P} _.

Definition plan_turn {E P : Type} (executable : P -> bool)
    (stopped : E -> bool) (read_phase : E -> P) (lookup : unit -> option E) :=
  match lookup tt with
  | None => Registry_phase_missing
  | Some entry =>
      if stopped entry then Supervisor_stopped
      else let p := read_phase entry in
           if executable p then Phase_executable p else Phase_not_executable p
  end.

Theorem plan_from_one_entry {E : Type} stopped read_phase
    (lookup : unit -> option E) p :
  plan_turn can_execute_turn stopped read_phase lookup = Phase_executable p <->
  p = Running /\ exists e, lookup tt = Some e /\ stopped e = false /\ read_phase e = p.
Proof.
  unfold plan_turn. destruct (lookup tt) as [entry|] eqn:Source.
  - rewrite <- work_capable_iff_running.
    destruct (stopped entry) eqn:Stop, (can_execute_turn (read_phase entry)) eqn:Allowed.
    all: split; [intro Selected; inversion Selected; subst; eauto 6|].
    all: intros [Ok [e [Same [Live Read]]]]; inversion Same; subst; congruence.
  - split; [discriminate|intros [_ [e [Impossible _]]]; discriminate].
Qed.

Theorem stopped_does_not_need_phase {E P : Type} (allowed : P -> bool)
    (stop : E -> bool) read other lookup entry :
  lookup tt = Some entry -> stop entry = true ->
  plan_turn allowed stop read lookup = Supervisor_stopped /\
  plan_turn allowed stop other lookup = Supervisor_stopped.
Proof. intros Seen StoppedNow. unfold plan_turn. rewrite Seen, StoppedNow. auto. Qed.

(** * Composite operator recommendations

    The observer supplies a phase only if the recorded phase agrees with
    the fiber conditions. A missing turn can be normal between requests.
    Only a pending source with measured overdue work warrants an idle
    probe. A probe neither admits the source nor posts another message. *)
Module Advice.

Inductive activity :=
| In_progress
| Waiting_empty
| Waiting_queued (overdue : bool)
| Not_running.

Inductive blocker := Effect | Setup | Operator.

Inductive response :=
| Inspect_effect
| Inspect_setup
| Inspect_operator_action
| Inspect_stop
| Inspect_idle
| Inspect_stall
| Inspect_mismatch
| No_response.

Definition assess (lifecycle : phase) (work : activity) :=
  match lifecycle with
  | Running =>
    match work with
    | Waiting_queued true => Inspect_idle
    | Waiting_queued false | In_progress | Waiting_empty | Not_running => No_response
    end
  | Crashed =>
    match work with
    | Not_running => Inspect_stall
    | In_progress | Waiting_empty | Waiting_queued _ => No_response
    end
  | Offline | Draining | Paused | Stopped | Restarting => No_response
  end.

Definition recommend (observed : option phase) (work : activity)
    (stop paused : bool) (blocking : option blocker) :=
  match blocking with
  | Some Effect => Inspect_effect
  | Some Setup => Inspect_setup
  | Some Operator => Inspect_operator_action
  | None =>
    if stop then
      match observed with
      | Some Stopped => No_response
      | Some (Offline | Running | Draining | Paused | Crashed | Restarting)
      | None => Inspect_stop
      end
    else match observed with
    | None => Inspect_mismatch
    | Some p => if paused then No_response else assess p work
    end
  end.

Theorem effect_first observed work stop paused :
  recommend observed work stop paused (Some Effect) = Inspect_effect.
Proof. reflexivity. Qed.

Theorem stop_before_recovery observed work paused :
  recommend observed work true paused None <> Inspect_stall.
Proof. now destruct observed as [[]|]. Qed.

Theorem stopped_clean work stop paused :
  recommend (Some Stopped) work stop paused None = No_response.
Proof. now destruct stop, paused. Qed.

Theorem inconsistent_observation work paused :
  recommend None work false paused None = Inspect_mismatch.
Proof. reflexivity. Qed.

Theorem empty_wait paused :
  recommend (Some Running) Waiting_empty false paused None = No_response.
Proof. now destruct paused. Qed.

Theorem running_turn p paused :
  recommend (Some p) In_progress false paused None = No_response.
Proof. now destruct paused, p. Qed.

Theorem recovery_iff observed work stop paused blocking :
  recommend observed work stop paused blocking = Inspect_stall <->
  blocking = None /\ stop = false /\ observed = Some Crashed /\
  paused = false /\ work = Not_running.
Proof.
  split.
  - destruct blocking as [[]|]; try discriminate.
    destruct stop; [destruct observed as [[]|]; discriminate|]. destruct observed as [p|]; [|discriminate].
    destruct paused; [discriminate|].
    destruct p, work as [| |[]|]; try discriminate; auto.
  - intros [-> [-> [-> [-> ->]]]]. reflexivity.
Qed.

Theorem idle_probe_iff observed work stop paused blocking :
  recommend observed work stop paused blocking = Inspect_idle <->
  blocking = None /\ stop = false /\ observed = Some Running /\
  paused = false /\ work = Waiting_queued true.
Proof.
  split.
  - destruct blocking as [[]|]; try discriminate.
    destruct stop; [destruct observed as [[]|]; discriminate|]. destruct observed as [p|]; [|discriminate].
    destruct paused; [discriminate|].
    destruct p, work as [| |[]|]; try discriminate; auto.
  - intros [-> [-> [-> [-> ->]]]]. reflexivity.
Qed.

End Advice.
