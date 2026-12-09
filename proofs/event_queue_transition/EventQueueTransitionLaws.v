(** Keeper event queue transition legality laws: replay classification,
    stimulus-count validation, and pending-selection resolution, with
    mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to
    [lib/keeper_event_queue_transition_laws/keeper_event_queue_transition_laws.{ml,mli}].

    Outside the Rocq proof boundary (in
    [lib/keeper_runtime/keeper_event_queue_state_core.ml]):
    - Which prior disposition an operation id resolves to, transition
      equality and fingerprint comparison, stimulus and selection equality
      beyond the boolean inputs threaded through here, count-class
      computation from list lengths, WAL and snapshot codecs, and error
      message formatting. *)

From Coq Require Import List Bool.
Import ListNotations.

(** The three durable pending-transition kinds. Replay classification is
    shared by all three; the kind is threaded through so a future
    kind-specific divergence stays inside this module. *)
Inductive transition_kind :=
| TK_Cancel
| TK_Transfer
| TK_Ack_terminal.

Definition all_transition_kinds : list transition_kind :=
  [ TK_Cancel; TK_Transfer; TK_Ack_terminal ].

(** What an operation id resolves to before a new transition is applied:
    nothing, an exact prior disposition (already applied), or a different
    prior disposition under the same operation id (conflict). Current
    receipts and projected witnesses share the exact/other split. *)
Inductive prior_disposition_kind :=
| PD_None
| PD_Current_exact
| PD_Current_other
| PD_Projected_exact
| PD_Projected_other.

Definition all_prior_disposition_kinds : list prior_disposition_kind :=
  [ PD_None; PD_Current_exact; PD_Current_other
  ; PD_Projected_exact; PD_Projected_other ].

Inductive replay_decision :=
| RD_Fresh
| RD_Already
| RD_Conflict.

Definition replay_decide (kind : transition_kind)
    (prior : prior_disposition_kind) : replay_decision :=
  match prior with
  | PD_None => RD_Fresh
  | PD_Current_exact | PD_Projected_exact => RD_Already
  | PD_Current_other | PD_Projected_other => RD_Conflict
  end.

Theorem replay_none_is_fresh :
  forall kind, replay_decide kind PD_None = RD_Fresh.
Proof.
  intros []; reflexivity.
Qed.

Theorem replay_exact_is_already :
  forall kind,
    replay_decide kind PD_Current_exact = RD_Already /\
    replay_decide kind PD_Projected_exact = RD_Already.
Proof.
  intros []; split; reflexivity.
Qed.

Theorem replay_other_is_conflict :
  forall kind,
    replay_decide kind PD_Current_other = RD_Conflict /\
    replay_decide kind PD_Projected_other = RD_Conflict.
Proof.
  intros []; split; reflexivity.
Qed.

Theorem replay_fresh_only_without_prior :
  forall kind prior,
    replay_decide kind prior = RD_Fresh -> prior = PD_None.
Proof.
  intros [] [] H; simpl in H; congruence.
Qed.

Theorem replay_already_only_on_exact :
  forall kind prior,
    replay_decide kind prior = RD_Already ->
    prior = PD_Current_exact \/ prior = PD_Projected_exact.
Proof.
  intros kind [] H; simpl in H; try discriminate.
  - left; reflexivity.
  - right; reflexivity.
Qed.

Theorem replay_conflict_only_on_other :
  forall kind prior,
    replay_decide kind prior = RD_Conflict ->
    prior = PD_Current_other \/ prior = PD_Projected_other.
Proof.
  intros kind [] H; simpl in H; try discriminate.
  - left; reflexivity.
  - right; reflexivity.
Qed.

Theorem replay_kind_independent :
  forall left right prior,
    replay_decide left prior = replay_decide right prior.
Proof.
  intros [] [] []; reflexivity.
Qed.

(** Length class of a stimulus or selection match list, computed by the
    caller. [source_matches] is meaningful only for a singleton list. *)
Inductive count_class :=
| CC_Zero
| CC_One
| CC_Many.

Definition all_count_classes : list count_class :=
  [ CC_Zero; CC_One; CC_Many ].

Inductive stimuli_decision :=
| SD_Accept
| SD_Source_mismatch
| SD_Count_error.

Definition stimuli_decide (kind : transition_kind) (count : count_class)
    (source_matches : bool) : stimuli_decision :=
  match count with
  | CC_One => if source_matches then SD_Accept else SD_Source_mismatch
  | CC_Zero | CC_Many => SD_Count_error
  end.

Theorem stimuli_accept_only_from_one_match :
  forall kind count source_matches,
    stimuli_decide kind count source_matches = SD_Accept ->
    count = CC_One /\ source_matches = true.
Proof.
  intros [] [] [] H; simpl in H; try discriminate; repeat split; reflexivity.
Qed.

Theorem stimuli_mismatch_only_from_one_other :
  forall kind count source_matches,
    stimuli_decide kind count source_matches = SD_Source_mismatch ->
    count = CC_One /\ source_matches = false.
Proof.
  intros [] [] [] H; simpl in H; try discriminate; repeat split; reflexivity.
Qed.

Theorem stimuli_count_error_only_from_wrong_count :
  forall kind count source_matches,
    stimuli_decide kind count source_matches = SD_Count_error ->
    count = CC_Zero \/ count = CC_Many.
Proof.
  intros kind [] [] H; simpl in H; try discriminate.
  - left; reflexivity.
  - left; reflexivity.
  - right; reflexivity.
  - right; reflexivity.
Qed.

Theorem stimuli_decide_cases :
  forall kind,
    stimuli_decide kind CC_One true = SD_Accept /\
    stimuli_decide kind CC_One false = SD_Source_mismatch /\
    stimuli_decide kind CC_Zero true = SD_Count_error /\
    stimuli_decide kind CC_Many false = SD_Count_error.
Proof.
  intros []; repeat split; reflexivity.
Qed.

(** Pending-selection resolution by source reference: a singleton whose
    admitted revision equals the offered incarnation resolves exactly;
    a singleton with a different incarnation has changed; no match is no
    longer pending; several matches are ambiguous. *)
Inductive selection_decision :=
| SEL_Exact
| SEL_Incarnation_changed
| SEL_Not_pending
| SEL_Ambiguous.

Definition selection_decide (count : count_class)
    (incarnation_equal : bool) : selection_decision :=
  match count with
  | CC_One => if incarnation_equal then SEL_Exact else SEL_Incarnation_changed
  | CC_Zero => SEL_Not_pending
  | CC_Many => SEL_Ambiguous
  end.

Theorem selection_exact_only_from_singleton_equal :
  forall count incarnation_equal,
    selection_decide count incarnation_equal = SEL_Exact ->
    count = CC_One /\ incarnation_equal = true.
Proof.
  intros [] [] H; simpl in H; try discriminate; repeat split; reflexivity.
Qed.

Theorem selection_incarnation_changed_only_from_singleton_other :
  forall count incarnation_equal,
    selection_decide count incarnation_equal = SEL_Incarnation_changed ->
    count = CC_One /\ incarnation_equal = false.
Proof.
  intros [] [] H; simpl in H; try discriminate; repeat split; reflexivity.
Qed.

Theorem selection_absent_and_ambiguous_only_from_count :
  (forall incarnation_equal,
      selection_decide CC_Zero incarnation_equal = SEL_Not_pending) /\
  (forall incarnation_equal,
      selection_decide CC_Many incarnation_equal = SEL_Ambiguous) /\
  (forall count incarnation_equal,
      selection_decide count incarnation_equal = SEL_Not_pending ->
      count = CC_Zero) /\
  (forall count incarnation_equal,
      selection_decide count incarnation_equal = SEL_Ambiguous ->
      count = CC_Many).
Proof.
  split; [| split; [| split]].
  - intros []; reflexivity.
  - intros []; reflexivity.
  - intros c e H; destruct c; destruct e; simpl in H; try discriminate; reflexivity.
  - intros c e H; destruct c; destruct e; simpl in H; try discriminate; reflexivity.
Qed.

(** Pending-selection validation by identity and full entry equality: an
    exact singleton validates; a singleton whose source changed reports a
    snapshot change; a singleton whose entry differs only in fencing
    reports an incarnation change; absence and duplication are count
    outcomes. *)
Inductive validate_decision :=
| PV_Exact
| PV_Snapshot_changed
| PV_Incarnation_changed
| PV_Not_present
| PV_Duplicated.

Definition validate_decide (count : count_class)
    (entry_equal source_equal : bool) : validate_decision :=
  match count with
  | CC_Zero => PV_Not_present
  | CC_Many => PV_Duplicated
  | CC_One =>
      if entry_equal then PV_Exact
      else if source_equal then PV_Incarnation_changed
      else PV_Snapshot_changed
  end.

Theorem validate_exact_only_from_equal_entry :
  forall count entry_equal source_equal,
    validate_decide count entry_equal source_equal = PV_Exact ->
    count = CC_One /\ entry_equal = true.
Proof.
  intros [] [] [] H; simpl in H; try discriminate; repeat split; reflexivity.
Qed.

Theorem validate_snapshot_changed_only_from_changed_source :
  forall count entry_equal source_equal,
    validate_decide count entry_equal source_equal = PV_Snapshot_changed ->
    count = CC_One /\ entry_equal = false /\ source_equal = false.
Proof.
  intros [] [] [] H; simpl in H; try discriminate; repeat split; reflexivity.
Qed.

Theorem validate_incarnation_changed_only_from_fenced_entry :
  forall count entry_equal source_equal,
    validate_decide count entry_equal source_equal = PV_Incarnation_changed ->
    count = CC_One /\ entry_equal = false /\ source_equal = true.
Proof.
  intros [] [] [] H; simpl in H; try discriminate; repeat split; reflexivity.
Qed.

Theorem validate_absent_and_duplicated_only_from_count :
  (forall count entry_equal source_equal,
      validate_decide count entry_equal source_equal = PV_Not_present ->
      count = CC_Zero) /\
  (forall count entry_equal source_equal,
      validate_decide count entry_equal source_equal = PV_Duplicated ->
      count = CC_Many).
Proof.
  split.
  - intros c e se H; destruct c; destruct e; destruct se; simpl in H; try discriminate; reflexivity.
  - intros c e se H; destruct c; destruct e; destruct se; simpl in H; try discriminate; reflexivity.
Qed.

Theorem transition_enumerations_complete_and_nodup :
  (forall k, In k all_transition_kinds) /\
  (forall p, In p all_prior_disposition_kinds) /\
  (forall c, In c all_count_classes) /\
  NoDup all_transition_kinds /\
  NoDup all_prior_disposition_kinds /\
  NoDup all_count_classes.
Proof.
  repeat split.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
Qed.
