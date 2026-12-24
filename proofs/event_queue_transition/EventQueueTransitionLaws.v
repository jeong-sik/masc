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

From Stdlib Require Import List Bool.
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

(** Reconciliation can race the earlier publication's removal from
    pending. Accumulate all evidence for this Keeper and post. Two pending
    entries are inconsistent. Several matching terminal records are normal
    while a projection is being retired. Delivery only confirms the handoff
    to the queue, including a later cancellation or transfer. *)
Module Verdict.

Inductive evidence := Absent | Pending | Settled | Conflict.
Inductive decision := Insert | Resume | Confirm | Withhold.

Definition observe (same_post same_payload terminal : bool) :=
  if same_post then
    if same_payload then if terminal then Settled else Pending
    else Conflict
  else Absent.

Definition combine a b :=
  match a, b with
  | Absent, e | e, Absent => e
  | Settled, Settled => Settled
  | _, _ => Conflict
  end.

Definition collect entries := fold_right combine Absent entries.

Definition decide evidence :=
  match evidence with
  | Absent => Insert
  | Pending => Resume
  | Settled => Confirm
  | Conflict => Withhold
  end.

Theorem observe_exact post payload terminal :
  observe post payload terminal = Settled <->
  post = true /\ payload = true /\ terminal = true.
Proof. destruct post, payload, terminal; simpl; intuition congruence. Qed.

Theorem order_independent a b rest :
  combine a (combine b rest) = combine b (combine a rest).
Proof. destruct a,b,rest; reflexivity. Qed.

Theorem evidence_append xs ys :
  collect (xs ++ ys) = combine (collect xs) (collect ys).
Proof.
  induction xs as [|x xs IH]; [reflexivity|].
  change (combine x (collect (xs ++ ys)) = combine (combine x (collect xs)) (collect ys)).
  rewrite IH. destruct x, (collect xs), (collect ys); reflexivity.
Qed.

Theorem insert_iff entries :
  decide (collect entries) = Insert <-> Forall (fun x => x = Absent) entries.
Proof.
  induction entries as [|x xs IH].
  - split; constructor.
  - rewrite Forall_cons_iff, <- IH.
    cbn [collect fold_right]. fold (collect xs).
    destruct x, (collect xs); simpl; intuition congruence.
Qed.

Theorem resume_iff entries :
  decide (collect entries) = Resume <->
  exists before after, entries = before ++ Pending :: after /\
    Forall (fun e => e = Absent) before /\ Forall (fun e => e = Absent) after.
Proof.
  split.
  - induction entries as [|e es IH]; [discriminate|].
    change (collect (e :: es)) with (combine e (collect es)).
    destruct e.
    + intro D. destruct (IH D) as (b & a & -> & B & A).
      exists (Absent :: b), a. split; [reflexivity|]. split; auto.
    + intro D. exists [], es. split; [reflexivity|]. split; [constructor|].
      apply insert_iff. destruct (collect es); simpl in *; congruence.
    + destruct (collect es); discriminate.
    + destruct (collect es); discriminate.
  - intros (b & a & -> & B & A).
    apply insert_iff in B, A. rewrite evidence_append.
    change (decide (combine (collect b) (combine Pending (collect a))) = Resume).
    destruct (collect b), (collect a); simpl in *; congruence.
Qed.

Theorem confirm_iff entries :
  decide (collect entries) = Confirm <->
  In Settled entries /\ Forall (fun x => x = Absent \/ x = Settled) entries.
Proof.
  induction entries as [|e es IH].
  - simpl. intuition congruence.
  - assert (Clean : Forall (fun x => x = Absent \/ x = Settled) es <->
        (collect es = Absent \/ collect es = Settled)).
    { clear IH. induction es as [|r rs H]; [simpl; intuition|].
      rewrite Forall_cons_iff, H. change (collect (r :: rs)) with (combine r (collect rs)).
      destruct r, (collect rs); simpl; intuition congruence. }
    rewrite Forall_cons_iff, Clean. rewrite Clean in IH.
    change (collect (e :: es)) with (combine e (collect es)).
    destruct e, (collect es); simpl in *; intuition congruence.
Qed.

Theorem conflict_dominates before after :
  decide (collect (before ++ Conflict :: after)) = Withhold.
Proof.
  rewrite evidence_append.
  change (decide (combine (collect before) (combine Conflict (collect after))) = Withhold).
  destruct (collect before), (collect after); reflexivity.
Qed.

Theorem settled_never_requeues before after :
  decide (collect (before ++ Settled :: after)) = Confirm \/
  decide (collect (before ++ Settled :: after)) = Withhold.
Proof.
  rewrite evidence_append.
  change (decide (combine (collect before) (combine Settled (collect after))) = Confirm \/
          decide (combine (collect before) (combine Settled (collect after))) = Withhold).
  destruct (collect before), (collect after); simpl; auto.
Qed.

Theorem project_then_retire others :
  decide (collect (Settled :: Settled :: others)) =
  decide (collect (Settled :: others)).
Proof.
  change (decide (combine Settled (combine Settled (collect others))) =
          decide (combine Settled (collect others))).
  destruct (collect others); reflexivity.
Qed.
Theorem left_scan entries acc :
  fold_left combine entries acc = combine acc (collect entries).
Proof.
  revert acc. induction entries as [|e es IH]; intro acc.
  - destruct acc; reflexivity.
  - change (fold_left combine es (combine acc e) =
            combine acc (combine e (collect es))).
    rewrite IH. destruct acc,e,(collect es); reflexivity.
Qed.

Theorem interrupted_publication rows :
  decide (collect rows) = Insert ->
  decide (collect (Pending :: rows)) = Resume /\
  decide (collect (Settled :: rows)) = Confirm /\
  decide (collect (Pending :: Settled :: rows)) = Withhold.
Proof.
  change (decide (collect rows) = Insert ->
     decide (combine Pending (collect rows)) = Resume /\
     decide (combine Settled (collect rows)) = Confirm /\
     decide (combine Pending (combine Settled (collect rows))) = Withhold).
  destruct (collect rows); simpl; intuition congruence.
Qed.
End Verdict.

(** A transition WAL may be absorbed by an unrelated write or an
    out-of-order projection. Read-time retirement must also account for
    a visible rename whose sync returned an error. A strict rename already
    covered the file and its immediate directory, but the Keeper directory
    and the workspace metadata directory may themselves be new. *)
Module Checkpoint.

Inductive boundary := Snapshot | Keeper_directory | Workspace_directory.
Inductive operation := Strict_rename | Retire_wal.

Definition required op :=
  match op with
  | Strict_rename => [Keeper_directory; Workspace_directory]
  | Retire_wal => [Snapshot; Keeper_directory; Workspace_directory]
  end.

Section Barrier.
Variable failure : Type.
Variable check : boundary -> option failure.

Fixpoint run steps :=
  match steps with
  | [] => None
  | step :: rest =>
    match check step with
    | Some reason => Some reason
    | None => run rest
    end
  end.

Definition confirm op := run (required op).

Theorem complete_iff steps :
  run steps = None <-> forall step, In step steps -> check step = None.
Proof.
  induction steps as [|s rest IH].
  - simpl; intuition.
  - simpl. destruct (check s) eqn:C.
    + split; [discriminate|]. intro H. specialize (H s (or_introl eq_refl)). congruence.
    + rewrite IH. split.
      * intros H step [<-|I]; auto.
      * intros H step I. apply H. auto.
Qed.

Theorem first_failure steps reason :
  run steps = Some reason <->
  exists prefix step suffix, steps = prefix ++ step :: suffix /\
    (forall prior, In prior prefix -> check prior = None) /\ check step = Some reason.
Proof.
  split.
  - induction steps as [|s rest IH]; simpl; [discriminate|].
    destruct (check s) eqn:C.
    + intro H. inversion H; subst. exists [], s, rest. split; [reflexivity|]. split; [intros b I; inversion I|assumption].
    + intro H. destruct (IH H) as (p & step & suff & -> & P & R).
      exists (s :: p), step, suff. split; [reflexivity|]. split; [|assumption].
      intros prior [<-|I]; auto.
  - intros (p & step & suff & -> & P & R).
    induction p as [|s p IH]; simpl; [rewrite R; reflexivity|].
    rewrite (P s (or_introl eq_refl)). apply IH. intros b H. apply P. right. exact H.
Qed.

Theorem retire_iff :
  confirm Retire_wal = None <-> forall step, check step = None.
Proof.
  unfold confirm. rewrite complete_iff. split; auto.
  intros H b. apply H. destruct b; simpl; auto.
Qed.

Theorem visible_requires_recheck :
  confirm Retire_wal = None <->
    check Snapshot = None /\ confirm Strict_rename = None.
Proof.
  unfold confirm. simpl. destruct (check Snapshot); intuition congruence.
Qed.
End Barrier.

(** A write, even one unrelated to a verdict, invalidates a previous
    confirmation. The next retirement relies on the current snapshot. *)
Inductive phase := Logged | Visible | Confirmed | Retired.
Inductive event := Publish | Recheck | Retire.
Definition advance (p : phase) event (sync_ok : bool) :=
  match event with
  | Publish => Visible
  | Recheck => if sync_ok then Confirmed else Visible
  | Retire => match p with Confirmed => Retired | _ => p end
  end.

Theorem unconfirmed_writes_keep_log p ok :
  advance (advance p Publish ok) Retire ok = Visible.
Proof. reflexivity. Qed.

Theorem retirement_after_recheck failure check p :
  advance (advance p Recheck
    (match confirm failure check Retire_wal with None => true | Some _ => false end))
    Retire false = Retired <-> forall step, check step = None.
Proof.
  rewrite <- retire_iff. destruct (confirm failure check Retire_wal);
    simpl; intuition congruence.
Qed.
End Checkpoint.

(** Classify each WAL row against the snapshot as it was read. A row
    reconstructed from a predecessor's journal is never snapshot evidence.
    An exact copy in the durable outbox already covers the row, even when
    another transition projected first. *)
Module Coverage.

Inductive evidence := Projected | Copied | Displaced | Replay.

Definition classify (snapshot projected copied older retained_id : bool) :=
  if snapshot then
    if projected then Projected
    else if copied then Copied
    else if older && retained_id then Displaced
    else Replay
  else Replay.

Definition covered entry :=
  match entry with Projected | Copied | Displaced => true | Replay => false end.

Definition may_retire {A : Type} (certificate : A -> evidence) (rows : list A) :=
  match rows with
  | [] => false
  | _ :: _ => forallb (fun row => covered (certificate row)) rows
  end.

Theorem covered_iff snapshot projected copied older retained_id :
  covered (classify snapshot projected copied older retained_id) = true <->
  snapshot = true /\
  (projected = true \/ copied = true \/ older = true /\ retained_id = true).
Proof.
  destruct snapshot, projected, copied, older, retained_id; simpl; intuition congruence.
Qed.

Theorem retire_iff A (certificate : A -> evidence) rows :
  may_retire certificate rows = true <->
  rows <> [] /\ forall row, In row rows -> certificate row <> Replay.
Proof.
  destruct rows as [|r rest]; [simpl; intuition congruence|].
  unfold may_retire. rewrite forallb_forall. split.
  - intro H. split; [discriminate|]. intros row I. specialize (H _ I).
    destruct (certificate row); discriminate.
  - intros [_ H] row I. specialize (H _ I).
    destruct (certificate row); try reflexivity; contradiction.
Qed.

Theorem replay_blocks_retirement A (certificate : A -> evidence) before row after :
  certificate row = Replay ->
  may_retire certificate (before ++ row :: after) = false.
Proof.
  intro E. destruct (may_retire _ _) eqn:D; [|reflexivity].
  apply retire_iff in D. destruct D as [_ D].
  exfalso. apply (D row); [apply in_or_app; right; simpl; auto|assumption].
Qed.

Theorem mixed_snapshot_is_ready :
  may_retire (fun e => e) [Copied; Projected; Displaced] = true.
Proof. reflexivity. Qed.
End Coverage.

(** Projected verdicts that predate the per-post digest can be split across
    day files. Count only validated terminal receipts, each paired with its
    normalized payload fingerprint. A disagreement is permanent. Absence
    allows admission only when all files were readable and decodable. *)
Module Retained.

Inductive evidence (A : Type) := Exact (value : A) | Conflict.
Arguments Exact {A} _.
Arguments Conflict {A}.
Inductive result := Import | Missing | Disagrees | Incomplete.

Section Index.
Context {A : Type} (eqb : A -> A -> bool).

Definition combine (left right : evidence A) :=
  match left, right with
  | Exact x, Exact y => if eqb x y then left else Conflict
  | _, _ => Conflict
  end.

Definition lookup (requested : A) entry (complete : bool) :=
  match entry with
  | None => if complete then Missing else Incomplete
  | Some (Exact x) => if eqb x requested then Import else Disagrees
  | Some Conflict => Disagrees
  end.

Theorem missing_iff requested entry complete :
  lookup requested entry complete = Missing <-> entry = None /\ complete = true.
Proof.
  destruct entry as [[x|]|], complete; simpl;
    try destruct (eqb x requested); intuition congruence.
Qed.

Theorem disagreement_persists left right :
  combine (combine left Conflict) right = Conflict /\
  combine left (combine Conflict right) = Conflict.
Proof. destruct left; split; reflexivity. Qed.

Hypothesis reflects : forall a b, eqb a b = true <-> a = b.

Theorem combine_exact left right x :
  combine left right = Exact x <-> left = Exact x /\ right = Exact x.
Proof.
  destruct left as [a|], right as [b|]; simpl; try (intuition congruence).
  destruct (eqb a b) eqn:E.
  - apply reflects in E. intuition congruence.
  - assert (a <> b) by (intro H; apply reflects in H; congruence).
    intuition congruence.
Qed.

Theorem same_entries (left right : evidence A) :
  (forall x, left = Exact x <-> right = Exact x) -> left = right.
Proof.
  destruct left as [x|], right as [y|]; intros H; try reflexivity.
  - specialize (H x). intuition congruence.
  - specialize (H x). intuition congruence.
  - specialize (H y). intuition congruence.
Qed.

Theorem day_order left right : combine left right = combine right left.
Proof. apply same_entries. intros. rewrite !combine_exact. tauto. Qed.

Theorem day_grouping first second third :
  combine (combine first second) third = combine first (combine second third).
Proof. apply same_entries. intros. rewrite !combine_exact. tauto. Qed.

Theorem repeated_receipt entry : combine entry entry = entry.
Proof. apply same_entries. intros. rewrite combine_exact. tauto. Qed.

Theorem import_iff requested entry complete :
  lookup requested entry complete = Import <-> entry = Some (Exact requested).
Proof.
  destruct entry as [[x|]|]; simpl; try (destruct complete; intuition congruence).
  destruct (eqb x requested) eqn:E.
  - apply reflects in E. intuition congruence.
  - assert (x <> requested) by (intro H; apply reflects in H; congruence).
    intuition congruence.
Qed.

End Index.
End Retained.

(** The caller has read the current snapshot under the Keeper owner lock.
    Identity comparison includes the file generation and revision. It is
    sampled only for an unchanged strict operation. A confirmed hit can
    refresh the live projection without another write or notification. *)
Module Publication.

Inductive action := Keep | Refresh | Reconfirm | Write.

Definition plan (unchanged strict confirmed : bool) :=
  if unchanged then
    if strict then if confirmed then Refresh else Reconfirm
    else Keep
  else Write.

Theorem write_iff unchanged strict confirmed :
  plan unchanged strict confirmed = Write <-> unchanged = false.
Proof. destruct unchanged, strict, confirmed; simpl; intuition congruence. Qed.

Theorem refresh_iff unchanged strict confirmed :
  plan unchanged strict confirmed = Refresh <->
    unchanged = true /\ strict = true /\ confirmed = true.
Proof. destruct unchanged, strict, confirmed; simpl; intuition congruence. Qed.

Theorem reconfirm_iff unchanged strict confirmed :
  plan unchanged strict confirmed = Reconfirm <->
    unchanged = true /\ strict = true /\ confirmed = false.
Proof. destruct unchanged, strict, confirmed; simpl; intuition congruence. Qed.

(** [count] is the number of pending sources with the exact stored
    fingerprint. An earlier observation alone carries no standing.
    The two completion flags cover the checkpoint and WAL retirement. *)
Definition publish_pending count incarnation confirmed (checkpoint retired : bool) :=
  match selection_decide count incarnation with
  | SEL_Exact =>
    match plan true true confirmed with
    | Refresh => true
    | Reconfirm => checkpoint && retired
    | Keep | Write => false
    end
  | SEL_Not_pending | SEL_Incarnation_changed | SEL_Ambiguous => false
  end.

Theorem publish_iff count incarnation confirmed checkpoint retired :
  publish_pending count incarnation confirmed checkpoint retired = true <->
    count = CC_One /\ incarnation = true /\
      (confirmed = true \/ checkpoint = true /\ retired = true).
Proof.
  unfold publish_pending, plan, selection_decide.
  destruct count, incarnation, confirmed, checkpoint, retired;
    simpl; split; intro H; try discriminate; try solve [intuition congruence]; repeat split; auto.
Qed.

Theorem consumed_never_reappears incarnation confirmed checkpoint retired :
  publish_pending CC_Zero incarnation confirmed checkpoint retired = false.
Proof. reflexivity. Qed.

Theorem replaced_cannot_refresh count confirmed checkpoint retired :
  publish_pending count false confirmed checkpoint retired = false.
Proof. destruct count; reflexivity. Qed.

Theorem recheck_after_visible_rename failure check retired :
  publish_pending CC_One true false
    (match Checkpoint.confirm failure check Checkpoint.Strict_rename with
     | Some _ => false | None => true end) retired = true <->
    check Checkpoint.Keeper_directory = None /\
    check Checkpoint.Workspace_directory = None /\ retired = true.
Proof.
  unfold publish_pending, Checkpoint.confirm. simpl.
  destruct (check Checkpoint.Keeper_directory), (check Checkpoint.Workspace_directory);
    simpl; intuition congruence.
Qed.

End Publication.

(** The snapshot confirmation cache says nothing about a second file.
    A previously failed digest publication can leave matching bytes visible.
    Require independent confirmation on that path, even when the queue was
    strictly written by another operation. *)
Module Receipt.

Inductive action := Insert | Resume | Confirm_queue | Sync_digest | Withhold.

Definition route digest queue :=
  match Verdict.decide (Verdict.combine digest queue) with
  | Verdict.Insert => Insert
  | Verdict.Resume => Resume
  | Verdict.Withhold => Withhold
  | Verdict.Confirm =>
    match digest with
    | Verdict.Settled => Sync_digest
    | _ => Confirm_queue
    end
  end.

Definition finished digest queue (digest_ok queue_ok : bool) :=
  match route digest queue with
  | Sync_digest => digest_ok && queue_ok
  | Confirm_queue => queue_ok
  | _ => false
  end.

Theorem independent_confirmation queue digest_ok queue_ok :
  finished Verdict.Settled queue digest_ok queue_ok = true <->
    (queue = Verdict.Absent \/ queue = Verdict.Settled) /\
      digest_ok = true /\ queue_ok = true.
Proof.
  destruct queue, digest_ok, queue_ok; cbv; intuition congruence.
Qed.

Theorem queue_only_iff digest queue :
  route digest queue = Confirm_queue <->
    digest = Verdict.Absent /\ queue = Verdict.Settled.
Proof. destruct digest, queue; cbv; intuition congruence. Qed.

Theorem interrupted_import queue :
  finished Verdict.Settled queue false true = false.
Proof. destruct queue; reflexivity. Qed.

Theorem new_requires_both_absent digest queue :
  route digest queue = Insert <->
    digest = Verdict.Absent /\ queue = Verdict.Absent.
Proof. destruct digest, queue; cbv; intuition congruence. Qed.

Theorem source_contradiction_blocks digest queue :
  route digest queue = Withhold <->
    Verdict.combine digest queue = Verdict.Conflict.
Proof. destruct digest, queue; cbv; intuition congruence. Qed.

End Receipt.

(** A pending schedule row is indexed by its enclosing post. Reprioritizing
    the same row keeps the post, but two such rows are ambiguous. Recheck
    both the originally observed typed value and its admission generation.
    A compact source uses the same restoration candidates as a full one. *)
Module Occurrence.

Definition select count (same_source same_generation : bool) :=
  selection_decide count (same_source && same_generation).

Theorem select_iff count same_source same_generation :
  select count same_source same_generation = SEL_Exact <->
    count = CC_One /\ same_source = true /\ same_generation = true.
Proof.
  destruct count, same_source, same_generation; cbv; intuition congruence.
Qed.

Theorem publish_iff count same_source same_generation confirmed checkpoint retired :
  Publication.publish_pending count (same_source && same_generation)
    confirmed checkpoint retired = true <->
    select count same_source same_generation = SEL_Exact /\
    (confirmed = true \/ checkpoint = true /\ retired = true).
Proof. rewrite Publication.publish_iff, select_iff, andb_true_iff. tauto. Qed.

Section Reconstruction.
Context {A : Type} (matches : A -> bool) (current : A).

Definition restore (legacy : option A) :=
  if matches current then Some current
  else match legacy with
       | Some old => if matches old then Some old else None
       | None => None
       end.

Theorem restored_has_evidence legacy row :
  restore legacy = Some row -> matches row = true.
Proof.
  unfold restore. destruct (matches current) eqn:E.
  - intro H. congruence.
  - destruct legacy as [old|]; [|discriminate].
    destruct (matches old) eqn:F; [|discriminate].
    intro H. congruence.
Qed.

Theorem restored_has_origin legacy row :
  restore legacy = Some row ->
  row = current \/ (matches current = false /\ legacy = Some row).
Proof.
  unfold restore. destruct (matches current) eqn:E.
  - intros. left. congruence.
  - destruct legacy as [old|]; [|discriminate].
    destruct (matches old); intuition congruence.
Qed.

Theorem no_unmatched_delivery :
  restore None = Some current <-> matches current = true.
Proof. unfold restore. destruct (matches current); intuition congruence. Qed.

Theorem preserve_original old :
  restore (Some old) = None <->
    matches current = false /\ matches old = false.
Proof.
  unfold restore. destruct (matches current), (matches old); intuition congruence.
Qed.

End Reconstruction.
End Occurrence.

(** Each queue stores a transfer in one of two roles. Projection on the
    receiving side preserves its original sender. Never interpret that copy
    as evidence that the receiver passed the source onward. *)
Module TransferOwner.

Inductive side := Outgoing | Incoming.

Section Owners.
Context {A : Type} (eqb : A -> A -> bool).

Definition accepts side owner sender target :=
  negb (eqb sender target) &&
  match side with
  | Outgoing => eqb owner sender
  | Incoming => eqb owner target
  end.

Hypothesis reflects : forall a b, eqb a b = true <-> a = b.

Theorem accepts_iff role owner sender target :
  accepts role owner sender target = true <->
  sender <> target /\ owner = (match role with Outgoing => sender | Incoming => target end).
Proof.
  assert (NE : negb (eqb sender target) = true <-> sender <> target).
  { pose proof (reflects sender target) as E. destruct (eqb sender target); simpl; intuition congruence. }
  destruct role; unfold accepts; rewrite andb_true_iff, NE, reflects; tauto.
Qed.

Theorem distinct_authorities owner sender target :
  accepts Outgoing owner sender target = true ->
  accepts Incoming owner sender target = false.
Proof.
  rewrite accepts_iff. intros [NE ->].
  destruct (accepts Incoming sender sender target) eqn:E; [|reflexivity].
  rewrite accepts_iff in E. intuition congruence.
Qed.

Theorem forwarding original owner next :
  accepts Incoming owner original owner = true ->
  accepts Outgoing owner owner next = true ->
  original <> owner /\ owner <> next.
Proof. rewrite !accepts_iff. intuition. Qed.

Theorem same_owner_is_invalid role owner :
  accepts role owner owner owner = false.
Proof.
  unfold accepts. rewrite (proj2 (reflects owner owner) eq_refl). reflexivity.
Qed.

End Owners.
End TransferOwner.

(** An accepted source is discoverable on restart through its outbox.
    Keep that entry until the target queue confirms its durable binding.
    A target refusal is distinct from a later source projection failure.
    The OCaml callbacks supply the actual transactions under intake fences. *)
Module Handoff.

Inductive outcome (A E : Type) := Stored (value : A) | Failed (reason : E).
Arguments Stored {A E} _.
Arguments Failed {A E} _.

Definition authorize {E : Type} (bound : bool) (check : unit -> outcome unit E) :=
  if bound then Stored tt else check tt.

Theorem new_needs_authority E (check : unit -> outcome unit E) :
  authorize false check = Stored tt <-> check tt = Stored tt.
Proof. reflexivity. Qed.

Theorem replay_preserves_authority E (check : unit -> outcome unit E) :
  authorize true check = Stored tt.
Proof. reflexivity. Qed.

Theorem refusal_iff E bound (check : unit -> outcome unit E) reason :
  authorize bound check = Failed reason <-> bound = false /\ check tt = Failed reason.
Proof. destruct bound; simpl; intuition congruence. Qed.

Inductive delivery (T S TE SE : Type) :=
| Target_pending (reason : TE)
| Source_pending (placed : T) (reason : SE)
| Complete (placed : T) (projected : S).
Arguments Target_pending {T S TE SE} _.
Arguments Source_pending {T S TE SE} _ _.
Arguments Complete {T S TE SE} _ _.

Section Transaction.
Context {T S TE SE : Type}.
Variable place : unit -> outcome T TE.
Variable project : unit -> outcome S SE.

Definition deliver :=
  match place tt with
  | Failed reason => Target_pending reason
  | Stored target =>
    match project tt with
    | Failed reason => Source_pending target reason
    | Stored source => Complete target source
    end
  end.

Theorem pending_iff reason :
  deliver = Target_pending reason <-> place tt = Failed reason.
Proof.
  unfold deliver. destruct (place tt), (project tt); intuition congruence.
Qed.

Theorem repair_iff placed reason :
  deliver = Source_pending placed reason <->
    place tt = Stored placed /\ project tt = Failed reason.
Proof.
  unfold deliver. destruct (place tt), (project tt); intuition congruence.
Qed.

Theorem complete_iff placed projected :
  deliver = Complete placed projected <->
    place tt = Stored placed /\ project tt = Stored projected.
Proof.
  unfold deliver. destruct (place tt), (project tt); intuition congruence.
Qed.

Theorem target_failure_independent_of_cleanup reason :
  place tt = Failed reason -> deliver = Target_pending reason.
Proof. intros H. unfold deliver. rewrite H. reflexivity. Qed.

End Transaction.

Theorem retry_after_confirmation T S TE SE (target : T) (source : S)
    (retry : unit -> outcome T TE) (retire : unit -> outcome S SE) :
  retry tt = Stored target ->
  retire tt = Stored source ->
  deliver retry retire = Complete target source.
Proof. intros. apply complete_iff. auto. Qed.

End Handoff.

(** A sender chooses an operation id. A destination persists that pair
    even after consumption. Only a pending entry can absorb a fresh
    delivery. In particular, an outgoing notification about the same
    stimulus is not a pending entry, even during a round trip. *)
Module Destination.

Section Operation.
Context {A : Type} (eqb : A -> A -> bool).
Definition same_key sender operation owner prior :=
  eqb sender owner && eqb operation prior.

Hypothesis reflects : forall a b, eqb a b = true <-> a = b.

Theorem same_key_iff sender operation owner prior :
  same_key sender operation owner prior = true <->
  sender = owner /\ operation = prior.
Proof. unfold same_key. rewrite andb_true_iff, !reflects. tauto. Qed.

Theorem independent_senders sender owner operation :
  sender <> owner -> same_key sender operation owner operation = false.
Proof.
  intro H. destruct (same_key sender operation owner operation) eqn:E; [|reflexivity].
  apply same_key_iff in E. tauto.
Qed.
End Operation.

Inductive action :=
  | Replay | Operation_conflict | Receive | Attach | Source_conflict | Ambiguous.

Section Admission.
Context {B P : Type}.
Variable bound exact : B -> bool.
Variable matches identical : P -> bool.

Definition decide (bindings : list B) (pending : list P) :=
  match find bound bindings with
  | Some b => if exact b then Replay else Operation_conflict
  | None =>
    match filter matches pending with
    | [] => Receive
    | [p] => if identical p then Attach else Source_conflict
    | _ :: _ :: _ => Ambiguous
    end
  end.

Theorem receive_iff bindings pending :
  decide bindings pending = Receive <->
  find bound bindings = None /\ filter matches pending = [].
Proof.
  unfold decide. destruct (find bound bindings) as [b|].
  - destruct (exact b); intuition discriminate.
  - destruct (filter matches pending) as [|p [|p' rest]]; try destruct (identical p);
      intuition congruence.
Qed.

Theorem attach_iff bindings pending :
  decide bindings pending = Attach <->
  find bound bindings = None /\
  exists p, filter matches pending = [p] /\ identical p = true.
Proof.
  unfold decide. destruct (find bound bindings) as [b|].
  - destruct (exact b); intuition discriminate.
  - destruct (filter matches pending) as [|p [|p' rest]].
    + split; [discriminate|intros [_ [? [E _]]]; discriminate].
    + split.
      * destruct (identical p) eqn:E; [|discriminate].
        intro. split; [reflexivity|exists p; auto].
      * intros [_ [x [Ex Hx]]]. inversion Ex; subst. rewrite Hx. reflexivity.
    + split; [discriminate|intros [_ [? [E _]]]; discriminate].
Qed.

Theorem replay_iff bindings pending :
  decide bindings pending = Replay <->
  exists b, find bound bindings = Some b /\ exact b = true.
Proof.
  unfold decide. destruct (find bound bindings) as [b|].
  - split.
    + destruct (exact b) eqn:E; [|discriminate]. intro. exists b; auto.
    + intros [x [Ex Hx]]. inversion Ex; subst. rewrite Hx. reflexivity.
  - split.
    + destruct (filter matches pending) as [|p [|p' rest]]; try destruct (identical p);
        discriminate.
    + intros [? [E _]]. discriminate.
Qed.

Theorem binding_conflict bindings b pending :
  find bound bindings = Some b -> exact b = false ->
  decide bindings pending = Operation_conflict.
Proof. intros Found Other. unfold decide. rewrite Found, Other. reflexivity. Qed.

Theorem after_acceptance bindings b later :
  find bound bindings = None -> bound b = true -> exact b = true ->
  decide (bindings ++ [b]) later = Replay.
Proof.
  intros Fresh Key Exact. apply replay_iff. exists b. split; [|assumption].
  induction bindings as [|x rest IH].
  - simpl. rewrite Key. reflexivity.
  - simpl in *. destruct (bound x); [discriminate|]. now apply IH.
Qed.

Theorem no_pending_return bindings :
  find bound bindings = None -> decide bindings [] = Receive.
Proof. intros H. apply receive_iff. auto. Qed.
End Admission.

End Destination.

(** A previously delivered verdict can return to its original queue.
    Only an exact target binding for the single pending entry permits
    carrying forward evidence about prior outgoing transfers. A digest
    must still be confirmed independently of the pending queue. *)
Module ReturnedVerdict.

Inductive plan := Ordinary (action : Receipt.action) | Sync_return.

Definition route (received : bool) (pending past digest : Verdict.evidence) :=
  match received, pending, past, digest with
  | true, Verdict.Pending, (Verdict.Absent | Verdict.Settled), Verdict.Settled =>
    Sync_return
  | true, Verdict.Pending, Verdict.Settled, Verdict.Absent =>
    Ordinary Receipt.Resume
  | _, _, _, _ => Ordinary (Receipt.route digest (Verdict.combine pending past))
  end.

Theorem unbound pending past digest :
  route false pending past digest =
  Ordinary (Receipt.route digest (Verdict.combine pending past)).
Proof. reflexivity. Qed.

Theorem sync_iff received pending past digest :
  route received pending past digest = Sync_return <->
  received = true /\ pending = Verdict.Pending /\
  (past = Verdict.Absent \/ past = Verdict.Settled) /\ digest = Verdict.Settled.
Proof. destruct received, pending, past, digest; simpl; intuition congruence. Qed.

Theorem after_forwarding digest :
  digest = Verdict.Absent \/ digest = Verdict.Settled ->
  route true Verdict.Pending Verdict.Settled digest =
    match digest with
    | Verdict.Absent => Ordinary Receipt.Resume
    | _ => Sync_return
    end.
Proof. intros [-> | ->]; reflexivity. Qed.

Theorem pending_conflict received past digest :
  route received Verdict.Conflict past digest = Ordinary Receipt.Withhold.
Proof. destruct received, past, digest; reflexivity. Qed.

Theorem history_conflict received pending digest :
  route received pending Verdict.Conflict digest = Ordinary Receipt.Withhold.
Proof. destruct received, pending, digest; reflexivity. Qed.

Theorem digest_conflict received pending past :
  route received pending past Verdict.Conflict = Ordinary Receipt.Withhold.
Proof. destruct received, pending, past; reflexivity. Qed.

Theorem never_insert_return received past digest :
  route received Verdict.Pending past digest <> Ordinary Receipt.Insert.
Proof. destruct received, past, digest; discriminate. Qed.

End ReturnedVerdict.

(** A compact transfer receipt must never erase evidence that a verdict
    finished. A live return is associated with a specific local arrival.
    The receiver certificate, old binding and pending entry must agree. *)
Module VerdictArchive.
Inductive history := Missing | Forwarded | Finished | Invalid.

Definition store (prior : history) (forward : bool) :=
  match prior with
  | Invalid => Invalid
  | Finished => Finished
  | Missing | Forwarded => if forward then Forwarded else Finished
  end.

Definition route prior (received : bool) pending past :=
  let evidence :=
    match prior with
    | Missing => Verdict.Absent
    | Forwarded | Finished => Verdict.Settled
    | Invalid => Verdict.Conflict
    end in
  let eligible := match prior with Missing | Forwarded => received | _ => false end in
  ReturnedVerdict.route eligible pending past evidence.

Theorem completion_absorbs prior direction :
  prior <> Invalid -> store (store prior false) direction = Finished.
Proof. destruct prior; intuition congruence. Qed.

Theorem projection_order prior first second :
  store (store prior first) second = store (store prior second) first.
Proof. destruct prior, first, second; reflexivity. Qed.

Theorem replay prior direction :
  store (store prior direction) direction = store prior direction.
Proof. destruct prior, direction; reflexivity. Qed.

Theorem terminal_blocks_reinsertion received past :
  route Finished received Verdict.Pending past = ReturnedVerdict.Ordinary Receipt.Withhold.
Proof. destruct past; reflexivity. Qed.

Theorem invalid_withheld received pending past :
  route Invalid received pending past = ReturnedVerdict.Ordinary Receipt.Withhold.
Proof. destruct pending, past; reflexivity. Qed.

Theorem returned_iff prior received pending past :
  route prior received pending past = ReturnedVerdict.Sync_return <->
  prior = Forwarded /\ received = true /\ pending = Verdict.Pending /\
  (past = Verdict.Absent \/ past = Verdict.Settled).
Proof.
  unfold route. rewrite ReturnedVerdict.sync_iff.
  destruct prior; simpl; intuition congruence.
Qed.

Theorem old_binding_alone past :
  route Forwarded false Verdict.Pending past = ReturnedVerdict.Ordinary Receipt.Withhold.
Proof. destruct past; reflexivity. Qed.

End VerdictArchive.

(** Compare two observations about the same occurrence at one Keeper.
    The lower local admission may precede another admission only after a
    transfer. Projection order, time and the remote revision do not rank
    the local admissions. Ties require the very same disposition. *)
Module Generation.
Inductive choice := Keep | Replace | Conflict.

(** Ordinary insertion has no receiving transfer binding. Check the
    owner's pending, outbox and projected rows before opening the
    archive. An unreadable file is not evidence of absence. *)
Section Intake.
Context {W E : Type} (archive : unit -> Handoff.outcome (option W) E).

Definition ordinary (occupied : bool) : Handoff.outcome bool E :=
  if occupied then Handoff.Stored false else
    match archive tt with
    | Handoff.Stored None => Handoff.Stored true
    | Handoff.Stored (Some _) => Handoff.Stored false
    | Handoff.Failed reason => Handoff.Failed reason
    end.

Theorem fresh_iff occupied :
  ordinary occupied = Handoff.Stored true <->
    occupied = false /\ archive tt = Handoff.Stored None.
Proof.
  unfold ordinary. destruct occupied, (archive tt) as [[w|]|e]; intuition discriminate.
Qed.

Theorem occupied_or_archived occupied :
  ordinary occupied = Handoff.Stored false <->
    occupied = true \/ exists w, archive tt = Handoff.Stored (Some w).
Proof.
  unfold ordinary. destruct occupied; [intuition|].
  destruct (archive tt) as [[w|]|e].
  - split; auto. intro. right. now exists w.
  - split; [discriminate|]. intros [H|[w H]]; discriminate.
  - split; [discriminate|]. intros [H|[w H]]; discriminate.
Qed.

Theorem archive_failure occupied reason :
  ordinary occupied = Handoff.Failed reason <->
    occupied = false /\ archive tt = Handoff.Failed reason.
Proof.
  unfold ordinary. destruct occupied, (archive tt) as [[w|]|e]; intuition congruence.
Qed.
End Intake.

Section Order.
Context {A : Type} (before : A -> A -> bool).

Definition select (left right : A) (forward_left forward_right : bool)
                  (identical compatible : unit -> bool) :=
  if before left right then
    if forward_left && compatible tt then Replace else Conflict
  else if before right left then
    if forward_right && compatible tt then Keep else Conflict
  else if identical tt then Keep else Conflict.

Theorem replace_iff left right f g exact compatible :
  select left right f g exact compatible = Replace <->
  before left right = true /\ f = true /\ compatible tt = true.
Proof.
  unfold select. destruct (before left right), (before right left),
    f, g, (exact tt), (compatible tt); simpl; intuition congruence.
Qed.

Theorem cannot_replace_terminal left right g exact compatible :
  select left right false g exact compatible <> Replace.
Proof. intros H. apply replace_iff in H. intuition discriminate. Qed.

Hypothesis irreflexive : forall x, before x x = false.
Hypothesis asymmetric : forall x y, before x y = true -> before y x = false.
Hypothesis transitive : forall x y z, before x y = true -> before y z = true -> before x z = true.

Theorem same_generation x f g exact compatible :
  select x x f g exact compatible = if exact tt then Keep else Conflict.
Proof. unfold select. now rewrite irreflexive. Qed.

Theorem order_independent old recent f exact compatible :
  before old recent = true -> compatible tt = true ->
  select old recent true f exact compatible = Replace /\
  select recent old f true exact compatible = Keep.
Proof.
  intros Lt Match. unfold select. rewrite Lt, (asymmetric _ _ Lt), Match.
  auto.
Qed.

Theorem late_terminal_conflict old recent f exact compatible :
  before old recent = true ->
  select recent old f false exact compatible = Conflict.
Proof. intro Lt. unfold select. now rewrite Lt, (asymmetric _ _ Lt). Qed.

Theorem different_sources old recent f g exact compatible :
  before old recent = true -> compatible tt = false ->
  select old recent f g exact compatible = Conflict /\
  select recent old g f exact compatible = Conflict.
Proof.
  intros Lt Ne. unfold select. rewrite Lt, (asymmetric _ _ Lt), Ne.
  destruct f; auto.
Qed.

Theorem multiple_returns old middle recent f exact compatible :
  before old middle = true -> before middle recent = true ->
  compatible tt = true ->
  select recent middle f true exact compatible = Keep /\
  select recent old f true exact compatible = Keep.
Proof.
  intros L M Match.
  split; [apply (proj2 (order_independent _ _ f exact compatible M Match)) |
    apply (proj2 (order_independent _ _ f exact compatible (transitive _ _ _ L M) Match))].
Qed.
(** Even a valid transfer return must use the projection path.
    With a previous receipt held only in the archive, an unbound
    insertion cannot claim a new generation under the same post. *)
Theorem return_only {W E} (archive : unit -> Handoff.outcome (option W) E)
                     old recent f exact compatible w :
  before old recent = true -> compatible tt = true ->
  archive tt = Handoff.Stored (Some w) ->
  ordinary archive false = Handoff.Stored false /\
  select old recent true f exact compatible = Replace /\
  select old recent false f exact compatible = Conflict.
Proof.
  intros Lt Match Stored. split.
  - apply occupied_or_archived. right. now exists w.
  - unfold select. now rewrite Lt, Match.
Qed.
End Order.

(** The consumer sorts observations of one occurrence by its local
    revision. An identical copy in the archive is coalesced before this
    walk. Every other predecessor must be a compatible transfer. *)
Inductive resolution (A : Type) :=
| Selected (current : A)
| Disputed (prior incoming : A).
Arguments Selected {A} _.
Arguments Disputed {A} _ _.

Fixpoint walk {A} (step : A -> A -> choice) (current : A) remaining :=
  match remaining with
  | [] => Selected current
  | next :: rest =>
    match step current next with
    | Replace => walk step next rest
    | Keep => walk step current rest
    | Conflict => Disputed current next
    end
  end.

Section Chain.
Context {A : Type} (before : A -> A -> bool)
  (forwarded : A -> bool) (compatible : A -> A -> bool).

Definition compare_rows a b :=
  select before a b (forwarded a) (forwarded b)
         (fun _ => false) (fun _ => compatible a b).

Fixpoint ordered (first : A) others :=
  match others with
  | [] => True
  | next :: rest => before next first = false /\ ordered next rest
  end.

Fixpoint transfers (first : A) others :=
  match others with
  | [] => True
  | next :: rest =>
    before first next = true /\ forwarded first = true /\
    compatible first next = true /\ transfers next rest
  end.

Fixpoint newest (first : A) others :=
  match others with [] => first | next :: rest => newest next rest end.

Theorem selected_iff first others result :
  ordered first others ->
  walk compare_rows first others = Selected result <->
    transfers first others /\ newest first others = result.
Proof.
  revert first. induction others as [|next rest IH]; intros first Order.
  - cbn; intuition congruence.
  - cbn [ordered] in Order. destruct Order as [Not_earlier Order].
    cbn [walk transfers]. unfold compare_rows at 1. unfold select.
    cbn [newest]. rewrite Not_earlier.
    destruct (before first next), (forwarded first), (compatible first next);
      cbn [andb]; try (intuition discriminate).
    rewrite IH by exact Order. intuition.
Qed.

Theorem prior_terminal_blocks first next rest :
  before next first = false -> forwarded first = false ->
  walk compare_rows first (next :: rest) = Disputed first next.
Proof.
  intros Order Stopped. cbn [walk]. unfold compare_rows, select.
  rewrite Order, Stopped. now destruct (before first next).
Qed.

Theorem same_generation_blocks first next rest :
  before first next = false -> before next first = false ->
  walk compare_rows first (next :: rest) = Disputed first next.
Proof.
  intros L R. cbn [walk]. unfold compare_rows, select. now rewrite L, R.
Qed.
End Chain.
(** A receiving operation at this owner can justify one distinct
    interval of the local history. Its admission precedes or equals the
    observed revision, since a later priority edit can advance that
    revision. A pending entry also has to keep the arrival that the
    receiver assigned. No sender revision participates in this order. *)
Section Receiving.
Context {Revision Ticket Transfer : Type}
  (earlier : Revision -> Revision -> bool).

Definition covers (lower upper received : Revision) :=
  earlier lower received && negb (earlier upper received).

Definition linked (lower upper : Revision) (live : Ticket -> bool)
    (inspect : Transfer -> option (Revision * Ticket)) (receipts : list Transfer) :=
  existsb (fun t =>
    match inspect t with
    | Some (received, arrival) => covers lower upper received && live arrival
    | None => false
    end) receipts.

Theorem linked_iff lower upper live inspect receipts :
  linked lower upper live inspect receipts = true <->
    exists t received arrival,
      In t receipts /\ inspect t = Some (received, arrival) /\
      earlier lower received = true /\ earlier upper received = false /\
      live arrival = true.
Proof.
  unfold linked. rewrite existsb_exists. split.
  - intros [t [Member Used]]. destruct (inspect t) as [[r a]|] eqn:Read; [|discriminate].
    unfold covers in Used. rewrite !andb_true_iff, negb_true_iff in Used.
    exists t, r, a. tauto.
  - intros [t [r [a [Member [Read [L [H Live]]]]]]].
    exists t. split; [exact Member|]. now rewrite Read; unfold covers; rewrite L, H, Live.
Qed.

Theorem disjoint_intervals first middle last received :
  covers first middle received = true -> covers middle last received = false.
Proof.
  unfold covers. destruct (earlier middle received); simpl; auto.
  now rewrite andb_false_r.
Qed.

Theorem unbound lower upper live inspect receipts :
  (forall t r a, In t receipts -> inspect t = Some (r, a) ->
     earlier lower r = false \/ earlier upper r = true \/ live a = false) ->
  linked lower upper live inspect receipts = false.
Proof.
  intro Invalid. destruct (linked lower upper live inspect receipts) eqn:Found; auto.
  apply linked_iff in Found as [t [r [a [Member [Read [L [H Live]]]]]]].
  specialize (Invalid t r a Member Read). intuition congruence.
Qed.

(** Only after resolving the history without the single restored
    pending entry may the clock ignore that copy. *)
Definition retired (previous current : Revision) (recorded same_source : bool) :=
  recorded && earlier previous current && same_source.

Theorem retired_iff previous current recorded same_source :
  retired previous current recorded same_source = true <->
    recorded = true /\ earlier previous current = true /\ same_source = true.
Proof. unfold retired. rewrite !andb_true_iff. tauto. Qed.
End Receiving.

(** The enclosing post is the lookup key. An older unrouted wake can
    omit its inner identifier. A nonempty disagreement is never an
    omission. The adapter checks the same source at intake and recovery. *)
Definition address (named agrees omitted routed : bool) :=
  named && (agrees || (omitted && negb routed)).

Theorem address_iff named agrees omitted routed :
  address named agrees omitted routed = true <->
    named = true /\ (agrees = true \/ (omitted = true /\ routed = false)).
Proof.
  unfold address. rewrite andb_true_iff, orb_true_iff, andb_true_iff, negb_true_iff.
  reflexivity.
Qed.

Theorem renamed named routed :
  address named false false routed = false.
Proof. now destruct named. Qed.

(** The queue callback has no disposition receipt. A write on that
    path must retain every pending schedule arrival. Reconciliation
    preserves an arrival only for the same immutable entry. *)
Definition retained {A : Type} (present : A -> bool) (prior : list A) :=
  forallb present prior.

Theorem retained_iff {A : Type} (present : A -> bool) prior :
  retained present prior = true <-> forall k, In k prior -> present k = true.
Proof. apply forallb_forall. Qed.

Theorem removal_refused {A : Type} (present : A -> bool) prior k :
  In k prior -> present k = false -> retained present prior = false.
Proof.
  intros Member Missing. destruct (retained present prior) eqn:Kept; auto.
  rewrite retained_iff in Kept. specialize (Kept k Member). congruence.
Qed.


(** A failed target commit can leave a stamp. A retry may see
    unrelated arrivals, but the saved insertion must still follow
    every earlier local disposition of this same occurrence. *)
Definition reissue {A T : Type} (earlier : A -> A -> bool) (lt : T -> T -> bool)
    (saved proposed : A * T) (previous : list A) :=
  negb (earlier (fst proposed) (fst saved)) &&
  negb (lt (snd proposed) (snd saved)) &&
  forallb (fun old => earlier old (fst saved)) previous.

Theorem reissue_iff {A T : Type} (earlier : A -> A -> bool) (lt : T -> T -> bool)
    r a s b previous :
  reissue earlier lt (r, a) (s, b) previous = true <->
    earlier s r = false /\ lt b a = false /\
    forall old, In old previous -> earlier old r = true.
Proof.
  unfold reissue. cbn. rewrite !andb_true_iff, !negb_true_iff, forallb_forall.
  tauto.
Qed.

Theorem old_receiver_refused {A T : Type} (earlier : A -> A -> bool) (lt : T -> T -> bool)
    r a s b previous old :
  In old previous -> earlier old r = false ->
  reissue earlier lt (r, a) (s, b) previous = false.
Proof.
  intros Member Stale. destruct (reissue earlier lt (r, a) (s, b) previous) eqn:Decision; auto.
  apply reissue_iff in Decision as [_ [_ Prior]].
  specialize (Prior old Member). congruence.
Qed.


(** The operation key is shared by insertion and attachment. Even if
    the projection disappears, recovery must preserve the original
    action. Only an insertion can witness a return. *)
Inductive reception := Inserted | Attached.

Definition evidence {A : Type} (kind : reception) (stamp : A) :=
  match kind with Inserted => Some stamp | Attached => None end.

Definition resume {R T : Type} (earlier : R -> R -> bool) (lt eqb : T -> T -> bool)
    (old next : reception) (saved proposed : R * T) (previous : unit -> list R) :=
  match old, next with
  | Inserted, Inserted => reissue earlier lt saved proposed (previous tt)
  | Attached, Attached => eqb (snd saved) (snd proposed)
  | Inserted, Attached | Attached, Inserted => false
  end.

Theorem preserves_kind {R T : Type} (earlier : R -> R -> bool) (lt eqb : T -> T -> bool)
    old next saved proposed previous :
  resume earlier lt eqb old next saved proposed previous = true -> old = next.
Proof. destruct old, next; cbn; congruence. Qed.

Theorem attach_only {R T : Type} (earlier : R -> R -> bool) (lt eqb : T -> T -> bool)
    next saved proposed previous :
  evidence Attached saved = None /\
  (resume earlier lt eqb Attached next saved proposed previous = true <->
    next = Attached /\ eqb (snd saved) (snd proposed) = true).
Proof. destruct next; cbn; intuition discriminate. Qed.

Theorem attach_not_receiving {R T X : Type} (earlier : R -> R -> bool)
    (stamp : X -> R * T) lower upper live receipts :
  linked earlier lower upper live (fun x => evidence Attached (stamp x)) receipts = false.
Proof. apply unbound. intros t r a Member Read. discriminate. Qed.

End Generation.

(** A request can reuse a target observation only when it followed the
    observation of the delegating owner. Cross-file disagreement can
    reflect two different instants. Re-read that path once. Do not turn
    an unreadable owner or a persistent disagreement into absence. *)
Module Observation.
Definition reusable {A} (before : A -> A -> bool) fresh source observed :=
  negb fresh && before source observed.

Theorem reuse_iff {A} (before : A -> A -> bool) fresh source observed :
  reusable before fresh source observed = true <->
  fresh = false /\ before source observed = true.
Proof. unfold reusable. rewrite andb_true_iff, negb_true_iff. reflexivity. Qed.

Inductive failure (E : Type) := Unavailable (error : E) | Inconsistent (error : E).
Arguments Unavailable {E} _.
Arguments Inconsistent {E} _.

Section Read.
Context {A E : Type}.
Variable read : bool -> Handoff.outcome A (failure E).
Definition resolve :=
  match read false with
  | Handoff.Failed (Inconsistent _) => read true
  | Handoff.Failed (Unavailable e) => Handoff.Failed (Unavailable e)
  | Handoff.Stored value => Handoff.Stored value
  end.

Theorem stable value :
  read false = Handoff.Stored value -> resolve = Handoff.Stored value.
Proof. intro H. unfold resolve. now rewrite H. Qed.

Theorem no_retry_for_io e :
  read false = Handoff.Failed (Unavailable e) ->
  resolve = Handoff.Failed (Unavailable e).
Proof. intro H. unfold resolve. now rewrite H. Qed.

Theorem reread e :
  read false = Handoff.Failed (Inconsistent e) -> resolve = read true.
Proof. intro H. unfold resolve. now rewrite H. Qed.

Theorem confirmed_disagreement first last :
  read false = Handoff.Failed (Inconsistent first) ->
  read true = Handoff.Failed (Inconsistent last) ->
  resolve = Handoff.Failed (Inconsistent last).
Proof. intros H K. rewrite (reread first H). exact K. Qed.
End Read.
End Observation.

(** Validate an incoming Task verdict against the same evidence used by
    ordinary delivery. A new receiving binding cannot manufacture proof
    of a previously installed arrival. Exact replays are handled before
    this decision, including after consumption. *)
Module TransferAdmission.

Inductive action := No_marker | Save_return | Confirm_return | Refuse.

Definition plan (new_entry eligible : bool) prior pending past :=
  match VerdictArchive.route prior eligible pending past with
  | ReturnedVerdict.Ordinary Receipt.Resume =>
    match past with
    | Verdict.Absent => No_marker
    | Verdict.Settled => if new_entry then Save_return else Confirm_return
    | Verdict.Pending | Verdict.Conflict => Refuse
    end
  | ReturnedVerdict.Sync_return => if new_entry then Save_return else Confirm_return
  | ReturnedVerdict.Ordinary (Receipt.Insert | Receipt.Confirm_queue | Receipt.Sync_digest | Receipt.Withhold) => Refuse
  end.

Theorem finished_no_entry fresh eligible pending past :
  plan fresh eligible VerdictArchive.Finished pending past = Refuse.
Proof. destruct fresh, eligible, pending, past; reflexivity. Qed.

Theorem invalid_no_entry fresh eligible pending past :
  plan fresh eligible VerdictArchive.Invalid pending past = Refuse.
Proof. destruct fresh, eligible, pending, past; reflexivity. Qed.

Theorem attach_never_creates eligible prior pending past :
  plan false eligible prior pending past <> Save_return.
Proof. unfold plan. destruct (VerdictArchive.route prior eligible pending past) as [[]|];
  destruct past; discriminate. Qed.

Theorem needs_binding fresh past :
  plan fresh false VerdictArchive.Forwarded Verdict.Pending past = Refuse.
Proof. destruct fresh, past; reflexivity. Qed.

Theorem confirmed_return fresh eligible :
  plan fresh eligible VerdictArchive.Forwarded Verdict.Pending Verdict.Absent =
    if eligible then if fresh then Save_return else Confirm_return else Refuse.
Proof. destruct fresh, eligible; reflexivity. Qed.

Theorem forward_only fresh eligible :
  plan fresh eligible VerdictArchive.Missing Verdict.Pending Verdict.Settled =
    if eligible then if fresh then Save_return else Confirm_return else Refuse.
Proof. destruct fresh, eligible; reflexivity. Qed.

Theorem first_delivery fresh eligible :
  plan fresh eligible VerdictArchive.Missing Verdict.Pending Verdict.Absent = No_marker.
Proof. destruct fresh, eligible; reflexivity. Qed.

End TransferAdmission.

(** Older versions could retire the source before the destination was
    confirmed. The compact source proves a past submission. Only a
    matching full intent can still authorize installation. A matching
    destination copy, even one already consumed, permits confirmation. *)
Module Restoration.
Inductive decision (A : Type) :=
  | Install (intent : A) | Confirm (binding : A) | Incomplete.
Arguments Install {A} _.
Arguments Confirm {A} _.
Arguments Incomplete {A}.

Section Witness.
Context {A : Type}.
Variable matches : A -> bool.

Definition decide (intent : option A) (bindings : list A) :=
  match intent with
  | Some i => if matches i then Install i else Incomplete
  | None =>
    match find matches bindings with
    | Some b => Confirm b
    | None => Incomplete
    end
  end.

Theorem install_iff intent bindings i :
  decide intent bindings = Install i <-> intent = Some i /\ matches i = true.
Proof.
  split.
  - unfold decide. destruct intent as [j|].
    + destruct (matches j) eqn:E; [|discriminate]. intro H. inversion H; subst. auto.
    + destruct (find matches bindings); discriminate.
  - intros [-> Match]. unfold decide. now rewrite Match.
Qed.

Theorem confirm_iff intent bindings b :
  decide intent bindings = Confirm b <->
  intent = None /\ find matches bindings = Some b.
Proof.
  split.
  - unfold decide. destruct intent as [i|].
    + destruct (matches i); discriminate.
    + destruct (find matches bindings); intuition congruence.
  - intros [-> Found]. unfold decide. now rewrite Found.
Qed.

Theorem confirm_has_evidence intent bindings b :
  decide intent bindings = Confirm b -> In b bindings /\ matches b = true.
Proof. rewrite confirm_iff. intros [_ Found]. now apply find_some. Qed.

Theorem intent_mismatch i bindings :
  matches i = false -> decide (Some i) bindings = Incomplete.
Proof. intro E. unfold decide. now rewrite E. Qed.

Theorem compact_alone : decide None [] = Incomplete.
Proof. reflexivity. Qed.

End Witness.
End Restoration.

(** A manual operation id is local to one sender. An ordinary operator
    first records a queue transition. Paused work first records an intent.
    Under the common writer lock, each first write consults the other
    store. A confirmed intent may then project its OWN queue transition.
    Replays of a known owner follow the separate exact payload checks. *)
Module Claim.
Import Handoff.

Definition claim {A E : Type}
    (occupied : unit -> outcome bool E) (save : unit -> outcome A E)
    : outcome (option A) E :=
  match occupied tt with
  | Failed e => Failed e
  | Stored true => Stored None
  | Stored false =>
    match save tt with
    | Failed e => Failed e
    | Stored a => Stored (Some a)
    end
  end.

Section ClaimResult.
Context {A E : Type}.
Variable probe : unit -> outcome bool E.
Variable save : unit -> outcome A E.

Theorem applied_iff a : claim probe save = Stored (Some a) <->
  probe tt = Stored false /\ save tt = Stored a.
Proof.
  unfold claim. destruct (probe tt) as [[]|], (save tt); intuition congruence.
Qed.

Theorem occupied_iff : claim probe save = Stored None <-> probe tt = Stored true.
Proof.
  unfold claim. destruct (probe tt) as [[]|], (save tt); intuition congruence.
Qed.

Theorem failure_iff e : claim probe save = Failed e <->
  probe tt = Failed e \/ (probe tt = Stored false /\ save tt = Failed e).
Proof.
  unfold claim. destruct (probe tt) as [[]|], (save tt); intuition congruence.
Qed.

Theorem refused_no_write other : probe tt <> Stored false ->
  claim probe save = claim probe other.
Proof.
  unfold claim. destruct (probe tt) as [[]|]; intros; congruence.
Qed.
End ClaimResult.

(** One visible operation, up to deliberate retirement of the retained
    evidence. A failed write can be visible after rename. The next holder
    must observe its actual durable state, regardless of prior replies. *)
Inductive origin := Queue | Intent.
Definition same (a b : origin) :=
  match a, b with
  | Queue, Queue | Intent, Intent => true
  | _, _ => false
  end.

Definition first (owner : option origin) (request : origin) :=
  let other := match owner with
    | None => false
    | Some prior => negb (same prior request)
    end in
  match @claim origin unit (fun _ => Stored other) (fun _ => Stored request) with
  | Stored (Some recorded) => Some recorded
  | _ => owner
  end.

Theorem vacancy request : first None request = Some request.
Proof. reflexivity. Qed.

Theorem ownership prior request : first (Some prior) request = Some prior.
Proof. destruct prior, request; reflexivity. Qed.

Theorem interleavings prior later :
  fold_left first later (Some prior) = Some prior.
Proof.
  induction later as [|next rest IH]; simpl; [reflexivity|].
  now rewrite ownership.
Qed.

Theorem first_visible request later :
  fold_left first (request :: later) None = Some request.
Proof. simpl. apply interleavings. Qed.

End Claim.

(** A historical lookup trimmed the producer for metadata, but kept its
    original spelling in a queued approval. A possible legacy destination
    prevents retirement without authorizing a new delivery. An explicit
    transfer changes the recipient, never the producer. *)
Module VerdictProducer.

Inductive spelling := Exact | Padded | Blank.
Definition classify {name : Type} (equal : name -> name -> bool)
    (empty raw trimmed : name) : spelling :=
  if equal trimmed empty then Blank else
  if equal raw trimmed then Exact else Padded.

Inductive route (name : Type) :=
  | Deliver (keeper : name)
  | No_queue
  | Ambiguous.
Arguments Deliver {name}.
Arguments No_queue {name}.
Arguments Ambiguous {name}.

(** A successful, read-only lookup. A lookup error never reaches this
    decision. [None] is an established absence, including a blank name. *)
Definition resolve {name : Type} (written : spelling)
    (destination : option name) : route name :=
  match destination with
  | None => No_queue
  | Some keeper =>
    match written with Exact => Deliver keeper | Padded | Blank => Ambiguous end
  end.

(** Only an approval encodes its original producer. Rejection standing
    is checked against the Task relation before consumption. *)
Definition admissible (finite : bool) (producer : option spelling) :=
  match producer with
  | Some Padded | Some Blank => false
  | Some Exact | None => finite
  end.

Theorem absent_iff name written (destination : option name) :
  resolve written destination = No_queue <-> destination = None.
Proof. destruct written, destination; simpl; intuition congruence. Qed.

Theorem legacy_held name (keeper : name) :
  resolve Padded (Some keeper) = Ambiguous /\
  admissible true (Some Padded) = false.
Proof. split; reflexivity. Qed.

Theorem rejection_needs_time finite :
  admissible finite None = true <-> finite = true.
Proof. reflexivity. Qed.

Section Comparison.
Variable name : Type.
Variable equal : name -> name -> bool.
Hypothesis equality : forall x y, equal x y = true <-> x = y.
Variable empty raw trimmed : name.
Let written := classify equal empty raw trimmed.

Theorem exact_iff :
  written = Exact <-> trimmed <> empty /\ raw = trimmed.
Proof.
  unfold written, classify.
  destruct (equal trimmed empty) eqn:E.
  - apply equality in E. intuition congruence.
  - assert (Ne : trimmed <> empty) by (intro H; apply equality in H; congruence).
    destruct (equal raw trimmed) eqn:R.
    + apply equality in R. intuition congruence.
    + assert (Different : raw <> trimmed) by (intro H; apply equality in H; congruence).
      intuition congruence.
Qed.

Theorem deliver_iff destination (keeper : name) :
  resolve written destination = Deliver keeper <->
    trimmed <> empty /\ raw = trimmed /\ destination = Some keeper.
Proof.
  assert (Step : resolve written destination = Deliver keeper <->
    written = Exact /\ destination = Some keeper).
  { destruct written, destination; simpl; intuition congruence. }
  now rewrite Step, exact_iff, and_assoc.
Qed.

Theorem approval_iff finite :
  admissible finite (Some written) = true <->
    finite = true /\ trimmed <> empty /\ raw = trimmed.
Proof.
  rewrite <- exact_iff. destruct written, finite; simpl; intuition congruence.
Qed.

Theorem approved_projection finite destination (keeper : name) :
  resolve written destination = Deliver keeper -> finite = true ->
  admissible finite (Some written) = true.
Proof. rewrite deliver_iff, approval_iff. intuition. Qed.

End Comparison.
End VerdictProducer.

(** A Board candidate can be consumed by the Keeper while its producer
    still owes a consumption write. The queue and its retirement evidence
    are scanned independently. A durable receipt can coexist with the sole
    live row after an interrupted ACK or an explicit transfer back. *)
Module BoardDelivery.
Import Verdict.

Definition route (live retired : evidence) : decision :=
  match live, retired with
  | Absent, Absent => Insert
  | Pending, (Absent | Settled) => Resume
  | Absent, Settled => Confirm
  | _, _ => Withhold
  end.

Theorem insert_iff live retired :
  route live retired = Insert <-> live = Absent /\ retired = Absent.
Proof. destruct live, retired; simpl; intuition congruence. Qed.

Theorem resume_iff live retired :
  route live retired = Resume <->
  live = Pending /\ (retired = Absent \/ retired = Settled).
Proof. destruct live, retired; simpl; intuition congruence. Qed.

Theorem confirm_iff live retired :
  route live retired = Confirm <-> live = Absent /\ retired = Settled.
Proof. destruct live, retired; simpl; intuition congruence. Qed.

Theorem insert_needs_two_empty_scans pending history digest :
  route (fold_left combine pending Absent) (fold_left combine history digest) = Insert <->
  digest = Absent /\ Forall (fun e => e = Absent) (pending ++ history).
Proof.
  rewrite !left_scan, insert_iff, Forall_app, <- !Verdict.insert_iff.
  destruct digest, (collect pending), (collect history); simpl; intuition congruence.
Qed.

Theorem conflict_at_any_position prefix suffix other :
  let bad := fold_left combine (prefix ++ Conflict :: suffix) Absent in
  route bad other = Withhold /\ route other bad = Withhold.
Proof.
  rewrite left_scan, evidence_append.
  change (let bad := combine Absent (combine (collect prefix) (combine Conflict (collect suffix)))
          in route bad other = Withhold /\ route other bad = Withhold).
  destruct (collect prefix), (collect suffix), other; split; reflexivity.
Qed.

Theorem archive_preserves_route live remaining :
  route live (fold_left combine (Settled :: remaining) Absent) =
  route live (fold_left combine remaining Settled).
Proof. reflexivity. Qed.
(** Only a complete negative can authorize a first insertion when a
    pre-upgrade transition may still be present in the reaction ledger. *)
Inductive recovery := Fresh | Restore | Refuse | Unavailable.
Definition recover evidence :=
  match evidence with
  | Retained.Missing => Fresh
  | Retained.Import => Restore
  | Retained.Disagrees => Refuse
  | Retained.Incomplete => Unavailable
  end.

Theorem unavailable_iff {A : Type} eqb (key : A) entry complete :
  recover (Retained.lookup eqb key entry complete) = Unavailable <->
  entry = None /\ complete = false.
Proof.
  unfold Retained.lookup. destruct entry as [[x|]|], complete;
    try destruct (eqb x key); simpl; intuition congruence.
Qed.

Theorem fresh_iff {A : Type} eqb (key : A) entry complete :
  recover (Retained.lookup eqb key entry complete) = Fresh <->
  entry = None /\ complete = true.
Proof.
  rewrite <- (Retained.missing_iff eqb key).
  destruct (Retained.lookup eqb key entry complete); simpl; intuition congruence.
Qed.

Theorem restore_iff {A : Type} eqb (key : A) entry complete
    (reflects : forall x y, eqb x y = true <-> x = y) :
  recover (Retained.lookup eqb key entry complete) = Restore <->
  entry = Some (Retained.Exact key).
Proof.
  rewrite <- (Retained.import_iff eqb reflects key entry complete).
  destruct (Retained.lookup eqb key entry complete); simpl; intuition congruence.
Qed.
End BoardDelivery.

(** A unique-post intake reads pending entries and the transition
    outbox from a single queue revision. Only a vacant slot may ask
    about older receipts. The insertion closure is a capability local
    to that revision. It never leaves the transaction. *)
Module Admission.
Import Handoff.
Section Evidence.
Context {I E : Type}.
Definition available (queue : outcome (option I) E)
    (earlier : unit -> outcome bool E) :=
  match queue with
  | Failed reason => Failed reason
  | Stored None => Stored None
  | Stored (Some write) =>
      match earlier tt with
      | Failed reason => Failed reason
      | Stored held => Stored (if held then None else Some write)
      end
  end.

Definition held (decision : outcome (option I) E) :=
  match decision with
  | Stored (Some _) => Stored false
  | Stored None => Stored true
  | Failed reason => Failed reason
  end.

Theorem fresh_iff queue earlier write :
  available queue earlier = Stored (Some write) <->
  queue = Stored (Some write) /\ earlier tt = Stored false.
Proof.
  unfold available. destruct queue as [[w|]|e], (earlier tt) as [[|]|err];
    intuition congruence.
Qed.

Theorem held_iff queue earlier :
  held (available queue earlier) = Stored true <->
  queue = Stored None \/
    (exists w, queue = Stored (Some w) /\ earlier tt = Stored true).
Proof.
  split.
  - intro Held. destruct queue as [[w|]|e]; [|now left|discriminate].
    unfold available in Held. destruct (earlier tt) as [[|]|err] eqn:Read; try discriminate.
    right. exists w. auto.
  - intros [->|[w [-> H]]]; [reflexivity|]. unfold available. rewrite H. reflexivity.
Qed.

Theorem missing_iff queue earlier :
  held (available queue earlier) = Stored false <->
  exists w, queue = Stored (Some w) /\ earlier tt = Stored false.
Proof.
  split.
  - unfold held. destruct (available queue earlier) as [[w|]|e] eqn:Result;
      try discriminate. intros _. exists w. now apply fresh_iff.
  - intros [w Facts]. rewrite (proj2 (fresh_iff _ _ w) Facts). reflexivity.
Qed.

Theorem unread_iff queue earlier reason :
  held (available queue earlier) = Failed reason <->
  queue = Failed reason \/
    (exists w, queue = Stored (Some w) /\ earlier tt = Failed reason).
Proof.
  split.
  - intro Unread. destruct queue as [[w|]|e]; [|discriminate|left; now inversion Unread].
    unfold available in Unread. destruct (earlier tt) as [[|]|err] eqn:Read; try discriminate.
    right. exists w. split; [reflexivity|]. now inversion Unread.
  - intros [->|[w [-> H]]]; [reflexivity|]. unfold available. rewrite H. reflexivity.
Qed.
End Evidence.
End Admission.

(** * One ordered admission of unowned result hints

    The queue and its transition outbox seed the index. It uses the
    producer's admission identity, not the identity used to acknowledge
    a specific queue entry. The caller commits the bounded prefix once.
    A later discovery still sees each deferred receipt in its outbox. *)
Module WakeBatch.
Section Ordered.
Context {A K Index : Type}.
Variable key : A -> K.
Variable mem : K -> Index -> bool.
Variable add : K -> Index -> Index.

(* [true] means there is a new item without a slot. An exact fit,
   including any number of subsequent retries, succeeds. *)
Fixpoint scan (room : nat) (seen : Index) (xs acc : list A) : list A * bool :=
  match xs with
  | [] => (acc, false)
  | x :: rest =>
      let k := key x in
      if mem k seen then scan room seen rest acc
      else match room with
           | O => (acc, true)
           | S n => scan n (add k seen) rest (x :: acc)
           end
  end.

Definition select room seen xs :=
  let '(backwards, deferred) := scan room seen xs [] in
  (rev_append backwards [], deferred).

Inductive prefix : nat -> Index -> list A -> list A -> bool -> Prop :=
| Empty n s : prefix n s [] [] false
| Retry n s x xs ys b :
    mem (key x) s = true -> prefix n s xs ys b ->
    prefix n s (x :: xs) ys b
| Full s x xs : mem (key x) s = false -> prefix 0 s (x :: xs) [] true
| Admit n s x xs ys b :
    mem (key x) s = false -> prefix n (add (key x) s) xs ys b ->
    prefix (S n) s (x :: xs) (x :: ys) b.

Lemma scan_prefix xs n s acc :
  exists ys b, prefix n s xs ys b /\ scan n s xs acc = (rev ys ++ acc, b).
Proof.
  revert n s acc. induction xs as [|x xs IH]; intros n s acc.
  - exists [], false. split; [constructor | reflexivity].
  - cbn [scan]. destruct (mem (key x) s) eqn:Found.
    + destruct (IH n s acc) as (ys & b & P & H).
      exists ys, b. split; [now constructor | exact H].
    + destruct n as [|n].
      * exists [], true. split; [now constructor | reflexivity].
      * destruct (IH n (add (key x) s) (x :: acc)) as (ys & b & P & H).
        exists (x :: ys), b. split; [now constructor 4 |].
        cbn [rev]. rewrite <- app_assoc. exact H.
Qed.

Theorem ordered xs n s ys b :
  select n s xs = (ys,b) -> prefix n s xs ys b.
Proof.
  unfold select. destruct (scan_prefix xs n s []) as (zs & c & P & H).
  rewrite H, app_nil_r, rev_append_rev, app_nil_r, rev_involutive.
  intros E. inversion E; subst. exact P.
Qed.

Theorem capacity n s xs ys b : prefix n s xs ys b ->
    length ys <= n /\ (b = true -> length ys = n).
Proof.
  intro P. induction P; cbn.
  - split; [apply PeanoNat.Nat.le_0_l|discriminate].
  - exact IHP.
  - split; [constructor|reflexivity].
  - destruct IHP as [bound exact]. split.
    + now apply le_n_S.
    + intro blocked. now rewrite (exact blocked).
Qed.

Hypothesis indexed : forall k k' s, mem k (add k' s) = true <->
  k = k' \/ mem k s = true.

Lemma unseen n s xs ys b (P : prefix n s xs ys b) :
  forall k, In k (map key ys) -> mem k s = false.
Proof.
  induction P; simpl; try solve [intuition].
  intros k [<-|InTail]; [assumption|].
  specialize (IHP k InTail). destruct (mem k s) eqn:Old; [|reflexivity].
  assert (mem k (add (key x) s) = true) by (apply indexed; auto).
  congruence.
Qed.

Theorem unique n s xs ys b : prefix n s xs ys b -> NoDup (map key ys).
Proof.
  intro P. induction P; cbn; try constructor; try assumption.
  intro InTail. pose proof (unseen _ _ _ _ _ P _ InTail) as absent.
  assert (mem (key x) (add (key x) s) = true) by (apply indexed; auto).
  congruence.
Qed.

Theorem complete n s xs ys b (P : prefix n s xs ys b) :
  b = false -> forall x, In x xs -> mem (key x) s = true \/ In (key x) (map key ys).
Proof.
  induction P; intros done item present; simpl in *; try discriminate; try contradiction.
  - destruct present as [<-|later]; [auto|now apply IHP].
  - destruct present as [<-|later]; [auto|].
    destruct (IHP done item later) as [seen|selected]; [apply indexed in seen|]; intuition congruence.
Qed.

(* Delivery and notification are independent. A duplicate can still
   be in the runnable queue after a lost signal. Conversely, an outbox
   entry already on its way to projection is no longer runnable.
   Search all requested items, including beyond the capacity boundary. *)
Definition should_signal (pending : Index) (inputs fresh : list A) :=
  match fresh with
  | _ :: _ => true
  | [] => existsb (fun x => mem (key x) pending) inputs
  end.

Theorem signal_iff pending inputs fresh :
  should_signal pending inputs fresh = true <->
  fresh <> [] \/ exists x, In x inputs /\ mem (key x) pending = true.
Proof.
  destruct fresh; cbn [should_signal].
  - rewrite existsb_exists. intuition.
  - split; intro; [left; discriminate | reflexivity].
Qed.

End Ordered.
End WakeBatch.
