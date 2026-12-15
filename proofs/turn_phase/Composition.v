(** One admitted turn, from provider dispatch through terminal
    projection. The audit FSM and live registry have different clocks.
    A completed tool interval affects only the former. A new Agent Core
    round inside the same Keeper turn resets the latter. *)
From Coq Require Import List Bool.
From MascTurnFsm Require TurnFsmLaws.
From MascKeeperStateMachine Require KeeperStateMachineLaws Composition.
From MascTurnPhase Require TurnPhaseLaws.
Import ListNotations.
Module F := TurnFsmLaws.
Module K := KeeperStateMachineLaws.
Module G := MascKeeperStateMachine.Composition.Gate.
Module P := TurnPhaseLaws.

Module Provider.
Definition waiting := F.mk_composite_state F.Ts_awaiting_provider F.Ro_unset false.
Definition streaming := F.mk_composite_state F.Ts_streaming F.Ro_unset false.
Definition tool := F.mk_composite_state F.Ts_awaiting_tool_result F.Ro_unset false.
Definition completing := F.mk_composite_state F.Ts_completing F.Ro_unset false.
Definition done := F.mk_composite_state F.Ts_done F.Ro_done false.
Definition interrupted := F.mk_composite_state
  (F.Ts_cancelled F.Cr_input_required) F.Ro_cancelled false.

(** A successful runtime stop and the typed input error have different
    audit trails. Neither gives a substantive answer. *)
Inductive result := Answer | Checkpoint | AwaitInput | InputError.
Definition outcome r :=
  match r with InputError => interrupted | Answer | Checkpoint | AwaitInput => done end.
Definition deferred r :=
  match r with Answer => false | Checkpoint | AwaitInput | InputError => true end.
Definition needs_input r :=
  match r with AwaitInput | InputError => true | Answer | Checkpoint => false end.

Inductive interval := ToolWait | AgentRound.
Fixpoint audit_tail intervals r :=
  match intervals with
  | [] =>
    match r with
    | InputError => [(F.Act_input_required, interrupted)]
    | Answer | Checkpoint | AwaitInput =>
      [(F.Act_stream_complete, completing); (F.Act_finish_turn, done)]
    end
  | ToolWait :: rest =>
      (F.Act_stream_yields_tool, tool) :: (F.Act_tool_returned, streaming) :: audit_tail rest r
  | AgentRound :: rest => audit_tail rest r
  end.

Definition audit p intervals r :=
  G.transitions p ++ (F.Act_runtime_routed, waiting) ::
    (F.Act_provider_responded, streaming) :: audit_tail intervals r.

(** Policy selection precedes entering routing or execution.
    The register update starts a new round in prompting/undecided.
    An absent live observation is represented separately from idle. *)
Definition policy := P.decision_active_to_stage P.Da_tool_policy_selected.
Definition entering := (P.Tp_prompting, P.Ds_undecided).
Definition installed := (P.Tp_prompting, policy).
Definition routing := (P.Tp_routing, policy).
Definition executing := (P.Tp_executing, policy).
Definition finalizing := (P.Tp_finalizing, policy).

Fixpoint observations intervals :=
  match intervals with
  | [] => [finalizing]
  | ToolWait :: rest => observations rest
  | AgentRound :: rest =>
      entering :: installed :: routing :: executing :: observations rest
  end.

Definition checked (src dst : P.turn_phase) :=
  match P.resolve_turn_phase_transition src dst with
  | P.Out_violation _ => False
  | P.Out_transition _ | P.Out_idempotent => True
  end.

Fixpoint observed (src : P.turn_phase * P.decision_stage) rows :=
  match rows with
  | [] => src = finalizing
  | ((phase, stage) as row) :: tail =>
    checked (fst src) phase /\
    (phase = P.Tp_routing \/ phase = P.Tp_executing \/ phase = P.Tp_finalizing ->
     snd src = P.Ds_tool_policy_selected /\ stage = P.Ds_tool_policy_selected) /\
    observed row tail
  end.

Definition idle := (P.Tp_idle, P.Ds_undecided).

Theorem missing_policy_control :
  ~ observed idle [entering; executing; finalizing].
Proof. simpl. intuition discriminate. Qed.

Theorem rounds intervals r :
  G.follows streaming (audit_tail intervals r) (outcome r) /\
  observed executing (observations intervals).
Proof.
  induction intervals as [|[|] rest [A O]].
  - destruct r; simpl; unfold checked, policy in *; simpl in *; intuition congruence.
  - simpl. unfold checked, policy in *; simpl in *; intuition congruence.
  - simpl. unfold checked, policy in *; simpl in *; intuition congruence.
Qed.

(** Prepending the runtime-routed event is legal exactly on the
    executable branch. Skipping also ends in Ts_done, so inspecting
    the last state alone would not establish dispatch. *)
Theorem dispatch_iff {E : Type} stopped phase (lookup : unit -> option E) intervals r :
  let p := K.plan_turn K.can_execute_turn stopped phase lookup in
  G.follows F.init_composite (audit p intervals r) (outcome r) <->
    exists e, lookup tt = Some e /\ stopped e = false /\ phase e = K.Running.
Proof.
  intro p. pose proof (G.observed_route stopped phase lookup) as [_ Admitted].
  fold p in Admitted. rewrite <- Admitted.
  destruct p; simpl; try (split; [intuition discriminate|discriminate]).
  destruct (rounds intervals r) as [Tail _]. intuition congruence.
Qed.

Theorem close_running intervals r :
  G.follows F.init_composite (audit (K.Phase_executable K.Running) intervals r) (outcome r) /\
  observed idle (entering :: installed :: executing :: observations intervals) /\
  F.ocaml_composite_safety_inv (outcome r) /\
  (needs_input r = true -> deferred r = true /\ F.cs_stop (outcome r) = false).
Proof.
  destruct (rounds intervals r) as [A O].
  assert (Edges : G.follows F.init_composite
          (audit (K.Phase_executable K.Running) intervals r) (outcome r)).
  { simpl. intuition congruence. }
  destruct F.composite_receipt_safety_and_counterexamples as (_ & _ & Init & _).
  split; [assumption|]. split; [simpl; unfold checked, policy in *; simpl in *; intuition congruence|]. split.
  - exact (proj1 (G.trace_safe _ _ _ Edges Init)).
  - destruct r; simpl; intuition discriminate.
Qed.

Theorem response_is_not_completion :
  outcome AwaitInput = outcome Answer /\
  deferred AwaitInput <> deferred Answer /\
  needs_input AwaitInput = needs_input InputError /\
  F.cs_receipt (outcome AwaitInput) <> F.cs_receipt (outcome InputError).
Proof. repeat split; discriminate. Qed.

Theorem missing_return_control r :
  ~ G.follows streaming
    ((F.Act_stream_yields_tool,tool) :: audit_tail [] r) (outcome r).
Proof. destruct r; simpl; intuition discriminate. Qed.

Theorem stopped_control r :
  ~ G.follows G.noted
    ((F.Act_phase_gate_ok,G.route) :: (F.Act_runtime_routed,waiting) ::
      (F.Act_provider_responded,streaming) :: audit_tail [] r)
    (outcome r).
Proof. simpl; intuition discriminate. Qed.
End Provider.
