(** Formally verified laws for MASC Keeper slot alternation, retained-result
    carrier switching, nonblocking HITL deferred delivery, the line a decision
    reaches, the rows that open a turn together, backlog non-preemption, and
    reaction-queue wake/age bounds.

    Scope of extracted OCaml code ([lib/keeper_scheduling_laws/]):
    - Keeper owner slot alternation ([Keeper_owner]): [slot_line],
      [all_slot_lines], [contended_slot], [all_contended_slots],
      [pick_slot_line], polymorphic [slot_selection], [all_slot_selections_unit],
      [line_of_selection], [select_slot_winner], and [Permit.access].
    - Retained tool-result carrier switching
      ([Keeper_official_client_retained_results] and
       [Keeper_client_tool_outbox]): [carrier_form], [all_carrier_forms],
      [initial_carrier_action], [all_initial_carrier_actions],
      [decide_initial_carrier_action], [carrier_switch_decision],
      [all_carrier_switch_decisions], and [decide_carrier_switch].
    - Whose decision a queued approval is
      ([Keeper_heartbeat_stimulus_intake]): [Decision_line.whose].
    - Which rows open one autonomous turn ([Keeper_heartbeat_stimulus_intake])
      and where it runs ([Keeper_unified_turn]): [Turn_rows.scope_of],
      [Turn_rows.merge], and [Turn_rows.conversation].

    Proof-only unbounded models (not extracted):
    1. Keeper single-slot alternation between chat and autonomous event lines
       with operator override, maintenance neutrality, restart reset, and four
       starvation/corruption refutations.
    2. Retained tool-result carrier size-refusal reprojection and superseding-run
       short start with ranking-measure termination and four refutations.
    3. Nonblocking HITL deferred submission, durable wake commit, one-shot
       grant consumption, and four refutations; one chat request and the
       intakes of autonomous turns that read its approval, and three refutations.
    4. Backlog non-preemption turn-count bound ([turns_started <= 2 + 2 * addressed])
       and three premature-yield refutations.
    5. Keeper reaction-queue conservation, wake routability, and age upper
       bounds ([Now], [At_tick], [Carry]) across unbounded batches, and
       planted-bug refutations. *)

From Stdlib Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Extracted Cores: Keeper Slot Alternation & Retained Carrier Laws *)

Inductive slot_line : Type :=
| Sl_chat
| Sl_autonomous.

Definition all_slot_lines : list slot_line :=
  [ Sl_chat; Sl_autonomous ].

Inductive contended_slot : Type :=
| Cs_lines_alternate
| Cs_operator_chose_chat.

Definition all_contended_slots : list contended_slot :=
  [ Cs_lines_alternate; Cs_operator_chose_chat ].

Definition pick_slot_line
    (contended : contended_slot)
    (last_line : option slot_line)
    (chat_waiting event_waiting : bool) : option slot_line :=
  match chat_waiting, event_waiting with
  | false, false => None
  | true, false => Some Sl_chat
  | false, true => Some Sl_autonomous
  | true, true =>
    match contended with
    | Cs_operator_chose_chat => Some Sl_chat
    | Cs_lines_alternate =>
      match last_line with
      | Some Sl_chat => Some Sl_autonomous
      | Some Sl_autonomous => Some Sl_chat
      | None => Some Sl_chat
      end
    end
  end.

#[universes(template=no)]
Inductive slot_selection (C E : Type) : Type :=
| Ss_none
| Ss_chat (runner : C)
| Ss_autonomous (parked : E).
Arguments Ss_none {C E}.
Arguments Ss_chat {C E} runner.
Arguments Ss_autonomous {C E} parked.

Definition all_slot_selections_unit : list (slot_selection unit unit) :=
  [ Ss_none; Ss_chat tt; Ss_autonomous tt ].

Definition select_slot_winner {C E : Type}
    (contended : contended_slot)
    (last_line : option slot_line)
    (chat : option C)
    (event : option E) : slot_selection C E :=
  match chat, event with
  | None, None => Ss_none
  | Some runner, None => Ss_chat runner
  | None, Some parked => Ss_autonomous parked
  | Some runner, Some parked =>
    match contended with
    | Cs_operator_chose_chat => Ss_chat runner
    | Cs_lines_alternate =>
      match last_line with
      | Some Sl_chat => Ss_autonomous parked
      | Some Sl_autonomous => Ss_chat runner
      | None => Ss_chat runner
      end
    end
  end.

Definition line_of_selection {C E : Type}
    (sel : slot_selection C E) : option slot_line :=
  match sel with
  | Ss_none => None
  | Ss_chat _ => Some Sl_chat
  | Ss_autonomous _ => Some Sl_autonomous
  end.

Definition is_some_bool {A : Type} (x : option A) : bool :=
  match x with
  | Some _ => true
  | None => false
  end.

Inductive carrier_form : Type :=
| Cf_inline
| Cf_by_address.

Definition all_carrier_forms : list carrier_form :=
  [ Cf_inline; Cf_by_address ].

Inductive initial_carrier_action : Type :=
| Ica_keep_inline
| Ica_switch_to_address.

Definition all_initial_carrier_actions : list initial_carrier_action :=
  [ Ica_keep_inline; Ica_switch_to_address ].

Definition decide_initial_carrier_action
    (superseded_size_refusal : bool) : initial_carrier_action :=
  if superseded_size_refusal then Ica_switch_to_address else Ica_keep_inline.

Inductive carrier_switch_decision : Type :=
| Csd_unchanged
| Csd_reproject_to_address.

Definition all_carrier_switch_decisions : list carrier_switch_decision :=
  [ Csd_unchanged; Csd_reproject_to_address ].

Definition decide_carrier_switch
    (cur_form : carrier_form)
    (has_entries : bool)
    (address_strictly_shorter : bool) : carrier_switch_decision :=
  match cur_form with
  | Cf_by_address => Csd_unchanged
  | Cf_inline =>
    if andb has_entries address_strictly_shorter
    then Csd_reproject_to_address
    else Csd_unchanged
  end.

Theorem all_enumerations_complete_and_nodup :
  (forall x, In x all_slot_lines) /\ NoDup all_slot_lines /\
  (forall x, In x all_contended_slots) /\ NoDup all_contended_slots /\
  (forall x : slot_selection unit unit, In x all_slot_selections_unit) /\ NoDup all_slot_selections_unit /\
  (forall x, In x all_carrier_forms) /\ NoDup all_carrier_forms /\
  (forall x, In x all_initial_carrier_actions) /\ NoDup all_initial_carrier_actions /\
  (forall x, In x all_carrier_switch_decisions) /\ NoDup all_carrier_switch_decisions.
Proof.
  repeat split.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros [| [] | []]; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
Qed.

Theorem slot_selection_refines_pick_and_laws :
  (forall C E contended last_line (chat : option C) (event : option E),
     line_of_selection (select_slot_winner contended last_line chat event) =
     pick_slot_line contended last_line (is_some_bool chat) (is_some_bool event)) /\
  (forall last_line ev,
     pick_slot_line Cs_operator_chose_chat last_line true ev = Some Sl_chat) /\
  (pick_slot_line Cs_lines_alternate (Some Sl_chat) true true = Some Sl_autonomous /\
   pick_slot_line Cs_lines_alternate (Some Sl_autonomous) true true = Some Sl_chat /\
   pick_slot_line Cs_lines_alternate None true true = Some Sl_chat) /\
  (forall contended last_line cw ew,
     pick_slot_line contended last_line cw ew = None <->
     cw = false /\ ew = false).
Proof.
  split; [| split; [| split]].
  - intros C E [] [ [] | ] [c |] [e |]; reflexivity.
  - intros [ [] | ] []; reflexivity.
  - repeat split; reflexivity.
  - intros [] [ [] | ] [] []; simpl; split; intro H;
      try (split; reflexivity); try discriminate;
      destruct H as [Hc He]; discriminate.
Qed.

Theorem decide_initial_carrier_action_laws :
  (forall b,
     decide_initial_carrier_action b = Ica_switch_to_address <-> b = true) /\
  (forall b,
     decide_initial_carrier_action b = Ica_keep_inline <-> b = false).
Proof.
  split; intros []; simpl; split; intro H; try reflexivity; discriminate.
Qed.

Theorem decide_carrier_switch_laws :
  (forall cur has_entries shorter,
     decide_carrier_switch cur has_entries shorter = Csd_reproject_to_address <->
     cur = Cf_inline /\ has_entries = true /\ shorter = true) /\
  (forall has_entries shorter,
     decide_carrier_switch Cf_by_address has_entries shorter = Csd_unchanged).
Proof.
  split.
  - intros [] [] []; simpl; split; intro H;
      try (repeat split; reflexivity); try discriminate;
      destruct H as [Hc [He Hs]]; discriminate.
  - intros [] []; reflexivity.
Qed.

(** * 2. Proof-Only Models *)

(** ** 2a. Keeper single-slot alternation model *)

Inductive ksa_slot : Type :=
| Ksa_free
| Ksa_line (ln : slot_line)
| Ksa_maintenance.

Record ksa_started : Type := mk_ksa_started {
  ks_line : option slot_line;
  ks_prev_turn : option slot_line;
  ks_prev_last : option slot_line;
  ks_other_waiting : bool;
  ks_operator_pending : bool
}.

Definition ksa_no_start : ksa_started :=
  mk_ksa_started None None None false false.

Record ksa_state : Type := mk_ksa_state {
  ksa_cur_slot : ksa_slot;
  ksa_last_line : option slot_line;
  ksa_prev_turn : option slot_line;
  ksa_operator_next : bool;
  ksa_chat_waiting : bool;
  ksa_event_waiting : bool;
  ksa_operator_count : nat;
  ksa_maintenance_count : nat;
  ksa_restarts : nat;
  ksa_last_started : ksa_started
}.

Definition init_ksa_state : ksa_state :=
  mk_ksa_state Ksa_free None None false false false 0 0 0 ksa_no_start.

Definition ksa_contended_of_bool (op_next : bool) : contended_slot :=
  if op_next then Cs_operator_chose_chat else Cs_lines_alternate.

Definition ksa_pick (s : ksa_state) : option slot_line :=
  pick_slot_line
    (ksa_contended_of_bool (ksa_operator_next s))
    (ksa_last_line s)
    (ksa_chat_waiting s)
    (ksa_event_waiting s).

Definition ksa_apply_start
    (s : ksa_state) (ln : slot_line) (next_chat_waiting : bool) : ksa_state :=
  mk_ksa_state
    (Ksa_line ln)
    (Some ln)
    (Some ln)
    (match ln with Sl_chat => false | Sl_autonomous => ksa_operator_next s end)
    (match ln with Sl_chat => next_chat_waiting | Sl_autonomous => ksa_chat_waiting s end)
    (match ln with Sl_chat => ksa_event_waiting s | Sl_autonomous => false end)
    (ksa_operator_count s)
    (ksa_maintenance_count s)
    (ksa_restarts s)
    (mk_ksa_started
       (Some ln)
       (ksa_prev_turn s)
       (ksa_last_line s)
       (match ln with Sl_chat => ksa_event_waiting s | Sl_autonomous => ksa_chat_waiting s end)
       (andb (ksa_operator_next s) (ksa_chat_waiting s))).

Inductive ksa_step : ksa_state -> ksa_state -> Prop :=
| Ksa_chat_arrives : forall s,
    ksa_chat_waiting s = false ->
    ksa_step s
      (mk_ksa_state (ksa_cur_slot s) (ksa_last_line s) (ksa_prev_turn s)
         (ksa_operator_next s) true (ksa_event_waiting s)
         (ksa_operator_count s) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s))
| Ksa_event_arrives : forall s,
    ksa_event_waiting s = false ->
    ksa_step s
      (mk_ksa_state (ksa_cur_slot s) (ksa_last_line s) (ksa_prev_turn s)
         (ksa_operator_next s) (ksa_chat_waiting s) true
         (ksa_operator_count s) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s))
| Ksa_operator_names_next : forall s,
    ksa_chat_waiting s = true ->
    ksa_operator_next s = false ->
    ksa_step s
      (mk_ksa_state (ksa_cur_slot s) (ksa_last_line s) (ksa_prev_turn s)
         true true (ksa_event_waiting s)
         (S (ksa_operator_count s)) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s))
| Ksa_start_turn : forall s ln next_cw,
    ksa_cur_slot s = Ksa_free ->
    ksa_pick s = Some ln ->
    ksa_step s (ksa_apply_start s ln next_cw)
| Ksa_end_chat_turn : forall s,
    ksa_cur_slot s = Ksa_line Sl_chat ->
    ksa_step s
      (mk_ksa_state Ksa_free (ksa_last_line s) (ksa_prev_turn s)
         (ksa_operator_next s) (ksa_chat_waiting s) (ksa_event_waiting s)
         (ksa_operator_count s) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s))
| Ksa_end_event_admitting : forall s,
    ksa_cur_slot s = Ksa_line Sl_autonomous ->
    ksa_step s
      (mk_ksa_state Ksa_free (ksa_last_line s) (ksa_prev_turn s)
         (ksa_operator_next s) (ksa_chat_waiting s) (ksa_event_waiting s)
         (ksa_operator_count s) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s))
| Ksa_end_event_admitting_none : forall s,
    ksa_cur_slot s = Ksa_line Sl_autonomous ->
    ksa_step s
      (mk_ksa_state Ksa_free (ksa_last_line s) (ksa_prev_turn s)
         (ksa_operator_next s) (ksa_chat_waiting s) true
         (ksa_operator_count s) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s))
| Ksa_maintenance_starts : forall s,
    ksa_cur_slot s = Ksa_free ->
    ksa_step s
      (mk_ksa_state Ksa_maintenance (ksa_last_line s) (ksa_prev_turn s)
         (ksa_operator_next s) (ksa_chat_waiting s) (ksa_event_waiting s)
         (ksa_operator_count s) (S (ksa_maintenance_count s)) (ksa_restarts s)
         (ksa_last_started s))
| Ksa_maintenance_ends : forall s,
    ksa_cur_slot s = Ksa_maintenance ->
    ksa_step s
      (mk_ksa_state Ksa_free (ksa_last_line s) (ksa_prev_turn s)
         (ksa_operator_next s) (ksa_chat_waiting s) (ksa_event_waiting s)
         (ksa_operator_count s) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s))
| Ksa_restart : forall s,
    ksa_step s
      (mk_ksa_state Ksa_free None None false
         (ksa_chat_waiting s) (ksa_event_waiting s)
         (ksa_operator_count s) (ksa_maintenance_count s) (S (ksa_restarts s))
         ksa_no_start).

Inductive ksa_reachable : ksa_state -> ksa_state -> Prop :=
| Ksa_refl : forall s, ksa_reachable s s
| Ksa_trans : forall s1 s2 s3, ksa_reachable s1 s2 -> ksa_step s2 s3 -> ksa_reachable s1 s3.

Definition ksa_alternation (s : ksa_state) : Prop :=
  ks_line (ksa_last_started s) = ks_prev_turn (ksa_last_started s) ->
  ks_other_waiting (ksa_last_started s) = false \/
  (ks_operator_pending (ksa_last_started s) = true /\
   ks_line (ksa_last_started s) = Some Sl_chat).

Definition ksa_operator_gets_next (s : ksa_state) : Prop :=
  ks_operator_pending (ksa_last_started s) = true ->
  ks_line (ksa_last_started s) = Some Sl_chat.

Inductive ksa_bug_op_ignored : ksa_state -> ksa_state -> Prop :=
| Ksa_boi_clean : forall s s', ksa_step s s' -> ksa_bug_op_ignored s s'
| Ksa_boi_step : forall s,
    ksa_cur_slot s = Ksa_free ->
    ksa_operator_next s = true ->
    ksa_chat_waiting s = true ->
    ksa_event_waiting s = true ->
    ksa_last_line s = Some Sl_chat ->
    ksa_bug_op_ignored s (ksa_apply_start s Sl_autonomous true).

Inductive ksa_bug_chat_first : ksa_state -> ksa_state -> Prop :=
| Ksa_bcf_clean : forall s s', ksa_step s s' -> ksa_bug_chat_first s s'
| Ksa_bcf_step : forall s next_cw,
    ksa_cur_slot s = Ksa_free ->
    ksa_chat_waiting s = true ->
    ksa_bug_chat_first s (ksa_apply_start s Sl_chat next_cw).

Inductive ksa_bug_maint_clears : ksa_state -> ksa_state -> Prop :=
| Ksa_bmc_clean : forall s s', ksa_step s s' -> ksa_bug_maint_clears s s'
| Ksa_bmc_step : forall s,
    ksa_cur_slot s = Ksa_maintenance ->
    ksa_bug_maint_clears s
      (mk_ksa_state Ksa_free None (ksa_prev_turn s)
         (ksa_operator_next s) (ksa_chat_waiting s) (ksa_event_waiting s)
         (ksa_operator_count s) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s)).

Inductive ksa_bug_zero_admit : ksa_state -> ksa_state -> Prop :=
| Ksa_bza_clean : forall s s', ksa_step s s' -> ksa_bug_zero_admit s s'
| Ksa_bza_step : forall s,
    ksa_cur_slot s = Ksa_line Sl_autonomous ->
    ksa_bug_zero_admit s
      (mk_ksa_state Ksa_free (ks_prev_last (ksa_last_started s)) (ksa_prev_turn s)
         (ksa_operator_next s) (ksa_chat_waiting s) true
         (ksa_operator_count s) (ksa_maintenance_count s) (ksa_restarts s)
         (ksa_last_started s)).

Inductive ksa_bza_reachable : ksa_state -> ksa_state -> Prop :=
| Ksa_bza_refl : forall s, ksa_bza_reachable s s
| Ksa_bza_trans : forall s1 s2 s3, ksa_bza_reachable s1 s2 -> ksa_bug_zero_admit s2 s3 -> ksa_bza_reachable s1 s3.

Theorem ksa_alternation_and_operator_priority :
  forall s,
    ksa_reachable init_ksa_state s ->
    ksa_last_line s = ksa_prev_turn s /\
    ksa_alternation s /\
    ksa_operator_gets_next s.
Proof.
  intros s Hreach.
  remember init_ksa_state as s0 eqn:Hs0.
  induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
  - unfold init_ksa_state, ksa_alternation, ksa_operator_gets_next; simpl.
    split; [reflexivity | split; [intros _; left; reflexivity | intro Hc; discriminate]].
  - destruct (IH eq_refl) as [Hghost [Halt Hop]].
    inversion Hstep; subst; unfold ksa_alternation, ksa_operator_gets_next in *; simpl in *;
      try (exact (conj Hghost (conj Halt Hop))).
    + unfold ksa_pick, ksa_contended_of_bool in H0.
      rewrite Hghost in H0.
      split; [reflexivity | split].
      * destruct (ksa_chat_waiting s2) eqn:Hcw;
        destruct (ksa_event_waiting s2) eqn:Hew;
        destruct (ksa_operator_next s2) eqn:Hon;
        destruct (ksa_prev_turn s2) as [ [ | ] | ] eqn:Hpt;
        simpl in H0; try discriminate;
        inversion H0; subst ln; simpl; intro Heq; try discriminate;
        try (left; reflexivity);
        right; split; reflexivity.
      * destruct (ksa_chat_waiting s2) eqn:Hcw;
        destruct (ksa_event_waiting s2) eqn:Hew;
        destruct (ksa_operator_next s2) eqn:Hon;
        destruct (ksa_prev_turn s2) as [ [ | ] | ] eqn:Hpt;
        simpl in *; try discriminate;
        inversion H0; subst ln; intro Hpend; try discriminate; reflexivity.
    + split; [reflexivity | split; [intros _; left; reflexivity | intro Hc; discriminate]].
Qed.

Theorem ksa_bounded_event_and_chat_progress :
  (forall s,
     ksa_cur_slot s = Ksa_free ->
     ksa_event_waiting s = true ->
     ksa_operator_next s = false ->
     (exists s1, ksa_step s s1 /\ ksa_cur_slot s1 = Ksa_line Sl_autonomous) \/
     (exists s1 s2 s3,
        ksa_step s s1 /\
        ksa_cur_slot s1 = Ksa_line Sl_chat /\
        ksa_step s1 s2 /\
        ksa_step s2 s3 /\
        ksa_cur_slot s3 = Ksa_line Sl_autonomous)) /\
  (forall s,
     ksa_cur_slot s = Ksa_free ->
     ksa_chat_waiting s = true ->
     (exists s1, ksa_step s s1 /\ ksa_cur_slot s1 = Ksa_line Sl_chat) \/
     (exists s1 s2 s3,
        ksa_step s s1 /\
        ksa_cur_slot s1 = Ksa_line Sl_autonomous /\
        ksa_step s1 s2 /\
        ksa_step s2 s3 /\
        ksa_cur_slot s3 = Ksa_line Sl_chat)).
Proof.
  split.
  - intros s Hfree Hew Hon.
    destruct (ksa_chat_waiting s) eqn:Hcw.
    + destruct (ksa_last_line s) as [ [ | ] | ] eqn:Hll.
      * left. exists (ksa_apply_start s Sl_autonomous true).
        split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hon, Hcw, Hew, Hll; reflexivity] | reflexivity].
      * right.
        set (s1 := ksa_apply_start s Sl_chat true).
        set (s2 := mk_ksa_state Ksa_free (ksa_last_line s1) (ksa_prev_turn s1)
                     (ksa_operator_next s1) (ksa_chat_waiting s1) (ksa_event_waiting s1)
                     (ksa_operator_count s1) (ksa_maintenance_count s1) (ksa_restarts s1)
                     (ksa_last_started s1)).
        exists s1, s2, (ksa_apply_start s2 Sl_autonomous true).
        split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hon, Hcw, Hew, Hll; reflexivity] |].
        split; [reflexivity |].
        split; [exact (Ksa_end_chat_turn s1 eq_refl) |].
        split; [apply Ksa_start_turn; [reflexivity | unfold ksa_pick, s2, s1, ksa_apply_start; simpl; rewrite Hew; reflexivity] | reflexivity].
      * right.
        set (s1 := ksa_apply_start s Sl_chat true).
        set (s2 := mk_ksa_state Ksa_free (ksa_last_line s1) (ksa_prev_turn s1)
                     (ksa_operator_next s1) (ksa_chat_waiting s1) (ksa_event_waiting s1)
                     (ksa_operator_count s1) (ksa_maintenance_count s1) (ksa_restarts s1)
                     (ksa_last_started s1)).
        exists s1, s2, (ksa_apply_start s2 Sl_autonomous true).
        split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hon, Hcw, Hew, Hll; reflexivity] |].
        split; [reflexivity |].
        split; [exact (Ksa_end_chat_turn s1 eq_refl) |].
        split; [apply Ksa_start_turn; [reflexivity | unfold ksa_pick, s2, s1, ksa_apply_start; simpl; rewrite Hew; reflexivity] | reflexivity].
    + left. exists (ksa_apply_start s Sl_autonomous false).
      split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hon, Hcw, Hew; reflexivity] | reflexivity].
  - intros s Hfree Hcw.
    destruct (ksa_event_waiting s) eqn:Hew.
    + destruct (ksa_operator_next s) eqn:Hon.
      * left. exists (ksa_apply_start s Sl_chat false).
        split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hon, Hcw, Hew; reflexivity] | reflexivity].
      * destruct (ksa_last_line s) as [ [ | ] | ] eqn:Hll.
        -- right.
           set (s1 := ksa_apply_start s Sl_autonomous true).
           set (s2 := mk_ksa_state Ksa_free (ksa_last_line s1) (ksa_prev_turn s1)
                        (ksa_operator_next s1) (ksa_chat_waiting s1) (ksa_event_waiting s1)
                        (ksa_operator_count s1) (ksa_maintenance_count s1) (ksa_restarts s1)
                        (ksa_last_started s1)).
           exists s1, s2, (ksa_apply_start s2 Sl_chat false).
           split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hon, Hcw, Hew, Hll; reflexivity] |].
           split; [reflexivity |].
           split; [exact (Ksa_end_event_admitting s1 eq_refl) |].
           split; [apply Ksa_start_turn; [reflexivity | unfold ksa_pick, s2, s1, ksa_apply_start; simpl; rewrite Hcw, Hon; reflexivity] | reflexivity].
        -- left. exists (ksa_apply_start s Sl_chat false).
           split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hon, Hcw, Hew, Hll; reflexivity] | reflexivity].
        -- left. exists (ksa_apply_start s Sl_chat false).
           split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hon, Hcw, Hew, Hll; reflexivity] | reflexivity].
    + left. exists (ksa_apply_start s Sl_chat false).
      split; [apply Ksa_start_turn; [exact Hfree | unfold ksa_pick; rewrite Hcw, Hew; destruct (ksa_operator_next s); reflexivity] | reflexivity].
Qed.

Theorem bug_ksa_operator_ignored_and_chat_first_violate_invariants :
  (exists s1 s2 s3 s4 s5 s_bad,
     ksa_bug_op_ignored init_ksa_state s1 /\
     ksa_bug_op_ignored s1 s2 /\
     ksa_bug_op_ignored s2 s3 /\
     ksa_bug_op_ignored s3 s4 /\
     ksa_bug_op_ignored s4 s5 /\
     ksa_bug_op_ignored s5 s_bad /\
     ~ ksa_operator_gets_next s_bad) /\
  (exists s1 s2 s3 s4 s_bad,
     ksa_bug_chat_first init_ksa_state s1 /\
     ksa_bug_chat_first s1 s2 /\
     ksa_bug_chat_first s2 s3 /\
     ksa_bug_chat_first s3 s4 /\
     ksa_bug_chat_first s4 s_bad /\
     ~ ksa_alternation s_bad).
Proof.
  split.
  - set (s1 := mk_ksa_state Ksa_free None None false true false 0 0 0 ksa_no_start).
    set (s2 := ksa_apply_start s1 Sl_chat true).
    set (s3 := mk_ksa_state Ksa_free (Some Sl_chat) (Some Sl_chat) false true false 0 0 0 (ksa_last_started s2)).
    set (s4 := mk_ksa_state Ksa_free (Some Sl_chat) (Some Sl_chat) false true true 0 0 0 (ksa_last_started s2)).
    set (s5 := mk_ksa_state Ksa_free (Some Sl_chat) (Some Sl_chat) true true true 1 0 0 (ksa_last_started s2)).
    set (s_bad := ksa_apply_start s5 Sl_autonomous true).
    exists s1, s2, s3, s4, s5, s_bad.
    split; [apply Ksa_boi_clean; exact (Ksa_chat_arrives init_ksa_state eq_refl) |].
    split; [apply Ksa_boi_clean; exact (Ksa_start_turn s1 Sl_chat true eq_refl eq_refl) |].
    split; [apply Ksa_boi_clean; exact (Ksa_end_chat_turn s2 eq_refl) |].
    split; [apply Ksa_boi_clean; exact (Ksa_event_arrives s3 eq_refl) |].
    split; [apply Ksa_boi_clean; exact (Ksa_operator_names_next s4 eq_refl eq_refl) |].
    split; [exact (Ksa_boi_step s5 eq_refl eq_refl eq_refl eq_refl eq_refl) |].
    unfold ksa_operator_gets_next, s_bad; simpl; intro H; specialize (H eq_refl); discriminate.
  - set (s1 := mk_ksa_state Ksa_free None None false true false 0 0 0 ksa_no_start).
    set (s2 := mk_ksa_state Ksa_free None None false true true 0 0 0 ksa_no_start).
    set (s3 := ksa_apply_start s2 Sl_chat true).
    set (s4 := mk_ksa_state Ksa_free (Some Sl_chat) (Some Sl_chat) false true true 0 0 0 (ksa_last_started s3)).
    set (s_bad := ksa_apply_start s4 Sl_chat true).
    exists s1, s2, s3, s4, s_bad.
    split; [apply Ksa_bcf_clean; exact (Ksa_chat_arrives init_ksa_state eq_refl) |].
    split; [apply Ksa_bcf_clean; exact (Ksa_event_arrives s1 eq_refl) |].
    split; [apply Ksa_bcf_clean; exact (Ksa_start_turn s2 Sl_chat true eq_refl eq_refl) |].
    split; [apply Ksa_bcf_clean; exact (Ksa_end_chat_turn s3 eq_refl) |].
    split; [exact (Ksa_bcf_step s4 true eq_refl eq_refl) |].
    unfold ksa_alternation, s_bad; simpl; intro H.
    destruct (H eq_refl) as [Hc | [Hc _]]; discriminate.
Qed.

Theorem bug_ksa_maintenance_clears_and_zero_admit_violate_alternation :
  (exists s1 s2 s3 s4 s5 s6 s_bad,
     ksa_bug_maint_clears init_ksa_state s1 /\
     ksa_bug_maint_clears s1 s2 /\
     ksa_bug_maint_clears s2 s3 /\
     ksa_bug_maint_clears s3 s4 /\
     ksa_bug_maint_clears s4 s5 /\
     ksa_bug_maint_clears s5 s6 /\
     ksa_bug_maint_clears s6 s_bad /\
     ~ ksa_alternation s_bad) /\
  (exists s_bad,
     ksa_bza_reachable init_ksa_state s_bad /\
     ~ ksa_alternation s_bad).
Proof.
  split.
  - set (s1 := mk_ksa_state Ksa_free None None false true false 0 0 0 ksa_no_start).
    set (s2 := mk_ksa_state Ksa_free None None false true true 0 0 0 ksa_no_start).
    set (s3 := ksa_apply_start s2 Sl_chat true).
    set (s4 := mk_ksa_state Ksa_free (Some Sl_chat) (Some Sl_chat) false true true 0 0 0 (ksa_last_started s3)).
    set (s5 := mk_ksa_state Ksa_maintenance (Some Sl_chat) (Some Sl_chat) false true true 0 1 0 (ksa_last_started s3)).
    set (s6 := mk_ksa_state Ksa_free None (Some Sl_chat) false true true 0 1 0 (ksa_last_started s3)).
    set (s_bad := ksa_apply_start s6 Sl_chat true).
    exists s1, s2, s3, s4, s5, s6, s_bad.
    split; [apply Ksa_bmc_clean; exact (Ksa_chat_arrives init_ksa_state eq_refl) |].
    split; [apply Ksa_bmc_clean; exact (Ksa_event_arrives s1 eq_refl) |].
    split; [apply Ksa_bmc_clean; exact (Ksa_start_turn s2 Sl_chat true eq_refl eq_refl) |].
    split; [apply Ksa_bmc_clean; exact (Ksa_end_chat_turn s3 eq_refl) |].
    split; [apply Ksa_bmc_clean; exact (Ksa_maintenance_starts s4 eq_refl) |].
    split; [exact (Ksa_bmc_step s5 eq_refl) |].
    split; [apply Ksa_bmc_clean; exact (Ksa_start_turn s6 Sl_chat true eq_refl eq_refl) |].
    unfold ksa_alternation, s_bad; simpl; intro H.
    destruct (H eq_refl) as [Hc | [Hc _]]; discriminate.
  - set (u1 := mk_ksa_state Ksa_free None None false true false 0 0 0 ksa_no_start).
    set (u2 := mk_ksa_state Ksa_free None None false true true 0 0 0 ksa_no_start).
    set (u3 := ksa_apply_start u2 Sl_chat true).
    set (u4 := mk_ksa_state Ksa_free (Some Sl_chat) (Some Sl_chat) false true true 0 0 0 (ksa_last_started u3)).
    set (u5 := ksa_apply_start u4 Sl_autonomous false).
    set (u6 := mk_ksa_state Ksa_free (Some Sl_chat) (Some Sl_autonomous) false true true 0 0 0 (ksa_last_started u5)).
    set (u_bad := ksa_apply_start u6 Sl_autonomous false).
    exists u_bad; split.
    + eapply Ksa_bza_trans; [eapply Ksa_bza_trans; [eapply Ksa_bza_trans; [eapply Ksa_bza_trans; [eapply Ksa_bza_trans; [eapply Ksa_bza_trans; [eapply Ksa_bza_trans; [apply Ksa_bza_refl |] |] |] |] |] |] |].
      * apply Ksa_bza_clean; exact (Ksa_chat_arrives init_ksa_state eq_refl).
      * apply Ksa_bza_clean; exact (Ksa_event_arrives u1 eq_refl).
      * apply Ksa_bza_clean; exact (Ksa_start_turn u2 Sl_chat true eq_refl eq_refl).
      * apply Ksa_bza_clean; exact (Ksa_end_chat_turn u3 eq_refl).
      * apply Ksa_bza_clean; exact (Ksa_start_turn u4 Sl_autonomous false eq_refl eq_refl).
      * exact (Ksa_bza_step u5 eq_refl).
      * apply Ksa_bza_clean; exact (Ksa_start_turn u6 Sl_autonomous false eq_refl eq_refl).
    + unfold ksa_alternation, u_bad; simpl; intro H.
      destruct (H eq_refl) as [Hc | [Hc _]]; discriminate.
Qed.

(** ** 2b. Retained tool-result carrier model *)

Inductive rrc_phase : Type :=
| Rrc_idle
| Rrc_sending
| Rrc_locked.

Record rrc_params : Type := mk_rrc_params {
  rp_window : nat;
  rp_receipt_bytes : nat;
  rp_address_bytes : nat;
  rp_history_bytes : nat;
  rp_turn_bytes : nat
}.

Record rrc_state : Type := mk_rrc_state {
  rrc_receipts : nat;
  rrc_fixed : nat;
  rrc_form : carrier_form;
  rrc_history : nat;
  rrc_cur_phase : rrc_phase;
  rrc_closed : bool
}.

Definition rrc_inline_bytes (p : rrc_params) (receipts : nat) : nat :=
  receipts * rp_receipt_bytes p.

Definition rrc_carrier_bytes (p : rrc_params) (receipts : nat) (form : carrier_form) : nat :=
  match receipts with
  | 0 => 0
  | S _ =>
    match form with
    | Cf_inline => rrc_inline_bytes p receipts
    | Cf_by_address => rp_address_bytes p
    end
  end.

Definition rrc_request_bytes (p : rrc_params) (s : rrc_state) : nat :=
  rrc_fixed s + rrc_history s + rrc_carrier_bytes p (rrc_receipts s) (rrc_form s).

Definition rrc_floor_fits (p : rrc_params) (s : rrc_state) : Prop :=
  rrc_fixed s +
    (match rrc_receipts s with
     | 0 => 0
     | S _ => Nat.min (rrc_inline_bytes p (rrc_receipts s)) (rp_address_bytes p)
     end) <= rp_window p.

Definition rrc_address_is_shorter_b (p : rrc_params) (receipts : nat) : bool :=
  andb (Nat.ltb 0 receipts) (Nat.ltb (rp_address_bytes p) (rrc_inline_bytes p receipts)).

Definition rrc_switch_shortens_b (p : rrc_params) (s : rrc_state) : bool :=
  match decide_carrier_switch
          (rrc_form s)
          (Nat.ltb 0 (rrc_receipts s))
          (Nat.ltb (rp_address_bytes p) (rrc_inline_bytes p (rrc_receipts s))) with
  | Csd_reproject_to_address => true
  | Csd_unchanged => false
  end.

Definition rrc_initial_form (p : rrc_params) (closed : bool) (receipts : nat) : carrier_form :=
  match decide_initial_carrier_action closed with
  | Ica_keep_inline => Cf_inline
  | Ica_switch_to_address =>
    if rrc_address_is_shorter_b p receipts then Cf_by_address else Cf_inline
  end.

Definition init_rrc_state (f0 : nat) : rrc_state :=
  mk_rrc_state 0 f0 Cf_inline 0 Rrc_idle false.

Inductive rrc_step (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_retain : forall s,
    rrc_cur_phase s = Rrc_idle ->
    rrc_step p fixed_ok s
      (mk_rrc_state (S (rrc_receipts s)) (rrc_fixed s) (rrc_form s)
         (rrc_history s) Rrc_idle (rrc_closed s))
| Rrc_start_run : forall s f_new,
    rrc_cur_phase s = Rrc_idle ->
    fixed_ok f_new ->
    rrc_step p fixed_ok s
      (mk_rrc_state (rrc_receipts s) f_new
         (rrc_initial_form p (rrc_closed s) (rrc_receipts s))
         (rp_history_bytes p) Rrc_sending false)
| Rrc_accept : forall s next_rec,
    rrc_cur_phase s = Rrc_sending ->
    rrc_request_bytes p s <= rp_window p ->
    (next_rec = 0 \/ next_rec = rrc_receipts s) ->
    rrc_step p fixed_ok s
      (mk_rrc_state next_rec (rrc_fixed s) (rrc_form s)
         (rrc_history s) Rrc_idle (rrc_closed s))
| Rrc_refuse_and_switch : forall s,
    rrc_cur_phase s = Rrc_sending ->
    rrc_request_bytes p s > rp_window p ->
    rrc_switch_shortens_b p s = true ->
    rrc_step p fixed_ok s
      (mk_rrc_state (rrc_receipts s) (rrc_fixed s) Cf_by_address
         (rrc_history s) Rrc_sending (rrc_closed s))
| Rrc_refuse_and_shrink : forall s,
    rrc_cur_phase s = Rrc_sending ->
    rrc_request_bytes p s > rp_window p ->
    rrc_switch_shortens_b p s = false ->
    rrc_history s > 0 ->
    rrc_step p fixed_ok s
      (mk_rrc_state (rrc_receipts s) (rrc_fixed s) (rrc_form s)
         (Nat.div2 (rrc_history s)) Rrc_sending (rrc_closed s))
| Rrc_refuse_at_floor : forall s,
    rrc_cur_phase s = Rrc_sending ->
    rrc_request_bytes p s > rp_window p ->
    rrc_switch_shortens_b p s = false ->
    rrc_history s = 0 ->
    rrc_step p fixed_ok s
      (mk_rrc_state (rrc_receipts s) (rrc_fixed s) (rrc_form s)
         0 Rrc_locked (rrc_closed s))
| Rrc_refuse_after_effect : forall s next_rec,
    rrc_cur_phase s = Rrc_sending ->
    rrc_request_bytes p s <= rp_window p ->
    rrc_request_bytes p s + rp_turn_bytes p > rp_window p ->
    (next_rec = rrc_receipts s \/ next_rec = S (rrc_receipts s)) ->
    rrc_step p fixed_ok s
      (mk_rrc_state next_rec (rrc_fixed s) (rrc_form s)
         (rrc_history s) Rrc_idle true).

Inductive rrc_reachable (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_refl : forall s, rrc_reachable p fixed_ok s s
| Rrc_trans : forall s1 s2 s3,
    rrc_reachable p fixed_ok s1 s2 ->
    rrc_step p fixed_ok s2 s3 ->
    rrc_reachable p fixed_ok s1 s3.

Definition rrc_sending_rank (s : rrc_state) : nat :=
  2 * rrc_history s + (match rrc_form s with Cf_inline => 1 | Cf_by_address => 0 end).

Theorem rrc_no_lock_while_floor_fits_and_switch_before_shrink :
  forall p fixed_ok f0 s,
    fixed_ok f0 ->
    rrc_reachable p fixed_ok (init_rrc_state f0) s ->
    (rrc_cur_phase s = Rrc_locked -> ~ rrc_floor_fits p s) /\
    (rrc_cur_phase s = Rrc_sending /\ rrc_history s < rp_history_bytes p ->
     rrc_switch_shortens_b p s = false) /\
    (rrc_cur_phase s = Rrc_sending -> rrc_closed s = false) /\
    (rrc_cur_phase s = Rrc_sending /\ rrc_form s = Cf_by_address ->
     0 < rrc_receipts s /\ rp_address_bytes p < rrc_inline_bytes p (rrc_receipts s)).
Proof.
  intros p fixed_ok f0 s Hf0 Hreach.
  remember (init_rrc_state f0) as s0 eqn:Hs0.
  induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
  - unfold init_rrc_state; simpl.
    split; [intro Hc; discriminate | split; [intros [Hc _]; discriminate | split; [intro Hc; discriminate | intros [Hc _]; discriminate]]].
  - destruct (IH eq_refl) as [Hlock [Hsw [Hcl Haddr]]].
    inversion Hstep; subst; simpl in *.
    + split; [intro Hc; discriminate | split; [intros [Hc _]; discriminate | split; [intro Hc; discriminate | intros [Hc _]; discriminate]]].
    + split; [intro Hc; discriminate | split; [intros [_ Hlt]; lia | split; [intros _; reflexivity |]]].
      intros [_ Hf].
      unfold rrc_initial_form, decide_initial_carrier_action in Hf.
      destruct (rrc_closed s2); [| discriminate Hf].
      unfold rrc_address_is_shorter_b in Hf.
      destruct (Nat.ltb 0 (rrc_receipts s2)) eqn:Hpos; [| simpl in Hf; discriminate Hf].
      destruct (Nat.ltb (rp_address_bytes p) (rrc_inline_bytes p (rrc_receipts s2))) eqn:Hsh; [| simpl in Hf; discriminate Hf].
      apply Nat.ltb_lt in Hpos; apply Nat.ltb_lt in Hsh; exact (conj Hpos Hsh).
    + split; [intro Hc; discriminate | split; [intros [Hc _]; discriminate | split; [intro Hc; discriminate | intros [Hc _]; discriminate]]].
    + split; [intro Hc; discriminate | split; [intros _; reflexivity | split; [intros _; exact (Hcl H) |]]].
      intros [_ _].
      unfold rrc_switch_shortens_b, decide_carrier_switch in H1.
      destruct (rrc_form s2); [| discriminate H1].
      destruct (Nat.ltb 0 (rrc_receipts s2)) eqn:Hpos; [| discriminate H1].
      destruct (Nat.ltb (rp_address_bytes p) (rrc_inline_bytes p (rrc_receipts s2))) eqn:Hsh; [| discriminate H1].
      apply Nat.ltb_lt in Hpos; apply Nat.ltb_lt in Hsh; exact (conj Hpos Hsh).
    + split; [intro Hc; discriminate | split; [intros _; exact H1 | split; [intros _; exact (Hcl H) |]]].
      intros [_ Hf]; exact (Haddr (conj H Hf)).
    + split; [| split; [intros [Hc _]; discriminate | split; [intro Hc; discriminate | intros [Hc _]; discriminate]]].
      intros _ Hfit.
      unfold rrc_floor_fits in Hfit.
      unfold rrc_request_bytes, rrc_carrier_bytes in H0.
      unfold rrc_switch_shortens_b, decide_carrier_switch in H1.
      rewrite H2 in H0.
      cbn - [rrc_inline_bytes Nat.min Nat.ltb] in H0, Hfit, H1.
      destruct (rrc_receipts s2) as [| r'] eqn:Hrec.
      * cbn - [rrc_inline_bytes Nat.min Nat.ltb] in H0, Hfit; lia.
      * destruct (rrc_form s2) eqn:Hf.
        -- cbn - [rrc_inline_bytes Nat.min Nat.ltb] in H0, Hfit, H1.
           change (Nat.ltb 0 (S r')) with true in H1.
           cbn - [rrc_inline_bytes Nat.min Nat.ltb] in H1.
           destruct (Nat.ltb (rp_address_bytes p) (rrc_inline_bytes p (S r'))) eqn:Hlt.
           ++ discriminate H1.
           ++ apply Nat.ltb_ge in Hlt.
              rewrite (Nat.min_l _ _ Hlt) in Hfit.
              set (ib := rrc_inline_bytes p (S r')) in *; clearbody ib; lia.
        -- cbn - [rrc_inline_bytes Nat.min Nat.ltb] in H0, Hfit.
           destruct (Haddr (conj H eq_refl)) as [_ Hsh].
           assert (Hle : rp_address_bytes p <= rrc_inline_bytes p (S r')) by (set (ib := rrc_inline_bytes p (S r')) in *; clearbody ib; lia).
           rewrite (Nat.min_r _ _ Hle) in Hfit.
           lia.
    + split; [intro Hc; discriminate | split; [intros [Hc _]; discriminate | split; [intro Hc; discriminate | intros [Hc _]; discriminate]]].
Qed.

Theorem rrc_step_conservation_and_run_termination :
  forall p fixed_ok f0 s s',
    fixed_ok f0 ->
    rrc_reachable p fixed_ok (init_rrc_state f0) s ->
    rrc_step p fixed_ok s s' ->
    (rrc_receipts s' < rrc_receipts s ->
     rrc_cur_phase s = Rrc_sending /\ rrc_cur_phase s' = Rrc_idle /\ rrc_closed s' = false) /\
    (rrc_cur_phase s = Rrc_idle /\ rrc_cur_phase s' = Rrc_sending /\ rrc_closed s = true ->
     rrc_form s' = Cf_by_address \/ rrc_address_is_shorter_b p (rrc_receipts s) = false) /\
    (rrc_cur_phase s = Rrc_sending ->
     rrc_cur_phase s' <> Rrc_sending \/ rrc_sending_rank s' < rrc_sending_rank s).
Proof.
  intros p fixed_ok f0 s s' Hf0 Hreach Hstep.
  destruct (rrc_no_lock_while_floor_fits_and_switch_before_shrink p fixed_ok f0 s Hf0 Hreach)
    as [_ [_ [Hcl_send _]]].
  inversion Hstep; subst; unfold rrc_sending_rank in *; simpl in *.
  - split; [lia | split; [intros [_ [Hc _]]; discriminate | intro Hc; rewrite H in Hc; discriminate]].
  - split; [lia | split; [| intro Hc; rewrite H in Hc; discriminate]].
    intros [_ [_ Hcl]].
    unfold rrc_initial_form; rewrite Hcl; simpl.
    destruct (rrc_address_is_shorter_b p (rrc_receipts s)); [left; reflexivity | right; reflexivity].
  - split; [| split; [intros [Hc _]; rewrite H in Hc; discriminate | intros _; left; discriminate]].
    intro Hlt; split; [exact H | split; [reflexivity | exact (Hcl_send H)]].
  - split; [lia | split; [intros [Hc _]; rewrite H in Hc; discriminate |]].
    intros _; right.
    unfold rrc_switch_shortens_b in H1.
    destruct (rrc_form s); [lia | simpl in H1; discriminate].
  - split; [lia | split; [intros [Hc _]; rewrite H in Hc; discriminate |]].
    intros _; right.
    assert (Hdiv : Nat.div2 (rrc_history s) < rrc_history s) by (apply Nat.lt_div2; lia).
    destruct (rrc_form s); lia.
  - split; [lia | split; [intros [Hc _]; rewrite H in Hc; discriminate | intros _; left; discriminate]].
  - split; [destruct H2; lia | split; [intros [Hc _]; rewrite H in Hc; discriminate | intros _; left; discriminate]].
Qed.

Inductive rrc_bug_ignore_carrier (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_bic_clean : forall s s', rrc_step p fixed_ok s s' -> rrc_bug_ignore_carrier p fixed_ok s s'
| Rrc_bic_floor_lock : forall s,
    rrc_cur_phase s = Rrc_sending ->
    rrc_request_bytes p s > rp_window p ->
    rrc_history s = 0 ->
    rrc_bug_ignore_carrier p fixed_ok s
      (mk_rrc_state (rrc_receipts s) (rrc_fixed s) (rrc_form s) 0 Rrc_locked (rrc_closed s)).

Inductive rrc_bic_reachable (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_bic_refl : forall s, rrc_bic_reachable p fixed_ok s s
| Rrc_bic_trans : forall s1 s2 s3,
    rrc_bic_reachable p fixed_ok s1 s2 ->
    rrc_bug_ignore_carrier p fixed_ok s2 s3 ->
    rrc_bic_reachable p fixed_ok s1 s3.

Inductive rrc_bug_shrink_first (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_bsf_clean : forall s s', rrc_step p fixed_ok s s' -> rrc_bug_shrink_first p fixed_ok s s'
| Rrc_bsf_shrink : forall s,
    rrc_cur_phase s = Rrc_sending ->
    rrc_request_bytes p s > rp_window p ->
    rrc_history s > 0 ->
    rrc_bug_shrink_first p fixed_ok s
      (mk_rrc_state (rrc_receipts s) (rrc_fixed s) (rrc_form s)
         (Nat.div2 (rrc_history s)) Rrc_sending (rrc_closed s)).

Inductive rrc_bsf_reachable (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_bsf_refl : forall s, rrc_bsf_reachable p fixed_ok s s
| Rrc_bsf_trans : forall s1 s2 s3,
    rrc_bsf_reachable p fixed_ok s1 s2 ->
    rrc_bug_shrink_first p fixed_ok s2 s3 ->
    rrc_bsf_reachable p fixed_ok s1 s3.

Inductive rrc_bug_switch_back (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_bsb_clean : forall s s', rrc_step p fixed_ok s s' -> rrc_bug_switch_back p fixed_ok s s'
| Rrc_bsb_back : forall s,
    rrc_cur_phase s = Rrc_sending ->
    rrc_request_bytes p s > rp_window p ->
    rrc_form s = Cf_by_address ->
    rrc_bug_switch_back p fixed_ok s
      (mk_rrc_state (rrc_receipts s) (rrc_fixed s) Cf_inline (rrc_history s) Rrc_sending (rrc_closed s)).

Inductive rrc_bsb_reachable (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_bsb_refl : forall s, rrc_bsb_reachable p fixed_ok s s
| Rrc_bsb_trans : forall s1 s2 s3,
    rrc_bsb_reachable p fixed_ok s1 s2 ->
    rrc_bug_switch_back p fixed_ok s2 s3 ->
    rrc_bsb_reachable p fixed_ok s1 s3.

Inductive rrc_bug_inline_after_close (p : rrc_params) (fixed_ok : nat -> Prop) : rrc_state -> rrc_state -> Prop :=
| Rrc_biac_clean : forall s s', rrc_step p fixed_ok s s' -> rrc_bug_inline_after_close p fixed_ok s s'
| Rrc_biac_start : forall s f_new,
    rrc_cur_phase s = Rrc_idle ->
    fixed_ok f_new ->
    rrc_bug_inline_after_close p fixed_ok s
      (mk_rrc_state (rrc_receipts s) f_new Cf_inline (rp_history_bytes p) Rrc_sending false).

Theorem bug_rrc_ignore_carrier_and_shrink_first_violate_safety :
  let p := mk_rrc_params 100 60 15 0 30 in
  let p2 := mk_rrc_params 100 60 15 64 30 in
  let fixed_ok := fun f => f = 50 in
  (exists s_bad,
     rrc_bic_reachable p fixed_ok (init_rrc_state 50) s_bad /\
     rrc_cur_phase s_bad = Rrc_locked /\
     rrc_floor_fits p s_bad) /\
  (exists s_bad,
     rrc_bsf_reachable p2 fixed_ok (init_rrc_state 50) s_bad /\
     rrc_cur_phase s_bad = Rrc_sending /\
     rrc_history s_bad < rp_history_bytes p2 /\
     rrc_switch_shortens_b p2 s_bad = true).
Proof.
  intros p p2 fixed_ok; split.
  - set (s1 := mk_rrc_state 1 50 Cf_inline 0 Rrc_idle false).
    set (s2 := mk_rrc_state 1 50 Cf_inline 0 Rrc_sending false).
    set (s_bad := mk_rrc_state 1 50 Cf_inline 0 Rrc_locked false).
    exists s_bad.
    split.
    + eapply Rrc_bic_trans; [eapply Rrc_bic_trans; [eapply Rrc_bic_trans; [apply Rrc_bic_refl |] |] |].
      * apply Rrc_bic_clean; exact (Rrc_retain p fixed_ok (init_rrc_state 50) eq_refl).
      * apply Rrc_bic_clean; exact (Rrc_start_run p fixed_ok s1 50 eq_refl eq_refl).
      * apply (Rrc_bic_floor_lock p fixed_ok s2 eq_refl); [cbv; lia | reflexivity].
    + split; [reflexivity | cbv; lia].
  - set (s1 := mk_rrc_state 1 50 Cf_inline 0 Rrc_idle false).
    set (s2 := mk_rrc_state 1 50 Cf_inline 64 Rrc_sending false).
    set (s_bad := mk_rrc_state 1 50 Cf_inline 32 Rrc_sending false).
    exists s_bad.
    split.
    + eapply Rrc_bsf_trans; [eapply Rrc_bsf_trans; [eapply Rrc_bsf_trans; [apply Rrc_bsf_refl |] |] |].
      * apply Rrc_bsf_clean; exact (Rrc_retain p2 fixed_ok (init_rrc_state 50) eq_refl).
      * apply Rrc_bsf_clean; exact (Rrc_start_run p2 fixed_ok s1 50 eq_refl eq_refl).
      * apply (Rrc_bsf_shrink p2 fixed_ok s2 eq_refl); cbv; lia.
    + split; [reflexivity | split; [cbv; lia | reflexivity]].
Qed.

Theorem bug_rrc_switch_back_and_inline_after_close_violate_properties :
  let p_loop := mk_rrc_params 100 60 15 64 30 in
  let fixed_loop := fun f => f = 50 in
  let p_close := mk_rrc_params 100 20 15 20 30 in
  let fixed_close := fun f => f = 40 in
  (exists s_in s_addr,
     rrc_bsb_reachable p_loop fixed_loop (init_rrc_state 50) s_in /\
     rrc_cur_phase s_in = Rrc_sending /\
     rrc_cur_phase s_addr = Rrc_sending /\
     rrc_bug_switch_back p_loop fixed_loop s_in s_addr /\
     rrc_bug_switch_back p_loop fixed_loop s_addr s_in) /\
  (exists s_closed s_next,
     rrc_reachable p_close fixed_close (init_rrc_state 40) s_closed /\
     rrc_bug_inline_after_close p_close fixed_close s_closed s_next /\
     rrc_cur_phase s_closed = Rrc_idle /\
     rrc_cur_phase s_next = Rrc_sending /\
     rrc_closed s_closed = true /\
     rrc_form s_next = Cf_inline /\
     rrc_address_is_shorter_b p_close (rrc_receipts s_closed) = true).
Proof.
  intros p_loop fixed_loop p_close fixed_close; split.
  - set (s1 := mk_rrc_state 1 50 Cf_inline 0 Rrc_idle false).
    set (s_in := mk_rrc_state 1 50 Cf_inline 64 Rrc_sending false).
    set (s_addr := mk_rrc_state 1 50 Cf_by_address 64 Rrc_sending false).
    exists s_in, s_addr.
    split.
    + eapply Rrc_bsb_trans; [eapply Rrc_bsb_trans; [apply Rrc_bsb_refl |] |].
      * apply Rrc_bsb_clean; exact (Rrc_retain p_loop fixed_loop (init_rrc_state 50) eq_refl).
      * apply Rrc_bsb_clean; exact (Rrc_start_run p_loop fixed_loop s1 50 eq_refl eq_refl).
    + split; [reflexivity | split; [reflexivity | split]].
      * apply Rrc_bsb_clean; apply (Rrc_refuse_and_switch p_loop fixed_loop s_in eq_refl);
          [cbv; lia | reflexivity].
      * apply (Rrc_bsb_back p_loop fixed_loop s_addr eq_refl);
          [cbv; lia | reflexivity].
  - set (c1 := mk_rrc_state 1 40 Cf_inline 0 Rrc_idle false).
    set (c2 := mk_rrc_state 1 40 Cf_inline 20 Rrc_sending false).
    set (c_closed := mk_rrc_state 1 40 Cf_inline 20 Rrc_idle true).
    set (c_next := mk_rrc_state 1 40 Cf_inline 20 Rrc_sending false).
    exists c_closed, c_next.
    split.
    + eapply Rrc_trans; [eapply Rrc_trans; [eapply Rrc_trans; [apply Rrc_refl |] |] |].
      * exact (Rrc_retain p_close fixed_close (init_rrc_state 40) eq_refl).
      * exact (Rrc_start_run p_close fixed_close c1 40 eq_refl eq_refl).
      * apply (Rrc_refuse_after_effect p_close fixed_close c2 1 eq_refl);
          [cbv; lia | cbv; lia | left; reflexivity].
    + split; [exact (Rrc_biac_start p_close fixed_close c_closed 40 eq_refl eq_refl) |].
      repeat split; reflexivity.
Qed.

(** ** 2c. Nonblocking HITL deferred delivery model *)

Inductive hitl_phase : Type :=
| Hitl_absent
| Hitl_pending
| Hitl_resolved
| Hitl_consumed.

Inductive hitl_submit_res : Type :=
| Hsr_none
| Hsr_deferred.

Record hitl_state : Type := mk_hitl_state {
  hs_phase : hitl_phase;
  hs_submit_res : hitl_submit_res;
  hs_submitter_blocked : bool;
  hs_wake_durable : bool;
  hs_wake_sent : bool;
  hs_consume_count : nat;
  hs_origin_progress : nat;
  hs_other_progress : nat
}.

Definition init_hitl_state : hitl_state :=
  mk_hitl_state Hitl_absent Hsr_none false false false 0 0 0.

Inductive hitl_step : hitl_state -> hitl_state -> Prop :=
| Hitl_submit_deferred : forall s,
    hs_phase s = Hitl_absent ->
    hitl_step s
      (mk_hitl_state Hitl_pending Hsr_deferred false
         (hs_wake_durable s) (hs_wake_sent s) (hs_consume_count s)
         (hs_origin_progress s) (hs_other_progress s))
| Hitl_resolve_origin : forall s,
    hs_phase s = Hitl_pending ->
    hitl_step s
      (mk_hitl_state Hitl_resolved (hs_submit_res s) (hs_submitter_blocked s)
         (hs_wake_durable s) (hs_wake_sent s) (hs_consume_count s)
         (hs_origin_progress s) (hs_other_progress s))
| Hitl_commit_wake : forall s,
    hs_phase s = Hitl_resolved ->
    hs_wake_durable s = false ->
    hitl_step s
      (mk_hitl_state Hitl_resolved (hs_submit_res s) (hs_submitter_blocked s)
         true (hs_wake_sent s) (hs_consume_count s)
         (hs_origin_progress s) (hs_other_progress s))
| Hitl_signal_keeper : forall s,
    hs_phase s = Hitl_resolved ->
    hs_wake_durable s = true ->
    hs_wake_sent s = false ->
    hitl_step s
      (mk_hitl_state Hitl_resolved (hs_submit_res s) (hs_submitter_blocked s)
         true true (hs_consume_count s)
         (hs_origin_progress s) (hs_other_progress s))
| Hitl_restart : forall s,
    hs_wake_sent s = true ->
    hitl_step s
      (mk_hitl_state (hs_phase s) (hs_submit_res s) (hs_submitter_blocked s)
         (hs_wake_durable s) false (hs_consume_count s)
         (hs_origin_progress s) (hs_other_progress s))
| Hitl_consume_once : forall s,
    hs_phase s = Hitl_resolved ->
    hs_consume_count s = 0 ->
    hitl_step s
      (mk_hitl_state Hitl_consumed (hs_submit_res s) (hs_submitter_blocked s)
         (hs_wake_durable s) false 1
         (hs_origin_progress s) (hs_other_progress s))
| Hitl_progress_origin : forall s,
    hitl_step s
      (mk_hitl_state (hs_phase s) (hs_submit_res s) (hs_submitter_blocked s)
         (hs_wake_durable s) (hs_wake_sent s) (hs_consume_count s)
         (S (hs_origin_progress s)) (hs_other_progress s))
| Hitl_progress_other : forall s,
    hitl_step s
      (mk_hitl_state (hs_phase s) (hs_submit_res s) (hs_submitter_blocked s)
         (hs_wake_durable s) (hs_wake_sent s) (hs_consume_count s)
         (hs_origin_progress s) (S (hs_other_progress s)))
| Hitl_done_stutter : forall s,
    hs_phase s = Hitl_consumed ->
    hitl_step s s.

Inductive hitl_reachable : hitl_state -> hitl_state -> Prop :=
| Hitl_refl : forall s, hitl_reachable s s
| Hitl_trans : forall s1 s2 s3, hitl_reachable s1 s2 -> hitl_step s2 s3 -> hitl_reachable s1 s3.

Definition hitl_safety (s : hitl_state) : Prop :=
  (hs_phase s <> Hitl_absent ->
   hs_submit_res s = Hsr_deferred /\ hs_submitter_blocked s = false) /\
  (hs_wake_sent s = true ->
   hs_wake_durable s = true /\ (hs_phase s = Hitl_resolved \/ hs_phase s = Hitl_consumed)) /\
  hs_consume_count s <= 1.

Theorem hitl_deferred_safety_invariant :
  forall s,
    hitl_reachable init_hitl_state s ->
    hitl_safety s /\
    (hs_phase s = Hitl_resolved -> hs_consume_count s = 0).
Proof.
  intros s Hreach.
  assert (Hinv :
    hitl_safety s /\
    ((hs_phase s = Hitl_absent \/ hs_phase s = Hitl_pending \/ hs_phase s = Hitl_resolved) ->
     hs_consume_count s = 0)).
  { remember init_hitl_state as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold init_hitl_state, hitl_safety; simpl.
      split; [| intros _; reflexivity].
      split; [intro Hc; contradiction |
      split; [discriminate | lia]].
    - destruct (IH eq_refl) as [[Hdef [Hdur Hcnt]] Hcnt0].
      inversion Hstep; subst; unfold hitl_safety in *; simpl in *.
      + split; [| intros _; exact (Hcnt0 (or_introl H))].
        split; [intros _; split; reflexivity |
        split; [intro Hw; destruct (Hdur Hw) as [_ [Hr | Hc]]; congruence | exact Hcnt]].
      + split; [| intros _; exact (Hcnt0 (or_intror (or_introl H)))].
        split; [intros _; exact (Hdef (ltac:(congruence))) |
        split; [intro Hw; destruct (Hdur Hw) as [_ [Hr | Hc]]; congruence | exact Hcnt]].
      + split; [| intros _; exact (Hcnt0 (or_intror (or_intror H)))].
        split; [intros _; exact (Hdef (ltac:(congruence))) |
        split; [intros _; split; [reflexivity | left; reflexivity] | exact Hcnt]].
      + split; [| intros _; exact (Hcnt0 (or_intror (or_intror H)))].
        split; [intros _; exact (Hdef (ltac:(congruence))) |
        split; [intros _; split; [reflexivity | left; reflexivity] | exact Hcnt]].
      + split; [| exact Hcnt0].
        split; [exact Hdef |
        split; [discriminate | exact Hcnt]].
      + split; [| intros [Hc | [Hc | Hc]]; discriminate].
        split; [intros _; exact (Hdef (ltac:(congruence))) |
        split; [discriminate | lia]].
      + exact (conj (conj Hdef (conj Hdur Hcnt)) Hcnt0).
      + exact (conj (conj Hdef (conj Hdur Hcnt)) Hcnt0).
      + exact (conj (conj Hdef (conj Hdur Hcnt)) Hcnt0). }
  destruct Hinv as [Hsaf Hcnt0].
  split; [exact Hsaf | intro Hr; exact (Hcnt0 (or_intror (or_intror Hr)))].
Qed.

Theorem hitl_deferred_progress_and_restart_persistence :
  (forall s k,
     hitl_reachable init_hitl_state s ->
     exists s_prog,
       hitl_reachable s s_prog /\
       hs_other_progress s_prog = hs_other_progress s + k /\
       hs_phase s_prog = hs_phase s) /\
  (forall s,
     hitl_reachable init_hitl_state s ->
     hs_phase s = Hitl_resolved ->
     exists s_done,
       hitl_step s s_done /\ hs_phase s_done = Hitl_consumed).
Proof.
  split.
  - intros s k _.
    induction k as [| k IH].
    + exists s; split; [apply Hitl_refl | split; [lia | reflexivity]].
    + destruct IH as [sp [Hrp [Hoth Hph]]].
      exists (mk_hitl_state (hs_phase sp) (hs_submit_res sp) (hs_submitter_blocked sp)
                (hs_wake_durable sp) (hs_wake_sent sp) (hs_consume_count sp)
                (hs_origin_progress sp) (S (hs_other_progress sp))).
      split; [eapply Hitl_trans; [exact Hrp | exact (Hitl_progress_other sp)] |].
      simpl; split; [lia | exact Hph].
  - intros s Hreach Hres.
    destruct (hitl_deferred_safety_invariant s Hreach) as [_ Hc0].
    exists (mk_hitl_state Hitl_consumed (hs_submit_res s) (hs_submitter_blocked s)
              (hs_wake_durable s) false 1 (hs_origin_progress s) (hs_other_progress s)).
    split; [exact (Hitl_consume_once s Hres (Hc0 Hres)) | reflexivity].
Qed.

Inductive hitl_bug_blocking : hitl_state -> hitl_state -> Prop :=
| Hitl_bb_clean : forall s s', hitl_step s s' -> hitl_bug_blocking s s'
| Hitl_bb_submit : forall s,
    hs_phase s = Hitl_absent ->
    hitl_bug_blocking s
      (mk_hitl_state Hitl_pending Hsr_none true (hs_wake_durable s) (hs_wake_sent s)
         (hs_consume_count s) (hs_origin_progress s) (hs_other_progress s)).

Inductive hitl_bug_consume : hitl_state -> hitl_state -> Prop :=
| Hitl_bc_clean : forall s s', hitl_step s s' -> hitl_bug_consume s s'
| Hitl_bc_twice : forall s,
    hs_phase s = Hitl_consumed ->
    hs_consume_count s = 1 ->
    hitl_bug_consume s
      (mk_hitl_state Hitl_consumed (hs_submit_res s) (hs_submitter_blocked s)
         (hs_wake_durable s) (hs_wake_sent s) 2 (hs_origin_progress s) (hs_other_progress s)).

Inductive hitl_bug_early_signal : hitl_state -> hitl_state -> Prop :=
| Hitl_bes_clean : forall s s', hitl_step s s' -> hitl_bug_early_signal s s'
| Hitl_bes_signal : forall s,
    hs_phase s = Hitl_resolved ->
    hs_wake_durable s = false ->
    hs_wake_sent s = false ->
    hitl_bug_early_signal s
      (mk_hitl_state Hitl_resolved (hs_submit_res s) (hs_submitter_blocked s)
         false true (hs_consume_count s) (hs_origin_progress s) (hs_other_progress s)).

Inductive hitl_bug_restart_forget : hitl_state -> hitl_state -> Prop :=
| Hitl_brf_clean : forall s s', hitl_step s s' -> hitl_bug_restart_forget s s'
| Hitl_brf_forget : forall s,
    hs_phase s = Hitl_resolved ->
    hitl_bug_restart_forget s
      (mk_hitl_state Hitl_pending (hs_submit_res s) (hs_submitter_blocked s)
         (hs_wake_durable s) false (hs_consume_count s) (hs_origin_progress s) (hs_other_progress s)).

Theorem bug_hitl_blocking_and_consume_violate_safety :
  (exists s_bad,
     hitl_bug_blocking init_hitl_state s_bad /\ ~ hitl_safety s_bad) /\
  (exists s1 s2 s3 s_bad,
     hitl_bug_consume init_hitl_state s1 /\
     hitl_bug_consume s1 s2 /\
     hitl_bug_consume s2 s3 /\
     hitl_bug_consume s3 s_bad /\
     ~ hitl_safety s_bad).
Proof.
  split.
  - set (s_bad := mk_hitl_state Hitl_pending Hsr_none true false false 0 0 0).
    exists s_bad; split; [exact (Hitl_bb_submit init_hitl_state eq_refl) |].
    unfold hitl_safety, s_bad; simpl; intros [Hdef _].
    destruct (Hdef (ltac:(discriminate))) as [Hc _]; discriminate.
  - set (s1 := mk_hitl_state Hitl_pending Hsr_deferred false false false 0 0 0).
    set (s2 := mk_hitl_state Hitl_resolved Hsr_deferred false false false 0 0 0).
    set (s3 := mk_hitl_state Hitl_consumed Hsr_deferred false false false 1 0 0).
    set (s_bad := mk_hitl_state Hitl_consumed Hsr_deferred false false false 2 0 0).
    exists s1, s2, s3, s_bad.
    split; [apply Hitl_bc_clean; exact (Hitl_submit_deferred init_hitl_state eq_refl) |].
    split; [apply Hitl_bc_clean; exact (Hitl_resolve_origin s1 eq_refl) |].
    split; [apply Hitl_bc_clean; exact (Hitl_consume_once s2 eq_refl eq_refl) |].
    split; [exact (Hitl_bc_twice s3 eq_refl eq_refl) |].
    unfold hitl_safety, s_bad; simpl; intros [_ [_ Hle]]; lia.
Qed.

Theorem bug_hitl_early_signal_and_restart_forget_violate_invariants :
  (exists s1 s2 s_bad,
     hitl_bug_early_signal init_hitl_state s1 /\
     hitl_bug_early_signal s1 s2 /\
     hitl_bug_early_signal s2 s_bad /\
     ~ hitl_safety s_bad) /\
  (exists s_pend s_res,
     hitl_reachable init_hitl_state s_pend /\
     hs_phase s_pend = Hitl_pending /\
     hs_phase s_res = Hitl_resolved /\
     hitl_bug_restart_forget s_pend s_res /\
     hitl_bug_restart_forget s_res s_pend).
Proof.
  split.
  - set (s1 := mk_hitl_state Hitl_pending Hsr_deferred false false false 0 0 0).
    set (s2 := mk_hitl_state Hitl_resolved Hsr_deferred false false false 0 0 0).
    set (s_bad := mk_hitl_state Hitl_resolved Hsr_deferred false false true 0 0 0).
    exists s1, s2, s_bad.
    split; [apply Hitl_bes_clean; exact (Hitl_submit_deferred init_hitl_state eq_refl) |].
    split; [apply Hitl_bes_clean; exact (Hitl_resolve_origin s1 eq_refl) |].
    split; [exact (Hitl_bes_signal s2 eq_refl eq_refl eq_refl) |].
    unfold hitl_safety, s_bad; simpl; intros [_ [Hdur _]].
    destruct (Hdur eq_refl) as [Hd _]; discriminate.
  - set (s_pend := mk_hitl_state Hitl_pending Hsr_deferred false false false 0 0 0).
    set (s_res := mk_hitl_state Hitl_resolved Hsr_deferred false false false 0 0 0).
    exists s_pend, s_res.
    split; [eapply Hitl_trans; [apply Hitl_refl | exact (Hitl_submit_deferred init_hitl_state eq_refl)] |].
    split; [reflexivity | split; [reflexivity | split]].
    + apply Hitl_brf_clean; exact (Hitl_resolve_origin s_pend eq_refl).
    + exact (Hitl_brf_forget s_res eq_refl).
Qed.

(** Which line of the Keeper a decision reaches.

    A chat request or an autonomous turn asks a person to approve a call. The
    decision stays in the approval store, and a queue row wakes the Keeper for
    it. A chat request that stopped for the approval reads the decision from the
    store. An autonomous turn takes it from the row, and the row can come again:
    a start sends every decision again that nobody is known to have received. So
    the intake of a turn asks first whose decision it is. The row stays in the
    queue until somebody has received the decision. A request can be over before
    it does, and then the next turn takes what was decided. *)
Module Decision_line.
(** How far the chat request that asked has come. [Called_off]: a person took
    it back or stopped it. [Ended]: it is over for any other reason. *)
Inductive stage :=
| Stands
| Runs
| Ended
| Called_off.

(** The request as its stored run shows it at one read. [names]: the run names
    the approval. It does so from the stop until the request has handed the
    decision on, and for good when it was over before that. *)
Record run := asked {
  at_stage : stage;
  names : bool
}.

(** [Nobody]: the decision goes with the request that was called off. *)
Inductive owner :=
| A_turn
| Nobody
| Not_yet.

(** [None]: no chat request asked. A run that goes on can still stop for an
    approval that it does not name. A request that stands in the queue and does
    not name it left the approval open: a question that is also posted to a
    channel does not hold the request. *)
Definition whose (by_request : option run) : owner :=
  match by_request with
  | None => A_turn
  | Some one =>
    match at_stage one with
    | Runs => Not_yet
    | Stands => if names one then Not_yet else A_turn
    | Ended => A_turn
    | Called_off => if names one then Nobody else A_turn
    end
  end.

(** Where the request stands with one approval. A request that waits for
    several goes on with the first decision, so it can run while it still waits
    for this one. [Went_past]: it left the approval open, or it handed the
    decision on. What it does then is other work: a call that leaves its
    approval open leaves it open each time, so the request does not stop for it
    later. [Over]: it was over while its run named the approval. *)
Inductive place :=
| Asks
| Waits (runs : bool)
| Goes_on
| Went_past (then_at : stage)
| Over (called_off : bool).

Definition working (runs : bool) := if runs then Runs else Stands.
Definition ending (called_off : bool) := if called_off then Called_off else Ended.

Definition shown (stands : place) : run :=
  match stands with
  | Asks => asked Runs false
  | Waits runs => asked (working runs) true
  | Goes_on => asked Runs true
  | Went_past then_at => asked then_at false
  | Over called_off => asked (ending called_off) true
  end.

Inductive line :=
| The_request
| A_later_turn.

(** [row]: the row of the decision is in the queue. [came]: it was put there at
    least once. [received]: who settled the approval's continuation slot.
    [seen]: what an intake read of the request last. *)
Record state := now {
  stands : place;
  row : bool;
  came : bool;
  received : option line;
  seen : option run;
  turn_took : bool
}.
Definition fresh := now Asks false false None None false.

Inductive event :=
| It_stops
| It_leaves_it_open
| It_takes_the_decision
| It_waits_again
| It_settles_the_slot
| It_stops_naming
| It_does_other_work (runs : bool)
| It_is_over (called_off : bool)
| The_row_comes
| An_intake_reads
| The_intake_acts
| A_turn_settles_the_slot.

Section Steps.
(** [rule]: whose decision the intake holds it for. [slot_first]: the request
    settles the slot before it stops naming the approval. *)
Variable rule : option run -> owner.
Variable slot_first : bool.

Definition stand s to :=
  now to (row s) (came s) (received s) (seen s) (turn_took s).
Definition retire s :=
  now (stands s) false (came s) (received s) (seen s) (turn_took s).
Definition settle s who :=
  match received s with
  | Some _ => s
  | None => now (stands s) (row s) (came s) (Some who) (seen s) (turn_took s)
  end.

Definition step s e :=
  match e, stands s with
  | It_stops, Asks => stand s (Waits false)
  | It_leaves_it_open, Asks => stand s (Went_past Stands)
  | It_takes_the_decision, Waits _ => stand s Goes_on
  | It_waits_again, Goes_on => stand s (Waits false)
  | It_settles_the_slot, Goes_on => settle s The_request
  | It_settles_the_slot, Went_past _ => if slot_first then s else settle s The_request
  | It_stops_naming, Goes_on =>
    match slot_first, received s with
    | true, None => s
    | true, Some _ | false, _ => stand s (Went_past Runs)
    end
  | It_does_other_work runs, Waits _ => stand s (Waits runs)
  | It_does_other_work runs, Went_past (Stands | Runs) => stand s (Went_past (working runs))
  | It_is_over called_off, (Waits _ | Goes_on) => stand s (Over called_off)
  | It_is_over called_off, Went_past (Stands | Runs) =>
    stand s (Went_past (ending called_off))
  | The_row_comes, here => now here true true (received s) (seen s) (turn_took s)
  | An_intake_reads, here =>
    now here (row s) (came s) (received s) (Some (shown here)) (turn_took s)
  | The_intake_acts, here =>
    match row s, seen s with
    | true, Some one =>
      match rule (Some one), received s with
      | Not_yet, _ => s
      | Nobody, _ | A_turn, Some _ => retire s
      | A_turn, None => now here (row s) (came s) (received s) (seen s) true
      end
    | true, None | false, _ => s
    end
  | A_turn_settles_the_slot, _ => if turn_took s then settle s A_later_turn else s
  | _, _ => s
  end.
Definition run_all s evs := fold_left step evs s.
End Steps.

(** What every reachable state keeps. The reading of an intake can be old, and
    it is still right: only a request that is past the approval, or over, has
    been read as one that leaves the decision to a turn. *)
Definition one_taker s :=
  match received s, turn_took s with
  | Some The_request, true | Some A_later_turn, false => false
  | Some The_request, false | Some A_later_turn, true | None, _ => true
  end.
Definition no_turn_before_it_is_past s :=
  match stands s with
  | Asks | Waits _ | Goes_on | Over true => negb (turn_took s)
  | Went_past _ | Over false => true
  end.
Definition old_readings_hold s :=
  match seen s with
  | None => true
  | Some one =>
    match whose (Some one), stands s with
    | Not_yet, _ | A_turn, (Went_past _ | Over false) | Nobody, Over true => true
    | A_turn, (Asks | Waits _ | Goes_on | Over true)
    | Nobody, (Asks | Waits _ | Goes_on | Went_past _ | Over false) => false
    end
  end.
Definition row_stays s :=
  match stands s, received s with
  | Over true, _ | _, Some _ => true
  | (Asks | Waits _ | Goes_on | Went_past _ | Over false), None => negb (came s) || row s
  end.
Definition sound s :=
  one_taker s && no_turn_before_it_is_past s && old_readings_hold s && row_stays s.

Lemma every_step_keeps s e : sound s = true -> sound (step whose true s e) = true.
Proof.
  destruct s as [stands row came received seen turn_took].
  destruct stands as [|[|]| |[| | |]|[|]], received as [[|]|], turn_took;
    try (cbn; discriminate);
    destruct seen as [[[| | |] [|]]|]; try (cbn; discriminate);
    destruct row, came; try (cbn; discriminate);
    destruct e as [| | | | | |runs|called_off| | | |];
    try destruct runs; try destruct called_off; cbn; trivial.
Qed.

Lemma always_sound evs s : sound s = true -> sound (run_all whose true s evs) = true.
Proof.
  revert s. induction evs as [|e rest IH]; intros s Sound; [exact Sound|].
  exact (IH _ (every_step_keeps _ e Sound)).
Qed.

(** A decision has one taker, however often its row comes, whenever an intake
    read the request, and however the request ends. No turn takes what the
    request received, or what it can still receive. *)
Theorem a_decision_has_one_taker evs :
  let s := run_all whose true fresh evs in
  (received s = Some The_request -> turn_took s = false) /\
  match stands s with
  | Asks | Waits _ | Goes_on | Over true => turn_took s = false
  | Went_past _ | Over false => True
  end.
Proof.
  cbv zeta. pose proof (always_sound evs fresh eq_refl) as Sound. revert Sound.
  generalize (run_all whose true fresh evs) as s.
  intros [stands row came received seen turn_took]. unfold sound. cbn.
  rewrite !andb_true_iff. intros [[[One Before] _] _]. split.
  - intros ->. now destruct turn_took.
  - destruct stands as [|waits| |then_at|[|]]; trivial; now apply negb_true_iff.
Qed.

(** No decision is lost. Its row stays while the request runs or can still
    receive the decision. After that the next intake gives the decision to a
    turn, unless somebody received it. Only a request that is called off before
    it received the decision takes it along. *)
Theorem no_decision_is_lost evs :
  let s := run_all whose true fresh evs in
  came s = true -> received s = None ->
  match stands s with
  | Asks | Waits _ | Goes_on | Went_past Runs => row s = true
  | Went_past (Stands | Ended | Called_off) | Over false =>
    turn_took (run_all whose true s [An_intake_reads; The_intake_acts]) = true
  | Over true => True
  end.
Proof.
  cbv zeta. pose proof (always_sound evs fresh eq_refl) as Sound. revert Sound.
  generalize (run_all whose true fresh evs) as s.
  intros [stands row came received seen turn_took]. unfold sound. cbn.
  rewrite !andb_true_iff. intros [_ Stays] -> ->. unfold row_stays in Stays. cbn in Stays.
  destruct stands as [|waits| |[| | |]|[|]]; trivial; now subst row.
Qed.

(** The row comes before the request takes the decision and again after it. *)
Example an_approved_request_goes_on :
  let s := run_all whose true fresh
    [It_stops; The_row_comes; An_intake_reads; The_intake_acts; It_takes_the_decision;
     It_settles_the_slot; It_stops_naming; It_does_other_work false; The_row_comes;
     An_intake_reads; The_intake_acts] in
  received s = Some The_request /\ turn_took s = false /\ row s = false.
Proof. repeat split. Qed.

(** The request cannot go on where it stopped, so it ends with a reason. *)
Example an_ended_request_leaves_its_decision_to_a_turn :
  let s := run_all whose true fresh
    [It_stops; The_row_comes; An_intake_reads; The_intake_acts; It_does_other_work true;
     It_is_over false; An_intake_reads; The_intake_acts; A_turn_settles_the_slot;
     An_intake_reads; The_intake_acts] in
  received s = Some A_later_turn /\ row s = false.
Proof. repeat split. Qed.

(** An intake that retires the row because a request names the approval loses
    the decision when that request ends. *)
Example a_row_retired_too_early_is_lost :
  let for_the_request by_request :=
    match by_request with
    | Some (asked _ true) => Nobody
    | Some (asked _ false) | None => whose by_request
    end in
  let s := run_all for_the_request true fresh
    [It_stops; The_row_comes; An_intake_reads; The_intake_acts; It_is_over false;
     An_intake_reads; The_intake_acts] in
  received s = None /\ row s = false /\ turn_took s = false.
Proof. repeat split. Qed.

(** An intake that takes every row gives the decision to a turn as well. *)
Example a_row_for_anybody_reaches_two_lines :
  let s := run_all (fun _ => A_turn) true fresh
    [It_stops; The_row_comes; An_intake_reads; The_intake_acts; It_takes_the_decision;
     It_settles_the_slot] in
  received s = Some The_request /\ turn_took s = true.
Proof. split; reflexivity. Qed.

(** So does a request that stops naming the approval before the slot is settled. *)
Example a_name_dropped_first_reaches_two_lines :
  let s := run_all whose false fresh
    [It_stops; The_row_comes; It_takes_the_decision; It_stops_naming;
     It_does_other_work false; An_intake_reads; The_intake_acts; It_settles_the_slot] in
  received s = Some The_request /\ turn_took s = true.
Proof. split; reflexivity. Qed.
End Decision_line.

(** Which queue rows open one autonomous turn together, and where that turn
    speaks. The Gate lets a reviewed call through only on the route where its
    approval was asked ([Keeper_gate.decide_review]), so the turn that takes
    the decision has to run there. *)
Module Turn_rows.
Section Rows.
Context {Channel : Type}.
(** [same_talk]: one conversation, whoever wrote. [same_route]: the same person
    and message to answer as well. *)
Variables same_talk same_route : Channel -> Channel -> bool.

(** What a channel is to a turn of this Keeper. [Nowhere]: no turn can speak
    there. [Home]: the lane of the Keeper itself, where a turn without a
    conversation runs. [Apart]: a conversation whose news opens a turn of it
    alone. [Shared]: any other conversation. *)
Inductive place :=
| Nowhere
| Home
| Apart
| Shared.
Variable place_of : Channel -> place.

(** A row by what it brings: news and where it came from, the decision of an
    approval and where its call was asked, the result of a fork, or a schedule
    and where its result goes. *)
Inductive row :=
| News (from : option Channel)
| Decision (asked : Channel)
| Fork (asked : option Channel)
| Due (deliver : option Channel).

Inductive scope :=
| General_sources
| Routed_attention
| Conversation_attention (c : Channel)
| Conversation_approval (c : Channel)
| Fork_delivery
| Unrouted_scheduled_work
| Scheduled_delivery (c : Channel).

Definition scope_of (r : row) : scope :=
  match r with
  | News None => General_sources
  | News (Some c) =>
    match place_of c with
    | Apart => Conversation_attention c
    | Nowhere | Home | Shared => Routed_attention
    end
  | Decision c =>
    match place_of c with
    | Apart | Shared => Conversation_approval c
    | Nowhere | Home => Routed_attention
    end
  | Fork _ => Fork_delivery
  | Due None => Unrouted_scheduled_work
  | Due (Some c) => Scheduled_delivery c
  end.

(** The scope of a turn once it takes one more row. [None]: the row waits for
    a turn of its own. *)
Definition merge (turn next : scope) : option scope :=
  match turn, next with
  | General_sources, General_sources => Some General_sources
  | General_sources, Routed_attention | Routed_attention, (General_sources | Routed_attention) =>
    Some Routed_attention
  | General_sources, Unrouted_scheduled_work
  | Unrouted_scheduled_work, (General_sources | Unrouted_scheduled_work) =>
    Some Unrouted_scheduled_work
  | Conversation_attention a, Conversation_attention b => if same_talk a b then Some turn else None
  | Conversation_approval a, Conversation_approval b
  | Scheduled_delivery a, Scheduled_delivery b => if same_route a b then Some turn else None
  | (General_sources | Routed_attention | Unrouted_scheduled_work),
    (Conversation_attention _ | Conversation_approval _ | Fork_delivery | Scheduled_delivery _)
  | Routed_attention, Unrouted_scheduled_work | Unrouted_scheduled_work, Routed_attention
  | Conversation_attention _,
    (General_sources | Routed_attention | Conversation_approval _ | Fork_delivery
     | Unrouted_scheduled_work | Scheduled_delivery _)
  | Conversation_approval _,
    (General_sources | Routed_attention | Conversation_attention _ | Fork_delivery
     | Unrouted_scheduled_work | Scheduled_delivery _)
  | Fork_delivery, _
  | Scheduled_delivery _,
    (General_sources | Routed_attention | Conversation_attention _ | Conversation_approval _
     | Fork_delivery | Unrouted_scheduled_work) => None
  end.

(** The conversation of a turn, by where each row can be answered, the newest
    first: the one that every row names. *)
Definition conversation (places : list (option Channel)) : option Channel :=
  match places with
  | Some newest :: older =>
    if forallb (fun place => match place with
                             | Some c => same_talk c newest
                             | None => false
                             end) older
    then Some newest else None
  | None :: _ | [] => None
  end.

Definition answered_at (r : row) : option Channel :=
  match r with
  | News (Some c) | Decision c | Fork (Some c) | Due (Some c) =>
    match place_of c with
    | Nowhere => None
    | Home | Apart | Shared => Some c
    end
  | News None | Fork None | Due None => None
  end.

(** [runs_on home rows route]: the turn of these rows can run on [route]. In a
    conversation it is the place of one of the rows, not always the newest: the
    turn names the writer that no post of it may reach. *)
Definition runs_on (home : Channel) (rows : list row) (route : Channel) : Prop :=
  match conversation (rev (map answered_at rows)) with
  | Some _ => In (Some route) (map answered_at rows)
  | None => route = home
  end.

(** The rows of one turn, however many of the queue it passes over. *)
Inductive joined : list row -> scope -> Prop :=
| First r : joined [r] (scope_of r)
| Next rows turn r both :
  joined rows turn -> merge turn (scope_of r) = Some both -> joined (rows ++ [r]) both.

Section Routes.
Variable home : Channel.
Hypothesis route_self : forall c, place_of c <> Nowhere -> same_route c c = true.
Hypothesis route_sym : forall a b, same_route a b = true -> same_route b a = true.
Hypothesis route_trans : forall a b c,
  same_route a b = true -> same_route b c = true -> same_route a c = true.
Hypothesis route_talks : forall a b, same_route a b = true -> same_talk a b = true.
Hypothesis talk_sym : forall a b, same_talk a b = true -> same_talk b a = true.
Hypothesis talk_trans : forall a b c,
  same_talk a b = true -> same_talk b c = true -> same_talk a c = true.
(** The Keeper's own lane has one route. *)
Hypothesis home_is : forall c, place_of c = Home -> same_route c home = true.
Hypothesis home_route : forall c, same_talk c home = true -> same_route c home = true.

Definition fits (turn : scope) (r : row) : Prop :=
  match turn, r with
  | Conversation_approval a, Decision c => place_of c <> Nowhere /\ same_route a c = true
  | Conversation_approval _, (News _ | Fork _ | Due _) => False
  | (General_sources | Routed_attention | Unrouted_scheduled_work), Decision c =>
    place_of c = Nowhere \/ place_of c = Home
  | (Conversation_attention _ | Fork_delivery | Scheduled_delivery _), Decision _ => False
  | (General_sources | Routed_attention | Unrouted_scheduled_work
     | Conversation_attention _ | Fork_delivery | Scheduled_delivery _),
    (News _ | Fork _ | Due _) => True
  end.

Lemma a_row_fits_its_scope r : fits (scope_of r) r.
Proof.
  destruct r as [[c|]|c|[c|]|[c|]]; simpl; trivial.
  - now destruct (place_of c).
  - pose proof (route_self c) as Self.
    destruct (place_of c) eqn:Place; simpl; auto;
      (split; [congruence|apply Self; discriminate]).
Qed.

Lemma a_turn_keeps_its_rows turn next both r :
  merge turn next = Some both ->
  (fits turn r -> fits both r) /\ (fits next r -> fits both r).
Proof.
  destruct turn, next; simpl; try discriminate;
    try (destruct (same_talk _ _); [|discriminate]);
    try (destruct (same_route _ _) eqn:Same; [|discriminate]);
    injection 1 as <-; split; destruct r; simpl; trivial;
    try (intros []; fail).
  intros [Named Next]. split; [exact Named|]. exact (route_trans _ _ _ Same Next).
Qed.

Lemma every_row_fits rows turn : joined rows turn -> Forall (fits turn) rows.
Proof.
  induction 1 as [r | rows turn r both _ Fit Both].
  - constructor; [apply a_row_fits_its_scope|constructor].
  - apply Forall_app. split.
    + eapply Forall_impl; [|exact Fit].
      intros row. exact (proj1 (a_turn_keeps_its_rows _ _ _ row Both)).
    + constructor; [|constructor].
      exact (proj2 (a_turn_keeps_its_rows _ _ _ r Both) (a_row_fits_its_scope r)).
Qed.

Lemma conversation_is_named_by_all places c :
  conversation places = Some c ->
  In (Some c) places /\
  forall d, In (Some d) places -> d = c \/ same_talk d c = true.
Proof.
  destruct places as [|[newest|] older]; simpl; try discriminate.
  destruct (forallb _ older) eqn:All; [|discriminate]. injection 1 as ->.
  split; [now left|].
  intros d [Same|Older]; [injection Same as ->; now left|]. right.
  rewrite forallb_forall in All. exact (All _ Older).
Qed.

Lemma all_name_a_conversation places c :
  places <> [] ->
  (forall p, In p places -> exists d, p = Some d /\ same_route c d = true) ->
  conversation places <> None.
Proof.
  destruct places as [|first older]; [congruence|]. intros _ All.
  destruct (All first (or_introl eq_refl)) as [newest [-> New]]. simpl.
  destruct (forallb _ older) eqn:Each; [discriminate|]. exfalso.
  enough (forallb (fun place => match place with
                                | Some c => same_talk c newest
                                | None => false
                                end) older = true) by congruence.
  apply forallb_forall. intros p Of. destruct (All p (or_intror Of)) as [d [-> Old]].
  exact (route_talks _ _ (route_trans _ _ _ (route_sym _ _ Old) New)).
Qed.

Lemma an_answered_row rows place :
  In place (rev (map answered_at rows)) <-> exists r, answered_at r = place /\ In r rows.
Proof. rewrite <- in_rev. apply in_map_iff. Qed.

(** A turn runs on the route of every decision that it takes, whatever else it
    takes: the Gate can let the approved call through there. *)
Theorem a_decision_is_good_in_its_turn rows turn c route :
  joined rows turn -> In (Decision c) rows -> place_of c <> Nowhere ->
  runs_on home rows route -> same_route c route = true.
Proof.
  intros Joined Taken Named Runs.
  pose proof (proj1 (Forall_forall _ _) (every_row_fits _ _ Joined)) as Fit.
  assert (In (Some c) (rev (map answered_at rows))) as Asked.
  { apply an_answered_row. exists (Decision c). split; [|exact Taken].
    simpl. destruct (place_of c); [congruence|reflexivity..]. }
  pose proof (Fit _ Taken) as Mine.
  assert (match conversation (rev (map answered_at rows)) with
          | Some _ => In (Some route) (rev (map answered_at rows))
          | None => route = home
          end) as Goes.
  { unfold runs_on in Runs. destruct (conversation _); [now rewrite <- in_rev|exact Runs]. }
  assert (place_of c = Home \/
    forall p, In p (rev (map answered_at rows)) -> exists d, p = Some d /\ same_route c d = true)
    as [At_home|All].
  { destruct turn; simpl in Mine; try contradiction; try (left; now destruct Mine).
    right. destruct Mine as [_ Mine]. intros p Of. apply an_answered_row in Of.
    destruct Of as [r [<- Of]]. pose proof (Fit _ Of) as Its.
    destruct r as [|d| |]; simpl in Its; try contradiction. destruct Its as [Known Its].
    exists d. split; [|exact (route_trans _ _ _ (route_sym _ _ Mine) Its)].
    simpl. destruct (place_of d); [congruence|reflexivity..]. }
  - pose proof (home_is _ At_home) as Lane.
    destruct (conversation _) as [talk|] eqn:Talk; [|now rewrite Goes].
    destruct (conversation_is_named_by_all _ _ Talk) as [_ Same].
    pose proof (route_talks _ _ (route_self c Named)) as Self.
    assert (same_talk route c = true) as Near.
    { destruct (Same _ Asked) as [->|Mine_too], (Same _ Goes) as [->|Its_too];
        [exact Self|exact Its_too|now apply talk_sym|].
      exact (talk_trans _ _ _ Its_too (talk_sym _ _ Mine_too)). }
    apply (route_trans _ home); [exact Lane|]. apply route_sym, home_route.
    apply (talk_trans _ c); [exact Near|now apply route_talks].
  - destruct (conversation _) as [talk|] eqn:Talk.
    + destruct (All _ Goes) as [d [Is Same]]. injection Is as ->. exact Same.
    + exfalso. revert Talk. apply (all_name_a_conversation _ c); [|exact All].
      intros None. rewrite None in Asked. exact Asked.
Qed.
End Routes.
End Rows.

(** With the Keeper's own lane as [0]: a turn that took other news with an
    approval asked in the shared conversation [1] ran at home, where the
    approved call was refused and asked again. Such a decision now waits for a
    turn of its own, and one asked at home still joins. *)
Example an_approval_in_a_mixed_turn_was_not_good_there :
  let place_of c := if Nat.eqb 0 c then Home else Shared in
  let runs := runs_on Nat.eqb place_of 0 in
  let scope := scope_of place_of in
  runs [News None; Decision 1] 0 /\
  merge Nat.eqb Nat.eqb (scope (News None)) (scope (Decision 1)) = None /\
  merge Nat.eqb Nat.eqb (scope (News None)) (scope (Decision 0)) = Some Routed_attention.
Proof. repeat split. Qed.
End Turn_rows.

(** ** 2d. Backlog non-preemption model *)

Inductive kbp_lane : Type :=
| Kbp_none
| Kbp_direct
| Kbp_sched.

Record kbp_switches : Type := mk_kbp_switches {
  ksw_direct_to_sched : bool;
  ksw_successor : bool;
  ksw_receipt_row : bool
}.

Definition kbp_clean_switches : kbp_switches :=
  mk_kbp_switches false false false.

Record kbp_state : Type := mk_kbp_state {
  kbp_chat_left : nat;
  kbp_sched_left : nat;
  kbp_sched_pending : bool;
  kbp_chat_queued : bool;
  kbp_reserved : bool;
  kbp_cur_lane : kbp_lane;
  kbp_at_boundary : bool;
  kbp_later_chat : bool;
  kbp_addressed_total : nat;
  kbp_successor : bool;
  kbp_successor_total : nat;
  kbp_receipt_row : bool;
  kbp_rows_total : nat;
  kbp_turns_started : nat
}.

Definition init_kbp_state (chat_calls sched_calls : nat) : kbp_state :=
  mk_kbp_state chat_calls sched_calls true true false Kbp_none false false 0 false 0 false 0 0.

Inductive kbp_step (chat_calls sched_calls : nat) (sw : kbp_switches) : kbp_state -> kbp_state -> Prop :=
| Kbp_address : forall s,
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         true (kbp_reserved s) (kbp_cur_lane s) (kbp_at_boundary s)
         true (S (kbp_addressed_total s)) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_new_occurrence : forall s,
    kbp_cur_lane s = Kbp_sched ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         (kbp_chat_queued s) (kbp_reserved s) Kbp_sched (kbp_at_boundary s)
         (kbp_later_chat s) (kbp_addressed_total s) true (S (kbp_successor_total s))
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_pulse_row : forall s,
    kbp_cur_lane s <> Kbp_none ->
    kbp_receipt_row s = false ->
    kbp_rows_total s < (chat_calls - kbp_chat_left s) + (sched_calls - kbp_sched_left s) ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         (kbp_chat_queued s) (kbp_reserved s) (kbp_cur_lane s) (kbp_at_boundary s)
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         true (S (kbp_rows_total s)) (kbp_turns_started s))
| Kbp_start_direct : forall s,
    kbp_cur_lane s = Kbp_none ->
    kbp_chat_queued s = true ->
    kbp_reserved s = false ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         false (kbp_sched_pending s) Kbp_direct false
         false (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (S (kbp_turns_started s)))
| Kbp_start_sched : forall s,
    kbp_cur_lane s = Kbp_none ->
    kbp_sched_pending s = true ->
    (kbp_reserved s = true \/ kbp_chat_queued s = false) ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) true
         (kbp_chat_queued s) false Kbp_sched false
         (kbp_later_chat s) (kbp_addressed_total s) false (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (S (kbp_turns_started s)))
| Kbp_direct_call : forall s,
    kbp_cur_lane s = Kbp_direct ->
    kbp_at_boundary s = false ->
    kbp_chat_left s > 0 ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s - 1) (kbp_sched_left s) (kbp_sched_pending s)
         (kbp_chat_queued s) (kbp_reserved s) Kbp_direct true
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_direct_continue : forall s,
    kbp_cur_lane s = Kbp_direct ->
    kbp_at_boundary s = true ->
    kbp_later_chat s = false ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         (kbp_chat_queued s) (kbp_reserved s) Kbp_direct false
         false (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_direct_yield_later_chat : forall s,
    kbp_cur_lane s = Kbp_direct ->
    kbp_at_boundary s = true ->
    kbp_later_chat s = true ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         true (kbp_reserved s) Kbp_none false
         false (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_direct_complete : forall s,
    kbp_cur_lane s = Kbp_direct ->
    kbp_at_boundary s = false ->
    kbp_chat_left s = 0 ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state 0 (kbp_sched_left s) (kbp_sched_pending s)
         (kbp_chat_queued s) (kbp_reserved s) Kbp_none false
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_sched_call : forall s,
    kbp_cur_lane s = Kbp_sched ->
    kbp_at_boundary s = false ->
    kbp_sched_left s > 0 ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s - 1) (kbp_sched_pending s)
         (kbp_chat_queued s) (kbp_reserved s) Kbp_sched true
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_sched_continue : forall s,
    kbp_cur_lane s = Kbp_sched ->
    kbp_at_boundary s = true ->
    kbp_chat_queued s = false ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         false (kbp_reserved s) Kbp_sched false
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_sched_yield_chat : forall s,
    kbp_cur_lane s = Kbp_sched ->
    kbp_at_boundary s = true ->
    kbp_chat_queued s = true ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         true (kbp_reserved s) Kbp_none false
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_sched_complete : forall s,
    kbp_cur_lane s = Kbp_sched ->
    kbp_at_boundary s = false ->
    kbp_sched_left s = 0 ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) 0 false
         (kbp_chat_queued s) (kbp_reserved s) Kbp_none false
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         false (kbp_rows_total s) (kbp_turns_started s))
| Kbp_direct_yield_schedule : forall s,
    ksw_direct_to_sched sw = true ->
    kbp_cur_lane s = Kbp_direct ->
    kbp_at_boundary s = true ->
    kbp_sched_pending s = true ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) true
         true true Kbp_none false
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_sched_yield_successor : forall s,
    ksw_successor sw = true ->
    kbp_cur_lane s = Kbp_sched ->
    kbp_at_boundary s = true ->
    kbp_successor s = true ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         (kbp_chat_queued s) true Kbp_none false
         (kbp_later_chat s) (kbp_addressed_total s) false (kbp_successor_total s)
         (kbp_receipt_row s) (kbp_rows_total s) (kbp_turns_started s))
| Kbp_yield_receipt_row : forall s,
    ksw_receipt_row sw = true ->
    kbp_cur_lane s = Kbp_sched ->
    kbp_at_boundary s = true ->
    kbp_receipt_row s = true ->
    kbp_step chat_calls sched_calls sw s
      (mk_kbp_state (kbp_chat_left s) (kbp_sched_left s) (kbp_sched_pending s)
         (kbp_chat_queued s) (kbp_reserved s) Kbp_none false
         (kbp_later_chat s) (kbp_addressed_total s) (kbp_successor s) (kbp_successor_total s)
         true (kbp_rows_total s) (kbp_turns_started s))
| Kbp_done_stutter : forall s,
    kbp_chat_left s = 0 ->
    kbp_sched_pending s = false ->
    kbp_chat_queued s = false ->
    kbp_cur_lane s = Kbp_none ->
    kbp_step chat_calls sched_calls sw s s.

Inductive kbp_reachable (cc sc : nat) (sw : kbp_switches) : kbp_state -> kbp_state -> Prop :=
| Kbp_refl : forall s, kbp_reachable cc sc sw s s
| Kbp_trans : forall s1 s2 s3,
    kbp_reachable cc sc sw s1 s2 ->
    kbp_step cc sc sw s2 s3 ->
    kbp_reachable cc sc sw s1 s3.

Definition kbp_sched_ready_b (s : kbp_state) : nat :=
  if andb (kbp_sched_pending s)
          (orb (kbp_reserved s)
               (andb (match kbp_cur_lane s with Kbp_sched => false | _ => true end)
                     (negb (kbp_chat_queued s))))
  then 1 else 0.

Definition kbp_b2n (b : bool) : nat := if b then 1 else 0.

Theorem kbp_rows_from_calls_and_turns_follow_outside_causes :
  forall chat_calls sched_calls s,
    chat_calls >= 1 ->
    sched_calls >= 1 ->
    kbp_reachable chat_calls sched_calls kbp_clean_switches
      (init_kbp_state chat_calls sched_calls) s ->
    kbp_rows_total s <= (chat_calls - kbp_chat_left s) + (sched_calls - kbp_sched_left s) /\
    kbp_turns_started s <= 2 + 2 * kbp_addressed_total s.
Proof.
  intros chat_calls sched_calls s Hcc Hsc Hreach.
  assert (Hinv :
    kbp_chat_left s <= chat_calls /\
    kbp_sched_left s <= sched_calls /\
    kbp_rows_total s <= (chat_calls - kbp_chat_left s) + (sched_calls - kbp_sched_left s) /\
    (kbp_later_chat s = true -> kbp_chat_queued s = true) /\
    (kbp_cur_lane s = Kbp_sched -> kbp_reserved s = false) /\
    exists d_turns s_turns,
      kbp_turns_started s = d_turns + s_turns /\
      d_turns + kbp_b2n (kbp_chat_queued s) <= 1 + kbp_addressed_total s /\
      s_turns + kbp_sched_ready_b s <= d_turns).
  { remember (init_kbp_state chat_calls sched_calls) as s0 eqn:Hs0.
    induction Hreach as [s0' | s1 s2 s3 Hreach IH Hstep]; subst.
    - unfold init_kbp_state, kbp_b2n, kbp_sched_ready_b; simpl.
      split; [lia | split; [lia | split; [lia | split; [intro Hc; discriminate | split; [intro Hc; discriminate |]]]]].
      exists 0, 0; repeat split; lia.
    - destruct (IH eq_refl) as [Hcl [Hsl [Hrows [Hlc [Hsres [dt [st [Hsum [Hdt Hst]]]]]]]]].
      inversion Hstep; subst; unfold kbp_clean_switches in *; simpl in *;
        try discriminate.
      + split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [intros _; reflexivity | split; [exact Hsres |]]]]].
        exists dt, st; split; [exact Hsum | split].
        * unfold kbp_b2n in *; destruct (kbp_chat_queued s2); lia.
        * unfold kbp_sched_ready_b in *; simpl in *.
          destruct (kbp_sched_pending s2), (kbp_reserved s2), (kbp_cur_lane s2), (kbp_chat_queued s2); simpl in *; lia.
      + split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [exact Hlc | split; [intros _; exact (Hsres H) |]]]]].
        exists dt, st; split; [exact Hsum | split; [exact Hdt |]].
        unfold kbp_sched_ready_b in *; rewrite H in Hst; simpl in *; exact Hst.
      + split; [exact Hcl | split; [exact Hsl | split; [lia | split; [exact Hlc | split; [exact Hsres |]]]]].
        exists dt, st; exact (conj Hsum (conj Hdt Hst)).
      + split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [intro Hc; discriminate | split; [intro Hc; discriminate |]]]]].
        exists (S dt), st; split; [lia | split].
        * unfold kbp_b2n in *; rewrite H0 in Hdt; simpl in *; lia.
        * unfold kbp_sched_ready_b in *; simpl in *.
          destruct (kbp_sched_pending s2), (kbp_reserved s2), (kbp_cur_lane s2), (kbp_chat_queued s2); simpl in *; lia.
      + split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [exact Hlc | split; [intros _; reflexivity |]]]]].
        exists dt, (S st); split; [lia | split; [exact Hdt |]].
        unfold kbp_sched_ready_b in *; rewrite H, H0 in Hst; simpl in *.
        destruct H1 as [Hr | Hnq].
        * rewrite Hr in Hst; simpl in Hst; lia.
        * destruct (kbp_reserved s2); rewrite Hnq in Hst; simpl in Hst; lia.
      + split; [lia | split; [exact Hsl | split; [lia | split; [exact Hlc | split; [intro Hc; discriminate |]]]]].
        exists dt, st; split; [exact Hsum | split; [exact Hdt |]].
        unfold kbp_sched_ready_b in *; rewrite H in Hst; simpl in *; exact Hst.
      + split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [intro Hc; discriminate | split; [intro Hc; discriminate |]]]]].
        exists dt, st; split; [exact Hsum | split; [exact Hdt |]].
        unfold kbp_sched_ready_b in *; rewrite H in Hst; simpl in *; exact Hst.
      + pose proof (Hlc H1) as Hcq.
        split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [intro Hc; discriminate | split; [intro Hc; discriminate |]]]]].
        exists dt, st; split; [exact Hsum | split].
        * unfold kbp_b2n in *; rewrite Hcq in Hdt; exact Hdt.
        * unfold kbp_sched_ready_b in *; rewrite H, Hcq in Hst; simpl in *; exact Hst.
      + split; [lia | split; [exact Hsl | split; [rewrite H1 in Hrows; exact Hrows | split; [exact Hlc | split; [intro Hc; discriminate |]]]]].
        exists dt, st; split; [exact Hsum | split; [exact Hdt |]].
        unfold kbp_sched_ready_b in *; rewrite H in Hst; simpl in *; exact Hst.
      + split; [exact Hcl | split; [lia | split; [lia | split; [exact Hlc | split; [intros _; exact (Hsres H) |]]]]].
        exists dt, st; split; [exact Hsum | split; [exact Hdt |]].
        unfold kbp_sched_ready_b in *; rewrite H in Hst; simpl in *; exact Hst.
      + split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [intro Hc; rewrite (Hlc Hc) in H1; discriminate | split; [intros _; exact (Hsres H) |]]]]].
        exists dt, st; split; [exact Hsum | split].
        * unfold kbp_b2n in *; rewrite H1 in Hdt; exact Hdt.
        * unfold kbp_sched_ready_b in *; rewrite H in Hst; simpl in *; exact Hst.
      + pose proof (Hsres H) as Hrf.
        split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [intros _; reflexivity | split; [intro Hc; discriminate |]]]]].
        exists dt, st; split; [exact Hsum | split].
        * unfold kbp_b2n in *; rewrite H1 in Hdt; exact Hdt.
        * unfold kbp_sched_ready_b in *; rewrite H, H1, Hrf in *; simpl in *; exact Hst.
      + split; [exact Hcl | split; [lia | split; [rewrite H1 in Hrows; exact Hrows | split; [exact Hlc | split; [intro Hc; discriminate |]]]]].
        exists dt, st; split; [exact Hsum | split; [exact Hdt |]].
        unfold kbp_sched_ready_b in *; simpl in *; lia.
      + split; [exact Hcl | split; [exact Hsl | split; [exact Hrows | split; [exact Hlc | split; [exact Hsres |]]]]].
        exists dt, st; exact (conj Hsum (conj Hdt Hst)). }
  destruct Hinv as [_ [_ [Hrows [_ [_ [dt [st [Hsum [Hdt Hst]]]]]]]]].
  split; [exact Hrows | lia].
Qed.

Theorem bug_kbp_direct_yield_to_schedule_violates_turn_bound :
  let sw := mk_kbp_switches true false false in
  exists s_bad,
    kbp_reachable 2 2 sw (init_kbp_state 2 2) s_bad /\
    kbp_turns_started s_bad > 2 + 2 * kbp_addressed_total s_bad.
Proof.
  intro sw.
  set (s0 := init_kbp_state 2 2).
  set (s1 := mk_kbp_state 2 2 true false true Kbp_direct false false 0 false 0 false 0 1).
  set (s2 := mk_kbp_state 1 2 true false true Kbp_direct true false 0 false 0 false 0 1).
  set (s3 := mk_kbp_state 1 2 true true true Kbp_none false false 0 false 0 false 0 1).
  set (s4 := mk_kbp_state 1 2 true true false Kbp_sched false false 0 false 0 false 0 2).
  set (s5 := mk_kbp_state 1 1 true true false Kbp_sched true false 0 false 0 false 0 2).
  set (s6 := mk_kbp_state 1 1 true true false Kbp_none false false 0 false 0 false 0 2).
  set (s_bad := mk_kbp_state 1 1 true false true Kbp_direct false false 0 false 0 false 0 3).
  exists s_bad; split; [| unfold s_bad; simpl; lia].
  eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [apply Kbp_refl |] |] |] |] |] |] |].
  - exact (Kbp_start_direct 2 2 sw s0 eq_refl eq_refl eq_refl).
  - apply (Kbp_direct_call 2 2 sw s1 eq_refl eq_refl); unfold s1; simpl; lia.
  - exact (Kbp_direct_yield_schedule 2 2 sw s2 eq_refl eq_refl eq_refl eq_refl).
  - exact (Kbp_start_sched 2 2 sw s3 eq_refl eq_refl (or_introl eq_refl)).
  - apply (Kbp_sched_call 2 2 sw s4 eq_refl eq_refl); unfold s4; simpl; lia.
  - exact (Kbp_sched_yield_chat 2 2 sw s5 eq_refl eq_refl eq_refl).
  - exact (Kbp_start_direct 2 2 sw s6 eq_refl eq_refl eq_refl).
Qed.

Theorem bug_kbp_successor_yield_violates_turn_bound :
  let sw := mk_kbp_switches false true false in
  exists s_bad,
    kbp_reachable 1 2 sw (init_kbp_state 1 2) s_bad /\
    kbp_turns_started s_bad > 2 + 2 * kbp_addressed_total s_bad.
Proof.
  intro sw.
  set (s0 := init_kbp_state 1 2).
  set (s1 := mk_kbp_state 1 2 true false true Kbp_direct false false 0 false 0 false 0 1).
  set (s2 := mk_kbp_state 0 2 true false true Kbp_direct true false 0 false 0 false 0 1).
  set (s3 := mk_kbp_state 0 2 true false true Kbp_direct false false 0 false 0 false 0 1).
  set (s4 := mk_kbp_state 0 2 true false true Kbp_none false false 0 false 0 false 0 1).
  set (s5 := mk_kbp_state 0 2 true false false Kbp_sched false false 0 false 0 false 0 2).
  set (s6 := mk_kbp_state 0 2 true false false Kbp_sched false false 0 true 1 false 0 2).
  set (s7 := mk_kbp_state 0 1 true false false Kbp_sched true false 0 true 1 false 0 2).
  set (s8 := mk_kbp_state 0 1 true false true Kbp_none false false 0 false 1 false 0 2).
  set (s_bad := mk_kbp_state 0 1 true false false Kbp_sched false false 0 false 1 false 0 3).
  exists s_bad; split; [| unfold s_bad; simpl; lia].
  eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [apply Kbp_refl |] |] |] |] |] |] |] |] |].
  - exact (Kbp_start_direct 1 2 sw s0 eq_refl eq_refl eq_refl).
  - apply (Kbp_direct_call 1 2 sw s1 eq_refl eq_refl); unfold s1; simpl; lia.
  - exact (Kbp_direct_continue 1 2 sw s2 eq_refl eq_refl eq_refl).
  - exact (Kbp_direct_complete 1 2 sw s3 eq_refl eq_refl eq_refl).
  - exact (Kbp_start_sched 1 2 sw s4 eq_refl eq_refl (or_introl eq_refl)).
  - exact (Kbp_new_occurrence 1 2 sw s5 eq_refl).
  - apply (Kbp_sched_call 1 2 sw s6 eq_refl eq_refl); unfold s6; simpl; lia.
  - exact (Kbp_sched_yield_successor 1 2 sw s7 eq_refl eq_refl eq_refl eq_refl).
  - exact (Kbp_start_sched 1 2 sw s8 eq_refl eq_refl (or_introl eq_refl)).
Qed.

Theorem bug_kbp_receipt_row_yield_violates_turn_bound :
  let sw := mk_kbp_switches false false true in
  exists s_bad,
    kbp_reachable 1 2 sw (init_kbp_state 1 2) s_bad /\
    kbp_turns_started s_bad > 2 + 2 * kbp_addressed_total s_bad.
Proof.
  intro sw.
  set (s0 := init_kbp_state 1 2).
  set (s1 := mk_kbp_state 1 2 true false true Kbp_direct false false 0 false 0 false 0 1).
  set (s2 := mk_kbp_state 0 2 true false true Kbp_direct true false 0 false 0 false 0 1).
  set (s3 := mk_kbp_state 0 2 true false true Kbp_direct false false 0 false 0 false 0 1).
  set (s4 := mk_kbp_state 0 2 true false true Kbp_none false false 0 false 0 false 0 1).
  set (s5 := mk_kbp_state 0 2 true false false Kbp_sched false false 0 false 0 false 0 2).
  set (s6 := mk_kbp_state 0 1 true false false Kbp_sched true false 0 false 0 false 0 2).
  set (s7 := mk_kbp_state 0 1 true false false Kbp_sched true false 0 false 0 true 1 2).
  set (s8 := mk_kbp_state 0 1 true false false Kbp_none false false 0 false 0 true 1 2).
  set (s_bad := mk_kbp_state 0 1 true false false Kbp_sched false false 0 false 0 true 1 3).
  exists s_bad; split; [| unfold s_bad; simpl; lia].
  eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [eapply Kbp_trans; [apply Kbp_refl |] |] |] |] |] |] |] |] |].
  - exact (Kbp_start_direct 1 2 sw s0 eq_refl eq_refl eq_refl).
  - apply (Kbp_direct_call 1 2 sw s1 eq_refl eq_refl); unfold s1; simpl; lia.
  - exact (Kbp_direct_continue 1 2 sw s2 eq_refl eq_refl eq_refl).
  - exact (Kbp_direct_complete 1 2 sw s3 eq_refl eq_refl eq_refl).
  - exact (Kbp_start_sched 1 2 sw s4 eq_refl eq_refl (or_introl eq_refl)).
  - apply (Kbp_sched_call 1 2 sw s5 eq_refl eq_refl); unfold s5; simpl; lia.
  - apply (Kbp_pulse_row 1 2 sw s6 (ltac:(discriminate)) eq_refl); unfold s6; simpl; lia.
  - exact (Kbp_yield_receipt_row 1 2 sw s7 eq_refl eq_refl eq_refl eq_refl).
  - exact (Kbp_start_sched 1 2 sw s8 eq_refl eq_refl (or_intror eq_refl)).
Qed.

(** ** 2e. Keeper reaction-queue wake and age-bound model *)

Inductive krq_kind : Type :=
| Krq_now
| Krq_at_tick
| Krq_carry.

Inductive krq_cycle : Type :=
| Krq_sleeping
| Krq_running.

Inductive krq_cause : Type :=
| Kcause_idle
| Kcause_raised
| Kcause_periodic
| Kcause_none.

Record krq_entry : Type := mk_krq_entry {
  ke_id : nat;
  ke_kind : krq_kind;
  ke_source : nat;
  ke_arrived : nat;
  ke_raised : bool
}.

Record krq_state : Type := mk_krq_state {
  krq_now : nat;
  krq_waiting : list krq_entry;
  krq_enqueued_total : nat;
  krq_claimed_total : nat;
  krq_wake : bool;
  krq_cur_cycle : krq_cycle;
  krq_turn_started : nat;
  krq_turn_periodic : bool;
  krq_turn_cause : krq_cause;
  krq_last_periodic : nat;
  krq_interval : nat
}.

Definition krq_periodic_due_b (s : krq_state) : bool :=
  Nat.leb (krq_interval s) (krq_now s - krq_last_periodic s).

Definition krq_any_raised_b (es : list krq_entry) : bool :=
  existsb ke_raised es.

Definition krq_any_unraised_at_tick_b (es : list krq_entry) : bool :=
  existsb (fun e =>
    match ke_kind e with
    | Krq_at_tick => negb (ke_raised e)
    | _ => false
    end) es.

Definition krq_raise_at_tick_entries (es : list krq_entry) : list krq_entry :=
  map (fun e =>
    mk_krq_entry (ke_id e) (ke_kind e) (ke_source e) (ke_arrived e)
      (orb (ke_raised e)
           (match ke_kind e with Krq_at_tick => true | _ => false end))) es.

Definition krq_compute_cause (s : krq_state) : krq_cause :=
  if krq_any_raised_b (krq_waiting s) then Kcause_raised
  else if krq_periodic_due_b s then Kcause_periodic
  else Kcause_none.

Definition init_krq_state (iv0 : nat) : krq_state :=
  mk_krq_state 0 [] 0 0 false Krq_sleeping 0 false Kcause_idle 0 iv0.

Inductive krq_step (period turn_bound : nat) : krq_state -> krq_state -> Prop :=
| Krq_enqueue : forall s knd src,
    krq_step period turn_bound s
      (mk_krq_state (krq_now s)
         (mk_krq_entry (S (krq_enqueued_total s)) knd src (krq_now s)
            (match knd with Krq_now => true | _ => false end)
          :: krq_waiting s)
         (S (krq_enqueued_total s))
         (krq_claimed_total s)
         (orb (krq_wake s) (match knd with Krq_now => true | _ => false end))
         (krq_cur_cycle s) (krq_turn_started s) (krq_turn_periodic s)
         (krq_turn_cause s) (krq_last_periodic s) (krq_interval s))
| Krq_boundary : forall s,
    ~ (krq_cur_cycle s = Krq_sleeping /\
       (krq_wake s = true \/ krq_periodic_due_b s = true)) ->
    ~ (krq_cur_cycle s = Krq_running /\
       krq_now s - krq_turn_started s >= turn_bound) ->
    krq_step period turn_bound s
      (mk_krq_state (S (krq_now s))
         (krq_raise_at_tick_entries (krq_waiting s))
         (krq_enqueued_total s) (krq_claimed_total s)
         (orb (krq_wake s) (krq_any_unraised_at_tick_b (krq_waiting s)))
         (krq_cur_cycle s) (krq_turn_started s) (krq_turn_periodic s)
         (krq_turn_cause s) (krq_last_periodic s) (krq_interval s))
| Krq_cycle_start_noop : forall s iv_new,
    krq_cur_cycle s = Krq_sleeping ->
    (krq_wake s = true \/ krq_periodic_due_b s = true) ->
    krq_compute_cause s = Kcause_none ->
    1 <= iv_new -> iv_new <= period ->
    krq_step period turn_bound s
      (mk_krq_state (krq_now s) (krq_waiting s) (krq_enqueued_total s)
         (krq_claimed_total s) false Krq_sleeping
         (krq_turn_started s) (krq_turn_periodic s) (krq_turn_cause s)
         (krq_last_periodic s) iv_new)
| Krq_cycle_start_open : forall s,
    krq_cur_cycle s = Krq_sleeping ->
    (krq_wake s = true \/ krq_periodic_due_b s = true) ->
    krq_compute_cause s <> Kcause_none ->
    krq_step period turn_bound s
      (mk_krq_state (krq_now s) [] (krq_enqueued_total s)
         (krq_claimed_total s + length (krq_waiting s))
         false Krq_running (krq_now s) (krq_periodic_due_b s)
         (krq_compute_cause s) (krq_last_periodic s) (krq_interval s))
| Krq_late_wake : forall s,
    krq_cur_cycle s = Krq_running ->
    krq_wake s = false ->
    krq_step period turn_bound s
      (mk_krq_state (krq_now s) (krq_waiting s) (krq_enqueued_total s)
         (krq_claimed_total s) true Krq_running
         (krq_turn_started s) (krq_turn_periodic s) (krq_turn_cause s)
         (krq_last_periodic s) (krq_interval s))
| Krq_turn_end : forall s iv_new,
    krq_cur_cycle s = Krq_running ->
    1 <= iv_new -> iv_new <= period ->
    krq_step period turn_bound s
      (mk_krq_state (krq_now s) (krq_waiting s) (krq_enqueued_total s)
         (krq_claimed_total s) (krq_wake s) Krq_sleeping
         (krq_turn_started s) (krq_turn_periodic s) (krq_turn_cause s)
         (if krq_turn_periodic s then krq_now s else krq_last_periodic s)
         iv_new)
| Krq_horizon : forall s,
    krq_step period turn_bound s s.

Inductive krq_reachable (period turn_bound : nat) : krq_state -> krq_state -> Prop :=
| Krq_refl : forall s, krq_reachable period turn_bound s s
| Krq_trans : forall s1 s2 s3,
    krq_reachable period turn_bound s1 s2 ->
    krq_step period turn_bound s2 s3 ->
    krq_reachable period turn_bound s1 s3.

Definition krq_safety (period turn_bound : nat) (s : krq_state) : Prop :=
  1 <= krq_interval s /\ krq_interval s <= period /\
  krq_claimed_total s + length (krq_waiting s) = krq_enqueued_total s /\
  (forall e, In e (krq_waiting s) -> ke_kind e = Krq_now ->
     krq_wake s = true \/ krq_cur_cycle s = Krq_running) /\
  (forall e, In e (krq_waiting s) -> ke_raised e = true ->
     krq_wake s = true \/ krq_cur_cycle s = Krq_running) /\
  (forall e, In e (krq_waiting s) -> ke_kind e = Krq_now ->
     krq_now s - ke_arrived e <= turn_bound) /\
  (forall e, In e (krq_waiting s) -> ke_kind e = Krq_at_tick ->
     krq_now s - ke_arrived e <= Nat.max 1 turn_bound) /\
  (forall e, In e (krq_waiting s) -> ke_kind e = Krq_carry ->
     krq_now s - ke_arrived e <= period + turn_bound) /\
  (krq_cur_cycle s = Krq_running ->
   krq_turn_cause s = Kcause_raised \/ krq_turn_cause s = Kcause_periodic).

Lemma krq_any_raised_iff :
  forall es, krq_any_raised_b es = true <-> exists e, In e es /\ ke_raised e = true.
Proof.
  intro es; unfold krq_any_raised_b; apply existsb_exists.
Qed.

Lemma krq_any_unraised_at_tick_true :
  forall es e,
    In e es -> ke_kind e = Krq_at_tick -> ke_raised e = false ->
    krq_any_unraised_at_tick_b es = true.
Proof.
  intros es e Hin Hk Hr; unfold krq_any_unraised_at_tick_b.
  apply existsb_exists; exists e; split; [exact Hin | rewrite Hk, Hr; reflexivity].
Qed.

(** What every reachable state keeps. *)
Definition krq_invariant (period turn_bound : nat) (s : krq_state) : Prop :=
  1 <= krq_interval s /\ krq_interval s <= period /\
  krq_last_periodic s <= krq_now s /\
  krq_claimed_total s + length (krq_waiting s) = krq_enqueued_total s /\
  (krq_cur_cycle s = Krq_running ->
   krq_turn_started s <= krq_now s /\
   krq_now s - krq_turn_started s <= turn_bound /\
   (krq_turn_cause s = Kcause_raised \/ krq_turn_cause s = Kcause_periodic) /\
   (forall e, In e (krq_waiting s) -> krq_turn_started s <= ke_arrived e) /\
   (forall e, In e (krq_waiting s) -> ke_raised e = true -> krq_wake s = true)) /\
  (forall e, In e (krq_waiting s) ->
     ke_arrived e <= krq_now s /\
     krq_last_periodic s <= ke_arrived e + turn_bound /\
     krq_now s - ke_arrived e <= period + turn_bound /\
     (ke_kind e = Krq_now -> ke_raised e = true) /\
     (ke_raised e = true -> krq_wake s = true \/ krq_cur_cycle s = Krq_running) /\
     (ke_kind e = Krq_now -> krq_now s - ke_arrived e <= turn_bound) /\
     (ke_kind e = Krq_at_tick -> ke_raised e = false -> ke_arrived e = krq_now s) /\
     (ke_kind e = Krq_at_tick -> krq_now s - ke_arrived e <= Nat.max 1 turn_bound)).

Lemma krq_step_keeps_the_invariant :
  forall period turn_bound s2 s3,
    period >= 1 -> turn_bound >= 1 ->
    krq_invariant period turn_bound s2 ->
    krq_step period turn_bound s2 s3 ->
    krq_invariant period turn_bound s3.
Proof.
  intros period turn_bound s2 s3 Hper Htb [Hi1 [Hi2 [Hlp [Hcons [Hrun Hwait]]]]] Hstep.
  unfold krq_invariant.
  inversion Hstep; subst; cbn - [Nat.sub Nat.max] in *.
  + split; [exact Hi1 | split; [exact Hi2 | split; [exact Hlp | split; [lia | split]]]].
    * intro Hr; destruct (Hrun Hr) as [Hts [Hdur [Hcause [Harr Hrw]]]].
      split; [exact Hts | split; [exact Hdur | split; [exact Hcause | split]]].
      -- intros e [Heq | Hin]; [subst e; simpl; exact Hts | exact (Harr e Hin)].
      -- intros e [Heq | Hin] Hre.
         ++ subst e; simpl in *; destruct knd; try discriminate; apply orb_true_r.
         ++ rewrite (Hrw e Hin Hre); reflexivity.
    * intros e [Heq | Hin].
      -- subst e; cbn - [Nat.sub Nat.max].
         split; [lia | split; [lia | split; [lia | split]]].
         ++ intro Hk; subst knd; reflexivity.
         ++ split.
            ** intro Hr; left; destruct knd; try discriminate; apply orb_true_r.
            ** split; [intros _; lia | split; [intros _ _; reflexivity | intros _; pose proof (Nat.le_max_l 1 turn_bound); lia]].
      -- destruct (Hwait e Hin) as [Ha [Hle [Hca [Hnr [Hrr [Hna [Hatu Hatb]]]]]]].
         split; [exact Ha | split; [exact Hle | split; [exact Hca | split; [exact Hnr | split]]]].
         ++ intro Hr; destruct (Hrr Hr) as [Hw | Hc]; [left; rewrite Hw; reflexivity | right; exact Hc].
         ++ split; [exact Hna | split; [exact Hatu | exact Hatb]].
  + split; [exact Hi1 | split; [exact Hi2 | split; [lia | split]]].
    * unfold krq_raise_at_tick_entries; rewrite length_map; exact Hcons.
    * split.
      -- intro Hr; destruct (Hrun Hr) as [Hts [Hdur [Hcause [Harr Hrw]]]].
         assert (Hlt_tb : krq_now s2 - krq_turn_started s2 < turn_bound).
         { destruct (Nat.lt_ge_cases (krq_now s2 - krq_turn_started s2) turn_bound);
             [assumption | exfalso; apply H0; split; assumption]. }
         split; [lia | split; [lia | split; [exact Hcause | split]]].
         ++ intros e Hin; unfold krq_raise_at_tick_entries in Hin; apply in_map_iff in Hin.
            destruct Hin as [e0 [Heq Hin0]]; subst e; simpl; exact (Harr e0 Hin0).
         ++ intros e Hin Hre; unfold krq_raise_at_tick_entries in Hin; apply in_map_iff in Hin.
            destruct Hin as [e0 [Heq Hin0]]; subst e; simpl in *.
            destruct (ke_raised e0) eqn:Hre0.
            ** rewrite (Hrw e0 Hin0 Hre0); reflexivity.
            ** simpl in Hre; destruct (ke_kind e0) eqn:Hk0; try discriminate.
               rewrite (krq_any_unraised_at_tick_true (krq_waiting s2) e0 Hin0 Hk0 Hre0).
               apply orb_true_r.
      -- intros e Hin; unfold krq_raise_at_tick_entries in Hin; apply in_map_iff in Hin.
         destruct Hin as [e0 [Heq Hin0]]; subst e; cbn - [Nat.sub Nat.max].
         destruct (Hwait e0 Hin0) as [Ha [Hle [Hca [Hnr [Hrr [Hna [Hatu Hatb]]]]]]].
         assert (Hcarry_next : S (krq_now s2) - ke_arrived e0 <= period + turn_bound).
         { destruct (krq_cur_cycle s2) eqn:Hcyc.
           - assert (Hnpd : krq_periodic_due_b s2 = false).
             { destruct (krq_periodic_due_b s2) eqn:Hpd; [exfalso; apply H; split; [reflexivity | right; reflexivity] | reflexivity]. }
             unfold krq_periodic_due_b in Hnpd; apply Nat.leb_gt in Hnpd; lia.
           - destruct (Hrun eq_refl) as [Hts [Hdur [_ [Harr _]]]].
             assert (Hlt_tb : krq_now s2 - krq_turn_started s2 < turn_bound).
             { destruct (Nat.lt_ge_cases (krq_now s2 - krq_turn_started s2) turn_bound);
                 [assumption | exfalso; apply H0; split; [reflexivity | assumption]]. }
             pose proof (Harr e0 Hin0); pose proof (Nat.le_max_r 1 turn_bound); lia. }
         split; [lia | split; [exact Hle | split; [exact Hcarry_next | split]]].
         ++ intro Hk; rewrite (Hnr Hk); reflexivity.
         ++ split.
            ** intro Hre; destruct (ke_raised e0) eqn:Hre0.
               --- destruct (Hrr eq_refl) as [Hw | Hc]; [left; rewrite Hw; reflexivity | right; exact Hc].
               --- simpl in Hre; destruct (ke_kind e0) eqn:Hk0; try discriminate.
                   left; rewrite (krq_any_unraised_at_tick_true (krq_waiting s2) e0 Hin0 Hk0 Hre0); apply orb_true_r.
            ** split.
               --- intro Hnow.
                   pose proof (Hrr (Hnr Hnow)) as Hown.
                   destruct (krq_cur_cycle s2) eqn:Hcyc.
                   +++ destruct Hown as [Hw | Hc]; [exfalso; apply H; split; [reflexivity | left; exact Hw] | discriminate].
                   +++ destruct (Hrun eq_refl) as [Hts [_ [_ [Harr _]]]].
                       assert (Hlt_tb : krq_now s2 - krq_turn_started s2 < turn_bound).
                       { destruct (Nat.lt_ge_cases (krq_now s2 - krq_turn_started s2) turn_bound);
                           [assumption | exfalso; apply H0; split; [reflexivity | assumption]]. }
                       pose proof (Harr e0 Hin0); pose proof (Nat.le_max_r 1 turn_bound); lia.
               --- split.
                   +++ intros Hk Hrf; rewrite Hk in Hrf; rewrite orb_true_r in Hrf; discriminate.
                   +++ intro Hk.
                       destruct (ke_raised e0) eqn:Hre0.
                       *** destruct (krq_cur_cycle s2) eqn:Hcyc.
                           ---- destruct (Hrr eq_refl) as [Hw | Hc];
                                  [exfalso; apply H; split; [reflexivity | left; exact Hw] | discriminate].
                           ---- destruct (Hrun eq_refl) as [Hts [_ [_ [Harr _]]]].
                                assert (Hlt_tb : krq_now s2 - krq_turn_started s2 < turn_bound).
                                { destruct (Nat.lt_ge_cases (krq_now s2 - krq_turn_started s2) turn_bound);
                                    [assumption | exfalso; apply H0; split; [reflexivity | assumption]]. }
                                pose proof (Harr e0 Hin0); pose proof (Nat.le_max_r 1 turn_bound); lia.
                       *** pose proof (Hatu Hk eq_refl) as Heq_now; pose proof (Nat.le_max_l 1 turn_bound); lia.
  + split; [exact H2 | split; [exact H3 | split; [exact Hlp | split; [exact Hcons | split]]]].
    * intro Hc; discriminate.
    * intros e Hin.
      destruct (Hwait e Hin) as [Ha [Hle [Hca [Hnr [Hrr [Hna [Hatu Hatb]]]]]]].
      assert (Hnre : ke_raised e = false).
      { destruct (ke_raised e) eqn:Hre; [| reflexivity].
        unfold krq_compute_cause in H1.
        assert (Har : krq_any_raised_b (krq_waiting s2) = true)
          by (apply krq_any_raised_iff; exists e; split; [exact Hin | exact Hre]).
        rewrite Har in H1; discriminate. }
      split; [exact Ha | split; [exact Hle | split; [exact Hca | split; [exact Hnr | split]]]].
      -- intro Hre; congruence.
      -- split; [exact Hna | split; [exact Hatu | exact Hatb]].
  + split; [exact Hi1 | split; [exact Hi2 | split; [exact Hlp | split; [lia | split]]]].
    * intros _; split; [lia | split; [lia | split; [| split; [intros e [] | intros e []]]]].
      unfold krq_compute_cause in H1 |- *.
      destruct (krq_any_raised_b (krq_waiting s2)); [left; reflexivity |].
      destruct (krq_periodic_due_b s2); [right; reflexivity | exfalso; exact (H1 eq_refl)].
    * intros e [].
  + split; [exact Hi1 | split; [exact Hi2 | split; [exact Hlp | split; [exact Hcons | split]]]].
    * intro Hr; destruct (Hrun H) as [Hts [Hdur [Hcause [Harr _]]]].
      split; [exact Hts | split; [exact Hdur | split; [exact Hcause | split; [exact Harr | intros _ _ _; reflexivity]]]].
    * intros e Hin; destruct (Hwait e Hin) as [Ha [Hle [Hca [Hnr [_ [Hna [Hatu Hatb]]]]]]].
      split; [exact Ha | split; [exact Hle | split; [exact Hca | split; [exact Hnr | split]]]].
      -- intros _; left; reflexivity.
      -- split; [exact Hna | split; [exact Hatu | exact Hatb]].
  + destruct (Hrun H) as [Hts [Hdur [Hcause [Harr Hrw]]]].
    split; [exact H0 | split; [exact H1 | split; [destruct (krq_turn_periodic s2); lia | split; [exact Hcons | split]]]].
    * intro Hc; discriminate.
    * intros e Hin; destruct (Hwait e Hin) as [Ha [Hle [Hca [Hnr [_ [Hna [Hatu Hatb]]]]]]].
      pose proof (Harr e Hin) as Hte.
      split; [exact Ha | split; [destruct (krq_turn_periodic s2); lia | split; [exact Hca | split; [exact Hnr | split]]]].
      -- intro Hre; left; exact (Hrw e Hin Hre).
      -- split; [exact Hna | split; [exact Hatu | exact Hatb]].
  + exact (conj Hi1 (conj Hi2 (conj Hlp (conj Hcons (conj Hrun Hwait))))).
Qed.

Lemma krq_reachable_keeps_the_invariant :
  forall period turn_bound s1 s,
    period >= 1 -> turn_bound >= 1 ->
    krq_invariant period turn_bound s1 ->
    krq_reachable period turn_bound s1 s ->
    krq_invariant period turn_bound s.
Proof.
  intros period turn_bound s1 s Hper Htb Hinv Hreach.
  induction Hreach as [|s1 s2 s3 _ IH Hstep]; [exact Hinv |].
  exact (krq_step_keeps_the_invariant _ _ _ _ Hper Htb (IH Hinv) Hstep).
Qed.

Lemma krq_the_first_state_keeps_the_invariant :
  forall period turn_bound iv0,
    1 <= iv0 -> iv0 <= period ->
    krq_invariant period turn_bound (init_krq_state iv0).
Proof.
  intros period turn_bound iv0 Hiv1 Hiv2.
  unfold krq_invariant, init_krq_state; simpl.
  split; [exact Hiv1 | split; [exact Hiv2 | split; [lia | split; [lia | split]]]].
  - intro Hc; discriminate.
  - intros e [].
Qed.

Lemma krq_the_invariant_is_safe :
  forall period turn_bound s,
    krq_invariant period turn_bound s -> krq_safety period turn_bound s.
Proof.
  intros period turn_bound s [Hi1 [Hi2 [_ [Hcons [Hrun Hwait]]]]].
  unfold krq_safety.
  split; [exact Hi1 | split; [exact Hi2 | split; [exact Hcons | split]]].
  - intros e Hin Hk; destruct (Hwait e Hin) as [_ [_ [_ [Hnr [Hrr _]]]]]; exact (Hrr (Hnr Hk)).
  - split.
    + intros e Hin Hr; destruct (Hwait e Hin) as [_ [_ [_ [_ [Hrr _]]]]]; exact (Hrr Hr).
    + split; [intros e Hin Hk; exact (proj1 (proj2 (proj2 (proj2 (proj2 (proj2 (Hwait e Hin)))))) Hk) | split].
      * intros e Hin Hk; exact (proj2 (proj2 (proj2 (proj2 (proj2 (proj2 (proj2 (Hwait e Hin))))))) Hk).
      * split.
        -- intros e Hin _; exact (proj1 (proj2 (proj2 (Hwait e Hin)))).
        -- intro Hr; exact (proj1 (proj2 (proj2 (Hrun Hr)))).
Qed.

Theorem krq_safety_invariant_unbounded :
  forall period turn_bound iv0 s,
    period >= 1 ->
    turn_bound >= 1 ->
    1 <= iv0 -> iv0 <= period ->
    krq_reachable period turn_bound (init_krq_state iv0) s ->
    krq_safety period turn_bound s.
Proof.
  intros period turn_bound iv0 s Hper Htb Hiv1 Hiv2 Hreach.
  apply krq_the_invariant_is_safe.
  exact (krq_reachable_keeps_the_invariant _ _ _ _ Hper Htb
    (krq_the_first_state_keeps_the_invariant _ _ _ Hiv1 Hiv2) Hreach).
Qed.

(** *** A server start

    The rows that were saved before a start wait from its first moment: those
    that wake at once have set the wake, and the periodic timer begins. The
    same state is reached when the rows arrive at that moment one by one, so
    every bound above holds from the start on, for any rows and for any first
    interval up to [period]. *)

Definition krq_wakes_at_once_b (knd : krq_kind) : bool :=
  match knd with
  | Krq_now => true
  | Krq_at_tick | Krq_carry => false
  end.

Fixpoint krq_rows_at_start (rows : list (krq_kind * nat)) : list krq_entry :=
  match rows with
  | [] => []
  | (knd, src) :: older =>
    mk_krq_entry (S (length older)) knd src 0 (krq_wakes_at_once_b knd)
      :: krq_rows_at_start older
  end.

Definition krq_started (rows : list (krq_kind * nat)) (first_interval : nat) : krq_state :=
  mk_krq_state 0 (krq_rows_at_start rows) (length rows) 0
    (existsb (fun row => krq_wakes_at_once_b (fst row)) rows)
    Krq_sleeping 0 false Kcause_idle 0 first_interval.

Lemma krq_a_start_is_reached :
  forall period turn_bound first_interval rows,
    krq_reachable period turn_bound (init_krq_state first_interval)
      (krq_started rows first_interval).
Proof.
  intros period turn_bound first_interval rows.
  induction rows as [|[knd src] older IH]; [apply Krq_refl |].
  eapply Krq_trans; [exact IH |].
  unfold krq_started; cbn [krq_rows_at_start length existsb fst].
  rewrite orb_comm.
  destruct knd; exact (Krq_enqueue period turn_bound (krq_started older first_interval) _ src).
Qed.

Lemma krq_reachable_after :
  forall period turn_bound s1 s2 s3,
    krq_reachable period turn_bound s1 s2 ->
    krq_reachable period turn_bound s2 s3 ->
    krq_reachable period turn_bound s1 s3.
Proof.
  intros period turn_bound s1 s2 s3 H12 H23.
  induction H23 as [|s2 s3 s4 _ IH Hstep]; [exact H12 |].
  eapply Krq_trans; [exact (IH H12) | exact Hstep].
Qed.

Theorem krq_a_start_keeps_every_bound :
  forall period turn_bound first_interval rows s,
    period >= 1 -> turn_bound >= 1 ->
    1 <= first_interval -> first_interval <= period ->
    krq_reachable period turn_bound (krq_started rows first_interval) s ->
    krq_safety period turn_bound s.
Proof.
  intros period turn_bound first_interval rows s Hper Htb H1 H2 Hreach.
  apply (krq_safety_invariant_unbounded period turn_bound first_interval s Hper Htb H1 H2).
  exact (krq_reachable_after _ _ _ _ _ (krq_a_start_is_reached _ _ _ _) Hreach).
Qed.

(** The age that a waiting row reaches at most, by how it wakes the Keeper. *)
Definition krq_age_bound (period turn_bound : nat) (knd : krq_kind) : nat :=
  match knd with
  | Krq_now => turn_bound
  | Krq_at_tick => Nat.max 1 turn_bound
  | Krq_carry => period + turn_bound
  end.

(** A start that opens no turn before its moment [held], whatever waits. The
    first turn waits like that for the Add-ons that the Keeper reads, at the
    latest until its second tick. Rows still arrive, and a tick still raises
    those that wait for it. *)
Inductive krq_held_step (held period turn_bound : nat) : krq_state -> krq_state -> Prop :=
| Krq_held_over : forall s s',
    held <= krq_now s ->
    krq_step period turn_bound s s' ->
    krq_held_step held period turn_bound s s'
| Krq_held_arrival : forall s s',
    krq_now s < held ->
    krq_step period turn_bound s s' ->
    krq_enqueued_total s' = S (krq_enqueued_total s) ->
    krq_held_step held period turn_bound s s'
| Krq_held_tick : forall s,
    krq_now s < held ->
    krq_cur_cycle s = Krq_sleeping ->
    krq_held_step held period turn_bound s
      (mk_krq_state (S (krq_now s))
         (krq_raise_at_tick_entries (krq_waiting s))
         (krq_enqueued_total s) (krq_claimed_total s)
         (orb (krq_wake s) (krq_any_unraised_at_tick_b (krq_waiting s)))
         (krq_cur_cycle s) (krq_turn_started s) (krq_turn_periodic s)
         (krq_turn_cause s) (krq_last_periodic s) (krq_interval s)).

Inductive krq_held_reachable (held period turn_bound : nat) : krq_state -> krq_state -> Prop :=
| Krq_held_refl : forall s, krq_held_reachable held period turn_bound s s
| Krq_held_trans : forall s1 s2 s3,
    krq_held_reachable held period turn_bound s1 s2 ->
    krq_held_step held period turn_bound s2 s3 ->
    krq_held_reachable held period turn_bound s1 s3.

(** The same state with each wait counted from [moment] at the earliest. No step
    reads when a row arrived, so the steps after [moment] stay steps. *)
Definition krq_entry_from (moment : nat) (e : krq_entry) : krq_entry :=
  mk_krq_entry (ke_id e) (ke_kind e) (ke_source e) (Nat.max moment (ke_arrived e))
    (ke_raised e).

Definition krq_counted_from (moment : nat) (s : krq_state) : krq_state :=
  mk_krq_state (krq_now s) (map (krq_entry_from moment) (krq_waiting s))
    (krq_enqueued_total s) (krq_claimed_total s) (krq_wake s) (krq_cur_cycle s)
    (krq_turn_started s) (krq_turn_periodic s) (krq_turn_cause s)
    (krq_last_periodic s) (krq_interval s).

Lemma krq_counted_from_the_start :
  forall s, krq_counted_from 0 s = s.
Proof.
  intros [now waiting enqueued claimed wake cycle started periodic cause last interval].
  unfold krq_counted_from; simpl; f_equal.
  induction waiting as [|e es IH]; [reflexivity |].
  simpl; rewrite IH; destruct e; reflexivity.
Qed.

Lemma krq_counting_changes_no_wake :
  forall moment es,
    krq_any_raised_b (map (krq_entry_from moment) es) = krq_any_raised_b es /\
    krq_any_unraised_at_tick_b (map (krq_entry_from moment) es)
      = krq_any_unraised_at_tick_b es /\
    krq_raise_at_tick_entries (map (krq_entry_from moment) es)
      = map (krq_entry_from moment) (krq_raise_at_tick_entries es).
Proof.
  intros moment es.
  unfold krq_any_raised_b, krq_any_unraised_at_tick_b, krq_raise_at_tick_entries.
  induction es as [|e es [Hraised [Hunraised Hraise]]]; [repeat split; reflexivity |].
  cbn [map existsb]; rewrite Hraised, Hunraised, Hraise.
  repeat split; reflexivity.
Qed.

Lemma krq_counting_changes_no_cause :
  forall moment s, krq_compute_cause (krq_counted_from moment s) = krq_compute_cause s.
Proof.
  intros moment s.
  destruct (krq_counting_changes_no_wake moment (krq_waiting s)) as [Hraised _].
  unfold krq_compute_cause; change (krq_waiting (krq_counted_from moment s))
    with (map (krq_entry_from moment) (krq_waiting s)).
  rewrite Hraised; reflexivity.
Qed.

Lemma krq_counted_step :
  forall period turn_bound moment s s',
    moment <= krq_now s ->
    krq_step period turn_bound s s' ->
    krq_step period turn_bound (krq_counted_from moment s) (krq_counted_from moment s').
Proof.
  intros period turn_bound moment s s' Hle Hstep; revert Hle.
  destruct Hstep as [s knd src | s Hrest Hrun | s iv Hc Hw Hnone Hiv1 Hiv2
    | s Hc Hw Hsome | s Hc Hw | s iv Hc Hiv1 Hiv2 | s]; intro Hle;
    pose proof (krq_counting_changes_no_cause moment s) as Hcause;
    destruct (krq_counting_changes_no_wake moment (krq_waiting s)) as [_ [Hunraised Hraise]].
  - refine (eq_rect _ (krq_step period turn_bound (krq_counted_from moment s))
      (Krq_enqueue period turn_bound (krq_counted_from moment s) knd src) _ _).
    unfold krq_counted_from, krq_entry_from; cbn - [Nat.max].
    rewrite (Nat.max_r _ _ Hle); reflexivity.
  - refine (eq_rect _ (krq_step period turn_bound (krq_counted_from moment s))
      (Krq_boundary period turn_bound (krq_counted_from moment s) Hrest Hrun) _ _).
    unfold krq_counted_from; cbn [krq_now krq_waiting krq_enqueued_total krq_claimed_total
      krq_wake krq_cur_cycle krq_turn_started krq_turn_periodic krq_turn_cause
      krq_last_periodic krq_interval].
    rewrite Hunraised, Hraise; reflexivity.
  - exact (Krq_cycle_start_noop period turn_bound (krq_counted_from moment s) iv Hc Hw
      (eq_trans Hcause Hnone) Hiv1 Hiv2).
  - refine (eq_rect _ (krq_step period turn_bound (krq_counted_from moment s))
      (Krq_cycle_start_open period turn_bound (krq_counted_from moment s) Hc Hw
        (fun none => Hsome (eq_trans (eq_sym Hcause) none))) _ _).
    rewrite Hcause; unfold krq_counted_from; cbn - [Nat.max krq_periodic_due_b krq_compute_cause].
    rewrite length_map; reflexivity.
  - exact (Krq_late_wake period turn_bound (krq_counted_from moment s) Hc Hw).
  - exact (Krq_turn_end period turn_bound (krq_counted_from moment s) iv Hc Hiv1 Hiv2).
  - exact (Krq_horizon period turn_bound (krq_counted_from moment s)).
Qed.

Lemma krq_a_held_start_keeps_the_invariant :
  forall held period turn_bound s1 s,
    period >= 1 -> turn_bound >= 1 ->
    krq_invariant period turn_bound (krq_counted_from (Nat.min held (krq_now s1)) s1) ->
    krq_held_reachable held period turn_bound s1 s ->
    krq_invariant period turn_bound (krq_counted_from (Nat.min held (krq_now s)) s).
Proof.
  intros held period turn_bound s1 s Hper Htb Hfirst Hreach.
  induction Hreach as [|s1 s2 s3 _ IH Hstep]; [exact Hfirst |].
  specialize (IH Hfirst); revert IH.
  destruct Hstep as [s s' Hover Hstep | s s' Hheld Hstep Harrival | s Hheld Hcycle]; intro IH.
  - assert (Hon : krq_now s <= krq_now s') by (destruct Hstep; simpl; lia).
    rewrite Nat.min_l in IH by lia; rewrite Nat.min_l by lia.
    exact (krq_step_keeps_the_invariant _ _ _ _ Hper Htb IH
      (krq_counted_step _ _ _ _ _ Hover Hstep)).
  - assert (Hon : krq_now s' = krq_now s)
      by (revert Harrival; destruct Hstep; simpl; intro Harrival; lia).
    rewrite Nat.min_r in IH by lia; rewrite Hon, Nat.min_r by lia.
    exact (krq_step_keeps_the_invariant _ _ _ _ Hper Htb IH
      (krq_counted_step _ _ _ _ _ (le_n _) Hstep)).
  - cbn [krq_now].
    rewrite Nat.min_r in IH by lia; rewrite Nat.min_r by lia.
    destruct IH as [Hi1 [Hi2 [Hlp [Hcons [_ Hwait]]]]].
    unfold krq_invariant; cbn - [Nat.max Nat.sub krq_raise_at_tick_entries
      krq_any_unraised_at_tick_b] in *.
    split; [exact Hi1 | split; [exact Hi2 | split; [lia | split; [| split]]]].
    + unfold krq_raise_at_tick_entries; rewrite !length_map in *; exact Hcons.
    + rewrite Hcycle; intro Hc; discriminate.
    + intros e Hin; apply in_map_iff in Hin as [e1 [Heq Hin]]; subst e.
      unfold krq_raise_at_tick_entries in Hin.
      apply in_map_iff in Hin as [e0 [Heq Hin]]; subst e1.
      destruct (Hwait _ (in_map (krq_entry_from (krq_now s)) _ _ Hin))
        as [Ha [_ [_ [Hnr [Hrr _]]]]].
      cbn - [Nat.max Nat.sub krq_any_unraised_at_tick_b] in *.
      split; [lia | split; [lia | split; [lia | split; [| split]]]].
      * intro Hk; rewrite (Hnr Hk); reflexivity.
      * intro Hre; left; destruct (ke_raised e0) eqn:Hre0.
        -- destruct (Hrr eq_refl) as [Hw | Hc]; [rewrite Hw; reflexivity | congruence].
        -- destruct (ke_kind e0) eqn:Hk0; try discriminate.
           rewrite (krq_any_unraised_at_tick_true _ e0 Hin Hk0 Hre0); apply orb_true_r.
      * split; [lia | split; [intros; lia | lia]].
Qed.

(** Rows that a start holds until [held] wait at most that much longer than
    every bound above. *)
Theorem krq_a_held_start_adds_at_most_the_hold :
  forall held period turn_bound first_interval rows s e,
    period >= 1 -> turn_bound >= 1 ->
    1 <= first_interval -> first_interval <= period ->
    krq_held_reachable held period turn_bound (krq_started rows first_interval) s ->
    In e (krq_waiting s) ->
    krq_now s - ke_arrived e <= held + krq_age_bound period turn_bound (ke_kind e).
Proof.
  intros held period turn_bound first_interval rows s e Hper Htb H1 H2 Hreach Hin.
  assert (Hstart : krq_invariant period turn_bound
    (krq_counted_from (Nat.min held (krq_now (krq_started rows first_interval)))
       (krq_started rows first_interval))).
  { change (krq_now (krq_started rows first_interval)) with 0.
    rewrite Nat.min_0_r, krq_counted_from_the_start.
    exact (krq_reachable_keeps_the_invariant _ _ _ _ Hper Htb
      (krq_the_first_state_keeps_the_invariant _ _ _ H1 H2)
      (krq_a_start_is_reached _ _ _ _)). }
  destruct (krq_a_held_start_keeps_the_invariant _ _ _ _ _ Hper Htb Hstart Hreach)
    as [_ [_ [_ [_ [_ Hwait]]]]].
  destruct (Hwait _ (in_map (krq_entry_from _) _ _ Hin))
    as [Ha [_ [Hcarry [_ [_ [Hnow [_ Htick]]]]]]].
  cbn - [Nat.max Nat.min Nat.sub] in *.
  unfold krq_age_bound; destruct (ke_kind e) eqn:Hk.
  - pose proof (Hnow eq_refl); lia.
  - pose proof (Htick eq_refl); lia.
  - lia.
Qed.

(** The hold belongs in that bound. A row that wakes at once and was saved before
    the start grows older than one running turn when the hold is longer than one. *)
Theorem bug_krq_a_start_delay_holds_waiting_rows :
  forall held period turn_bound first_interval src,
    turn_bound < held ->
    exists s e,
      krq_held_reachable held period turn_bound (krq_started [(Krq_now, src)] first_interval) s /\
      In e (krq_waiting s) /\ ke_kind e = Krq_now /\
      turn_bound < krq_now s - ke_arrived e.
Proof.
  intros held period turn_bound first_interval src Hlong.
  set (at_moment := fun moment =>
    mk_krq_state moment [mk_krq_entry 1 Krq_now src 0 true] 1 0 true
      Krq_sleeping 0 false Kcause_idle 0 first_interval).
  assert (Hheld : forall moment, moment <= held ->
    krq_held_reachable held period turn_bound (at_moment 0) (at_moment moment)).
  { induction moment as [|moment IH]; intro Hle; [apply Krq_held_refl |].
    eapply Krq_held_trans; [apply IH; lia |].
    refine (Krq_held_tick held period turn_bound (at_moment moment) _ eq_refl).
    simpl; lia. }
  exists (at_moment (S turn_bound)), (mk_krq_entry 1 Krq_now src 0 true).
  split; [apply Hheld; lia |].
  split; [left; reflexivity |].
  split; [reflexivity |].
  simpl; lia.
Qed.

Inductive krq_bug_missed_wake (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_bmw_clean : forall s s', krq_step p tb s s' -> krq_bug_missed_wake p tb s s'
| Krq_bmw_drop : forall s,
    krq_cur_cycle s = Krq_sleeping ->
    krq_wake s = true ->
    krq_any_raised_b (krq_waiting s) = true ->
    krq_bug_missed_wake p tb s
      (mk_krq_state (krq_now s) (krq_waiting s) (krq_enqueued_total s) (krq_claimed_total s)
         false Krq_sleeping (krq_turn_started s) (krq_turn_periodic s)
         (krq_turn_cause s) (krq_last_periodic s) (krq_interval s)).

Inductive krq_bug_now_waits (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_bnw_clean : forall s s', krq_step p tb s s' -> krq_bug_now_waits p tb s s'
| Krq_bnw_enq : forall s src,
    krq_bug_now_waits p tb s
      (mk_krq_state (krq_now s)
         (mk_krq_entry (S (krq_enqueued_total s)) Krq_now src (krq_now s) false :: krq_waiting s)
         (S (krq_enqueued_total s)) (krq_claimed_total s) (krq_wake s)
         (krq_cur_cycle s) (krq_turn_started s) (krq_turn_periodic s)
         (krq_turn_cause s) (krq_last_periodic s) (krq_interval s)).

Inductive krq_bug_unraised_turn (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_but_clean : forall s s', krq_step p tb s s' -> krq_bug_unraised_turn p tb s s'
| Krq_but_open : forall s,
    krq_cur_cycle s = Krq_sleeping ->
    krq_wake s = true ->
    krq_compute_cause s = Kcause_none ->
    krq_waiting s <> [] ->
    krq_bug_unraised_turn p tb s
      (mk_krq_state (krq_now s) [] (krq_enqueued_total s)
         (krq_claimed_total s + length (krq_waiting s))
         false Krq_running (krq_now s) false Kcause_none
         (krq_last_periodic s) (krq_interval s)).

Inductive krq_but_reachable (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_but_refl : forall s, krq_but_reachable p tb s s
| Krq_but_trans : forall s1 s2 s3,
    krq_but_reachable p tb s1 s2 ->
    krq_bug_unraised_turn p tb s2 s3 ->
    krq_but_reachable p tb s1 s3.

Theorem bug_krq_missed_wake_and_now_waits_and_unraised_turn :
  (exists s1 s_bad,
     krq_bug_missed_wake 3 1 (init_krq_state 3) s1 /\
     krq_bug_missed_wake 3 1 s1 s_bad /\
     ~ krq_safety 3 1 s_bad) /\
  (exists s_bad,
     krq_bug_now_waits 3 1 (init_krq_state 3) s_bad /\
     ~ krq_safety 3 1 s_bad) /\
  (exists s_bad,
     krq_but_reachable 3 1 (init_krq_state 3) s_bad /\
     ~ krq_safety 3 1 s_bad).
Proof.
  split; [| split].
  - set (s1 := mk_krq_state 0 [mk_krq_entry 1 Krq_now 1 0 true] 1 0 true Krq_sleeping 0 false Kcause_idle 0 3).
    set (s_bad := mk_krq_state 0 [mk_krq_entry 1 Krq_now 1 0 true] 1 0 false Krq_sleeping 0 false Kcause_idle 0 3).
    exists s1, s_bad.
    split; [apply Krq_bmw_clean; exact (Krq_enqueue 3 1 (init_krq_state 3) Krq_now 1) |].
    split; [exact (Krq_bmw_drop 3 1 s1 eq_refl eq_refl eq_refl) |].
    unfold krq_safety, s_bad; simpl; intros [_ [_ [_ [_ [Hrr _]]]]].
    destruct (Hrr (mk_krq_entry 1 Krq_now 1 0 true) (or_introl eq_refl) eq_refl) as [Hc | Hc]; discriminate.
  - set (s_bad := mk_krq_state 0 [mk_krq_entry 1 Krq_now 1 0 false] 1 0 false Krq_sleeping 0 false Kcause_idle 0 3).
    exists s_bad; split; [exact (Krq_bnw_enq 3 1 (init_krq_state 3) 1) |].
    unfold krq_safety, s_bad; simpl; intros [_ [_ [_ [Hnr _]]]].
    destruct (Hnr (mk_krq_entry 1 Krq_now 1 0 false) (or_introl eq_refl) eq_refl) as [Hc | Hc]; discriminate.
  - set (s1 := mk_krq_state 0 [mk_krq_entry 1 Krq_now 1 0 true] 1 0 true Krq_sleeping 0 false Kcause_idle 0 3).
    set (s2 := mk_krq_state 0 [] 1 1 false Krq_running 0 false Kcause_raised 0 3).
    set (s3 := mk_krq_state 0 [mk_krq_entry 2 Krq_carry 1 0 false] 2 1 false Krq_running 0 false Kcause_raised 0 3).
    set (s4 := mk_krq_state 0 [mk_krq_entry 2 Krq_carry 1 0 false] 2 1 true Krq_running 0 false Kcause_raised 0 3).
    set (s5 := mk_krq_state 0 [mk_krq_entry 2 Krq_carry 1 0 false] 2 1 true Krq_sleeping 0 false Kcause_raised 0 3).
    set (s_bad := mk_krq_state 0 [] 2 2 false Krq_running 0 false Kcause_none 0 3).
    exists s_bad; split.
    + eapply Krq_but_trans; [eapply Krq_but_trans; [eapply Krq_but_trans; [eapply Krq_but_trans; [eapply Krq_but_trans; [eapply Krq_but_trans; [apply Krq_but_refl |] |] |] |] |] |].
      * apply Krq_but_clean; exact (Krq_enqueue 3 1 (init_krq_state 3) Krq_now 1).
      * apply Krq_but_clean; apply (Krq_cycle_start_open 3 1 s1 eq_refl (or_introl eq_refl)); unfold s1, krq_compute_cause; simpl; discriminate.
      * apply Krq_but_clean; exact (Krq_enqueue 3 1 s2 Krq_carry 1).
      * apply Krq_but_clean; exact (Krq_late_wake 3 1 s3 eq_refl eq_refl).
      * apply Krq_but_clean; apply (Krq_turn_end 3 1 s4 3 eq_refl); lia.
      * apply (Krq_but_open 3 1 s5 eq_refl eq_refl eq_refl); unfold s5; simpl; discriminate.
    + unfold krq_safety, s_bad; simpl; intros [_ [_ [_ [_ [_ [_ [_ [_ Htc]]]]]]]].
      destruct (Htc eq_refl) as [Hc | Hc]; discriminate.
Qed.

Definition krq_oldest_source (es : list krq_entry) : nat :=
  match rev es with
  | [] => 0
  | e :: _ => ke_source e
  end.

Definition krq_start_one_source (keep_wake : bool) (s : krq_state) : krq_state :=
  let src := krq_oldest_source (krq_waiting s) in
  let taken := filter (fun e => Nat.eqb (ke_source e) src) (krq_waiting s) in
  let rem := filter (fun e => negb (Nat.eqb (ke_source e) src)) (krq_waiting s) in
  mk_krq_state (krq_now s) rem (krq_enqueued_total s)
    (krq_claimed_total s + length taken)
    (andb keep_wake (krq_any_raised_b rem))
    Krq_running (krq_now s) (krq_periodic_due_b s)
    (krq_compute_cause s) (krq_last_periodic s) (krq_interval s).

Inductive krq_bug_one_source (keep_wake : bool) (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_bos_clean : forall s s', krq_step p tb s s' -> krq_bug_one_source keep_wake p tb s s'
| Krq_bos_start : forall s,
    krq_cur_cycle s = Krq_sleeping ->
    (krq_wake s = true \/ krq_periodic_due_b s = true) ->
    krq_compute_cause s <> Kcause_none ->
    krq_waiting s <> [] ->
    krq_bug_one_source keep_wake p tb s (krq_start_one_source keep_wake s).

Inductive krq_bos_reachable (kw : bool) (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_bos_refl : forall s, krq_bos_reachable kw p tb s s
| Krq_bos_trans : forall s1 s2 s3,
    krq_bos_reachable kw p tb s1 s2 ->
    krq_bug_one_source kw p tb s2 s3 ->
    krq_bos_reachable kw p tb s1 s3.

Theorem bug_krq_claim_one_source_and_one_turn_per_tick :
  (exists s_bad,
     krq_bos_reachable true 3 1 (init_krq_state 3) s_bad /\
     ~ krq_safety 3 1 s_bad) /\
  (exists s_bad,
     krq_bos_reachable false 3 1 (init_krq_state 3) s_bad /\
     ~ krq_safety 3 1 s_bad).
Proof.
  set (s1 := mk_krq_state 0 [mk_krq_entry 1 Krq_carry 1 0 false] 1 0 false Krq_sleeping 0 false Kcause_idle 0 3).
  set (s2 := mk_krq_state 0 [mk_krq_entry 2 Krq_at_tick 2 0 false; mk_krq_entry 1 Krq_carry 1 0 false]
               2 0 false Krq_sleeping 0 false Kcause_idle 0 3).
  set (s3 := mk_krq_state 1 [mk_krq_entry 2 Krq_at_tick 2 0 true; mk_krq_entry 1 Krq_carry 1 0 false]
               2 0 true Krq_sleeping 0 false Kcause_idle 0 3).
  split.
  - set (s4 := krq_start_one_source true s3).
    set (s_bad := mk_krq_state 2 [mk_krq_entry 2 Krq_at_tick 2 0 true]
                    2 1 true Krq_running 1 false Kcause_raised 0 3).
    exists s_bad; split.
    + eapply Krq_bos_trans; [eapply Krq_bos_trans; [eapply Krq_bos_trans; [eapply Krq_bos_trans; [eapply Krq_bos_trans; [apply Krq_bos_refl |] |] |] |] |].
      * apply Krq_bos_clean; exact (Krq_enqueue 3 1 (init_krq_state 3) Krq_carry 1).
      * apply Krq_bos_clean; exact (Krq_enqueue 3 1 s1 Krq_at_tick 2).
      * apply Krq_bos_clean; apply (Krq_boundary 3 1 s2);
          [unfold s2, krq_periodic_due_b; simpl; intros [_ [Hc | Hc]]; discriminate |
           unfold s2; simpl; intros [Hc _]; discriminate].
      * apply (Krq_bos_start true 3 1 s3 eq_refl (or_introl eq_refl));
          [unfold s3, krq_compute_cause; simpl; discriminate | unfold s3; simpl; discriminate].
      * apply Krq_bos_clean; apply (Krq_boundary 3 1 s4);
          [unfold s4; simpl; intros [Hc _]; discriminate |
           unfold s4; simpl; intros [_ Hc]; lia].
    + unfold krq_safety, s_bad; simpl; intros [_ [_ [_ [_ [_ [_ [Hat _]]]]]]].
      specialize (Hat (mk_krq_entry 2 Krq_at_tick 2 0 true) (or_introl eq_refl) eq_refl).
      simpl in Hat; lia.
  - set (s4 := krq_start_one_source false s3).
    set (s_bad := mk_krq_state 1 [mk_krq_entry 2 Krq_at_tick 2 0 true]
                    2 1 false Krq_sleeping 1 false Kcause_raised 0 3).
    exists s_bad; split.
    + eapply Krq_bos_trans; [eapply Krq_bos_trans; [eapply Krq_bos_trans; [eapply Krq_bos_trans; [eapply Krq_bos_trans; [apply Krq_bos_refl |] |] |] |] |].
      * apply Krq_bos_clean; exact (Krq_enqueue 3 1 (init_krq_state 3) Krq_carry 1).
      * apply Krq_bos_clean; exact (Krq_enqueue 3 1 s1 Krq_at_tick 2).
      * apply Krq_bos_clean; apply (Krq_boundary 3 1 s2);
          [unfold s2, krq_periodic_due_b; simpl; intros [_ [Hc | Hc]]; discriminate |
           unfold s2; simpl; intros [Hc _]; discriminate].
      * apply (Krq_bos_start false 3 1 s3 eq_refl (or_introl eq_refl));
          [unfold s3, krq_compute_cause; simpl; discriminate | unfold s3; simpl; discriminate].
      * apply Krq_bos_clean; apply (Krq_turn_end 3 1 s4 3 eq_refl); lia.
    + unfold krq_safety, s_bad; simpl; intros [_ [_ [_ [_ [Hrr _]]]]].
      destruct (Hrr (mk_krq_entry 2 Krq_at_tick 2 0 true) (or_introl eq_refl) eq_refl) as [Hc | Hc]; discriminate.
Qed.

Inductive krq_bug_periodic_skips_carry (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_bpsc_clean : forall s s', krq_step p tb s s' -> krq_bug_periodic_skips_carry p tb s s'
| Krq_bpsc_skip : forall s,
    krq_cur_cycle s = Krq_sleeping ->
    krq_compute_cause s = Kcause_periodic ->
    existsb (fun e => match ke_kind e with Krq_carry => true | _ => false end) (krq_waiting s) = true ->
    krq_bug_periodic_skips_carry p tb s
      (mk_krq_state (krq_now s) (krq_waiting s) (krq_enqueued_total s) (krq_claimed_total s)
         false Krq_sleeping (krq_turn_started s) (krq_turn_periodic s)
         (krq_turn_cause s) (krq_now s) (krq_interval s)).

Inductive krq_bpsc_reachable (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_bpsc_refl : forall s, krq_bpsc_reachable p tb s s
| Krq_bpsc_trans : forall s1 s2 s3,
    krq_bpsc_reachable p tb s1 s2 ->
    krq_bug_periodic_skips_carry p tb s2 s3 ->
    krq_bpsc_reachable p tb s1 s3.

Inductive krq_bug_interval_past_cap (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_bipc_clean : forall s s', krq_step p tb s s' -> krq_bug_interval_past_cap p tb s s'
| Krq_bipc_end : forall s,
    krq_cur_cycle s = Krq_running ->
    krq_bug_interval_past_cap p tb s
      (mk_krq_state (krq_now s) (krq_waiting s) (krq_enqueued_total s) (krq_claimed_total s)
         (krq_wake s) Krq_sleeping (krq_turn_started s) (krq_turn_periodic s)
         (krq_turn_cause s) (if krq_turn_periodic s then krq_now s else krq_last_periodic s)
         (S p)).

Inductive krq_bipc_reachable (p tb : nat) : krq_state -> krq_state -> Prop :=
| Krq_bipc_refl : forall s, krq_bipc_reachable p tb s s
| Krq_bipc_trans : forall s1 s2 s3,
    krq_bipc_reachable p tb s1 s2 ->
    krq_bug_interval_past_cap p tb s2 s3 ->
    krq_bipc_reachable p tb s1 s3.

Theorem bug_krq_periodic_skips_carry_and_interval_past_cap :
  (exists s_bad,
     krq_bpsc_reachable 1 1 (init_krq_state 1) s_bad /\
     exists e, In e (krq_waiting s_bad) /\ ke_kind e = Krq_carry /\
               krq_now s_bad - ke_arrived e > 1 + 1) /\
  (exists s_bad,
     krq_bipc_reachable 1 1 (init_krq_state 1) s_bad /\
     exists e, In e (krq_waiting s_bad) /\ ke_kind e = Krq_carry /\
               krq_now s_bad - ke_arrived e > 1 + 1).
Proof.
  split.
  - set (s1 := mk_krq_state 0 [mk_krq_entry 1 Krq_carry 1 0 false] 1 0 false Krq_sleeping 0 false Kcause_idle 0 1).
    set (s2 := mk_krq_state 1 [mk_krq_entry 1 Krq_carry 1 0 false] 1 0 false Krq_sleeping 0 false Kcause_idle 0 1).
    set (s3 := mk_krq_state 1 [mk_krq_entry 1 Krq_carry 1 0 false] 1 0 false Krq_sleeping 0 false Kcause_idle 1 1).
    set (s4 := mk_krq_state 2 [mk_krq_entry 1 Krq_carry 1 0 false] 1 0 false Krq_sleeping 0 false Kcause_idle 1 1).
    set (s5 := mk_krq_state 2 [mk_krq_entry 1 Krq_carry 1 0 false] 1 0 false Krq_sleeping 0 false Kcause_idle 2 1).
    set (s_bad := mk_krq_state 3 [mk_krq_entry 1 Krq_carry 1 0 false] 1 0 false Krq_sleeping 0 false Kcause_idle 2 1).
    exists s_bad; split.
    + eapply Krq_bpsc_trans; [eapply Krq_bpsc_trans; [eapply Krq_bpsc_trans; [eapply Krq_bpsc_trans; [eapply Krq_bpsc_trans; [eapply Krq_bpsc_trans; [apply Krq_bpsc_refl |] |] |] |] |] |].
      * apply Krq_bpsc_clean; exact (Krq_enqueue 1 1 (init_krq_state 1) Krq_carry 1).
      * apply Krq_bpsc_clean; apply (Krq_boundary 1 1 s1);
          [unfold s1, krq_periodic_due_b; simpl; intros [_ [Hc | Hc]]; discriminate |
           unfold s1; simpl; intros [Hc _]; discriminate].
      * exact (Krq_bpsc_skip 1 1 s2 eq_refl eq_refl eq_refl).
      * apply Krq_bpsc_clean; apply (Krq_boundary 1 1 s3);
          [unfold s3, krq_periodic_due_b; simpl; intros [_ [Hc | Hc]]; discriminate |
           unfold s3; simpl; intros [Hc _]; discriminate].
      * exact (Krq_bpsc_skip 1 1 s4 eq_refl eq_refl eq_refl).
      * apply Krq_bpsc_clean; apply (Krq_boundary 1 1 s5);
          [unfold s5, krq_periodic_due_b; simpl; intros [_ [Hc | Hc]]; discriminate |
           unfold s5; simpl; intros [Hc _]; discriminate].
    + exists (mk_krq_entry 1 Krq_carry 1 0 false).
      simpl; split; [left; reflexivity | split; [reflexivity | lia]].
  - set (s1 := mk_krq_state 1 [] 0 0 false Krq_sleeping 0 false Kcause_idle 0 1).
    set (s2 := mk_krq_state 1 [] 0 0 false Krq_running 1 true Kcause_periodic 0 1).
    set (s3 := mk_krq_state 1 [mk_krq_entry 1 Krq_carry 1 1 false] 1 0 false Krq_running 1 true Kcause_periodic 0 1).
    set (s4 := mk_krq_state 2 [mk_krq_entry 1 Krq_carry 1 1 false] 1 0 false Krq_running 1 true Kcause_periodic 0 1).
    set (s5 := mk_krq_state 2 [mk_krq_entry 1 Krq_carry 1 1 false] 1 0 false Krq_sleeping 1 true Kcause_periodic 2 2).
    set (s6 := mk_krq_state 3 [mk_krq_entry 1 Krq_carry 1 1 false] 1 0 false Krq_sleeping 1 true Kcause_periodic 2 2).
    set (s_bad := mk_krq_state 4 [mk_krq_entry 1 Krq_carry 1 1 false] 1 0 false Krq_sleeping 1 true Kcause_periodic 2 2).
    exists s_bad; split.
    + eapply Krq_bipc_trans; [eapply Krq_bipc_trans; [eapply Krq_bipc_trans; [eapply Krq_bipc_trans; [eapply Krq_bipc_trans; [eapply Krq_bipc_trans; [eapply Krq_bipc_trans; [apply Krq_bipc_refl |] |] |] |] |] |] |].
      * apply Krq_bipc_clean; apply (Krq_boundary 1 1 (init_krq_state 1));
          [unfold init_krq_state, krq_periodic_due_b; simpl; intros [_ [Hc | Hc]]; discriminate |
           unfold init_krq_state; simpl; intros [Hc _]; discriminate].
      * apply Krq_bipc_clean; apply (Krq_cycle_start_open 1 1 s1 eq_refl (or_intror eq_refl));
          unfold s1, krq_compute_cause, krq_periodic_due_b; simpl; discriminate.
      * apply Krq_bipc_clean; exact (Krq_enqueue 1 1 s2 Krq_carry 1).
      * apply Krq_bipc_clean; apply (Krq_boundary 1 1 s3);
          [unfold s3; simpl; intros [Hc _]; discriminate |
           unfold s3; simpl; intros [_ Hc]; lia].
      * exact (Krq_bipc_end 1 1 s4 eq_refl).
      * apply Krq_bipc_clean; apply (Krq_boundary 1 1 s5);
          [unfold s5, krq_periodic_due_b; simpl; intros [_ [Hc | Hc]]; discriminate |
           unfold s5; simpl; intros [Hc _]; discriminate].
      * apply Krq_bipc_clean; apply (Krq_boundary 1 1 s6);
          [unfold s6, krq_periodic_due_b; simpl; intros [_ [Hc | Hc]]; discriminate |
           unfold s6; simpl; intros [Hc _]; discriminate].
    + exists (mk_krq_entry 1 Krq_carry 1 1 false).
      simpl; split; [left; reflexivity | split; [reflexivity | lia]].
Qed.

(** Reserving a child and claiming a row are separate mailbox steps.
    Outside a chat slot a manual claim needs a free Owner. A running
    chat child may claim until the first success. The Owner retains the
    claimed identity through settlement, including a deferred response. *)
Module Permit.
Section Lifetime.
Context {Token : Type}.
Inductive holder := Free | Reserved (who : Token) | Busy.

Definition during (who : Token) (active spent : bool) :=
  if active && negb spent then Reserved who else Busy.

Definition access (same : Token -> Token -> bool) (slot : holder)
    (caller : option Token) :=
  match slot, caller with
  | Free, None => true
  | Reserved current, Some supplied => same current supplied
  | Free, Some _ | Reserved _, None | Busy, _ => false
  end.

Variable same : Token -> Token -> bool.
Hypothesis exact : forall x y, same x y = true <-> x = y.

Theorem access_iff slot caller :
  access same slot caller = true <->
  (slot = Free /\ caller = None) \/
  (exists who, slot = Reserved who /\ caller = Some who).
Proof.
  destruct slot, caller; simpl; rewrite ?exact;
    split; try solve [discriminate | eauto | intros [?|[? [? ?]]]; intuition congruence].
  intro H. subst. eauto.
Qed.

Theorem during_iff current active spent caller :
  access same (during current active spent) caller = true <->
    active = true /\ spent = false /\ caller = Some current.
Proof.
  destruct active, spent, caller; simpl; rewrite ?exact; intuition congruence.
Qed.

Theorem refuses_replacement previous current :
  previous <> current ->
  access same (Reserved current) (Some previous) = false.
Proof.
  intro Other. simpl. destruct (same current previous) eqn:Comparison;
    [apply exact in Comparison; congruence|reflexivity].
Qed.
End Lifetime.
End Permit.
