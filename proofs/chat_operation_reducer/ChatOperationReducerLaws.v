(** Formally verified laws for MASC [Keeper_chat_operation] and
    [Keeper_chat_operation_reducer], paired with constructive single-Keeper
    and two-Keeper models for scheduling and restart.

    Scope of extracted OCaml code:
    - [failure_kind] (8 closed kinds) and [all_failure_kinds]
    - [op_state] (5 lifecycle states) and [is_terminal]
    - [batch_role] (3 roles) and [classify_batch_role]
    - [reducer_cmd] (7 commands, 17 boolean validation shapes)
    - [input_policy] (3 policies), [reducer_effect] (7 effects),
      [effect_next_state], [effect_input_policy]
    - [reducer_error] (10 error causes), [reducer_outcome] (2 outcomes),
      and [decide_command]
    - [InputRelease.anchored], [InputRelease.writable] and [InputRelease.consume]

    Proof-only models (not extracted):
    - Symbolic operation record transition [sym_apply] proving immutable field
      preservation and terminal input scrubbing.
    - Composite 2-operation single-Keeper [koo_step] driven directly by
      [decide_command Role_standalone] and [effect_next_state], proving
      [SingleRunning], [TerminalImmutable], [RestartNoRequeue],
      [FifoExceptMove], and [ExecutionUsesLatestInput] over unbounded [nat]
      sequence and version numbers, plus non-vacuous refutations of
      [StartBuggy] (stale prepared input), FIFO inversion (missing [IsHead]),
      and double-start (missing [NoRunning]).
    - Full 2-Keeper / 3-operation fleet [koo_fleet_step] ([O1, O2] on [K1]
      and [O3] on [K2], synchronized unbounded [nextSequence], and exclusively
      fleet-wide [Restart]), proving all 5 safety invariants across the fleet
      plus concurrent cross-Keeper [Running] reachability and simultaneous
      fleet-wide [Restart] failure.
    - A lost run ends in one of two ways. [Koo_come_back] puts its request
      back where it stood, and [a_lost_run_is_next] shows that it is the next
      one to start. [Koo_restart] ends it as [Failed] for good
      ([RestartNoRequeue]). Which of the two it is, [Restart.verdict_of] of
      [receipt_wait_state] says. *)

From Stdlib Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Core domain types *)

Inductive failure_kind : Type :=
| Fk_interrupted_by_restart
| Fk_turn_cancelled
| Fk_turn_exception
| Fk_store_unavailable
| Fk_no_queued_operation
| Fk_invalid_input
| Fk_turn_invariant
| Fk_delivery_failed.

Definition all_failure_kinds : list failure_kind :=
  [ Fk_interrupted_by_restart
  ; Fk_turn_cancelled
  ; Fk_turn_exception
  ; Fk_store_unavailable
  ; Fk_no_queued_operation
  ; Fk_invalid_input
  ; Fk_turn_invariant
  ; Fk_delivery_failed
  ].

Inductive op_state : Type :=
| St_queued
| St_running
| St_succeeded
| St_failed
| St_cancelled.

Definition is_terminal (st : op_state) : bool :=
  match st with
  | St_queued => false
  | St_running => false
  | St_succeeded => true
  | St_failed => true
  | St_cancelled => true
  end.

Inductive batch_role : Type :=
| Role_standalone
| Role_batch_leader
| Role_batch_member.

Definition classify_batch_role (has_membership : bool) (is_leader : bool)
    : batch_role :=
  match has_membership with
  | false => Role_standalone
  | true =>
    match is_leader with
    | true => Role_batch_leader
    | false => Role_batch_member
    end
  end.

Inductive reducer_cmd : Type :=
| Cmd_start (started_at_valid : bool)
| Cmd_requeue_continuation
| Cmd_edit_queued (digest_len_ok : bool)
| Cmd_move_queued (sequence_nonneg : bool)
| Cmd_cancel_queued (completed_at_valid : bool)
| Cmd_succeed_running (completed_at_valid : bool) (outcome_ref_nonblank : bool)
| Cmd_fail_running (completed_at_valid : bool) (failure_detail_nonblank : bool).

Inductive input_policy : Type :=
| Input_preserve
| Input_replace
| Input_scrub.

Inductive reducer_effect : Type :=
| Eff_start
| Eff_requeue_continuation
| Eff_edit_queued
| Eff_move_queued
| Eff_cancel_queued
| Eff_succeed_running
| Eff_fail_running.

Definition effect_next_state (eff : reducer_effect) : op_state :=
  match eff with
  | Eff_start => St_running
  | Eff_requeue_continuation => St_queued
  | Eff_edit_queued => St_queued
  | Eff_move_queued => St_queued
  | Eff_cancel_queued => St_cancelled
  | Eff_succeed_running => St_succeeded
  | Eff_fail_running => St_failed
  end.

Definition effect_input_policy (eff : reducer_effect) : input_policy :=
  match eff with
  | Eff_start => Input_preserve
  | Eff_requeue_continuation => Input_preserve
  | Eff_edit_queued => Input_replace
  | Eff_move_queued => Input_preserve
  | Eff_cancel_queued => Input_scrub
  | Eff_succeed_running => Input_scrub
  | Eff_fail_running => Input_scrub
  end.

Inductive reducer_error : Type :=
| Err_not_queued
| Err_not_running
| Err_batch_member_forbidden
| Err_batch_leader_edit_frozen
| Err_invalid_started_at
| Err_invalid_execution_digest
| Err_invalid_sequence
| Err_invalid_completed_at
| Err_blank_outcome_ref
| Err_blank_failure_detail.

Inductive reducer_outcome : Type :=
| Outcome_ok (eff : reducer_effect)
| Outcome_err (err : reducer_error).

(** Full decision function matching [Keeper_chat_operation_reducer.apply]
    precedence:
    1. [Role_batch_member] is unconditionally refused.
    2. [Role_batch_leader] editing input is refused before checking [st].
    3. All remaining pairs dispatch by [(cmd, st)] with explicit branches so
       extracted OCaml compiles without fragile-match warnings. *)
Definition decide_command
    (role : batch_role) (st : op_state) (cmd : reducer_cmd)
    : reducer_outcome :=
  let decide_standalone (s : op_state) (c : reducer_cmd) : reducer_outcome :=
    match c with
    | Cmd_start started_at_valid =>
      match s with
      | St_queued =>
        match started_at_valid with
        | true => Outcome_ok Eff_start
        | false => Outcome_err Err_invalid_started_at
        end
      | St_running => Outcome_err Err_not_queued
      | St_succeeded => Outcome_err Err_not_queued
      | St_failed => Outcome_err Err_not_queued
      | St_cancelled => Outcome_err Err_not_queued
      end
    | Cmd_requeue_continuation =>
      match s with
      | St_queued => Outcome_err Err_not_running
      | St_running => Outcome_ok Eff_requeue_continuation
      | St_succeeded => Outcome_err Err_not_running
      | St_failed => Outcome_err Err_not_running
      | St_cancelled => Outcome_err Err_not_running
      end
    | Cmd_edit_queued digest_len_ok =>
      match s with
      | St_queued =>
        match digest_len_ok with
        | true => Outcome_ok Eff_edit_queued
        | false => Outcome_err Err_invalid_execution_digest
        end
      | St_running => Outcome_err Err_not_queued
      | St_succeeded => Outcome_err Err_not_queued
      | St_failed => Outcome_err Err_not_queued
      | St_cancelled => Outcome_err Err_not_queued
      end
    | Cmd_move_queued sequence_nonneg =>
      match s with
      | St_queued =>
        match sequence_nonneg with
        | true => Outcome_ok Eff_move_queued
        | false => Outcome_err Err_invalid_sequence
        end
      | St_running => Outcome_err Err_not_queued
      | St_succeeded => Outcome_err Err_not_queued
      | St_failed => Outcome_err Err_not_queued
      | St_cancelled => Outcome_err Err_not_queued
      end
    | Cmd_cancel_queued completed_at_valid =>
      match s with
      | St_queued =>
        match completed_at_valid with
        | true => Outcome_ok Eff_cancel_queued
        | false => Outcome_err Err_invalid_completed_at
        end
      | St_running => Outcome_err Err_not_queued
      | St_succeeded => Outcome_err Err_not_queued
      | St_failed => Outcome_err Err_not_queued
      | St_cancelled => Outcome_err Err_not_queued
      end
    | Cmd_succeed_running completed_at_valid outcome_ref_nonblank =>
      match s with
      | St_queued => Outcome_err Err_not_running
      | St_running =>
        match completed_at_valid with
        | false => Outcome_err Err_invalid_completed_at
        | true =>
          match outcome_ref_nonblank with
          | true => Outcome_ok Eff_succeed_running
          | false => Outcome_err Err_blank_outcome_ref
          end
        end
      | St_succeeded => Outcome_err Err_not_running
      | St_failed => Outcome_err Err_not_running
      | St_cancelled => Outcome_err Err_not_running
      end
    | Cmd_fail_running completed_at_valid failure_detail_nonblank =>
      match s with
      | St_queued => Outcome_err Err_not_running
      | St_running =>
        match completed_at_valid with
        | false => Outcome_err Err_invalid_completed_at
        | true =>
          match failure_detail_nonblank with
          | true => Outcome_ok Eff_fail_running
          | false => Outcome_err Err_blank_failure_detail
          end
        end
      | St_succeeded => Outcome_err Err_not_running
      | St_failed => Outcome_err Err_not_running
      | St_cancelled => Outcome_err Err_not_running
      end
    end
  in
  match role with
  | Role_batch_member => Outcome_err Err_batch_member_forbidden
  | Role_batch_leader =>
    match cmd with
    | Cmd_edit_queued _ => Outcome_err Err_batch_leader_edit_frozen
    | Cmd_start _ => decide_standalone st cmd
    | Cmd_requeue_continuation => decide_standalone st cmd
    | Cmd_move_queued _ => decide_standalone st cmd
    | Cmd_cancel_queued _ => decide_standalone st cmd
    | Cmd_succeed_running _ _ => decide_standalone st cmd
    | Cmd_fail_running _ _ => decide_standalone st cmd
    end
  | Role_standalone => decide_standalone st cmd
  end.

(** * 2. Proof-only enumerations and predicates *)

Definition all_op_states : list op_state :=
  [ St_queued; St_running; St_succeeded; St_failed; St_cancelled ].

Definition all_batch_roles : list batch_role :=
  [ Role_standalone; Role_batch_leader; Role_batch_member ].

Definition all_input_policies : list input_policy :=
  [ Input_preserve; Input_replace; Input_scrub ].

Definition all_reducer_effects : list reducer_effect :=
  [ Eff_start
  ; Eff_requeue_continuation
  ; Eff_edit_queued
  ; Eff_move_queued
  ; Eff_cancel_queued
  ; Eff_succeed_running
  ; Eff_fail_running
  ].

Definition all_reducer_errors : list reducer_error :=
  [ Err_not_queued
  ; Err_not_running
  ; Err_batch_member_forbidden
  ; Err_batch_leader_edit_frozen
  ; Err_invalid_started_at
  ; Err_invalid_execution_digest
  ; Err_invalid_sequence
  ; Err_invalid_completed_at
  ; Err_blank_outcome_ref
  ; Err_blank_failure_detail
  ].

Definition all_reducer_cmds : list reducer_cmd :=
  [ Cmd_start false
  ; Cmd_start true
  ; Cmd_requeue_continuation
  ; Cmd_edit_queued false
  ; Cmd_edit_queued true
  ; Cmd_move_queued false
  ; Cmd_move_queued true
  ; Cmd_cancel_queued false
  ; Cmd_cancel_queued true
  ; Cmd_succeed_running false false
  ; Cmd_succeed_running false true
  ; Cmd_succeed_running true false
  ; Cmd_succeed_running true true
  ; Cmd_fail_running false false
  ; Cmd_fail_running false true
  ; Cmd_fail_running true false
  ; Cmd_fail_running true true
  ].

Definition is_queued_only_cmd (cmd : reducer_cmd) : bool :=
  match cmd with
  | Cmd_start _ => true
  | Cmd_edit_queued _ => true
  | Cmd_move_queued _ => true
  | Cmd_cancel_queued _ => true
  | Cmd_requeue_continuation => false
  | Cmd_succeed_running _ _ => false
  | Cmd_fail_running _ _ => false
  end.

Definition is_edit_cmd (cmd : reducer_cmd) : bool :=
  match cmd with
  | Cmd_edit_queued _ => true
  | Cmd_start _ => false
  | Cmd_requeue_continuation => false
  | Cmd_move_queued _ => false
  | Cmd_cancel_queued _ => false
  | Cmd_succeed_running _ _ => false
  | Cmd_fail_running _ _ => false
  end.

Ltac prove_nodup :=
  repeat (constructor; [ simpl; intuition discriminate | ]); constructor.

(** * 3. Core reducer decision laws (Theorems 1-10) *)

Theorem all_enumerations_complete_and_nodup :
  (forall k, In k all_failure_kinds) /\ NoDup all_failure_kinds /\ length all_failure_kinds = 8 /\
  (forall st, In st all_op_states) /\ NoDup all_op_states /\ length all_op_states = 5 /\
  (forall r, In r all_batch_roles) /\ NoDup all_batch_roles /\ length all_batch_roles = 3 /\
  (forall p, In p all_input_policies) /\ NoDup all_input_policies /\ length all_input_policies = 3 /\
  (forall e, In e all_reducer_effects) /\ NoDup all_reducer_effects /\ length all_reducer_effects = 7 /\
  (forall err, In err all_reducer_errors) /\ NoDup all_reducer_errors /\ length all_reducer_errors = 10 /\
  (forall c, In c all_reducer_cmds) /\ NoDup all_reducer_cmds /\ length all_reducer_cmds = 17 /\
  length all_batch_roles * length all_op_states * length all_reducer_cmds = 255.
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
  - intros [[] | | [] | [] | [] | [] [] | [] []]; simpl; tauto.
  - prove_nodup.
Qed.

Theorem is_terminal_characterization_iff :
  (forall st,
     is_terminal st = true <->
     (st = St_succeeded \/ st = St_failed \/ st = St_cancelled)) /\
  (forall st,
     is_terminal st = false <->
     (st = St_queued \/ st = St_running)).
Proof.
  split; intros []; split; simpl; intros H; try discriminate;
    try (left; reflexivity);
    try (right; left; reflexivity);
    try (right; right; reflexivity);
    try (right; reflexivity);
    try reflexivity;
    intuition discriminate.
Qed.

Theorem classify_batch_role_characterization_iff :
  (forall has_m is_l,
     classify_batch_role has_m is_l = Role_standalone <-> has_m = false) /\
  (forall has_m is_l,
     classify_batch_role has_m is_l = Role_batch_leader <->
     (has_m = true /\ is_l = true)) /\
  (forall has_m is_l,
     classify_batch_role has_m is_l = Role_batch_member <->
     (has_m = true /\ is_l = false)).
Proof.
  split; [| split]; intros [] []; simpl; split; intros H;
    try discriminate; try reflexivity; try (split; reflexivity);
    try (destruct H as [H1 H2]; discriminate).
Qed.

Theorem batch_member_universal_refusal_iff :
  forall role st cmd,
    decide_command role st cmd = Outcome_err Err_batch_member_forbidden <->
    role = Role_batch_member.
Proof.
  intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
    simpl; split; intros H; try reflexivity; discriminate.
Qed.

Theorem batch_leader_edit_frozen_precedence_iff :
  forall role st cmd,
    decide_command role st cmd = Outcome_err Err_batch_leader_edit_frozen <->
    (role = Role_batch_leader /\ exists ok, cmd = Cmd_edit_queued ok).
Proof.
  intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
    simpl; split; intros H;
    try discriminate;
    try reflexivity;
    try (split; [reflexivity | eexists; reflexivity]);
    destruct H as [Hr [ok Hc]]; discriminate.
Qed.

Theorem terminal_states_absorb_all_commands_iff :
  (forall role st cmd eff,
     is_terminal st = true ->
     decide_command role st cmd <> Outcome_ok eff) /\
  (forall role st cmd,
     is_terminal st = true ->
     role <> Role_batch_member ->
     ~ (role = Role_batch_leader /\ is_edit_cmd cmd = true) ->
     decide_command role st cmd =
       Outcome_err (if is_queued_only_cmd cmd then Err_not_queued else Err_not_running)).
Proof.
  split.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []] eff Hterm Hdec;
      simpl in Hterm, Hdec; discriminate.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []] Hterm Hmem Hlead;
      simpl in *; try discriminate; try reflexivity;
      try (exfalso; apply Hmem; reflexivity);
      exfalso; apply Hlead; split; reflexivity.
Qed.

Theorem effect_next_state_and_terminal_input_scrubbing_iff :
  (forall eff,
     effect_input_policy eff = Input_scrub <->
     is_terminal (effect_next_state eff) = true) /\
  (forall eff,
     effect_input_policy eff = Input_replace <->
     eff = Eff_edit_queued) /\
  (forall eff,
     effect_input_policy eff = Input_preserve <->
     (eff = Eff_start \/ eff = Eff_requeue_continuation \/ eff = Eff_move_queued)) /\
  (effect_next_state Eff_start = St_running /\
   effect_next_state Eff_requeue_continuation = St_queued /\
   effect_next_state Eff_edit_queued = St_queued /\
   effect_next_state Eff_move_queued = St_queued /\
   effect_next_state Eff_cancel_queued = St_cancelled /\
   effect_next_state Eff_succeed_running = St_succeeded /\
   effect_next_state Eff_fail_running = St_failed).
Proof.
  split; [| split; [| split]].
  - intros []; simpl; split; intros H; try reflexivity; discriminate.
  - intros []; simpl; split; intros H; try reflexivity; discriminate.
  - intros []; simpl; split; intros H; try discriminate;
      try (left; reflexivity);
      try (right; left; reflexivity);
      try (right; right; reflexivity);
      try reflexivity;
      intuition discriminate.
  - repeat split.
Qed.

Theorem queued_commands_exact_outcome_iff :
  (forall role st cmd,
     decide_command role st cmd = Outcome_ok Eff_start <->
     (role <> Role_batch_member /\ st = St_queued /\ cmd = Cmd_start true)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_ok Eff_edit_queued <->
     (role = Role_standalone /\ st = St_queued /\ cmd = Cmd_edit_queued true)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_ok Eff_move_queued <->
     (role <> Role_batch_member /\ st = St_queued /\ cmd = Cmd_move_queued true)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_ok Eff_cancel_queued <->
     (role <> Role_batch_member /\ st = St_queued /\ cmd = Cmd_cancel_queued true)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_err Err_invalid_started_at <->
     (role <> Role_batch_member /\ st = St_queued /\ cmd = Cmd_start false)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_err Err_invalid_execution_digest <->
     (role = Role_standalone /\ st = St_queued /\ cmd = Cmd_edit_queued false)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_err Err_invalid_sequence <->
     (role <> Role_batch_member /\ st = St_queued /\ cmd = Cmd_move_queued false)).
Proof.
  split; [| split; [| split; [| split; [| split; [| split]]]]];
    intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
    simpl; split; intros H;
    try discriminate;
    try reflexivity;
    try (split; [discriminate | split; reflexivity]);
    try (split; [reflexivity | split; reflexivity]);
    destruct H as [H1 [H2 H3]]; try (exfalso; apply H1; reflexivity); discriminate.
Qed.

Theorem running_commands_and_validation_precedence_iff :
  (forall role st cmd,
     decide_command role st cmd = Outcome_ok Eff_requeue_continuation <->
     (role <> Role_batch_member /\ st = St_running /\ cmd = Cmd_requeue_continuation)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_ok Eff_succeed_running <->
     (role <> Role_batch_member /\ st = St_running /\ cmd = Cmd_succeed_running true true)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_ok Eff_fail_running <->
     (role <> Role_batch_member /\ st = St_running /\ cmd = Cmd_fail_running true true)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_err Err_invalid_completed_at <->
     (role <> Role_batch_member /\
      ((st = St_queued /\ cmd = Cmd_cancel_queued false) \/
       (st = St_running /\
        ((exists b, cmd = Cmd_succeed_running false b) \/
         (exists b, cmd = Cmd_fail_running false b)))))) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_err Err_blank_outcome_ref <->
     (role <> Role_batch_member /\ st = St_running /\ cmd = Cmd_succeed_running true false)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_err Err_blank_failure_detail <->
     (role <> Role_batch_member /\ st = St_running /\ cmd = Cmd_fail_running true false)) /\
  (* Explicit left-to-right validation precedence when both timestamp and text are invalid. *)
  (forall role,
     role <> Role_batch_member ->
     decide_command role St_running (Cmd_succeed_running false false) =
       Outcome_err Err_invalid_completed_at /\
     decide_command role St_running (Cmd_fail_running false false) =
       Outcome_err Err_invalid_completed_at).
Proof.
  split; [| split; [| split; [| split; [| split; [| split]]]]].
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
      simpl; split; intros H; try discriminate; try reflexivity;
      try (split; [discriminate | split; reflexivity]);
      destruct H as [H1 [H2 H3]]; try (exfalso; apply H1; reflexivity); discriminate.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
      simpl; split; intros H; try discriminate; try reflexivity;
      try (split; [discriminate | split; reflexivity]);
      destruct H as [H1 [H2 H3]]; try (exfalso; apply H1; reflexivity); discriminate.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
      simpl; split; intros H; try discriminate; try reflexivity;
      try (split; [discriminate | split; reflexivity]);
      destruct H as [H1 [H2 H3]]; try (exfalso; apply H1; reflexivity); discriminate.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
      simpl; split; intros H;
      try discriminate; try reflexivity;
      try (split; [discriminate | left; split; reflexivity]);
      try (split; [discriminate | right; split; [reflexivity | left; eexists; reflexivity]]);
      try (split; [discriminate | right; split; [reflexivity | right; eexists; reflexivity]]);
      destruct H as [H1 [[H2 H3] | [H2 [[b0 H3] | [b0 H3]]]]];
      try (exfalso; apply H1; reflexivity); discriminate.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
      simpl; split; intros H; try discriminate; try reflexivity;
      try (split; [discriminate | split; reflexivity]);
      destruct H as [H1 [H2 H3]]; try (exfalso; apply H1; reflexivity); discriminate.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
      simpl; split; intros H; try discriminate; try reflexivity;
      try (split; [discriminate | split; reflexivity]);
      destruct H as [H1 [H2 H3]]; try (exfalso; apply H1; reflexivity); discriminate.
  - intros [] Hmem; simpl; [split; reflexivity | split; reflexivity | exfalso; apply Hmem; reflexivity].
Qed.

Theorem error_not_queued_and_not_running_iff :
  (forall role st cmd,
     decide_command role st cmd = Outcome_err Err_not_queued <->
     (role <> Role_batch_member /\
      ~ (role = Role_batch_leader /\ is_edit_cmd cmd = true) /\
      is_queued_only_cmd cmd = true /\
      st <> St_queued)) /\
  (forall role st cmd,
     decide_command role st cmd = Outcome_err Err_not_running <->
     (role <> Role_batch_member /\
      is_queued_only_cmd cmd = false /\
      st <> St_running)).
Proof.
  split.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
      simpl; split; intros H; try discriminate; try reflexivity;
      try (split; [discriminate | split; [intros [Ha Hb]; discriminate | split; [reflexivity | discriminate]]]);
      destruct H as [Hmem [Hlead [Hq Hst]]];
      try (exfalso; apply Hmem; reflexivity);
      try (exfalso; apply Hlead; split; reflexivity);
      try (exfalso; apply Hst; reflexivity);
      discriminate.
  - intros [] [] [[] | | [] | [] | [] | [] [] | [] []];
      simpl; split; intros H; try discriminate; try reflexivity;
      try (split; [discriminate | split; [reflexivity | discriminate]]);
      destruct H as [Hmem [Hq Hst]];
      try (exfalso; apply Hmem; reflexivity);
      try (exfalso; apply Hst; reflexivity);
      discriminate.
Qed.

(** * 4. Symbolic operation record model (Theorem 11, proof-only) *)

Record sym_operation : Type := mk_sym_op {
  sym_op_id : nat;
  sym_batch_membership : option (nat * nat);
  sym_admission_digest : nat;
  sym_execution_digest : nat;
  sym_sequence : nat;
  sym_source : nat;
  sym_created_at : nat;
  sym_input : option nat;
  sym_state : op_state
}.

Record sym_payload : Type := mk_sym_payload {
  sp_input : nat;
  sp_execution_digest : nat;
  sp_sequence : nat
}.

Definition sym_role (op : sym_operation) : batch_role :=
  match sym_batch_membership op with
  | None => classify_batch_role false false
  | Some (exec_id, _) =>
    classify_batch_role true (Nat.eqb exec_id (sym_op_id op))
  end.

Definition sym_apply_input
    (pol : input_policy) (old_input : option nat) (new_input : nat)
    : option nat :=
  match pol with
  | Input_preserve => old_input
  | Input_replace => Some new_input
  | Input_scrub => None
  end.

Definition sym_apply
    (op : sym_operation) (cmd : reducer_cmd) (p : sym_payload)
    : option sym_operation :=
  match decide_command (sym_role op) (sym_state op) cmd with
  | Outcome_err _ => None
  | Outcome_ok eff =>
    let next_st := effect_next_state eff in
    let next_in := sym_apply_input (effect_input_policy eff) (sym_input op) (sp_input p) in
    let next_dig :=
      match eff with
      | Eff_edit_queued => sp_execution_digest p
      | Eff_start => sym_execution_digest op
      | Eff_requeue_continuation => sym_execution_digest op
      | Eff_move_queued => sym_execution_digest op
      | Eff_cancel_queued => sym_execution_digest op
      | Eff_succeed_running => sym_execution_digest op
      | Eff_fail_running => sym_execution_digest op
      end in
    let next_seq :=
      match eff with
      | Eff_move_queued => sp_sequence p
      | Eff_start => sym_sequence op
      | Eff_requeue_continuation => sym_sequence op
      | Eff_edit_queued => sym_sequence op
      | Eff_cancel_queued => sym_sequence op
      | Eff_succeed_running => sym_sequence op
      | Eff_fail_running => sym_sequence op
      end in
    Some (mk_sym_op
            (sym_op_id op)
            (sym_batch_membership op)
            (sym_admission_digest op)
            next_dig
            next_seq
            (sym_source op)
            (sym_created_at op)
            next_in
            next_st)
  end.

Definition sym_well_formed (op : sym_operation) : Prop :=
  is_terminal (sym_state op) = true -> sym_input op = None.

Theorem symbolic_record_invariants_preserved :
  forall op cmd p op',
    sym_apply op cmd p = Some op' ->
    sym_op_id op' = sym_op_id op /\
    sym_batch_membership op' = sym_batch_membership op /\
    sym_admission_digest op' = sym_admission_digest op /\
    sym_source op' = sym_source op /\
    sym_created_at op' = sym_created_at op /\
    is_terminal (sym_state op) = false /\
    (is_terminal (sym_state op') = true -> sym_input op' = None) /\
    (sym_well_formed op -> sym_well_formed op') /\
    (sym_execution_digest op' <> sym_execution_digest op -> cmd = Cmd_edit_queued true) /\
    (sym_sequence op' <> sym_sequence op -> cmd = Cmd_move_queued true) /\
    (cmd = Cmd_edit_queued true -> sym_input op' = Some (sp_input p)) /\
    ((cmd = Cmd_start true \/ cmd = Cmd_requeue_continuation \/ cmd = Cmd_move_queued true) ->
     sym_input op' = sym_input op).
Proof.
  intros op cmd p op' Happly.
  unfold sym_apply in Happly.
  destruct (decide_command (sym_role op) (sym_state op) cmd) as [eff | err] eqn:Hdec;
    [| discriminate].
  inversion Happly; subst op'; clear Happly.
  assert (Hnot_term : is_terminal (sym_state op) = false).
  { destruct (is_terminal (sym_state op)) eqn:Ht; [| reflexivity].
    exfalso. eapply (proj1 terminal_states_absorb_all_commands_iff); eauto. }
  repeat split; simpl; try reflexivity; try assumption.
  - intros Hterm'.
    destruct eff; simpl in Hterm'; try discriminate; reflexivity.
  - intros _ Hterm'.
    destruct eff; simpl in Hterm'; try discriminate; reflexivity.
  - intros Hneq.
    destruct eff; try (exfalso; apply Hneq; reflexivity).
    apply (proj1 (proj1 (proj2 queued_commands_exact_outcome_iff)
                        (sym_role op) (sym_state op) cmd)) in Hdec.
    destruct Hdec as [_ [_ Hcmd]]; exact Hcmd.
  - intros Hneq.
    destruct eff; try (exfalso; apply Hneq; reflexivity).
    apply (proj1 (proj1 (proj2 (proj2 queued_commands_exact_outcome_iff))
                        (sym_role op) (sym_state op) cmd)) in Hdec.
    destruct Hdec as [_ [_ Hcmd]]; exact Hcmd.
  - intros Hcmd. subst cmd.
    destruct (sym_role op), (sym_state op); simpl in Hdec; try discriminate.
    inversion Hdec; reflexivity.
  - intros [Hcmd | [Hcmd | Hcmd]]; subst cmd;
      destruct (sym_role op), (sym_state op); simpl in Hdec; try discriminate;
      inversion Hdec; reflexivity.
Qed.

(** * 5. Two operations on one Keeper (Theorems 12-15, proof-only) *)

Inductive slot_id : Type :=
| Slot_a
| Slot_b.

Inductive koo_status : Type :=
| Koo_absent
| Koo_op (st : op_state).

Record koo_slot : Type := mk_koo_slot {
  ks_status : koo_status;
  ks_sequence : nat;
  ks_input_version : nat;
  ks_prepared_version : nat;
  ks_execution_version : nat;
  ks_terminal_seen : bool;
  ks_terminal_kind : koo_status;
  ks_interrupted : bool
}.

Record koo_state : Type := mk_koo_state {
  koo_a : koo_slot;
  koo_b : koo_slot;
  koo_next_seq : nat
}.

Definition koo_get (s : koo_state) (id : slot_id) : koo_slot :=
  match id with
  | Slot_a => koo_a s
  | Slot_b => koo_b s
  end.

Definition koo_set (s : koo_state) (id : slot_id) (sl : koo_slot) (next_seq : nat)
    : koo_state :=
  match id with
  | Slot_a => mk_koo_state sl (koo_b s) next_seq
  | Slot_b => mk_koo_state (koo_a s) sl next_seq
  end.

Definition koo_empty_slot : koo_slot :=
  mk_koo_slot Koo_absent 0 0 0 0 false Koo_absent false.

Definition koo_init : koo_state :=
  mk_koo_state koo_empty_slot koo_empty_slot 0.

Definition koo_no_running (s : koo_state) : Prop :=
  forall id, ks_status (koo_get s id) <> Koo_op St_running.

Definition koo_is_head (s : koo_state) (id : slot_id) : Prop :=
  ks_status (koo_get s id) = Koo_op St_queued /\
  forall other,
    ks_status (koo_get s other) = Koo_op St_queued ->
    ks_sequence (koo_get s id) <= ks_sequence (koo_get s other).

Definition koo_restart_slot (sl : koo_slot) : koo_slot :=
  match ks_status sl with
  | Koo_absent => sl
  | Koo_op cur =>
    match decide_command Role_standalone cur (Cmd_fail_running true true) with
    | Outcome_ok eff =>
      let nxt := Koo_op (effect_next_state eff) in
      mk_koo_slot
        nxt
        (ks_sequence sl)
        (ks_input_version sl)
        (ks_prepared_version sl)
        (ks_execution_version sl)
        true
        nxt
        true
    | Outcome_err _ => sl
    end
  end.

(** Per-Keeper scheduling delegates every existing operation transition to the
    extracted [decide_command Role_standalone] and [effect_next_state]. *)
Inductive koo_step : koo_state -> koo_state -> Prop :=
| Koo_submit : forall s id,
    ks_status (koo_get s id) = Koo_absent ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (Koo_op St_queued)
            (koo_next_seq s)
            1
            (ks_prepared_version (koo_get s id))
            (ks_execution_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (S (koo_next_seq s)))
| Koo_edit : forall s id cur eff,
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_edit_queued true) = Outcome_ok eff ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (S (ks_input_version (koo_get s id)))
            (ks_prepared_version (koo_get s id))
            (ks_execution_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s))
| Koo_move_to_end : forall s id cur eff,
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_move_queued true) = Outcome_ok eff ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (koo_next_seq s)
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_execution_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (S (koo_next_seq s)))
| Koo_cancel : forall s id cur eff,
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_cancel_queued true) = Outcome_ok eff ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_execution_version (koo_get s id))
            true
            (Koo_op (effect_next_state eff))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s))
| Koo_prepare : forall s id,
    koo_is_head s id ->
    koo_no_running s ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (ks_status (koo_get s id))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_execution_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s))
| Koo_start : forall s id cur eff,
    koo_is_head s id ->
    koo_no_running s ->
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_start true) = Outcome_ok eff ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s))
| Koo_finish_succeed : forall s id cur eff,
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_succeed_running true true) = Outcome_ok eff ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_execution_version (koo_get s id))
            true
            (Koo_op (effect_next_state eff))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s))
| Koo_finish_fail : forall s id cur eff,
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_fail_running true true) = Outcome_ok eff ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_execution_version (koo_get s id))
            true
            (Koo_op (effect_next_state eff))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s))
| Koo_come_back : forall s id cur eff,
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur Cmd_requeue_continuation = Outcome_ok eff ->
    koo_step s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_execution_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s))
| Koo_restart : forall s id,
    ks_status (koo_get s id) = Koo_op St_running ->
    koo_step s
      (mk_koo_state
         (koo_restart_slot (koo_a s))
         (koo_restart_slot (koo_b s))
         (koo_next_seq s)).

Inductive koo_reachable : koo_state -> koo_state -> Prop :=
| Koo_reach_refl : forall s, koo_reachable s s
| Koo_reach_step : forall s1 s2 s3,
    koo_step s1 s2 ->
    koo_reachable s2 s3 ->
    koo_reachable s1 s3.

(** Five safety invariants for owner operations. *)

Definition koo_single_running (s : koo_state) : Prop :=
  forall id1 id2,
    ks_status (koo_get s id1) = Koo_op St_running ->
    ks_status (koo_get s id2) = Koo_op St_running ->
    id1 = id2.

Definition koo_terminal_immutable (s : koo_state) : Prop :=
  forall id,
    ks_terminal_seen (koo_get s id) = true ->
    exists st,
      ks_status (koo_get s id) = Koo_op st /\
      is_terminal st = true /\
      ks_terminal_kind (koo_get s id) = Koo_op st.

Definition koo_restart_no_requeue (s : koo_state) : Prop :=
  forall id,
    ks_interrupted (koo_get s id) = true ->
    ks_status (koo_get s id) = Koo_op St_failed.

Definition koo_fifo_except_move (s : koo_state) : Prop :=
  forall id_run id_q,
    ks_status (koo_get s id_run) = Koo_op St_running ->
    ks_status (koo_get s id_q) = Koo_op St_queued ->
    ks_sequence (koo_get s id_run) < ks_sequence (koo_get s id_q).

Definition koo_execution_uses_latest_input (s : koo_state) : Prop :=
  forall id,
    ks_status (koo_get s id) = Koo_op St_running ->
    ks_execution_version (koo_get s id) = ks_input_version (koo_get s id).

(** Inductive strengthening: strict sequence monotonicity and distinctness. *)
Definition koo_seq_lt_next (s : koo_state) : Prop :=
  forall id,
    ks_status (koo_get s id) <> Koo_absent ->
    ks_sequence (koo_get s id) < koo_next_seq s.

Definition koo_seq_distinct (s : koo_state) : Prop :=
  ks_status (koo_a s) <> Koo_absent ->
  ks_status (koo_b s) <> Koo_absent ->
  ks_sequence (koo_a s) <> ks_sequence (koo_b s).

Definition koo_strong_inv (s : koo_state) : Prop :=
  koo_single_running s /\
  koo_terminal_immutable s /\
  koo_restart_no_requeue s /\
  koo_fifo_except_move s /\
  koo_execution_uses_latest_input s /\
  koo_seq_lt_next s /\
  koo_seq_distinct s.

Lemma koo_strong_inv_init : koo_strong_inv koo_init.
Proof.
  unfold koo_strong_inv, koo_single_running, koo_terminal_immutable,
         koo_restart_no_requeue, koo_fifo_except_move,
         koo_execution_uses_latest_input, koo_seq_lt_next, koo_seq_distinct,
         koo_init, koo_empty_slot.
  repeat split; simpl.
  - intros [] [] H1 H2; simpl in *; discriminate.
  - intros [] H; simpl in *; discriminate.
  - intros [] H; simpl in *; discriminate.
  - intros [] [] H1 H2; simpl in *; discriminate.
  - intros [] H; simpl in *; discriminate.
  - intros [] H; simpl in *; exfalso; apply H; reflexivity.
  - intros Ha _; exfalso; apply Ha; reflexivity.
Qed.

Lemma koo_non_terminal_flags_false : forall s id,
  koo_terminal_immutable s ->
  koo_restart_no_requeue s ->
  (ks_status (koo_get s id) = Koo_absent \/
   ks_status (koo_get s id) = Koo_op St_queued \/
   ks_status (koo_get s id) = Koo_op St_running) ->
  ks_terminal_seen (koo_get s id) = false /\
  ks_interrupted (koo_get s id) = false.
Proof.
  intros s id Hterm Hrest Hst.
  split.
  - destruct (ks_terminal_seen (koo_get s id)) eqn:Hs; [| reflexivity].
    destruct (Hterm id Hs) as [st [Hks [Htr _]]].
    destruct Hst as [Ha | [Hq | Hr]]; rewrite Ha in Hks || rewrite Hq in Hks || rewrite Hr in Hks;
      try discriminate; inversion Hks; subst; simpl in Htr; discriminate.
  - destruct (ks_interrupted (koo_get s id)) eqn:Hi; [| reflexivity].
    specialize (Hrest id Hi).
    destruct Hst as [Ha | [Hq | Hr]];
      rewrite Ha in Hrest || rewrite Hq in Hrest || rewrite Hr in Hrest;
      discriminate.
Qed.

Ltac by_slot1 H hyp :=
  first [ exact (H Slot_a hyp) | exact (H Slot_b hyp) ].

Ltac by_slot2 H hyp1 hyp2 :=
  first [ exact (H Slot_a Slot_a hyp1 hyp2)
        | exact (H Slot_a Slot_b hyp1 hyp2)
        | exact (H Slot_b Slot_a hyp1 hyp2)
        | exact (H Slot_b Slot_b hyp1 hyp2) ].

Lemma koo_strong_inv_step : forall s1 s2,
  koo_strong_inv s1 ->
  koo_step s1 s2 ->
  koo_strong_inv s2.
Proof.
  intros s1 s2 [Hsr [Hti [Hrnr [Hfifo [Hexec [Hlt Hdist]]]]]] Hstep.
  destruct Hstep.
  - (* Koo_submit *)
    assert (Hflags : ks_terminal_seen (koo_get s id) = false /\
                     ks_interrupted (koo_get s id) = false).
    { eapply koo_non_terminal_flags_false; eauto. }
    destruct Hflags as [Hts Hintr].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + (* single_running *)
      intros id1 id2 H1 H2.
      destruct id, id1, id2; simpl in *; try discriminate;
        try reflexivity; by_slot2 Hsr H1 H2.
    + (* terminal_immutable *)
      intros id1 Hseen.
      destruct id, id1; simpl in *;
        try (rewrite Hts in Hseen; discriminate);
        by_slot1 Hti Hseen.
    + (* restart_no_requeue *)
      intros id1 Hi.
      destruct id, id1; simpl in *;
        try (rewrite Hintr in Hi; discriminate);
        by_slot1 Hrnr Hi.
    + (* fifo_except_move *)
      intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence;
        try (apply (Hlt Slot_a); simpl; congruence);
        try (apply (Hlt Slot_b); simpl; congruence);
        by_slot2 Hfifo Hr Hq.
    + (* execution_uses_latest_input *)
      intros id1 Hr.
      destruct id, id1; simpl in *; try discriminate; by_slot1 Hexec Hr.
    + (* seq_lt_next *)
      intros id1 Hna.
      destruct id, id1; simpl in *; try lia;
        [ specialize (Hlt Slot_b Hna); simpl in Hlt; lia
        | specialize (Hlt Slot_a Hna); simpl in Hlt; lia ].
    + (* seq_distinct *)
      unfold koo_seq_distinct.
      destruct id; simpl; intros Ha Hb.
      * specialize (Hlt Slot_b Hb); simpl in Hlt; lia.
      * specialize (Hlt Slot_a Ha); simpl in Hlt; lia.
  - (* Koo_edit *)
    destruct cur; simpl in H0; try discriminate.
    inversion H0; subst eff; clear H0.
    assert (Hflags : ks_terminal_seen (koo_get s id) = false /\
                     ks_interrupted (koo_get s id) = false).
    { eapply koo_non_terminal_flags_false; eauto. }
    destruct Hflags as [Hts Hintr].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 H1 H2.
      destruct id, id1, id2; simpl in *; try discriminate;
        try reflexivity; by_slot2 Hsr H1 H2.
    + intros id1 Hseen.
      destruct id, id1; simpl in *;
        try (rewrite Hts in Hseen; discriminate);
        by_slot1 Hti Hseen.
    + intros id1 Hi.
      destruct id, id1; simpl in *;
        try (rewrite Hintr in Hi; discriminate);
        by_slot1 Hrnr Hi.
    + intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence;
        try (exact (Hfifo Slot_b Slot_a Hr H));
        try (exact (Hfifo Slot_a Slot_b Hr H));
        by_slot2 Hfifo Hr Hq.
    + intros id1 Hr.
      destruct id, id1; simpl in *; try discriminate; by_slot1 Hexec Hr.
    + intros id1 Hna.
      destruct id, id1; simpl in *;
        [ exact (Hlt Slot_a ltac:(simpl; congruence))
        | exact (Hlt Slot_b Hna)
        | exact (Hlt Slot_a Hna)
        | exact (Hlt Slot_b ltac:(simpl; congruence)) ].
    + unfold koo_seq_distinct.
      destruct id; simpl in *; intros Ha Hb;
        [ exact (Hdist ltac:(simpl; congruence) Hb)
        | exact (Hdist Ha ltac:(simpl; congruence)) ].
  - (* Koo_move_to_end *)
    destruct cur; simpl in H0; try discriminate.
    inversion H0; subst eff; clear H0.
    assert (Hflags : ks_terminal_seen (koo_get s id) = false /\
                     ks_interrupted (koo_get s id) = false).
    { eapply koo_non_terminal_flags_false; eauto. }
    destruct Hflags as [Hts Hintr].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 H1 H2.
      destruct id, id1, id2; simpl in *; try discriminate;
        try reflexivity; by_slot2 Hsr H1 H2.
    + intros id1 Hseen.
      destruct id, id1; simpl in *;
        try (rewrite Hts in Hseen; discriminate);
        by_slot1 Hti Hseen.
    + intros id1 Hi.
      destruct id, id1; simpl in *;
        try (rewrite Hintr in Hi; discriminate);
        by_slot1 Hrnr Hi.
    + intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence;
        try (apply (Hlt Slot_b); simpl; congruence);
        try (apply (Hlt Slot_a); simpl; congruence);
        by_slot2 Hfifo Hr Hq.
    + intros id1 Hr.
      destruct id, id1; simpl in *; try discriminate; by_slot1 Hexec Hr.
    + intros id1 Hna.
      destruct id, id1; simpl in *; try lia;
        [ specialize (Hlt Slot_b Hna); simpl in Hlt; lia
        | specialize (Hlt Slot_a Hna); simpl in Hlt; lia ].
    + unfold koo_seq_distinct.
      destruct id; simpl in *; intros Ha Hb;
        [ specialize (Hlt Slot_b Hb); simpl in Hlt; lia
        | specialize (Hlt Slot_a Ha); simpl in Hlt; lia ].
  - (* Koo_cancel *)
    destruct cur; simpl in H0; try discriminate.
    inversion H0; subst eff; clear H0.
    assert (Hflags : ks_terminal_seen (koo_get s id) = false /\
                     ks_interrupted (koo_get s id) = false).
    { eapply koo_non_terminal_flags_false; eauto. }
    destruct Hflags as [Hts Hintr].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 H1 H2.
      destruct id, id1, id2; simpl in *; try discriminate;
        try reflexivity; by_slot2 Hsr H1 H2.
    + intros id1 Hseen.
      destruct id, id1; simpl in *;
        try (exists St_cancelled; repeat split; reflexivity);
        by_slot1 Hti Hseen.
    + intros id1 Hi.
      destruct id, id1; simpl in *;
        try (rewrite Hintr in Hi; discriminate);
        by_slot1 Hrnr Hi.
    + intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence;
        by_slot2 Hfifo Hr Hq.
    + intros id1 Hr.
      destruct id, id1; simpl in *; try discriminate; by_slot1 Hexec Hr.
    + intros id1 Hna.
      destruct id, id1; simpl in *;
        [ exact (Hlt Slot_a ltac:(simpl; congruence))
        | exact (Hlt Slot_b Hna)
        | exact (Hlt Slot_a Hna)
        | exact (Hlt Slot_b ltac:(simpl; congruence)) ].
    + unfold koo_seq_distinct.
      destruct id; simpl in *; intros Ha Hb;
        [ exact (Hdist ltac:(simpl; congruence) Hb)
        | exact (Hdist Ha ltac:(simpl; congruence)) ].
  - (* Koo_prepare *)
    destruct H as [Hhead_q _].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 H1 H2.
      destruct id, id1, id2; simpl in *;
        try congruence;
        by_slot2 Hsr H1 H2.
    + intros id1 Hseen.
      destruct id, id1; simpl in *; by_slot1 Hti Hseen.
    + intros id1 Hi.
      destruct id, id1; simpl in *; by_slot1 Hrnr Hi.
    + intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence; by_slot2 Hfifo Hr Hq.
    + intros id1 Hr.
      destruct id, id1; simpl in *; by_slot1 Hexec Hr.
    + intros id1 Hna.
      destruct id, id1; simpl in *; by_slot1 Hlt Hna.
    + unfold koo_seq_distinct.
      destruct id; simpl in *; exact Hdist.
  - (* Koo_start *)
    destruct cur; simpl in H2; try discriminate.
    inversion H2; subst eff; clear H2.
    destruct H as [Hhead_q Hhead_le].
    assert (Hflags : ks_terminal_seen (koo_get s id) = false /\
                     ks_interrupted (koo_get s id) = false).
    { eapply koo_non_terminal_flags_false; eauto. }
    destruct Hflags as [Hts Hintr].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 Hr1 Hr2.
      destruct id, id1, id2; simpl in *; try reflexivity;
        try (exfalso; apply (H0 Slot_b); exact Hr1);
        try (exfalso; apply (H0 Slot_b); exact Hr2);
        try (exfalso; apply (H0 Slot_a); exact Hr1);
        try (exfalso; apply (H0 Slot_a); exact Hr2).
    + intros id1 Hseen.
      destruct id, id1; simpl in *;
        try (rewrite Hts in Hseen; discriminate);
        by_slot1 Hti Hseen.
    + intros id1 Hi.
      destruct id, id1; simpl in *;
        try (rewrite Hintr in Hi; discriminate);
        by_slot1 Hrnr Hi.
    + intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence;
        try (exfalso; apply (H0 Slot_b); exact Hr);
        try (exfalso; apply (H0 Slot_a); exact Hr).
      * specialize (Hhead_le Slot_b Hq); simpl in Hhead_le.
        assert (Hne : ks_sequence (koo_a s) <> ks_sequence (koo_b s)).
        { apply Hdist; congruence. }
        lia.
      * specialize (Hhead_le Slot_a Hq); simpl in Hhead_le.
        assert (Hne : ks_sequence (koo_a s) <> ks_sequence (koo_b s)).
        { apply Hdist; congruence. }
        lia.
    + intros id1 Hr.
      destruct id, id1; simpl in *; try reflexivity;
        [ exfalso; apply (H0 Slot_b); exact Hr
        | exfalso; apply (H0 Slot_a); exact Hr ].
    + intros id1 Hna.
      destruct id, id1; simpl in *;
        [ exact (Hlt Slot_a ltac:(simpl; congruence))
        | exact (Hlt Slot_b Hna)
        | exact (Hlt Slot_a Hna)
        | exact (Hlt Slot_b ltac:(simpl; congruence)) ].
    + unfold koo_seq_distinct.
      destruct id; simpl in *; intros Ha Hb;
        [ exact (Hdist ltac:(simpl; congruence) Hb)
        | exact (Hdist Ha ltac:(simpl; congruence)) ].
  - (* Koo_finish_succeed *)
    destruct cur; simpl in H0; try discriminate.
    inversion H0; subst eff; clear H0.
    assert (Hflags : ks_terminal_seen (koo_get s id) = false /\
                     ks_interrupted (koo_get s id) = false).
    { eapply koo_non_terminal_flags_false; eauto. }
    destruct Hflags as [Hts Hintr].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 H1 H2.
      destruct id, id1, id2; simpl in *; try discriminate;
        try reflexivity; by_slot2 Hsr H1 H2.
    + intros id1 Hseen.
      destruct id, id1; simpl in *;
        try (exists St_succeeded; repeat split; reflexivity);
        by_slot1 Hti Hseen.
    + intros id1 Hi.
      destruct id, id1; simpl in *;
        try (rewrite Hintr in Hi; discriminate);
        by_slot1 Hrnr Hi.
    + intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence;
        by_slot2 Hfifo Hr Hq.
    + intros id1 Hr.
      destruct id, id1; simpl in *; try discriminate; by_slot1 Hexec Hr.
    + intros id1 Hna.
      destruct id, id1; simpl in *;
        [ exact (Hlt Slot_a ltac:(simpl; congruence))
        | exact (Hlt Slot_b Hna)
        | exact (Hlt Slot_a Hna)
        | exact (Hlt Slot_b ltac:(simpl; congruence)) ].
    + unfold koo_seq_distinct.
      destruct id; simpl in *; intros Ha Hb;
        [ exact (Hdist ltac:(simpl; congruence) Hb)
        | exact (Hdist Ha ltac:(simpl; congruence)) ].
  - (* Koo_finish_fail *)
    destruct cur; simpl in H0; try discriminate.
    inversion H0; subst eff; clear H0.
    assert (Hflags : ks_terminal_seen (koo_get s id) = false /\
                     ks_interrupted (koo_get s id) = false).
    { eapply koo_non_terminal_flags_false; eauto. }
    destruct Hflags as [Hts Hintr].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 H1 H2.
      destruct id, id1, id2; simpl in *; try discriminate;
        try reflexivity; by_slot2 Hsr H1 H2.
    + intros id1 Hseen.
      destruct id, id1; simpl in *;
        try (exists St_failed; repeat split; reflexivity);
        by_slot1 Hti Hseen.
    + intros id1 Hi.
      destruct id, id1; simpl in *;
        try (rewrite Hintr in Hi; discriminate);
        by_slot1 Hrnr Hi.
    + intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence;
        by_slot2 Hfifo Hr Hq.
    + intros id1 Hr.
      destruct id, id1; simpl in *; try discriminate; by_slot1 Hexec Hr.
    + intros id1 Hna.
      destruct id, id1; simpl in *;
        [ exact (Hlt Slot_a ltac:(simpl; congruence))
        | exact (Hlt Slot_b Hna)
        | exact (Hlt Slot_a Hna)
        | exact (Hlt Slot_b ltac:(simpl; congruence)) ].
    + unfold koo_seq_distinct.
      destruct id; simpl in *; intros Ha Hb;
        [ exact (Hdist ltac:(simpl; congruence) Hb)
        | exact (Hdist Ha ltac:(simpl; congruence)) ].
  - (* Koo_come_back *)
    destruct cur; simpl in H0; try discriminate.
    inversion H0; subst eff; clear H0.
    assert (Hflags : ks_terminal_seen (koo_get s id) = false /\
                     ks_interrupted (koo_get s id) = false).
    { eapply koo_non_terminal_flags_false; eauto. }
    destruct Hflags as [Hts Hintr].
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 H1 H2.
      destruct id, id1, id2; simpl in *; try discriminate;
        try reflexivity; by_slot2 Hsr H1 H2.
    + intros id1 Hseen.
      destruct id, id1; simpl in *;
        try (rewrite Hts in Hseen; discriminate);
        by_slot1 Hti Hseen.
    + intros id1 Hi.
      destruct id, id1; simpl in *;
        try (rewrite Hintr in Hi; discriminate);
        by_slot1 Hrnr Hi.
    + (* The lost run was the only one, so nothing runs beside its row. *)
      intros id_r id_q Hr Hq.
      destruct id, id_r, id_q; simpl in *; try congruence;
        try (pose proof (Hsr Slot_a Slot_b H Hr) as Same; discriminate Same);
        try (pose proof (Hsr Slot_a Slot_b Hr H) as Same; discriminate Same);
        by_slot2 Hfifo Hr Hq.
    + intros id1 Hr.
      destruct id, id1; simpl in *; try discriminate; by_slot1 Hexec Hr.
    + intros id1 Hna.
      destruct id, id1; simpl in *;
        [ exact (Hlt Slot_a ltac:(simpl; congruence))
        | exact (Hlt Slot_b Hna)
        | exact (Hlt Slot_a Hna)
        | exact (Hlt Slot_b ltac:(simpl; congruence)) ].
    + unfold koo_seq_distinct.
      destruct id; simpl in *; intros Ha Hb;
        [ exact (Hdist ltac:(simpl; congruence) Hb)
        | exact (Hdist Ha ltac:(simpl; congruence)) ].
  - (* Koo_restart *)
    assert (Hno_run_after : forall sl, ks_status (koo_restart_slot sl) <> Koo_op St_running).
    { intros sl. unfold koo_restart_slot.
      destruct (ks_status sl) as [| []] eqn:E; simpl; congruence. }
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + intros id1 id2 H1 _.
      destruct id1; simpl in H1; exfalso; eapply Hno_run_after; eauto.
    + intros id1 Hseen.
      destruct id1; simpl in *;
        unfold koo_restart_slot in *;
        [ destruct (ks_status (koo_a s)) as [| []] eqn:Ea; simpl in *;
          try (exists St_failed; repeat split; reflexivity);
          exact (Hti Slot_a Hseen)
        | destruct (ks_status (koo_b s)) as [| []] eqn:Eb; simpl in *;
          try (exists St_failed; repeat split; reflexivity);
          exact (Hti Slot_b Hseen) ].
    + intros id1 Hi.
      destruct id1; simpl in *;
        unfold koo_restart_slot in *;
        [ destruct (ks_status (koo_a s)) as [| []] eqn:Ea; simpl in *;
          try reflexivity;
          exact (Hrnr Slot_a Hi)
        | destruct (ks_status (koo_b s)) as [| []] eqn:Eb; simpl in *;
          try reflexivity;
          exact (Hrnr Slot_b Hi) ].
    + intros id_r id_q Hr _.
      destruct id_r; simpl in Hr; exfalso; eapply Hno_run_after; eauto.
    + intros id1 Hr.
      destruct id1; simpl in Hr; exfalso; eapply Hno_run_after; eauto.
    + intros id1 Hna.
      destruct id1; simpl in *;
        unfold koo_restart_slot in *;
        [ destruct (ks_status (koo_a s)) as [| []] eqn:Ea; simpl in *;
          try (exact (Hlt Slot_a Hna));
          exact (Hlt Slot_a ltac:(simpl; congruence))
        | destruct (ks_status (koo_b s)) as [| []] eqn:Eb; simpl in *;
          try (exact (Hlt Slot_b Hna));
          exact (Hlt Slot_b ltac:(simpl; congruence)) ].
    + unfold koo_seq_distinct. simpl. intros Ha Hb.
      unfold koo_restart_slot in *.
      destruct (ks_status (koo_a s)) as [| []] eqn:Ea;
      destruct (ks_status (koo_b s)) as [| []] eqn:Eb;
      simpl in *;
      try congruence;
      apply Hdist; congruence.
Qed.

Lemma koo_strong_inv_reachable : forall s1 s2,
  koo_strong_inv s1 ->
  koo_reachable s1 s2 ->
  koo_strong_inv s2.
Proof.
  intros s1 s2 Hinv Hreach.
  induction Hreach as [s | s1 s2 s3 Hstep _ IH].
  - exact Hinv.
  - exact (IH (koo_strong_inv_step _ _ Hinv Hstep)).
Qed.

Theorem owner_operation_safety_invariants :
  forall s,
    koo_reachable koo_init s ->
    koo_single_running s /\
    koo_terminal_immutable s /\
    koo_restart_no_requeue s /\
    koo_fifo_except_move s /\
    koo_execution_uses_latest_input s.
Proof.
  intros s Hreach.
  destruct (koo_strong_inv_reachable _ _ koo_strong_inv_init Hreach)
    as [H1 [H2 [H3 [H4 [H5 _]]]]].
  exact (conj H1 (conj H2 (conj H3 (conj H4 H5)))).
Qed.

(** A lost run leaves its request where it stood. Everything that still waits
    came after it, so the request is the next one to start, with the same
    input. *)
Theorem a_lost_run_is_next :
  forall s id,
    koo_reachable koo_init s ->
    ks_status (koo_get s id) = Koo_op St_running ->
    exists s',
      koo_step s s' /\
      koo_is_head s' id /\
      ks_input_version (koo_get s' id) = ks_input_version (koo_get s id).
Proof.
  intros s id Hreach Hrun.
  destruct (owner_operation_safety_invariants s Hreach) as [_ [_ [_ [Hfifo _]]]].
  eexists.
  split; [exact (Koo_come_back s id St_running Eff_requeue_continuation Hrun eq_refl) |].
  split.
  - split.
    + destruct id; reflexivity.
    + intros other Hq.
      destruct id, other; simpl in *; try lia;
        [ pose proof (Hfifo Slot_a Slot_b Hrun Hq) as Hlt
        | pose proof (Hfifo Slot_b Slot_a Hrun Hq) as Hlt ];
        simpl in Hlt; lia.
  - destruct id; reflexivity.
Qed.

(** The stale-start counterexample executes the
    stale [preparedVersion] cached before a queued [Edit]. *)
Inductive koo_step_buggy_start : koo_state -> koo_state -> Prop :=
| Koo_start_buggy : forall s id cur eff,
    koo_is_head s id ->
    koo_no_running s ->
    ks_prepared_version (koo_get s id) > 0 ->
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_start true) = Outcome_ok eff ->
    koo_step_buggy_start s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s)).

(** Bug model 2: Dropping [IsHead] permits FIFO inversion. *)
Inductive koo_step_buggy_no_head : koo_state -> koo_state -> Prop :=
| Koo_start_no_head : forall s id cur eff,
    koo_no_running s ->
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_start true) = Outcome_ok eff ->
    koo_step_buggy_no_head s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s)).

(** Bug model 3: Dropping [NoRunning] alone (while keeping [IsHead]) permits
    two concurrent Running ops. *)
Inductive koo_step_buggy_double_start : koo_state -> koo_state -> Prop :=
| Koo_start_double : forall s id cur eff,
    koo_is_head s id ->
    ks_status (koo_get s id) = Koo_op cur ->
    decide_command Role_standalone cur (Cmd_start true) = Outcome_ok eff ->
    koo_step_buggy_double_start s
      (koo_set s id
         (mk_koo_slot
            (Koo_op (effect_next_state eff))
            (ks_sequence (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_prepared_version (koo_get s id))
            (ks_input_version (koo_get s id))
            (ks_terminal_seen (koo_get s id))
            (ks_terminal_kind (koo_get s id))
            (ks_interrupted (koo_get s id)))
         (koo_next_seq s)).

Ltac koo_step_submit id :=
  eapply Koo_reach_step; [ eapply (Koo_submit _ id); reflexivity | simpl ].

Ltac koo_step_prepare id :=
  eapply Koo_reach_step;
  [ eapply (Koo_prepare _ id);
    [ split; [ reflexivity | let Hq := fresh in intros [] Hq; simpl in *; try discriminate; lia ]
    | let Hr := fresh in intros [] Hr; simpl in Hr; discriminate ]
  | simpl ].

Ltac koo_step_edit id :=
  eapply Koo_reach_step;
  [ eapply (Koo_edit _ id); [ reflexivity | reflexivity ]
  | simpl ].

Ltac koo_step_move id :=
  eapply Koo_reach_step;
  [ eapply (Koo_move_to_end _ id); [ reflexivity | reflexivity ]
  | simpl ].

Ltac koo_step_cancel id :=
  eapply Koo_reach_step;
  [ eapply (Koo_cancel _ id); [ reflexivity | reflexivity ]
  | simpl ].

Ltac koo_step_start id :=
  eapply Koo_reach_step;
  [ eapply (Koo_start _ id);
    [ split; [ reflexivity | let Hq := fresh in intros [] Hq; simpl in *; try discriminate; lia ]
    | let Hr := fresh in intros [] Hr; simpl in Hr; discriminate
    | reflexivity
    | reflexivity ]
  | simpl ].

Ltac koo_step_finish_succeed id :=
  eapply Koo_reach_step;
  [ eapply (Koo_finish_succeed _ id); [ reflexivity | reflexivity ]
  | simpl ].

Ltac koo_step_finish_fail id :=
  eapply Koo_reach_step;
  [ eapply (Koo_finish_fail _ id); [ reflexivity | reflexivity ]
  | simpl ].

Ltac koo_step_restart id :=
  eapply Koo_reach_step;
  [ eapply (Koo_restart _ id); reflexivity
  | simpl ].

Theorem bug_start_uses_stale_prepared_input_refuted :
  (exists s_pre s_bad s_good,
     koo_reachable koo_init s_pre /\
     koo_step_buggy_start s_pre s_bad /\
     ~ koo_execution_uses_latest_input s_bad /\
     koo_step s_pre s_good /\
     ks_status (koo_a s_good) = Koo_op St_running /\
     ks_execution_version (koo_a s_good) = 2 /\
     ks_input_version (koo_a s_good) = 2) /\
  (forall s, koo_reachable koo_init s -> koo_execution_uses_latest_input s).
Proof.
  split.
  - set (s_pre :=
      mk_koo_state
        (mk_koo_slot (Koo_op St_queued) 0 2 1 0 false Koo_absent false)
        koo_empty_slot
        1).
    set (s_bad :=
      mk_koo_state
        (mk_koo_slot (Koo_op St_running) 0 2 1 1 false Koo_absent false)
        koo_empty_slot
        1).
    set (s_good :=
      mk_koo_state
        (mk_koo_slot (Koo_op St_running) 0 2 1 2 false Koo_absent false)
        koo_empty_slot
        1).
    exists s_pre, s_bad, s_good.
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + koo_step_submit Slot_a.
      koo_step_prepare Slot_a.
      koo_step_edit Slot_a.
      apply Koo_reach_refl.
    + eapply (Koo_start_buggy s_pre Slot_a St_queued Eff_start).
      * split; [reflexivity | intros [] Hq; simpl in Hq; try discriminate; lia].
      * intros [] Hr; simpl in Hr; discriminate.
      * simpl; lia.
      * reflexivity.
      * reflexivity.
    + intros Hinv.
      specialize (Hinv Slot_a eq_refl).
      simpl in Hinv; discriminate.
    + eapply (Koo_start s_pre Slot_a St_queued Eff_start).
      * split; [reflexivity | intros [] Hq; simpl in Hq; try discriminate; lia].
      * intros [] Hr; simpl in Hr; discriminate.
      * reflexivity.
      * reflexivity.
    + reflexivity.
    + reflexivity.
    + reflexivity.
  - intros s Hr.
    destruct (owner_operation_safety_invariants s Hr) as [_ [_ [_ [_ Hexec]]]].
    exact Hexec.
Qed.

Theorem bug_fifo_inversion_and_double_start_refuted :
  (exists s_pre s_bad,
     koo_reachable koo_init s_pre /\
     koo_step_buggy_no_head s_pre s_bad /\
     ~ koo_fifo_except_move s_bad) /\
  (exists s_pre s_bad,
     koo_reachable koo_init s_pre /\
     koo_step_buggy_double_start s_pre s_bad /\
     ~ koo_single_running s_bad) /\
  (forall s,
     koo_reachable koo_init s ->
     koo_fifo_except_move s /\ koo_single_running s).
Proof.
  split; [| split].
  - set (s_pre :=
      mk_koo_state
        (mk_koo_slot (Koo_op St_queued) 0 1 0 0 false Koo_absent false)
        (mk_koo_slot (Koo_op St_queued) 1 1 0 0 false Koo_absent false)
        2).
    set (s_bad :=
      mk_koo_state
        (mk_koo_slot (Koo_op St_queued) 0 1 0 0 false Koo_absent false)
        (mk_koo_slot (Koo_op St_running) 1 1 0 1 false Koo_absent false)
        2).
    exists s_pre, s_bad.
    split; [| split].
    + koo_step_submit Slot_a.
      koo_step_submit Slot_b.
      apply Koo_reach_refl.
    + eapply (Koo_start_no_head s_pre Slot_b St_queued Eff_start).
      * intros [] Hr; simpl in Hr; discriminate.
      * reflexivity.
      * reflexivity.
    + intros Hfifo.
      specialize (Hfifo Slot_b Slot_a eq_refl eq_refl).
      simpl in Hfifo; lia.
  - set (s_pre :=
      mk_koo_state
        (mk_koo_slot (Koo_op St_running) 0 1 0 1 false Koo_absent false)
        (mk_koo_slot (Koo_op St_queued) 1 1 0 0 false Koo_absent false)
        2).
    set (s_bad :=
      mk_koo_state
        (mk_koo_slot (Koo_op St_running) 0 1 0 1 false Koo_absent false)
        (mk_koo_slot (Koo_op St_running) 1 1 0 1 false Koo_absent false)
        2).
    exists s_pre, s_bad.
    split; [| split].
    + koo_step_submit Slot_a.
      koo_step_submit Slot_b.
      koo_step_start Slot_a.
      apply Koo_reach_refl.
    + eapply (Koo_start_double s_pre Slot_b St_queued Eff_start).
      * split; [reflexivity | intros [] Hq; simpl in *; try discriminate; lia].
      * reflexivity.
      * reflexivity.
    + intros Hsr.
      specialize (Hsr Slot_a Slot_b eq_refl eq_refl).
      discriminate.
  - intros s Hr.
    destruct (owner_operation_safety_invariants s Hr) as [Hsr [_ [_ [Hfifo _]]]].
    exact (conj Hfifo Hsr).
Qed.

Theorem koo_composite_reachability_guards :
  (exists s,
     koo_reachable koo_init s /\
     ks_status (koo_a s) = Koo_op St_succeeded /\
     ks_status (koo_b s) = Koo_op St_succeeded /\
     ks_sequence (koo_b s) < ks_sequence (koo_a s)) /\
  (exists s,
     koo_reachable koo_init s /\
     ks_status (koo_a s) = Koo_op St_cancelled /\
     ks_terminal_seen (koo_a s) = true) /\
  (exists s,
     koo_reachable koo_init s /\
     ks_status (koo_a s) = Koo_op St_failed /\
     ks_interrupted (koo_a s) = true /\
     ks_terminal_seen (koo_a s) = true) /\
  (exists s,
     koo_reachable koo_init s /\
     ks_status (koo_a s) = Koo_op St_failed /\
     ks_interrupted (koo_a s) = false /\
     ks_execution_version (koo_a s) = 2).
Proof.
  split; [| split; [| split]].
  - (* MoveToEnd reorder: Submit A (0), Submit B (1), MoveToEnd A (2), Start/Finish B, Start/Finish A *)
    eexists.
    split; [| split; [| split]].
    + koo_step_submit Slot_a.
      koo_step_submit Slot_b.
      koo_step_move Slot_a.
      koo_step_start Slot_b.
      koo_step_finish_succeed Slot_b.
      koo_step_start Slot_a.
      koo_step_finish_succeed Slot_a.
      apply Koo_reach_refl.
    + reflexivity.
    + reflexivity.
    + simpl; lia.
  - (* Cancel queued *)
    eexists.
    split; [| split].
    + koo_step_submit Slot_a.
      koo_step_cancel Slot_a.
      apply Koo_reach_refl.
    + reflexivity.
    + reflexivity.
  - (* Restart running -> Failed & interrupted *)
    eexists.
    split; [| split; [| split]].
    + koo_step_submit Slot_a.
      koo_step_start Slot_a.
      koo_step_restart Slot_a.
      apply Koo_reach_refl.
    + reflexivity.
    + reflexivity.
    + reflexivity.
  - (* Prepare + Edit + Start + Finish_fail with latest input version 2 *)
    eexists.
    split; [| split; [| split]].
    + koo_step_submit Slot_a.
      koo_step_prepare Slot_a.
      koo_step_edit Slot_a.
      koo_step_start Slot_a.
      koo_step_finish_fail Slot_a.
      apply Koo_reach_refl.
    + reflexivity.
    + reflexivity.
    + reflexivity.
Qed.

(** * 6. Three operations on two Keepers (Theorems 16-17, proof-only) *)

Record koo_fleet_state : Type := mk_koo_fleet {
  kf_k1 : koo_state;
  kf_k2 : koo_state
}.

Definition koo_fleet_init : koo_fleet_state :=
  mk_koo_fleet koo_init koo_init.

Definition koo_with_next_seq (s : koo_state) (n : nat) : koo_state :=
  mk_koo_state (koo_a s) (koo_b s) n.

Definition koo_restart_all (s : koo_state) : koo_state :=
  mk_koo_state (koo_restart_slot (koo_a s)) (koo_restart_slot (koo_b s)) (koo_next_seq s).

(** Per-operation step on one Keeper (excludes [Koo_restart], which is
    exclusively fleet-wide via [Kf_global_restart_*]). *)
Definition koo_is_local_op_step (s s' : koo_state) : Prop :=
  koo_step s s' /\
  forall id, ks_interrupted (koo_get s id) = ks_interrupted (koo_get s' id).

Inductive koo_fleet_step : koo_fleet_state -> koo_fleet_state -> Prop :=
| Kf_step_k1 : forall k1 k1' k2,
    koo_is_local_op_step k1 k1' ->
    koo_fleet_step
      (mk_koo_fleet k1 k2)
      (mk_koo_fleet k1' (koo_with_next_seq k2 (koo_next_seq k1')))
| Kf_step_k2 : forall k1 k2 k2',
    koo_is_local_op_step k2 k2' ->
    ks_status (koo_b k2') = Koo_absent ->
    koo_fleet_step
      (mk_koo_fleet k1 k2)
      (mk_koo_fleet (koo_with_next_seq k1 (koo_next_seq k2')) k2')
| Kf_global_restart_k1 : forall k1 k2 id,
    ks_status (koo_get k1 id) = Koo_op St_running ->
    koo_fleet_step
      (mk_koo_fleet k1 k2)
      (mk_koo_fleet (koo_restart_all k1) (koo_restart_all k2))
| Kf_global_restart_k2 : forall k1 k2 id,
    ks_status (koo_get k2 id) = Koo_op St_running ->
    koo_fleet_step
      (mk_koo_fleet k1 k2)
      (mk_koo_fleet (koo_restart_all k1) (koo_restart_all k2)).

Inductive koo_fleet_reachable : koo_fleet_state -> koo_fleet_state -> Prop :=
| Kf_reach_refl : forall f, koo_fleet_reachable f f
| Kf_reach_step : forall f1 f2 f3,
    koo_fleet_reachable f1 f2 ->
    koo_fleet_step f2 f3 ->
    koo_fleet_reachable f1 f3.

Lemma koo_step_next_seq_monotone :
  forall s s', koo_step s s' -> koo_next_seq s <= koo_next_seq s'.
Proof.
  intros s s' Hstep.
  inversion Hstep; subst; destruct id; simpl; lia.
Qed.

Lemma koo_bump_seq_preserves_strong_inv :
  forall s n,
    koo_strong_inv s ->
    koo_next_seq s <= n ->
    koo_strong_inv (koo_with_next_seq s n).
Proof.
  intros [a b seq] n [H1 [H2 [H3 [H4 [H5 [H6 H7]]]]]] Hle.
  unfold koo_with_next_seq; simpl in *.
  unfold koo_strong_inv, koo_single_running, koo_terminal_immutable,
         koo_restart_no_requeue, koo_fifo_except_move,
         koo_execution_uses_latest_input, koo_seq_lt_next, koo_seq_distinct in *;
    simpl in *.
  repeat split; auto.
  intros id Hne. specialize (H6 id Hne). destruct id; simpl in *; lia.
Qed.

Lemma koo_restart_slot_non_running_id :
  forall sl,
    ks_status sl <> Koo_op St_running ->
    koo_restart_slot sl = sl.
Proof.
  intros [st seq iv pv ev ts tk intr] Hnr; simpl in *.
  destruct st as [| cur]; [ reflexivity | ].
  destruct cur; simpl; try reflexivity.
  exfalso; apply Hnr; reflexivity.
Qed.

Lemma koo_restart_all_preserves_strong_inv :
  forall s,
    koo_strong_inv s ->
    koo_strong_inv (koo_restart_all s).
Proof.
  intros s Hinv.
  destruct (ks_status (koo_a s)) as [| cur_a] eqn:Ha.
  - destruct (ks_status (koo_b s)) as [| cur_b] eqn:Hb.
    + unfold koo_restart_all.
      rewrite koo_restart_slot_non_running_id by (rewrite Ha; discriminate).
      rewrite koo_restart_slot_non_running_id by (rewrite Hb; discriminate).
      destruct s; exact Hinv.
    + destruct cur_b;
        try (unfold koo_restart_all;
             rewrite koo_restart_slot_non_running_id by (rewrite Ha; discriminate);
             rewrite koo_restart_slot_non_running_id by (rewrite Hb; discriminate);
             destruct s; exact Hinv).
      exact (koo_strong_inv_step s (koo_restart_all s) Hinv (Koo_restart s Slot_b Hb)).
  - destruct cur_a;
      try (destruct (ks_status (koo_b s)) as [| cur_b] eqn:Hb;
           [ unfold koo_restart_all;
             rewrite koo_restart_slot_non_running_id by (rewrite Ha; discriminate);
             rewrite koo_restart_slot_non_running_id by (rewrite Hb; discriminate);
             destruct s; exact Hinv
           | destruct cur_b;
               try (unfold koo_restart_all;
                    rewrite koo_restart_slot_non_running_id by (rewrite Ha; discriminate);
                    rewrite koo_restart_slot_non_running_id by (rewrite Hb; discriminate);
                    destruct s; exact Hinv);
               exact (koo_strong_inv_step s (koo_restart_all s) Hinv (Koo_restart s Slot_b Hb)) ]).
    exact (koo_strong_inv_step s (koo_restart_all s) Hinv (Koo_restart s Slot_a Ha)).
Qed.

Definition koo_fleet_strong_inv (f : koo_fleet_state) : Prop :=
  koo_strong_inv (kf_k1 f) /\
  koo_strong_inv (kf_k2 f) /\
  koo_next_seq (kf_k1 f) = koo_next_seq (kf_k2 f) /\
  ks_status (koo_b (kf_k2 f)) = Koo_absent.

Lemma koo_fleet_strong_inv_step :
  forall f1 f2,
    koo_fleet_strong_inv f1 ->
    koo_fleet_step f1 f2 ->
    koo_fleet_strong_inv f2.
Proof.
  intros f1 f2 [Hk1 [Hk2 [Hseq Hb2]]] Hstep.
  inversion Hstep; subst; unfold koo_fleet_strong_inv; simpl in *.
  - destruct H as [Hs1 _].
    pose proof (koo_strong_inv_step k1 k1' Hk1 Hs1) as Hk1'.
    pose proof (koo_step_next_seq_monotone k1 k1' Hs1) as Hmono.
    split; [ exact Hk1' | split; [ | split; [ reflexivity | exact Hb2 ] ] ].
    apply koo_bump_seq_preserves_strong_inv; [ exact Hk2 | lia ].
  - destruct H as [Hs2 _].
    pose proof (koo_strong_inv_step k2 k2' Hk2 Hs2) as Hk2'.
    pose proof (koo_step_next_seq_monotone k2 k2' Hs2) as Hmono.
    split; [ | split; [ exact Hk2' | split; [ reflexivity | exact H0 ] ] ].
    apply koo_bump_seq_preserves_strong_inv; [ exact Hk1 | lia ].
  - split; [ apply koo_restart_all_preserves_strong_inv; exact Hk1 | ].
    split; [ apply koo_restart_all_preserves_strong_inv; exact Hk2 | ].
    split; [ exact Hseq | ].
    rewrite koo_restart_slot_non_running_id by (rewrite Hb2; discriminate).
    exact Hb2.
  - split; [ apply koo_restart_all_preserves_strong_inv; exact Hk1 | ].
    split; [ apply koo_restart_all_preserves_strong_inv; exact Hk2 | ].
    split; [ exact Hseq | ].
    rewrite koo_restart_slot_non_running_id by (rewrite Hb2; discriminate).
    exact Hb2.
Qed.

Theorem koo_fleet_safety_invariants :
  forall f,
    koo_fleet_reachable koo_fleet_init f ->
    (koo_single_running (kf_k1 f) /\
     koo_terminal_immutable (kf_k1 f) /\
     koo_restart_no_requeue (kf_k1 f) /\
     koo_fifo_except_move (kf_k1 f) /\
     koo_execution_uses_latest_input (kf_k1 f)) /\
    (koo_single_running (kf_k2 f) /\
     koo_terminal_immutable (kf_k2 f) /\
     koo_restart_no_requeue (kf_k2 f) /\
     koo_fifo_except_move (kf_k2 f) /\
     koo_execution_uses_latest_input (kf_k2 f)) /\
    ks_status (koo_b (kf_k2 f)) = Koo_absent.
Proof.
  intros f Hreach.
  assert (Hinv : koo_fleet_strong_inv f).
  { remember koo_fleet_init as f0 eqn:Hf0.
    induction Hreach as [f_r | f1 f2 f3 Hreach IH Hstep]; subst.
    - unfold koo_fleet_strong_inv, koo_fleet_init.
      split; [ exact koo_strong_inv_init | ].
      split; [ exact koo_strong_inv_init | ].
      split; reflexivity.
    - exact (koo_fleet_strong_inv_step f2 f3 (IH eq_refl) Hstep). }
  destruct Hinv as [[A1 [A2 [A3 [A4 [A5 _]]]]] [[B1 [B2 [B3 [B4 [B5 _]]]]] [_ Hb2]]].
  repeat split; assumption.
Qed.

Theorem koo_fleet_cross_keeper_independence :
  exists f_concurrent f_restarted,
    koo_fleet_reachable koo_fleet_init f_concurrent /\
    ks_status (koo_a (kf_k1 f_concurrent)) = Koo_op St_running /\
    ks_status (koo_a (kf_k2 f_concurrent)) = Koo_op St_running /\
    koo_fleet_step f_concurrent f_restarted /\
    ks_status (koo_a (kf_k1 f_restarted)) = Koo_op St_failed /\
    ks_status (koo_a (kf_k2 f_restarted)) = Koo_op St_failed.
Proof.
  eexists. eexists.
  split.
  - assert (H1 : exists f1,
      koo_fleet_reachable koo_fleet_init f1 /\
      f1 = mk_koo_fleet
             (koo_set koo_init Slot_a (mk_koo_slot (Koo_op St_queued) 0 1 0 0 false Koo_absent false) 1)
             (koo_with_next_seq koo_init 1)).
    { eexists. split.
      - eapply Kf_reach_step; [ apply Kf_reach_refl | ].
        eapply Kf_step_k1; split; [ eapply (Koo_submit _ Slot_a); reflexivity | intros []; reflexivity ].
      - reflexivity. }
    destruct H1 as [f1 [Hr1 Ef1]]; subst f1.
    eapply Kf_reach_step.
    + eapply Kf_reach_step.
      * eapply Kf_reach_step.
        -- exact Hr1.
        -- eapply Kf_step_k1; split.
           ++ eapply (Koo_start _ Slot_a St_queued Eff_start);
                [ split; [ reflexivity | intros [] Hq; simpl in *; try lia; discriminate ]
                | intros [] Hr; simpl in Hr; discriminate
                | reflexivity
                | reflexivity ].
           ++ intros []; reflexivity.
      * eapply Kf_step_k2.
        -- split; [ eapply (Koo_submit _ Slot_a); reflexivity | intros []; reflexivity ].
        -- reflexivity.
    + eapply Kf_step_k2.
      * split.
        -- eapply (Koo_start _ Slot_a St_queued Eff_start);
             [ split; [ reflexivity | intros [] Hq; simpl in *; try lia; discriminate ]
             | intros [] Hr; simpl in Hr; discriminate
             | reflexivity
             | reflexivity ].
        -- intros []; reflexivity.
      * reflexivity.
  - split; [ reflexivity | ].
    split; [ reflexivity | ].
    split.
    + eapply (Kf_global_restart_k1 _ _ Slot_a); reflexivity.
    + split; reflexivity.
Qed.

(** An input response is prepared for one wait, source, candidate, answer
    and destination. The same bytes can be retained on a branch after a
    canonical installation attempt. The receipt must then be for the
    branch itself. The journal tests both the recorded intent and the
    predecessor inside the transaction that consumes the wait. *)
Module InputRelease.
Section References.
Context {K : Type}.
Variable same : K -> K -> bool.

Definition anchored (local : bool) (prior : K) (branch : option K) :=
  match branch with
  | None => true
  | Some ref => local && same ref prior
  end.

Definition writable local prior branch (global : option K) :=
  match global with
  | None => false
  | Some ref => anchored local prior branch && (local || same ref prior)
  end.

Hypothesis exact : forall x y, same x y = true <-> x = y.

Theorem predecessor local prior branch global :
  writable local prior branch global = true <->
    (local = false /\ branch = None /\ global = Some prior) \/
    (local = true /\ (branch = None \/ branch = Some prior) /\ global <> None).
Proof.
  destruct global as [g|], branch as [b|], local; simpl; rewrite ?andb_true_iff, ?exact;
    intuition congruence.
Qed.
End References.

Section Install.
Context {I : Type}.
Variable same : I -> I -> bool.
Definition consume (recorded : option I) (installed : I)
    (direct idle waiting aligned : bool) :=
  match recorded with
  | None => false
  | Some pinned => direct && idle && waiting && aligned && same pinned installed
  end.

Hypothesis exact : forall x y, same x y = true <-> x = y.

Theorem consume_iff recorded installed direct idle waiting aligned :
  consume recorded installed direct idle waiting aligned = true <->
  recorded = Some installed /\ direct = true /\ idle = true /\
    waiting = true /\ aligned = true.
Proof.
  destruct recorded; simpl; rewrite ?andb_true_iff, ?exact; intuition congruence.
Qed.

Theorem cannot_follow_promotion recorded installed {D : Type} (destination : I -> D) :
  destination recorded <> destination installed ->
  forall direct idle waiting aligned,
    consume (Some recorded) installed direct idle waiting aligned = false.
Proof.
  intros Moved direct idle waiting aligned.
  destruct (consume _ _ _ _ _ _) eqn:E; [|reflexivity].
  apply consume_iff in E. destruct E as [Pinned _]. congruence.
Qed.
End Install.
End InputRelease.
