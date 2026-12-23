(** Board attention lifecycle laws: candidate and partition transition
    kinds, and mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to
    [lib/keeper/keeper_board_attention_laws.{ml,mli}].

    Outside the Rocq proof boundary (in the candidate and partition modules):
    - Ledger and wire codecs, generation fencing, payload equality of
      judgments and failures, slot and visit equality beyond the boolean
      inputs threaded through here, and error message formatting. *)

From Stdlib Require Import List Bool.
Import ListNotations.

(** Candidate lifecycle kinds. The consumed kinds keep the resolution family
    because the two consumption paths accept different predecessors. *)
Inductive candidate_kind :=
| CK_Pending
| CK_Judged
| CK_Judgment_failed
| CK_Consumed_judged
| CK_Consumed_failed.

Definition all_candidate_kinds : list candidate_kind :=
  [ CK_Pending; CK_Judged; CK_Judgment_failed; CK_Consumed_judged
  ; CK_Consumed_failed ].

Inductive candidate_action :=
| CA_Record_judgment
| CA_Record_failure
| CA_Consume_judged
| CA_Consume_failed.

Definition all_candidate_actions : list candidate_action :=
  [ CA_Record_judgment; CA_Record_failure; CA_Consume_judged
  ; CA_Consume_failed ].

Inductive candidate_decision :=
| CD_Write
| CD_Already_same
| CD_Refused_other
| CD_Error_kind.

(** [same_payload] says the offered judgment or failure equals the recorded
    one. [same_delivery] says a repeat consumption carries the same delivery
    as the recorded consumption. *)
Definition candidate_decide (kind : candidate_kind) (action : candidate_action)
    (same_payload same_delivery : bool) : candidate_decision :=
  match action, kind with
  | CA_Record_judgment, CK_Pending => CD_Write
  | CA_Record_judgment, CK_Judged =>
      if same_payload then CD_Already_same else CD_Refused_other
  | CA_Record_judgment, CK_Consumed_judged =>
      if same_payload then CD_Already_same else CD_Refused_other
  | CA_Record_judgment, (CK_Judgment_failed | CK_Consumed_failed) =>
      CD_Error_kind
  | CA_Record_failure, CK_Pending => CD_Write
  | CA_Record_failure, CK_Judgment_failed =>
      if same_payload then CD_Already_same else CD_Error_kind
  | CA_Record_failure, CK_Consumed_failed =>
      if same_payload then CD_Already_same else CD_Error_kind
  | CA_Record_failure, (CK_Judged | CK_Consumed_judged) => CD_Error_kind
  | CA_Consume_judged, CK_Judged =>
      if same_payload then CD_Write else CD_Error_kind
  | CA_Consume_judged, CK_Consumed_judged =>
      if same_payload && same_delivery then CD_Already_same else CD_Error_kind
  | CA_Consume_judged, (CK_Pending | CK_Judgment_failed | CK_Consumed_failed) =>
      CD_Error_kind
  | CA_Consume_failed, CK_Judgment_failed =>
      if same_payload then CD_Write else CD_Error_kind
  | CA_Consume_failed, CK_Consumed_failed =>
      if same_payload && same_delivery then CD_Already_same else CD_Error_kind
  | CA_Consume_failed, (CK_Pending | CK_Judged | CK_Consumed_judged) =>
      CD_Error_kind
  end.

Theorem candidate_consumed_judged_never_writes :
  forall action same_payload same_delivery,
    candidate_decide CK_Consumed_judged action same_payload same_delivery <>
    CD_Write.
Proof.
  intros [] [] []; simpl; congruence.
Qed.

Theorem candidate_consumed_failed_never_writes :
  forall action same_payload same_delivery,
    candidate_decide CK_Consumed_failed action same_payload same_delivery <>
    CD_Write.
Proof.
  intros [] [] []; simpl; congruence.
Qed.

Theorem record_judgment_writes_only_from_pending :
  forall kind same_payload same_delivery,
    candidate_decide kind CA_Record_judgment same_payload same_delivery =
    CD_Write ->
    kind = CK_Pending.
Proof.
  intros [] [] []; simpl; congruence.
Qed.

Theorem record_failure_writes_only_from_pending :
  forall kind same_payload same_delivery,
    candidate_decide kind CA_Record_failure same_payload same_delivery =
    CD_Write ->
    kind = CK_Pending.
Proof.
  intros [] [] []; simpl; congruence.
Qed.

Theorem consume_judged_writes_only_from_judged :
  forall kind same_payload same_delivery,
    candidate_decide kind CA_Consume_judged same_payload same_delivery =
    CD_Write ->
    kind = CK_Judged.
Proof.
  intros [] [] []; simpl; congruence.
Qed.

Theorem consume_failed_writes_only_from_judgment_failed :
  forall kind same_payload same_delivery,
    candidate_decide kind CA_Consume_failed same_payload same_delivery =
    CD_Write ->
    kind = CK_Judgment_failed.
Proof.
  intros [] [] []; simpl; congruence.
Qed.

Theorem judged_family_actions_reject_failed_family :
  forall action same_payload same_delivery,
    (action = CA_Record_judgment \/ action = CA_Consume_judged) ->
    (candidate_decide CK_Judgment_failed action same_payload same_delivery =
     CD_Error_kind) /\
    (candidate_decide CK_Consumed_failed action same_payload same_delivery =
     CD_Error_kind).
Proof.
  intros [] [] [] H.
  all: try (destruct H as [H | H]; discriminate).
  all: split; reflexivity.
Qed.

Theorem failed_family_actions_reject_judged_family :
  forall action same_payload same_delivery,
    (action = CA_Record_failure \/ action = CA_Consume_failed) ->
    (candidate_decide CK_Judged action same_payload same_delivery =
     CD_Error_kind) /\
    (candidate_decide CK_Consumed_judged action same_payload same_delivery =
     CD_Error_kind).
Proof.
  intros [] [] [] H.
  all: try (destruct H as [H | H]; discriminate).
  all: split; reflexivity.
Qed.

Theorem pending_records_both_ways :
  forall same_payload same_delivery,
    candidate_decide CK_Pending CA_Record_judgment same_payload same_delivery =
    CD_Write /\
    candidate_decide CK_Pending CA_Record_failure same_payload same_delivery =
    CD_Write.
Proof.
  intros [] []; split; reflexivity.
Qed.

Theorem candidate_enumerations_complete_and_nodup :
  (forall k, In k all_candidate_kinds) /\
  (forall a, In a all_candidate_actions) /\
  NoDup all_candidate_kinds /\ NoDup all_candidate_actions.
Proof.
  repeat split.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
Qed.

(** Partition lifecycle kinds and walk progress kinds. *)
Inductive partition_kind :=
| PK_Ready
| PK_Running
| PK_Completed
| PK_Failed
| PK_Settled
| PK_Blocked.

Definition all_partition_kinds : list partition_kind :=
  [ PK_Ready; PK_Running; PK_Completed; PK_Failed; PK_Settled; PK_Blocked ].

Inductive progress_kind :=
| PG_Unbound
| PG_Bound
| PG_Advancing.

Definition all_progress_kinds : list progress_kind :=
  [ PG_Unbound; PG_Bound; PG_Advancing ].

(** Payload equalities the progress table branches on, computed by the
    caller from visits and slots: [last_bound_none] for an Advancing target
    of an Unbound source, [kept_eq] and [next_diff] for moves that keep the
    last bound visit and name another slot, [next_eq] for binding the slot a
    move named. *)
Record progress_flags := {
  pf_last_bound_none : bool;
  pf_kept_eq : bool;
  pf_next_diff : bool;
  pf_next_eq : bool;
}.

Definition progress_legal (previous next : progress_kind)
    (flags : progress_flags) : bool :=
  match previous, next with
  | PG_Unbound, PG_Bound => true
  | PG_Unbound, PG_Advancing => pf_last_bound_none flags
  | PG_Unbound, PG_Unbound => false
  | PG_Bound, PG_Bound => false
  | PG_Bound, PG_Advancing => pf_kept_eq flags && pf_next_diff flags
  | PG_Bound, PG_Unbound => false
  | PG_Advancing, PG_Bound => pf_next_eq flags
  | PG_Advancing, PG_Advancing => pf_kept_eq flags && pf_next_diff flags
  | PG_Advancing, PG_Unbound => false
  end.

(** [progress_ok], [completion_ok] and [fail_ok] are the payload verdicts the
    caller computes for Running-to-Running, Running-to-Completed and
    Running-to-Failed pairs. *)
Definition partition_legal (previous next : partition_kind)
    (next_progress : progress_kind) (progress_ok completion_ok fail_ok : bool) :
    bool :=
  match previous, next with
  | PK_Ready, PK_Running =>
      match next_progress with
      | PG_Unbound => true
      | PG_Bound | PG_Advancing => false
      end
  | PK_Ready, _ => false
  | PK_Running, PK_Ready => true
  | PK_Running, PK_Running => progress_ok
  | PK_Running, PK_Completed => completion_ok
  | PK_Running, PK_Failed => fail_ok
  | PK_Running, PK_Blocked => true
  | PK_Running, PK_Settled => false
  | PK_Completed, PK_Settled => true
  | PK_Completed, _ => false
  | PK_Failed, PK_Settled => true
  | PK_Failed, _ => false
  | PK_Blocked, PK_Ready => true
  | PK_Blocked, _ => false
  | PK_Settled, _ => false
  end.

Theorem partition_settled_absorbing :
  forall next next_progress progress_ok completion_ok fail_ok,
    partition_legal PK_Settled next next_progress progress_ok completion_ok
      fail_ok = false.
Proof.
  intros [] [] [] [] []; reflexivity.
Qed.

(** A process start returns a Blocked root to Ready; nothing else moves it. *)
Theorem partition_blocked_only_returns_to_ready :
  forall next next_progress progress_ok completion_ok fail_ok,
    partition_legal PK_Blocked next next_progress progress_ok completion_ok
      fail_ok = true <->
    next = PK_Ready.
Proof.
  intros [] [] [] [] []; simpl; split; congruence.
Qed.

Theorem partition_completed_only_settles :
  forall next next_progress progress_ok completion_ok fail_ok,
    partition_legal PK_Completed next next_progress progress_ok completion_ok
      fail_ok = true ->
    next = PK_Settled.
Proof.
  intros [] [] [] [] []; simpl; congruence.
Qed.

Theorem partition_failed_only_settles :
  forall next next_progress progress_ok completion_ok fail_ok,
    partition_legal PK_Failed next next_progress progress_ok completion_ok
      fail_ok = true ->
    next = PK_Settled.
Proof.
  intros [] [] [] [] []; simpl; congruence.
Qed.

Theorem partition_ready_only_claims_unbound :
  forall next next_progress progress_ok completion_ok fail_ok,
    partition_legal PK_Ready next next_progress progress_ok completion_ok
      fail_ok = true ->
    next = PK_Running /\ next_progress = PG_Unbound.
Proof.
  intros [] [] [] [] [] H; simpl in H; try discriminate; split; reflexivity.
Qed.

Theorem partition_running_never_settles :
  forall next_progress progress_ok completion_ok fail_ok,
    partition_legal PK_Running PK_Settled next_progress progress_ok completion_ok
      fail_ok = false.
Proof.
  intros [] [] [] []; reflexivity.
Qed.

Theorem progress_unbound_never_stays_unbound :
  forall flags, progress_legal PG_Unbound PG_Unbound flags = false.
Proof.
  intros []; reflexivity.
Qed.

Theorem progress_bound_never_rebinds_bound :
  forall flags, progress_legal PG_Bound PG_Bound flags = false.
Proof.
  intros []; reflexivity.
Qed.

Theorem progress_bound_or_advancing_never_forgets :
  forall flags,
    progress_legal PG_Bound PG_Unbound flags = false /\
    progress_legal PG_Advancing PG_Unbound flags = false.
Proof.
  intros []; split; reflexivity.
Qed.

Theorem progress_advancing_to_bound_is_slot_equality :
  forall flags,
    progress_legal PG_Advancing PG_Bound flags = pf_next_eq flags.
Proof.
  intros []; reflexivity.
Qed.

Theorem partition_enumerations_complete_and_nodup :
  (forall k, In k all_partition_kinds) /\
  (forall p, In p all_progress_kinds) /\
  NoDup all_partition_kinds /\ NoDup all_progress_kinds.
Proof.
  repeat split.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
Qed.

(** One completed partition can depend on an unavailable private receipt.
    Other members still have independent receipts. A failure of the shared
    store interrupts the walk unless another producer has finished this
    candidate while its failure was being recorded. *)
Module Snapshot.
Inductive scope := LocalReceipt | SharedQueue.
Inductive response := Finished | Hold | Stop.

Definition failed (source : scope) current recorded :=
  match current with
  | CK_Consumed_judged => Finished
  | CK_Judged =>
    match source, recorded with LocalReceipt, true => Hold | _, _ => Stop end
  | CK_Pending | CK_Judgment_failed | CK_Consumed_failed => Stop
  end.

Theorem hold_iff source current recorded :
  failed source current recorded = Hold <->
  source = LocalReceipt /\ current = CK_Judged /\ recorded = true.
Proof. destruct source, current, recorded; simpl; intuition congruence. Qed.

Theorem finished_iff source current recorded :
  failed source current recorded = Finished <-> current = CK_Consumed_judged.
Proof. destruct source, current, recorded; simpl; intuition congruence. Qed.

Section Captured.
Context {A : Type}.

Inductive outcome := Settled (member : A) | Held (member : A).

Definition advance (acc : option A * list A) item :=
  match item with
  | Settled x => (Some x, snd acc)
  | Held x => (fst acc, x :: snd acc)
  end.

Definition walk := fold_left advance.
Fixpoint held_items (xs : list outcome) :=
  match xs with
  | [] => []
  | Settled _ :: rest => held_items rest
  | Held x :: rest => x :: held_items rest
  end.

Theorem held_exact xs acc :
  snd (walk xs acc) = rev (held_items xs) ++ snd acc.
Proof.
  unfold walk. revert acc. induction xs as [|[x|x] xs IH]; intros acc; simpl.
  - reflexivity.
  - rewrite IH; reflexivity.
  - rewrite IH, <- app_assoc; reflexivity.
Qed.

Theorem later_settlement prefix member suffix acc :
  walk (prefix ++ Settled member :: map Held suffix) acc =
  (Some member, rev suffix ++ snd (walk prefix acc)).
Proof.
  unfold walk. rewrite fold_left_app. simpl.
  generalize (snd (fold_left advance prefix acc)).
  induction suffix as [|x xs IH]; intro previous; simpl.
  - reflexivity.
  - rewrite IH, <- app_assoc; reflexivity.
Qed.

Definition continuation (same : A -> A -> bool) (held remaining : list A) :=
  existsb (fun item => negb (existsb (same item) held)) remaining.

Theorem continuation_iff same held remaining :
  continuation same held remaining = true <->
  exists row, In row remaining /\ forall old, In old held -> same row old = false.
Proof.
  unfold continuation. rewrite existsb_exists.
  split; intros [row [I Row]]; exists row; split; auto.
  - intros old O. apply negb_true_iff in Row.
    destruct (same row old) eqn:E; auto.
    assert (existsb (same row) held = true).
    { apply existsb_exists. exists old. auto. }
    congruence.
  - apply negb_true_iff. destruct (existsb (same row) held) eqn:E; auto.
    apply existsb_exists in E. destruct E as [old [O E]].
    specialize (Row old O). congruence.
Qed.

Theorem held_only_quiet same held remaining (refl : forall x, same x x = true) :
  incl remaining held -> continuation same held remaining = false.
Proof.
  intro I. destruct (continuation same held remaining) eqn:E; auto.
  apply continuation_iff in E. destruct E as [row [R H]].
  specialize (H row (I row R)). rewrite refl in H. discriminate.
Qed.
End Captured.
End Snapshot.
