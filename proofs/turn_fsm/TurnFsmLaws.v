(** Mechanized laws for MASC's pure agent turn-cycle FSM ([Turn_fsm]).

    The transition contract is [lib/turn_fsm/turn_fsm.mli].

    Design principles:
    - All state, reason, context, and action domains are closed inductive types
      with pairwise-disjoint constructors so extraction via [ExtrOcamlBasic]
      emits flat OCaml types without wrapper modules.
    - All extracted functions avoid wildcards over multi-constructor inductives
      and use [if ... then ... else ...] on [bool] so [Turn_fsm_laws] compiles
      under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy with zero
      [Obj.magic] and zero extra stdlib helpers.
    - The composite model checks terminal receipts and the effect of a
      supervisor stop. With the OCaml transition rules a stopped turn may
      fail but cannot finish successfully. The stronger cancellation result
      requires excluding generic failure after a stop. *)

From Stdlib Require Import List.
Import ListNotations.

Inductive cancel_reason : Type :=
| Cr_supervisor_stop
| Cr_external
| Cr_provider_timeout
| Cr_input_required.

Inductive failure_kind : Type :=
| Fk_runtime_unavailable
| Fk_provider_error
| Fk_receipt_lost
| Fk_runtime_error
| Fk_unexpected_exception.

Inductive state_class : Type :=
| Sc_idle
| Sc_active
| Sc_terminal.

Inductive turn_state : Type :=
| Ts_idle
| Ts_phase_gating
| Ts_runtime_routing
| Ts_awaiting_provider
| Ts_streaming
| Ts_awaiting_tool_result
| Ts_completing
| Ts_done
| Ts_failed (fk : failure_kind)
| Ts_cancelled (cr : cancel_reason).

Inductive transition_action : Type :=
| Act_start_turn
| Act_phase_gate_skip
| Act_phase_gate_ok
| Act_runtime_routed
| Act_runtime_unavailable
| Act_provider_responded
| Act_provider_timeout
| Act_stream_yields_tool
| Act_tool_returned
| Act_tool_timeout
| Act_stream_complete
| Act_finish_turn
| Act_receipt_lost
| Act_provider_error
| Act_generic_fail
| Act_supervisor_requests_stop
| Act_honor_stop_signal
| Act_terminal_stutter
| Act_external_cancel
| Act_input_required.

Inductive ctx_opt : Type :=
| Ctx_omitted
| Ctx_present (stop_before : bool) (stop_after : bool).

(* ── Complete finite enumerations ──────────────────────────────────── *)

Definition all_cancel_reasons : list cancel_reason :=
  [ Cr_supervisor_stop
  ; Cr_external
  ; Cr_provider_timeout
  ; Cr_input_required
  ].

Definition all_failure_kinds : list failure_kind :=
  [ Fk_runtime_unavailable
  ; Fk_provider_error
  ; Fk_receipt_lost
  ; Fk_runtime_error
  ; Fk_unexpected_exception
  ].

Definition all_state_classes : list state_class :=
  [ Sc_idle
  ; Sc_active
  ; Sc_terminal
  ].

Definition all_turn_states : list turn_state :=
  [ Ts_idle
  ; Ts_phase_gating
  ; Ts_runtime_routing
  ; Ts_awaiting_provider
  ; Ts_streaming
  ; Ts_awaiting_tool_result
  ; Ts_completing
  ; Ts_done
  ; Ts_failed Fk_runtime_unavailable
  ; Ts_failed Fk_provider_error
  ; Ts_failed Fk_receipt_lost
  ; Ts_failed Fk_runtime_error
  ; Ts_failed Fk_unexpected_exception
  ; Ts_cancelled Cr_supervisor_stop
  ; Ts_cancelled Cr_external
  ; Ts_cancelled Cr_provider_timeout
  ; Ts_cancelled Cr_input_required
  ].

Definition all_transition_actions : list transition_action :=
  [ Act_start_turn
  ; Act_phase_gate_skip
  ; Act_phase_gate_ok
  ; Act_runtime_routed
  ; Act_runtime_unavailable
  ; Act_provider_responded
  ; Act_provider_timeout
  ; Act_stream_yields_tool
  ; Act_tool_returned
  ; Act_tool_timeout
  ; Act_stream_complete
  ; Act_finish_turn
  ; Act_receipt_lost
  ; Act_provider_error
  ; Act_generic_fail
  ; Act_supervisor_requests_stop
  ; Act_honor_stop_signal
  ; Act_terminal_stutter
  ; Act_external_cancel
  ; Act_input_required
  ].

Definition all_ctx_opts : list ctx_opt :=
  [ Ctx_omitted
  ; Ctx_present false false
  ; Ctx_present false true
  ; Ctx_present true false
  ; Ctx_present true true
  ].

(* ── Structural equality & state classification ────────────────────── *)

Definition cancel_reason_eqb (a b : cancel_reason) : bool :=
  match a with
  | Cr_supervisor_stop =>
      match b with
      | Cr_supervisor_stop => true
      | Cr_external | Cr_provider_timeout | Cr_input_required => false
      end
  | Cr_external =>
      match b with
      | Cr_external => true
      | Cr_supervisor_stop | Cr_provider_timeout | Cr_input_required => false
      end
  | Cr_provider_timeout =>
      match b with
      | Cr_provider_timeout => true
      | Cr_supervisor_stop | Cr_external | Cr_input_required => false
      end
  | Cr_input_required =>
      match b with
      | Cr_input_required => true
      | Cr_supervisor_stop | Cr_external | Cr_provider_timeout => false
      end
  end.

Definition failure_kind_eqb (a b : failure_kind) : bool :=
  match a with
  | Fk_runtime_unavailable =>
      match b with
      | Fk_runtime_unavailable => true
      | Fk_provider_error | Fk_receipt_lost | Fk_runtime_error
      | Fk_unexpected_exception => false
      end
  | Fk_provider_error =>
      match b with
      | Fk_provider_error => true
      | Fk_runtime_unavailable | Fk_receipt_lost | Fk_runtime_error
      | Fk_unexpected_exception => false
      end
  | Fk_receipt_lost =>
      match b with
      | Fk_receipt_lost => true
      | Fk_runtime_unavailable | Fk_provider_error | Fk_runtime_error
      | Fk_unexpected_exception => false
      end
  | Fk_runtime_error =>
      match b with
      | Fk_runtime_error => true
      | Fk_runtime_unavailable | Fk_provider_error | Fk_receipt_lost
      | Fk_unexpected_exception => false
      end
  | Fk_unexpected_exception =>
      match b with
      | Fk_unexpected_exception => true
      | Fk_runtime_unavailable | Fk_provider_error | Fk_receipt_lost
      | Fk_runtime_error => false
      end
  end.

Definition turn_state_eqb (a b : turn_state) : bool :=
  match a with
  | Ts_idle =>
      match b with
      | Ts_idle => true
      | Ts_phase_gating | Ts_runtime_routing | Ts_awaiting_provider
      | Ts_streaming | Ts_awaiting_tool_result | Ts_completing
      | Ts_done | Ts_failed _ | Ts_cancelled _ => false
      end
  | Ts_phase_gating =>
      match b with
      | Ts_phase_gating => true
      | Ts_idle | Ts_runtime_routing | Ts_awaiting_provider
      | Ts_streaming | Ts_awaiting_tool_result | Ts_completing
      | Ts_done | Ts_failed _ | Ts_cancelled _ => false
      end
  | Ts_runtime_routing =>
      match b with
      | Ts_runtime_routing => true
      | Ts_idle | Ts_phase_gating | Ts_awaiting_provider
      | Ts_streaming | Ts_awaiting_tool_result | Ts_completing
      | Ts_done | Ts_failed _ | Ts_cancelled _ => false
      end
  | Ts_awaiting_provider =>
      match b with
      | Ts_awaiting_provider => true
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_streaming | Ts_awaiting_tool_result | Ts_completing
      | Ts_done | Ts_failed _ | Ts_cancelled _ => false
      end
  | Ts_streaming =>
      match b with
      | Ts_streaming => true
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_awaiting_tool_result | Ts_completing
      | Ts_done | Ts_failed _ | Ts_cancelled _ => false
      end
  | Ts_awaiting_tool_result =>
      match b with
      | Ts_awaiting_tool_result => true
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_streaming | Ts_completing
      | Ts_done | Ts_failed _ | Ts_cancelled _ => false
      end
  | Ts_completing =>
      match b with
      | Ts_completing => true
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_streaming | Ts_awaiting_tool_result
      | Ts_done | Ts_failed _ | Ts_cancelled _ => false
      end
  | Ts_done =>
      match b with
      | Ts_done => true
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_streaming | Ts_awaiting_tool_result
      | Ts_completing | Ts_failed _ | Ts_cancelled _ => false
      end
  | Ts_failed fk1 =>
      match b with
      | Ts_failed fk2 => failure_kind_eqb fk1 fk2
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_streaming | Ts_awaiting_tool_result
      | Ts_completing | Ts_done | Ts_cancelled _ => false
      end
  | Ts_cancelled cr1 =>
      match b with
      | Ts_cancelled cr2 => cancel_reason_eqb cr1 cr2
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_streaming | Ts_awaiting_tool_result
      | Ts_completing | Ts_done | Ts_failed _ => false
      end
  end.

Definition state_class_of (s : turn_state) : state_class :=
  match s with
  | Ts_idle => Sc_idle
  | Ts_phase_gating
  | Ts_runtime_routing
  | Ts_awaiting_provider
  | Ts_streaming
  | Ts_awaiting_tool_result
  | Ts_completing => Sc_active
  | Ts_done
  | Ts_failed _
  | Ts_cancelled _ => Sc_terminal
  end.

Definition is_idle (s : turn_state) : bool :=
  match state_class_of s with
  | Sc_idle => true
  | Sc_active | Sc_terminal => false
  end.

Definition is_active (s : turn_state) : bool :=
  match state_class_of s with
  | Sc_active => true
  | Sc_idle | Sc_terminal => false
  end.

Definition is_terminal (s : turn_state) : bool :=
  match state_class_of s with
  | Sc_terminal => true
  | Sc_idle | Sc_active => false
  end.

(* ── Orthogonal stop-signal context predicates ───────────────────────── *)

Definition not_stop_before (ctx : ctx_opt) : bool :=
  match ctx with
  | Ctx_omitted => true
  | Ctx_present before _ => if before then false else true
  end.

Definition supervisor_stop_allowed (ctx : ctx_opt) : bool :=
  match ctx with
  | Ctx_omitted => true
  | Ctx_present before after => if before then false else after
  end.

Definition honor_stop_allowed (ctx : ctx_opt) : bool :=
  match ctx with
  | Ctx_omitted => true
  | Ctx_present before _ => before
  end.

Definition stop_unchanged (ctx : ctx_opt) : bool :=
  match ctx with
  | Ctx_omitted => true
  | Ctx_present before after =>
      if before then after else (if after then false else true)
  end.

(* ── Total closed-sum transition classifier ────────────────────────── *)

Definition classify_transition
    (ctx : ctx_opt) (from_s to_s : turn_state) : option transition_action :=
  match from_s with
  | Ts_idle =>
      match to_s with
      | Ts_phase_gating =>
          if not_stop_before ctx then Some Act_start_turn else None
      | Ts_idle | Ts_runtime_routing | Ts_awaiting_provider | Ts_streaming
      | Ts_awaiting_tool_result | Ts_completing | Ts_done
      | Ts_failed _ | Ts_cancelled _ => None
      end
  | Ts_phase_gating =>
      match to_s with
      | Ts_phase_gating =>
          if supervisor_stop_allowed ctx then Some Act_supervisor_requests_stop else None
      | Ts_done =>
          if not_stop_before ctx then Some Act_phase_gate_skip else None
      | Ts_runtime_routing =>
          if not_stop_before ctx then Some Act_phase_gate_ok else None
      | Ts_failed _ => Some Act_generic_fail
      | Ts_cancelled _ =>
          if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
      | Ts_idle | Ts_awaiting_provider | Ts_streaming
      | Ts_awaiting_tool_result | Ts_completing => None
      end
  | Ts_runtime_routing =>
      match to_s with
      | Ts_runtime_routing =>
          if supervisor_stop_allowed ctx then Some Act_supervisor_requests_stop else None
      | Ts_awaiting_provider =>
          if not_stop_before ctx then Some Act_runtime_routed else None
      | Ts_failed fk =>
          match fk with
          | Fk_runtime_unavailable =>
              if not_stop_before ctx then Some Act_runtime_unavailable
              else Some Act_generic_fail
          | Fk_provider_error =>
              if not_stop_before ctx then Some Act_provider_error
              else Some Act_generic_fail
          | Fk_receipt_lost | Fk_runtime_error | Fk_unexpected_exception =>
              Some Act_generic_fail
          end
      | Ts_cancelled _ =>
          if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
      | Ts_idle | Ts_phase_gating | Ts_streaming
      | Ts_awaiting_tool_result | Ts_completing | Ts_done => None
      end
  | Ts_awaiting_provider =>
      match to_s with
      | Ts_awaiting_provider =>
          if supervisor_stop_allowed ctx then Some Act_supervisor_requests_stop else None
      | Ts_streaming =>
          if not_stop_before ctx then Some Act_provider_responded else None
      | Ts_failed _ => Some Act_generic_fail
      | Ts_cancelled cr =>
          match cr with
          | Cr_provider_timeout =>
              if not_stop_before ctx then Some Act_provider_timeout
              else Some Act_honor_stop_signal
          | Cr_supervisor_stop | Cr_external | Cr_input_required =>
              if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
          end
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_tool_result | Ts_completing | Ts_done => None
      end
  | Ts_streaming =>
      match to_s with
      | Ts_streaming =>
          if supervisor_stop_allowed ctx then Some Act_supervisor_requests_stop else None
      | Ts_awaiting_tool_result =>
          if not_stop_before ctx then Some Act_stream_yields_tool else None
      | Ts_completing =>
          if not_stop_before ctx then Some Act_stream_complete else None
      | Ts_failed fk =>
          match fk with
          | Fk_receipt_lost =>
              if not_stop_before ctx then Some Act_receipt_lost
              else Some Act_generic_fail
          | Fk_provider_error =>
              if not_stop_before ctx then Some Act_provider_error
              else Some Act_generic_fail
          | Fk_runtime_unavailable | Fk_runtime_error | Fk_unexpected_exception =>
              Some Act_generic_fail
          end
      | Ts_cancelled cr =>
          match cr with
          | Cr_provider_timeout =>
              if not_stop_before ctx then Some Act_provider_timeout
              else Some Act_honor_stop_signal
          | Cr_external =>
              if not_stop_before ctx then Some Act_external_cancel
              else Some Act_honor_stop_signal
          | Cr_input_required =>
              if not_stop_before ctx then Some Act_input_required
              else Some Act_honor_stop_signal
          | Cr_supervisor_stop =>
              if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
          end
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_done => None
      end
  | Ts_awaiting_tool_result =>
      match to_s with
      | Ts_awaiting_tool_result =>
          if supervisor_stop_allowed ctx then Some Act_supervisor_requests_stop else None
      | Ts_streaming =>
          if not_stop_before ctx then Some Act_tool_returned else None
      | Ts_failed _ => Some Act_generic_fail
      | Ts_cancelled cr =>
          match cr with
          | Cr_provider_timeout =>
              if not_stop_before ctx then Some Act_tool_timeout
              else Some Act_honor_stop_signal
          | Cr_external =>
              if not_stop_before ctx then Some Act_external_cancel
              else Some Act_honor_stop_signal
          | Cr_input_required =>
              if not_stop_before ctx then Some Act_input_required
              else Some Act_honor_stop_signal
          | Cr_supervisor_stop =>
              if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
          end
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_completing | Ts_done => None
      end
  | Ts_completing =>
      match to_s with
      | Ts_completing =>
          if supervisor_stop_allowed ctx then Some Act_supervisor_requests_stop else None
      | Ts_done =>
          if not_stop_before ctx then Some Act_finish_turn else None
      | Ts_failed fk =>
          match fk with
          | Fk_receipt_lost =>
              if not_stop_before ctx then Some Act_receipt_lost
              else Some Act_generic_fail
          | Fk_runtime_unavailable | Fk_provider_error
          | Fk_runtime_error | Fk_unexpected_exception =>
              Some Act_generic_fail
          end
      | Ts_cancelled _ =>
          if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing
      | Ts_awaiting_provider | Ts_streaming | Ts_awaiting_tool_result => None
      end
  | Ts_done =>
      match to_s with
      | Ts_done =>
          if stop_unchanged ctx then Some Act_terminal_stutter else None
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing | Ts_awaiting_provider
      | Ts_streaming | Ts_awaiting_tool_result | Ts_completing
      | Ts_failed _ | Ts_cancelled _ => None
      end
  | Ts_failed fk1 =>
      match to_s with
      | Ts_failed fk2 =>
          if failure_kind_eqb fk1 fk2 then
            (if stop_unchanged ctx then Some Act_terminal_stutter else None)
          else None
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing | Ts_awaiting_provider
      | Ts_streaming | Ts_awaiting_tool_result | Ts_completing
      | Ts_done | Ts_cancelled _ => None
      end
  | Ts_cancelled cr1 =>
      match to_s with
      | Ts_cancelled cr2 =>
          if cancel_reason_eqb cr1 cr2 then
            (if stop_unchanged ctx then Some Act_terminal_stutter else None)
          else None
      | Ts_idle | Ts_phase_gating | Ts_runtime_routing | Ts_awaiting_provider
      | Ts_streaming | Ts_awaiting_tool_result | Ts_completing
      | Ts_done | Ts_failed _ => None
      end
  end.

(* ── Proof-only composite model & reachability predicates ─────── *)

Inductive receipt_outcome : Type :=
| Ro_unset
| Ro_done
| Ro_failed
| Ro_cancelled.

Record composite_state : Type := mk_composite_state {
  cs_turn : turn_state;
  cs_receipt : receipt_outcome;
  cs_stop : bool;
}.

Definition init_composite : composite_state :=
  mk_composite_state Ts_idle Ro_unset false.

(* Action-driven receipt transition:
   non-terminal transitions, [Act_supervisor_requests_stop], and
   [Act_terminal_stutter] leave [receipt_outcome] unchanged; terminal-entering
   actions write the receipt outcome determined solely by the action name.
   This forces Theorem 13's induction to verify that [classify_transition]
   assigns a receipt-compatible action to every terminal edge. *)
Definition receipt_transition
    (act : transition_action) (r r' : receipt_outcome) : Prop :=
  match act with
  | Act_start_turn
  | Act_phase_gate_ok
  | Act_runtime_routed
  | Act_provider_responded
  | Act_stream_yields_tool
  | Act_tool_returned
  | Act_stream_complete
  | Act_supervisor_requests_stop
  | Act_terminal_stutter => r' = r
  | Act_phase_gate_skip
  | Act_finish_turn => r' = Ro_done
  | Act_runtime_unavailable
  | Act_receipt_lost
  | Act_provider_error
  | Act_generic_fail => r' = Ro_failed
  | Act_provider_timeout
  | Act_tool_timeout
  | Act_external_cancel
  | Act_input_required
  | Act_honor_stop_signal => r' = Ro_cancelled
  end.

(* Receipt and stop invariants:
   - EveryTurnHasTerminalReceipt
   - ReceiptMatchesState (strengthened with non-terminal <-> Ro_unset)
   - ReceiptIsAuthoritative
   - StopSignalRespected *)
Definition every_turn_has_terminal_receipt (cs : composite_state) : Prop :=
  is_terminal (cs_turn cs) = true -> cs_receipt cs <> Ro_unset.

Definition receipt_matches_state (cs : composite_state) : Prop :=
  (cs_turn cs = Ts_done <-> cs_receipt cs = Ro_done) /\
  ((exists fk, cs_turn cs = Ts_failed fk) <-> cs_receipt cs = Ro_failed) /\
  ((exists cr, cs_turn cs = Ts_cancelled cr) <-> cs_receipt cs = Ro_cancelled) /\
  (is_terminal (cs_turn cs) = false <-> cs_receipt cs = Ro_unset).

Definition receipt_is_authoritative (cs : composite_state) : Prop :=
  cs_receipt cs = Ro_done -> cs_turn cs = Ts_done.

Definition stop_requires_cancellation (cs : composite_state) : Prop :=
  (cs_stop cs = true /\ is_terminal (cs_turn cs) = true) ->
  exists cr, cs_turn cs = Ts_cancelled cr.

Definition stop_signal_blocks_done (cs : composite_state) : Prop :=
  cs_stop cs = true -> cs_turn cs <> Ts_done /\ cs_receipt cs <> Ro_done.

Definition composite_safety_inv (cs : composite_state) : Prop :=
  every_turn_has_terminal_receipt cs /\
  receipt_matches_state cs /\
  receipt_is_authoritative cs /\
  stop_requires_cancellation cs.

Definition ocaml_composite_safety_inv (cs : composite_state) : Prop :=
  every_turn_has_terminal_receipt cs /\
  receipt_matches_state cs /\
  receipt_is_authoritative cs /\
  stop_signal_blocks_done cs.

(* OCaml-faithful composite step: combines [classify_transition], action-driven
   [receipt_transition], and the explicit caller-side stop-framing invariant
   [(act = Act_supervisor_requests_stop \/ cs_stop cs' = cs_stop cs)].
   Note: [classify_transition] itself does not inspect [stop_after] on
   non-stop/non-stutter edges (preserving [origin/main] parity); stop-signal
   framing is a caller-side protocol invariant explicitly stated here. *)
Definition ocaml_composite_step (cs cs' : composite_state) : Prop :=
  exists act,
    classify_transition
      (Ctx_present (cs_stop cs) (cs_stop cs'))
      (cs_turn cs) (cs_turn cs') = Some act /\
    receipt_transition act (cs_receipt cs) (cs_receipt cs') /\
    (act = Act_supervisor_requests_stop \/ cs_stop cs' = cs_stop cs).

(* Excluding [Act_generic_fail] after a stop is the additional premise for
   cancellation as the only terminal outcome. The production transition
   matrix permits a generic failure and still rules out [Ts_done]. *)
Definition strict_stop_composite_step (cs cs' : composite_state) : Prop :=
  exists act,
    classify_transition
      (Ctx_present (cs_stop cs) (cs_stop cs'))
      (cs_turn cs) (cs_turn cs') = Some act /\
    receipt_transition act (cs_receipt cs) (cs_receipt cs') /\
    (act = Act_supervisor_requests_stop \/ cs_stop cs' = cs_stop cs) /\
    (cs_stop cs = true -> act <> Act_generic_fail).

(* Counterexamples for a swallowed stop and a missing receipt. *)
Definition stop_signal_swallowed_step (cs cs' : composite_state) : Prop :=
  cs_stop cs = true /\
  is_active (cs_turn cs) = true /\
  cs' = mk_composite_state Ts_done Ro_done true.

Definition silent_receipt_drop_step (cs cs' : composite_state) : Prop :=
  cs_turn cs = Ts_completing /\
  cs_receipt cs = Ro_unset /\
  cs_stop cs = false /\
  cs' = mk_composite_state Ts_done Ro_unset false.

Fixpoint valid_path
    (ctx : ctx_opt) (curr : turn_state)
    (steps : list turn_state) (target : turn_state) : Prop :=
  match steps with
  | [] => curr = target
  | next :: rest =>
      (exists act, classify_transition ctx curr next = Some act) /\
      valid_path ctx next rest target
  end.

(* ── Reusable finite-domain proof tactics ──────────────────────────── *)

Ltac destruct_state s :=
  destruct s as [ | | | | | | | | [] | [] ].

Ltac destruct_ctx c :=
  destruct c as [ | [] [] ].

Ltac solve_nodup :=
  repeat (apply NoDup_cons;
          [ let H := fresh "Hin" in intro H; simpl in H; intuition discriminate | ]);
  apply NoDup_nil.

(* ── Theorem 1: State classification partition and predicates ──────── *)

Theorem state_class_partition_and_predicates :
  forall s : turn_state,
    (is_idle s = true <-> state_class_of s = Sc_idle /\ s = Ts_idle) /\
    (is_active s = true <->
       state_class_of s = Sc_active /\
       (s = Ts_phase_gating \/
        s = Ts_runtime_routing \/
        s = Ts_awaiting_provider \/
        s = Ts_streaming \/
        s = Ts_awaiting_tool_result \/
        s = Ts_completing)) /\
    (is_terminal s = true <->
       state_class_of s = Sc_terminal /\
       (s = Ts_done \/
        (exists fk, s = Ts_failed fk) \/
        (exists cr, s = Ts_cancelled cr))) /\
    ~(is_idle s = true /\ is_active s = true) /\
    ~(is_idle s = true /\ is_terminal s = true) /\
    ~(is_active s = true /\ is_terminal s = true) /\
    (is_idle s = true \/ is_active s = true \/ is_terminal s = true).
Proof.
  intro s.
  destruct s as [ | | | | | | | | fk | cr ]; simpl.
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
    right; left; exists fk; reflexivity.
  - repeat split; try tauto; try discriminate;
      try (intros [H _]; discriminate);
      try (intros [_ H]; repeat (destruct H as [H | H]); try discriminate;
           try (destruct H as [? H]; discriminate)).
    right; right; exists cr; reflexivity.
Qed.

(* ── Theorem 2: All finite enumerations complete, NoDup, exact size ── *)

Theorem all_enumerations_complete_and_nodup :
  (forall cr, In cr all_cancel_reasons) /\
  NoDup all_cancel_reasons /\
  length all_cancel_reasons = 4 /\
  (forall fk, In fk all_failure_kinds) /\
  NoDup all_failure_kinds /\
  length all_failure_kinds = 5 /\
  (forall sc, In sc all_state_classes) /\
  NoDup all_state_classes /\
  length all_state_classes = 3 /\
  (forall s, In s all_turn_states) /\
  NoDup all_turn_states /\
  length all_turn_states = 17 /\
  (forall act, In act all_transition_actions) /\
  NoDup all_transition_actions /\
  length all_transition_actions = 20 /\
  (forall ctx, In ctx all_ctx_opts) /\
  NoDup all_ctx_opts /\
  length all_ctx_opts = 5.
Proof.
  repeat split.
  - intro cr; destruct cr; simpl; tauto.
  - solve_nodup.
  - intro fk; destruct fk; simpl; tauto.
  - solve_nodup.
  - intro sc; destruct sc; simpl; tauto.
  - solve_nodup.
  - intro s; destruct_state s; simpl; tauto.
  - solve_nodup.
  - intro act; destruct act; simpl; tauto.
  - solve_nodup.
  - intro ctx; destruct_ctx ctx; simpl; tauto.
  - solve_nodup.
Qed.

(* ── Theorem 3: Exact boolean reflection of structural equality ────── *)

Theorem eqb_refl_and_spec :
  (forall a b : cancel_reason,
     (cancel_reason_eqb a b = true <-> a = b) /\
     (cancel_reason_eqb a b = false <-> a <> b)) /\
  (forall a b : failure_kind,
     (failure_kind_eqb a b = true <-> a = b) /\
     (failure_kind_eqb a b = false <-> a <> b)) /\
  (forall a b : turn_state,
     (turn_state_eqb a b = true <-> a = b) /\
     (turn_state_eqb a b = false <-> a <> b)).
Proof.
  split; [| split].
  - intros a b; destruct a, b; simpl; repeat split;
      try reflexivity; try discriminate; intro H; try discriminate; congruence.
  - intros a b; destruct a, b; simpl; repeat split;
      try reflexivity; try discriminate; intro H; try discriminate; congruence.
  - intros a b; destruct_state a; destruct_state b; simpl; repeat split;
      try reflexivity; try discriminate; intro H; try discriminate; congruence.
Qed.

(* ── Theorem 4: Idle is strictly initial; StartTurn is its sole exit ─ *)

Theorem idle_entry_and_exit_iff :
  (forall ctx s act, classify_transition ctx s Ts_idle <> Some act) /\
  (forall ctx to_s act,
     classify_transition ctx Ts_idle to_s = Some act <->
     to_s = Ts_phase_gating /\
     act = Act_start_turn /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)).
Proof.
  split.
  - intros ctx s act.
    destruct_ctx ctx; destruct_state s; simpl; discriminate.
  - intros ctx to_s act.
    destruct_ctx ctx; destruct_state to_s; simpl;
      (split;
       [ intro H; inversion H; repeat split;
         first [ left; reflexivity | right; eexists; reflexivity ]
       | intros [Ht [Ha [Hctx | [a Hctx]]]];
         try discriminate; subst; reflexivity ]).
Qed.

(* ── Theorem 5: Terminal states are absorbing; TerminalStutter iff ─── *)

Theorem terminal_closed_and_stutter_iff :
  (forall ctx from_s to_s act,
     is_terminal from_s = true ->
     classify_transition ctx from_s to_s = Some act ->
     to_s = from_s /\
     act = Act_terminal_stutter /\
     (ctx = Ctx_omitted \/ exists b, ctx = Ctx_present b b)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_terminal_stutter <->
     is_terminal from_s = true /\
     to_s = from_s /\
     (ctx = Ctx_omitted \/ exists b, ctx = Ctx_present b b)).
Proof.
  split.
  - intros ctx from_s to_s act Hterm Hcls.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s;
      simpl in Hterm, Hcls; try discriminate;
      inversion Hcls; repeat split;
      first [ left; reflexivity | right; eexists; reflexivity ].
  - intros ctx from_s to_s.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
      (split;
       [ intro H; inversion H; repeat split;
         first [ left; reflexivity | right; eexists; reflexivity ]
       | intros [Hterm [Heq [Hctx | [b Hctx]]]];
         try discriminate; try (inversion Hctx; subst; discriminate); reflexivity ]).
Qed.

(* ── Theorem 6: Exact entry characterization for Ts_done ───────────── *)

Theorem done_entry_characterization_iff :
  forall ctx from_s act,
    classify_transition ctx from_s Ts_done = Some act <->
    (from_s = Ts_phase_gating /\
     act = Act_phase_gate_skip /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) \/
    (from_s = Ts_completing /\
     act = Act_finish_turn /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) \/
    (from_s = Ts_done /\
     act = Act_terminal_stutter /\
     (ctx = Ctx_omitted \/ exists b, ctx = Ctx_present b b)).
Proof.
  intros ctx from_s act.
  destruct_ctx ctx; destruct_state from_s; simpl;
    (split;
     [ intro H; try discriminate; inversion H; subst;
       first
         [ left; repeat split;
           first [ left; reflexivity | right; eexists; reflexivity ]
         | right; left; repeat split;
           first [ left; reflexivity | right; eexists; reflexivity ]
         | right; right; repeat split;
           first [ left; reflexivity | right; eexists; reflexivity ] ]
     | intros [[Hf [Ha [Hctx | [a Hctx]]]]
              | [[Hf [Ha [Hctx | [a Hctx]]]]
                | [Hf [Ha [Hctx | [b Hctx]]]]]];
       try discriminate;
       try (inversion Hctx; subst; discriminate);
       subst; reflexivity ]).
Qed.

(* ── Theorem 7: Active stop_signaled blocks all forward progress ───── *)

Theorem stop_signaled_blocks_all_forward_progress :
  (forall after from_s to_s act,
     is_terminal from_s = false ->
     classify_transition (Ctx_present true after) from_s to_s = Some act ->
     (exists fk, to_s = Ts_failed fk /\ act = Act_generic_fail) \/
     (exists cr, to_s = Ts_cancelled cr /\ act = Act_honor_stop_signal)) /\
  (forall after from_s,
     from_s <> Ts_done ->
     classify_transition (Ctx_present true after) from_s Ts_done = None).
Proof.
  split.
  - intros after from_s to_s act Hnt Hcls.
    destruct after; destruct_state from_s; destruct to_s as [ | | | | | | | | fk | cr ];
      simpl in Hnt, Hcls; try discriminate.
    all: try (destruct fk; simpl in Hcls; inversion Hcls; left; eexists; split; reflexivity).
    all: try (destruct cr; simpl in Hcls; inversion Hcls; right; eexists; split; reflexivity).
  - intros after from_s Hneq.
    destruct after; destruct_state from_s; simpl;
      try reflexivity; contradiction.
Qed.

(* ── Theorem 8: Exact iff for Act_supervisor_requests_stop ─────────── *)

Theorem supervisor_requests_stop_iff :
  forall ctx from_s to_s,
    classify_transition ctx from_s to_s = Some Act_supervisor_requests_stop <->
    is_active from_s = true /\
    to_s = from_s /\
    (ctx = Ctx_omitted \/ ctx = Ctx_present false true).
Proof.
  intros ctx from_s to_s.
  destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
    (split;
     [ intro H; inversion H; repeat split;
       first [ left; reflexivity | right; reflexivity ]
     | intros [Hact [Heq [Hctx | Hctx]]]; try discriminate; reflexivity ]).
Qed.

(* Cancellation edges carrying a more specific reason without a
   supervisor stop. All other sources retain the ordinary stop rule. *)
Definition specific_cancellation from_s to_s : bool :=
  match from_s, to_s with
  | Ts_awaiting_provider, Ts_cancelled Cr_provider_timeout
  | Ts_awaiting_tool_result, Ts_cancelled Cr_provider_timeout
  | Ts_streaming, Ts_cancelled Cr_provider_timeout
  | Ts_awaiting_tool_result, Ts_cancelled Cr_external
  | Ts_awaiting_tool_result, Ts_cancelled Cr_input_required
  | Ts_streaming, Ts_cancelled Cr_external
  | Ts_streaming, Ts_cancelled Cr_input_required => true
  | _, _ => false
  end.

Theorem streaming_cancellation_iff ctx from_s to_s :
  (classify_transition ctx from_s to_s = Some Act_external_cancel <->
     (from_s = Ts_streaming \/ from_s = Ts_awaiting_tool_result) /\
     to_s = Ts_cancelled Cr_external /\ not_stop_before ctx = true) /\
  (classify_transition ctx from_s to_s = Some Act_input_required <->
     (from_s = Ts_streaming \/ from_s = Ts_awaiting_tool_result) /\
     to_s = Ts_cancelled Cr_input_required /\ not_stop_before ctx = true).
Proof.
  destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
    split; split; try discriminate; try (intros [[? | ?] [? ?]]; discriminate); auto.
Qed.

(* Theorem 9: Exact iff for timeouts and the supervisor stop. *)

Theorem honor_stop_and_timeout_cancel_iff :
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_provider_timeout <->
     (from_s = Ts_awaiting_provider \/ from_s = Ts_streaming) /\
     to_s = Ts_cancelled Cr_provider_timeout /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_tool_timeout <->
     from_s = Ts_awaiting_tool_result /\
     to_s = Ts_cancelled Cr_provider_timeout /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_honor_stop_signal <->
     is_active from_s = true /\
     (exists cr, to_s = Ts_cancelled cr) /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present true after) /\
     ~((ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after) /\
       specific_cancellation from_s to_s = true)).
Proof.
  split; [| split].
  - intros ctx from_s to_s.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
      (split;
       [ intro H; try discriminate; repeat split;
         first
           [ left; reflexivity
           | right; reflexivity
           | right; eexists; reflexivity ]
       | intros [[Hf | Hf] [Ht [Hctx | [a Hctx]]]]; try discriminate; reflexivity ]).
  - intros ctx from_s to_s.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
      (split;
       [ intro H; try discriminate; repeat split;
         first [ left; reflexivity | right; eexists; reflexivity ]
       | intros [Hf [Ht [Hctx | [a Hctx]]]]; try discriminate; reflexivity ]).
  - intros ctx from_s to_s.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
      split.
    all: try (solve [ intro H; discriminate ]).
    all: try (solve [ intros [Hact [[cr Hcr] [[Hctx | [a Hctx]] Hnot]]]; discriminate ]).
    all: try (solve [ intros [Hact [[cr Hcr] [[Hctx | [a Hctx]] Hnot]]];
                      try discriminate;
                      exfalso; apply Hnot;
                      split; [left; reflexivity|reflexivity] ]).
    all: try (solve [ intro H; repeat split;
                      [ eexists; reflexivity
                      | first [ left; reflexivity | right; eexists; reflexivity ]
                      | intros [[Hctx | [a Hctx]] Hspecific]; discriminate ] ]).
    all: try (solve [ intros [Hact [[cr Hcr] [[Hctx | [a Hctx]] Hnot]]]; reflexivity ]).
Qed.

(* ── Theorem 10: Exact iff for all four failure actions ────────────── *)

Theorem structured_failure_actions_iff :
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_runtime_unavailable <->
     from_s = Ts_runtime_routing /\
     to_s = Ts_failed Fk_runtime_unavailable /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_receipt_lost <->
     (from_s = Ts_streaming \/ from_s = Ts_completing) /\
     to_s = Ts_failed Fk_receipt_lost /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_provider_error <->
     (from_s = Ts_runtime_routing \/ from_s = Ts_streaming) /\
     to_s = Ts_failed Fk_provider_error /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_generic_fail <->
     is_active from_s = true /\
     (exists fk, to_s = Ts_failed fk) /\
     ~((ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after) /\
       ((from_s = Ts_runtime_routing /\ to_s = Ts_failed Fk_runtime_unavailable) \/
        ((from_s = Ts_streaming \/ from_s = Ts_completing) /\ to_s = Ts_failed Fk_receipt_lost) \/
        ((from_s = Ts_runtime_routing \/ from_s = Ts_streaming) /\ to_s = Ts_failed Fk_provider_error)))).
Proof.
  split; [| split; [| split]].
  - intros ctx from_s to_s.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
      (split;
       [ intro H; try discriminate; repeat split;
         first [ left; reflexivity | right; eexists; reflexivity ]
       | intros [Hf [Ht [Hctx | [a Hctx]]]]; try discriminate; reflexivity ]).
  - intros ctx from_s to_s.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
      (split;
       [ intro H; try discriminate; repeat split;
         first [ left; reflexivity | right; reflexivity | right; eexists; reflexivity ]
       | intros [[Hf | Hf] [Ht [Hctx | [a Hctx]]]]; try discriminate; reflexivity ]).
  - intros ctx from_s to_s.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
      (split;
       [ intro H; try discriminate; repeat split;
         first [ left; reflexivity | right; reflexivity | right; eexists; reflexivity ]
       | intros [[Hf | Hf] [Ht [Hctx | [a Hctx]]]]; try discriminate; reflexivity ]).
  - intros ctx from_s to_s.
    destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
      split.
    all: try (solve [ intro H; discriminate ]).
    all: try (solve [ intros [Hact [[fk Hfk] Hnot]]; discriminate ]).
    all: try (solve [ intros [Hact [[fk Hfk] Hnot]];
                      exfalso; apply Hnot;
                      (split;
                       [ first [ left; reflexivity | right; eexists; reflexivity ]
                       | first
                           [ left; split; reflexivity
                           | right; left; split; [ left; reflexivity | reflexivity ]
                           | right; left; split; [ right; reflexivity | reflexivity ]
                           | right; right; split; [ left; reflexivity | reflexivity ]
                           | right; right; split; [ right; reflexivity | reflexivity ] ] ]) ]).
    all: try (solve [ intro H; repeat split;
                      [ eexists; reflexivity
                      | intros [[Hctx | [a Hctx]] [[Hf Ht] | [[[Hf | Hf] Ht] | [[Hf | Hf] Ht]]]];
                        discriminate ] ]).
    all: try (solve [ intros [Hact [[fk Hfk] Hnot]]; reflexivity ]).
Qed.

(* ── Theorem 11: Non-vacuity — every action is explicitly realizable ─ *)

Theorem every_action_realizable_and_sound :
  forall act : transition_action,
    exists before after from_s to_s,
      classify_transition (Ctx_present before after) from_s to_s = Some act.
Proof.
  intro act.
  destruct act.
  - exists false, false, Ts_idle, Ts_phase_gating; reflexivity.
  - exists false, false, Ts_phase_gating, Ts_done; reflexivity.
  - exists false, false, Ts_phase_gating, Ts_runtime_routing; reflexivity.
  - exists false, false, Ts_runtime_routing, Ts_awaiting_provider; reflexivity.
  - exists false, false, Ts_runtime_routing, (Ts_failed Fk_runtime_unavailable); reflexivity.
  - exists false, false, Ts_awaiting_provider, Ts_streaming; reflexivity.
  - exists false, false, Ts_awaiting_provider, (Ts_cancelled Cr_provider_timeout); reflexivity.
  - exists false, false, Ts_streaming, Ts_awaiting_tool_result; reflexivity.
  - exists false, false, Ts_awaiting_tool_result, Ts_streaming; reflexivity.
  - exists false, false, Ts_awaiting_tool_result, (Ts_cancelled Cr_provider_timeout); reflexivity.
  - exists false, false, Ts_streaming, Ts_completing; reflexivity.
  - exists false, false, Ts_completing, Ts_done; reflexivity.
  - exists false, false, Ts_completing, (Ts_failed Fk_receipt_lost); reflexivity.
  - exists false, false, Ts_streaming, (Ts_failed Fk_provider_error); reflexivity.
  - exists false, false, Ts_streaming, (Ts_failed Fk_runtime_error); reflexivity.
  - exists false, true, Ts_streaming, Ts_streaming; reflexivity.
  - exists true, true, Ts_streaming, (Ts_cancelled Cr_supervisor_stop); reflexivity.
  - exists false, false, Ts_done, Ts_done; reflexivity.
  - exists false, false, Ts_streaming, (Ts_cancelled Cr_external); reflexivity.
  - exists false, false, Ts_streaming, (Ts_cancelled Cr_input_required); reflexivity.
Qed.

(* ── Theorem 12: Omitted vs explicit stop-signal context soundness ─── *)

Theorem omitted_vs_explicit_ctx_relationship :
  (forall from_s to_s act,
     classify_transition (Ctx_present false false) from_s to_s = Some act ->
     classify_transition Ctx_omitted from_s to_s = Some act) /\
  (forall from_s to_s act,
     classify_transition Ctx_omitted from_s to_s = Some act ->
     exists before after,
       classify_transition (Ctx_present before after) from_s to_s = Some act).
Proof.
  split.
  - intros from_s to_s act H.
    destruct_state from_s; destruct_state to_s; simpl in *;
      try discriminate; exact H.
  - intros from_s to_s act H.
    destruct_state from_s; destruct_state to_s; simpl in H; try discriminate.
    all: try (solve [ exists false, false; exact H ]).
    all: try (solve [ exists false, true; exact H ]).
    all: try (solve [ exists true, true; exact H ]).
Qed.

(* Theorem 13 covers both stop policies and refutes two faulty transitions. *)

Theorem composite_receipt_safety_and_counterexamples :
  composite_safety_inv init_composite /\
  (forall cs cs',
     composite_safety_inv cs ->
     strict_stop_composite_step cs cs' ->
     composite_safety_inv cs' /\ (cs_stop cs = true -> cs_stop cs' = true)) /\
  ocaml_composite_safety_inv init_composite /\
  (forall cs cs',
     ocaml_composite_safety_inv cs ->
     ocaml_composite_step cs cs' ->
     ocaml_composite_safety_inv cs' /\ (cs_stop cs = true -> cs_stop cs' = true)) /\
  (* Under cs_stop = true,
     OCaml's Act_generic_fail transitions to Ts_failed (preserving
     ocaml_composite_safety_inv) while violating stop_requires_cancellation
     and rejected by strict_stop_composite_step. *)
  (forall s fk,
     is_active s = true ->
     let cs := mk_composite_state s Ro_unset true in
     let cs' := mk_composite_state (Ts_failed fk) Ro_failed true in
     composite_safety_inv cs /\
     ocaml_composite_step cs cs' /\
     ocaml_composite_safety_inv cs' /\
     ~ strict_stop_composite_step cs cs' /\
     ~ stop_requires_cancellation cs') /\
  (* Relational Bug Model #1: StopSignalSwallowedAsDone *)
  (forall s,
     is_active s = true ->
     let cs := mk_composite_state s Ro_unset true in
     let cs' := mk_composite_state Ts_done Ro_done true in
     composite_safety_inv cs /\
     ocaml_composite_safety_inv cs /\
     stop_signal_swallowed_step cs cs' /\
     classify_transition (Ctx_present true true) s Ts_done = None /\
     ~ strict_stop_composite_step cs cs' /\
     ~ ocaml_composite_step cs cs' /\
     ~ composite_safety_inv cs' /\
     ~ ocaml_composite_safety_inv cs') /\
  (* Relational Bug Model #2: SilentReceiptDrop *)
  (let cs := mk_composite_state Ts_completing Ro_unset false in
   let cs' := mk_composite_state Ts_done Ro_unset false in
   composite_safety_inv cs /\
   ocaml_composite_safety_inv cs /\
   silent_receipt_drop_step cs cs' /\
   ~ strict_stop_composite_step cs cs' /\
   ~ ocaml_composite_step cs cs' /\
   ~ every_turn_has_terminal_receipt cs' /\
   ~ receipt_matches_state cs').
Proof.
  split; [| split; [| split; [| split; [| split; [| split]]]]].
  - (* composite_safety_inv init_composite *)
    unfold composite_safety_inv, every_turn_has_terminal_receipt,
      receipt_matches_state, receipt_is_authoritative,
      stop_requires_cancellation, init_composite; simpl.
    repeat split; try reflexivity; try discriminate;
      try (intro H; discriminate);
      try (intros [? H]; discriminate).
  - (* Inductive step + stop monotonicity for strict_stop_composite_step *)
    intros [t1 r1 b1] [t2 r2 b2] Hinv [act [Hcls [Hr2 [Hstop Hnogf]]]].
    split.
    + simpl in Hcls, Hr2, Hstop, Hnogf.
      destruct Hinv as [Htr [Hrm [Hauth Hsr]]].
      simpl in Htr, Hrm, Hauth, Hsr.
      destruct b1, b2; destruct_state t1; destruct_state t2;
        simpl in Hcls; try discriminate.
      all: inversion Hcls; subst act; simpl in Hr2.
      all: try (solve [ destruct Hstop as [Hact | Hbe]; discriminate ]).
      all: try (solve [ exfalso; apply Hnogf; reflexivity ]).
      all: destruct r1; subst r2.
      all: try (solve
             [ destruct Hrm as [[Hrm1 Hrm2] [[Hrm3 Hrm4] [[Hrm5 Hrm6] [Hrm7 Hrm8]]]];
               first
                 [ specialize (Hrm1 eq_refl); discriminate
                 | specialize (Hrm2 eq_refl); discriminate
                 | destruct (Hrm4 eq_refl) as [? H]; discriminate
                 | destruct (Hrm6 eq_refl) as [? H]; discriminate
                 | specialize (Hrm7 eq_refl); discriminate
                 | specialize (Hrm8 eq_refl); discriminate
                 | assert (Hex : exists fk, Ts_failed _ = Ts_failed fk) by (eexists; reflexivity);
                   specialize (Hrm3 Hex); discriminate
                 | assert (Hex : exists cr, Ts_cancelled _ = Ts_cancelled cr) by (eexists; reflexivity);
                   specialize (Hrm5 Hex); discriminate ] ]).
      all: try (solve
             [ unfold composite_safety_inv, every_turn_has_terminal_receipt,
                 receipt_matches_state, receipt_is_authoritative,
                 stop_requires_cancellation;
               repeat split; simpl;
               try tauto;
               try discriminate;
               try (intro H; discriminate);
               try (intros [? H]; discriminate);
               try (intro H; eexists; reflexivity);
               try (intros [? ?]; eexists; reflexivity) ]).
      all: exfalso; destruct (Hsr (conj eq_refl eq_refl)) as [cr Hcr]; discriminate.
    + intro Hb1.
      simpl in *. subst b1.
      destruct b2; [ reflexivity | ].
      destruct Hstop as [Hact | Hbe]; [ | discriminate ].
      subst act.
      destruct_state t1; destruct_state t2; simpl in Hcls; discriminate.
  - (* ocaml_composite_safety_inv init_composite *)
    unfold ocaml_composite_safety_inv, every_turn_has_terminal_receipt,
      receipt_matches_state, receipt_is_authoritative,
      stop_signal_blocks_done, init_composite; simpl.
    repeat split; try reflexivity; try discriminate;
      try (intro H; discriminate);
      try (intros [? H]; discriminate).
  - (* Inductive step + stop monotonicity for ocaml_composite_step *)
    intros [t1 r1 b1] [t2 r2 b2] Hinv [act [Hcls [Hr2 Hstop]]].
    split.
    + simpl in Hcls, Hr2, Hstop.
      destruct Hinv as [Htr [Hrm [Hauth Hbd]]].
      simpl in Htr, Hrm, Hauth, Hbd.
      destruct b1, b2; destruct_state t1; destruct_state t2;
        simpl in Hcls; try discriminate.
      all: inversion Hcls; subst act; simpl in Hr2.
      all: try (solve [ destruct Hstop as [Hact | Hbe]; discriminate ]).
      all: destruct r1; subst r2.
      all: try (solve
             [ destruct Hrm as [[Hrm1 Hrm2] [[Hrm3 Hrm4] [[Hrm5 Hrm6] [Hrm7 Hrm8]]]];
               first
                 [ specialize (Hrm1 eq_refl); discriminate
                 | specialize (Hrm2 eq_refl); discriminate
                 | destruct (Hrm4 eq_refl) as [? H]; discriminate
                 | destruct (Hrm6 eq_refl) as [? H]; discriminate
                 | specialize (Hrm7 eq_refl); discriminate
                 | specialize (Hrm8 eq_refl); discriminate
                 | assert (Hex : exists fk, Ts_failed _ = Ts_failed fk) by (eexists; reflexivity);
                   specialize (Hrm3 Hex); discriminate
                 | assert (Hex : exists cr, Ts_cancelled _ = Ts_cancelled cr) by (eexists; reflexivity);
                   specialize (Hrm5 Hex); discriminate ] ]).
      all: try (solve
             [ unfold ocaml_composite_safety_inv, every_turn_has_terminal_receipt,
                 receipt_matches_state, receipt_is_authoritative,
                 stop_signal_blocks_done;
               repeat split; simpl;
               try tauto;
               try discriminate;
               try (intro H; discriminate);
               try (intros [? H]; discriminate);
               try (intro H; eexists; reflexivity) ]).
      all: exfalso; destruct (Hbd eq_refl) as [Hnd _]; apply Hnd; reflexivity.
    + intro Hb1.
      simpl in *. subst b1.
      destruct b2; [ reflexivity | ].
      destruct Hstop as [Hact | Hbe]; [ | discriminate ].
      subst act.
      destruct_state t1; destruct_state t2; simpl in Hcls; discriminate.
  - (* Discrepancy witness: OCaml Act_generic_fail under cs_stop = true *)
    intros s fk Hact.
    destruct_state s; simpl in Hact; try discriminate; destruct fk;
      (repeat split;
       unfold composite_safety_inv, ocaml_composite_safety_inv,
         every_turn_has_terminal_receipt, receipt_matches_state,
         receipt_is_authoritative, stop_requires_cancellation,
         stop_signal_blocks_done, ocaml_composite_step,
         strict_stop_composite_step; simpl;
       try reflexivity; try discriminate;
       try (intro H; discriminate);
       try (intros [? H]; discriminate);
       try (intro H; eexists; reflexivity)).
    all: try (solve [ exists Act_generic_fail; repeat split; right; reflexivity ]).
    all: try (solve [ intros [act [Hcls [_ [_ Hnogf]]]];
                      simpl in Hcls; inversion Hcls; subst; apply Hnogf; reflexivity ]).
    all: try (solve [ intro Hsr; destruct (Hsr (conj eq_refl eq_refl)) as [cr Hcr]; discriminate ]).
  - (* Relational Bug Model #1: StopSignalSwallowedAsDone *)
    intros s Hact.
    destruct_state s; simpl in Hact; try discriminate;
      (repeat split;
       unfold composite_safety_inv, ocaml_composite_safety_inv,
         every_turn_has_terminal_receipt, receipt_matches_state,
         receipt_is_authoritative, stop_requires_cancellation,
         stop_signal_blocks_done, stop_signal_swallowed_step,
         strict_stop_composite_step, ocaml_composite_step; simpl;
       try reflexivity; try discriminate;
       try (intro H; discriminate);
       try (intros [? H]; discriminate)).
    all: try (solve [ intros [act [Hcls _]]; simpl in Hcls; discriminate ]).
    all: try (solve [ intros [_ [_ [_ Hsr]]];
                      destruct (Hsr (conj eq_refl eq_refl)) as [cr Hcr]; discriminate ]).
    all: try (solve [ intros [_ [_ [_ Hbd]]];
                      destruct (Hbd eq_refl) as [Hnd _]; apply Hnd; reflexivity ]).
  - (* Relational Bug Model #2: SilentReceiptDrop *)
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + unfold composite_safety_inv, every_turn_has_terminal_receipt,
        receipt_matches_state, receipt_is_authoritative,
        stop_requires_cancellation; simpl.
      repeat split; try reflexivity; try discriminate;
        try (intro H; discriminate);
        try (intros [? H]; discriminate).
    + unfold ocaml_composite_safety_inv, every_turn_has_terminal_receipt,
        receipt_matches_state, receipt_is_authoritative,
        stop_signal_blocks_done; simpl.
      repeat split; try reflexivity; try discriminate;
        try (intro H; discriminate);
        try (intros [? H]; discriminate).
    + unfold silent_receipt_drop_step; repeat split; reflexivity.
    + intros [act [Hcls [Hr2 _]]].
      simpl in Hcls; inversion Hcls; subst act; simpl in Hr2; discriminate.
    + intros [act [Hcls [Hr2 _]]].
      simpl in Hcls; inversion Hcls; subst act; simpl in Hr2; discriminate.
    + intro H. apply (H eq_refl). reflexivity.
    + intros [[Hdone _] _].
      specialize (Hdone eq_refl).
      simpl in Hdone. discriminate.
Qed.

(* ── Theorem 14: Universal bounded termination reachability ────────── *)

Theorem universal_bounded_termination_reachability :
  (forall s : turn_state,
     is_active s = true ->
     classify_transition (Ctx_present true true) s (Ts_cancelled Cr_supervisor_stop) =
       Some Act_honor_stop_signal /\
     is_terminal (Ts_cancelled Cr_supervisor_stop) = true) /\
  (forall s : turn_state,
     is_terminal s = false ->
     exists path : list turn_state,
       length path <= 6 /\
       valid_path (Ctx_present false false) s path Ts_done).
Proof.
  split.
  - intros s Hact.
    destruct_state s; simpl in Hact; try discriminate;
      split; reflexivity.
  - intros s Hnt.
    destruct_state s; simpl in Hnt; try discriminate.
    + (* Ts_idle -> Phase_gating -> Runtime_routing -> Awaiting_provider -> Streaming -> Completing -> Done (6 steps) *)
      exists [ Ts_phase_gating; Ts_runtime_routing; Ts_awaiting_provider
             ; Ts_streaming; Ts_completing; Ts_done ].
      split; [ repeat constructor | ].
      simpl; repeat split; try reflexivity; eexists; reflexivity.
    + (* Ts_phase_gating -> Done (1 step via PhaseGateSkip) *)
      exists [ Ts_done ].
      split; [ repeat constructor | ].
      simpl; repeat split; try reflexivity; eexists; reflexivity.
    + (* Ts_runtime_routing -> Awaiting_provider -> Streaming -> Completing -> Done (4 steps) *)
      exists [ Ts_awaiting_provider; Ts_streaming; Ts_completing; Ts_done ].
      split; [ repeat constructor | ].
      simpl; repeat split; try reflexivity; eexists; reflexivity.
    + (* Ts_awaiting_provider -> Streaming -> Completing -> Done (3 steps) *)
      exists [ Ts_streaming; Ts_completing; Ts_done ].
      split; [ repeat constructor | ].
      simpl; repeat split; try reflexivity; eexists; reflexivity.
    + (* Ts_streaming -> Completing -> Done (2 steps) *)
      exists [ Ts_completing; Ts_done ].
      split; [ repeat constructor | ].
      simpl; repeat split; try reflexivity; eexists; reflexivity.
    + (* Ts_awaiting_tool_result -> Streaming -> Completing -> Done (3 steps) *)
      exists [ Ts_streaming; Ts_completing; Ts_done ].
      split; [ repeat constructor | ].
      simpl; repeat split; try reflexivity; eexists; reflexivity.
    + (* Ts_completing -> Done (1 step via FinishTurn) *)
      exists [ Ts_done ].
      split; [ repeat constructor | ].
      simpl; repeat split; try reflexivity; eexists; reflexivity.
Qed.

(* ── Theorem 15: Exact iff for all 9 forward progress actions ────────
   Together with Theorems 5 (TerminalStutter), 8 (SupervisorRequestsStop),
   9 (5 cancel actions), and 10 (4 failure actions), this pins all 20
   actions and every single cell of the 5 x 17 x 17 transition matrix. *)

Theorem forward_actions_characterization_iff :
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_start_turn <->
     from_s = Ts_idle /\ to_s = Ts_phase_gating /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_phase_gate_skip <->
     from_s = Ts_phase_gating /\ to_s = Ts_done /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_phase_gate_ok <->
     from_s = Ts_phase_gating /\ to_s = Ts_runtime_routing /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_runtime_routed <->
     from_s = Ts_runtime_routing /\ to_s = Ts_awaiting_provider /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_provider_responded <->
     from_s = Ts_awaiting_provider /\ to_s = Ts_streaming /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_stream_yields_tool <->
     from_s = Ts_streaming /\ to_s = Ts_awaiting_tool_result /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_tool_returned <->
     from_s = Ts_awaiting_tool_result /\ to_s = Ts_streaming /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_stream_complete <->
     from_s = Ts_streaming /\ to_s = Ts_completing /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)) /\
  (forall ctx from_s to_s,
     classify_transition ctx from_s to_s = Some Act_finish_turn <->
     from_s = Ts_completing /\ to_s = Ts_done /\
     (ctx = Ctx_omitted \/ exists after, ctx = Ctx_present false after)).
Proof.
  split; [| split; [| split; [| split; [| split; [| split; [| split; [| split]]]]]]].
  all: intros ctx from_s to_s;
       destruct_ctx ctx; destruct_state from_s; destruct_state to_s; simpl;
       (split;
        [ intro H; try discriminate; repeat split;
          first [ left; reflexivity | right; eexists; reflexivity ]
        | intros [Hf [Ht [Hctx | [a Hctx]]]]; try discriminate; reflexivity ]).
Qed.


(** One consumed call/completion changes the audit state only at zero.
    An unmatched return is reported by the tracker and never
    decrements the aggregate count. *)
Module ToolBus.
Inductive event := Called | Completed.
Inductive edge := Enter_awaiting | Leave_awaiting.

Definition advance (pending : nat) (e : event) : nat * option edge :=
  match e, pending with
  | Called, O => (1, Some Enter_awaiting)
  | Called, S _ => (S pending, None)
  | Completed, O => (0, None)
  | Completed, S O => (0, Some Leave_awaiting)
  | Completed, S (S n) => (S n, None)
  end.

(** The first counter belongs to one invocation. Only a completion
    for an outstanding call may reach the aggregate counter. *)
Definition correlate (local : nat) (e : event) : nat * option event :=
  match e, local with
  | Called, _ => (S local, Some Called)
  | Completed, O => (0, None)
  | Completed, S n => (n, Some Completed)
  end.

Theorem correlate_frame local others e :
  let '(next, forwarded) := correlate local e in
  (forwarded = None <-> e = Completed /\ local = 0) /\
  (match forwarded with
   | Some event => fst (advance (local + others) event)
   | None => local + others
   end = next + others).
Proof.
  destruct e, local as [|[|n]], others; simpl; intuition congruence.
Qed.

Definition waiting (pending : nat) :=
  match pending with O => false | S _ => true end.

Theorem boundary pending e :
  let '(next, action) := advance pending e in
  (next = match e with Called => S pending | Completed => pred pending end) /\
  (action = Some Enter_awaiting <-> waiting pending = false /\ waiting next = true) /\
  (action = Some Leave_awaiting <-> waiting pending = true /\ waiting next = false) /\
  (action = None <-> waiting pending = waiting next).
Proof. destruct pending as [|[|n]], e; simpl; intuition congruence. Qed.
Record coverage := view {
  pending_calls : nat;
  dropped_events : nat;
  orphan_return : bool
}.

Definition complete (c : coverage) : bool :=
  match pending_calls c, dropped_events c with
  | 0, 0 => negb (orphan_return c)
  | S _, _ | 0, S _ => false
  end.

Theorem complete_iff c :
  complete c = true <->
  pending_calls c = 0 /\ dropped_events c = 0 /\ orphan_return c = false.
Proof. destruct c as [n d b]. destruct n, d, b; cbv; intuition congruence. Qed.
End ToolBus.

(** One manifest finish attempt for a single run. A runtime candidate
    can be observed before the runtime responds. Receipt evidence takes
    precedence over later candidate callbacks. *)
Module Finish.
Inductive evidence (A R : Type) :=
| Preparing | Driver (candidate : option A) | Recorded (receipt : R).
Arguments Preparing {A R}.
Arguments Driver {A R} _.
Arguments Recorded {A R} _.
Inductive notice (A R : Type) :=
| Enter | Attempt (candidate : A) | Publish (receipt : R) | Close.
Arguments Enter {A R}.
Arguments Attempt {A R} _.
Arguments Publish {A R} _.
Arguments Close {A R}.

Section Run.
Context {A R : Type}.
Definition state := option (evidence A R).
Definition advance (s : state) (n : notice A R) : state * state :=
  match s, n with
  | None, _ => (None, None)
  | Some e, Close => (None, Some e)
  | Some (Recorded _), Enter | Some (Recorded _), Attempt _
  | Some (Recorded _), Publish _ => (s, None)
  | Some Preparing, Enter => (Some (Driver None), None)
  | Some (Driver _), Enter => (s, None)
  | Some Preparing, Attempt a | Some (Driver _), Attempt a =>
    (Some (Driver (Some a)), None)
  | Some Preparing, Publish r | Some (Driver _), Publish r =>
    (Some (Recorded r), None)
  end.

Fixpoint follow (s : state) (ns : list (notice A R)) : state * list (evidence A R) :=
  match ns with
  | [] => (s, [])
  | n :: tail =>
    let '(next, emitted) := advance s n in
    match emitted with
    | None => follow next tail
    | Some e => let '(last, rest) := follow next tail in (last, e :: rest)
    end
  end.

Theorem closed ns : follow None ns = (None, []).
Proof. induction ns as [|n ns IH]; [reflexivity|].
  destruct n; simpl; rewrite IH; reflexivity.
Qed.

Theorem no_close ns e :
  ~ In Close ns -> exists last, follow (Some e) ns = (Some last, []).
Proof.
  revert e. induction ns as [|[|a|r|] ns IH]; intros e H; simpl in *.
  - eexists; reflexivity.
  - destruct e; apply IH; intuition.
  - destruct e; apply IH; intuition.
  - destruct e; apply IH; intuition.
  - intuition.
Qed.

Theorem once ns e :
  In Close ns -> exists final, follow (Some e) ns = (None, [final]).
Proof.
  revert e. induction ns as [|[|a|r|] ns IH]; intros e H; simpl in *.
  - contradiction.
  - destruct e; apply IH; intuition discriminate.
  - destruct e; apply IH; intuition discriminate.
  - destruct e; apply IH; intuition discriminate.
  - exists e. destruct e; simpl; rewrite closed; reflexivity.
Qed.

Theorem confirmed ns r :
  In Close ns -> follow (Some (Recorded r)) ns = (None, [Recorded r]).
Proof.
  induction ns as [|[|a|r'|] ns IH]; simpl; intro H; try contradiction;
    try (apply IH; intuition discriminate).
  rewrite closed. reflexivity.
Qed.
End Run.

(** The driver returns an answer (including its operator disposition)
    or an error. The receipt is attempted in either case. Only a
    successful answer can be demoted by an unconfirmed append. *)
Section Return.
Context {Answer Failure Detail : Type}.
Definition settle (from_append : Detail -> Failure)
    (body : Answer + Failure) (append : unit + Detail) : Answer + Failure :=
  match body, append with
  | inr _, _ | inl _, inl _ => body
  | inl _, inr d => inr (from_append d)
  end.

Definition succeeded (result : Answer + Failure) :=
  match result with inl _ => true | inr _ => false end.

(** The decision to retire prior source invalidations still checks
    the original turn as well as the result returned to the caller. *)
Definition may_retire (original settled : Answer + Failure) :=
  andb (succeeded original) (succeeded settled).

Theorem answer_iff from_append body append answer :
  settle from_append body append = inl answer <->
  body = inl answer /\ append = inl tt.
Proof.
  destruct body, append as [[]|]; simpl; intuition congruence.
Qed.

Theorem keeps_error from_append failure append :
  settle from_append (inr failure) append = inr failure.
Proof. reflexivity. Qed.

Theorem receipt_failed from_append answer detail :
  settle from_append (inl answer) (inr detail) = inr (from_append detail).
Proof. reflexivity. Qed.

Theorem success_iff from_append body append :
  succeeded (settle from_append body append) = true <->
  succeeded body = true /\ append = inl tt.
Proof. destruct body, append as [[]|]; simpl; intuition congruence. Qed.

Theorem retirement_iff from_append original body append :
  succeeded original = succeeded body ->
  may_retire original (settle from_append body append) = true <->
  succeeded original = true /\ append = inl tt.
Proof.
  intro Same. unfold may_retire. rewrite Bool.andb_true_iff, success_iff, Same. tauto.
Qed.
End Return.
End Finish.

(** The driver reports zero-based candidate numbers. A materialization
    and a failure can both report one candidate, and an unavailable
    candidate can be observed only on failure. A terminal callback on
    its own does not observe an attempt. *)
From Stdlib Require Import PeanoNat.
Module Lane.
Definition observe (prior : option nat) (i : nat) :=
  match prior with
  | None => Some i
  | Some n => Some (Nat.max n i)
  end.

Definition facts (success : bool) (last : option nat) : nat * bool :=
  match last with
  | None => (0, false)
  | Some O => (1, false)
  | Some (S n) => (S (S n), success)
  end.

Definition scan (xs : list nat) := fold_left observe xs None.

Theorem no_attempt xs success :
  fst (facts success (scan xs)) = 0 <-> xs = [].
Proof.
  unfold scan. split.
  - destruct xs as [|x xs]; [reflexivity|].
    assert (H : forall ys i, fst (facts success (fold_left observe ys (Some i))) <> 0).
    { induction ys as [|y ys IH]; intro i.
      - destruct i; discriminate.
      - simpl. apply IH. }
    intro E. exact (False_rect _ (H xs x E)).
  - intros ->. reflexivity.
Qed.

Theorem counted_once i previous :
  observe (observe previous i) i = observe previous i /\
  forall j, j <= i -> observe (observe previous i) j = observe previous i.
Proof.
  destruct previous as [n|]; simpl.
  - split.
    + rewrite Nat.max_l; [reflexivity|apply Nat.le_max_r].
    + intros j H. rewrite Nat.max_l; [reflexivity|].
      eapply Nat.le_trans; [exact H|apply Nat.le_max_r].
  - split; [now rewrite Nat.max_id|].
    intros j H. now rewrite Nat.max_l.
Qed.

Theorem fallback_iff success last :
  snd (facts success last) = true <->
  success = true /\ 1 < fst (facts success last).
Proof.
  destruct last as [[|n]|]; simpl.
  - split; [discriminate|]. intros [_ H]. now apply Nat.lt_irrefl in H.
  - split; [intro H; split; [exact H|]|intros [H _]; exact H].
    unfold lt. do 2 apply le_n_S. apply Nat.le_0_l.
  - split; [discriminate|]. intros [_ H]. inversion H.
Qed.
End Lane.
