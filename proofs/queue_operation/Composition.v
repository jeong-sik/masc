(** Operator admission and replay, at one Keeper. A compact operation
    and an evicted transition are different records. Only the former
    can establish a replay. The evicted list is the one still present
    at the time of this lookup. *)
From Stdlib Require Import List Bool.
From MascEventQueueTransition Require EventQueueTransitionLaws.
From MascCompactCancellation Require CompactCancellationLaws.
From MascKeeperWorkingContext Require WorkingContextLaws.
From MascQueueOperation Require QueueOperationLaws.
From MascKeeperCycle Require KeeperCycleLaws Composition.
Import ListNotations.
Module Q := EventQueueTransitionLaws.
Module C := CompactCancellationLaws.
Module O := QueueOperationLaws.
Module H := Q.Handoff.

Module Operator.
Section Admission.
Context {id value error : Type}.
Variable eqb : id -> id -> bool.
Hypothesis exact : forall x y, eqb x y = true <-> x = y.

(** Only the fresh branch enters the shared paused-work lock. On
    that branch a failed read under the lock cannot mean vacancy. *)
Definition occupied who key evicted (read : unit -> H.outcome bool error) :=
  if O.available who (O.retired eqb key evicted)
  then read tt else H.Stored true.

Definition inserts kind prior who key evicted read
    (write : unit -> H.outcome value error) result :=
  Q.replay_decide kind prior = Q.RD_Fresh /\
  Q.Claim.claim (fun _ => occupied who key evicted read) write =
    H.Stored (Some result).

Theorem inserts_iff kind prior who key evicted read write result :
  inserts kind prior who key evicted read write result <->
  prior = Q.PD_None /\ who = O.Operator /\ ~ In key evicted /\
  read tt = H.Stored false /\ write tt = H.Stored result.
Proof.
  assert (Fresh : Q.replay_decide kind prior = Q.RD_Fresh <-> prior = Q.PD_None).
  { destruct prior; simpl; intuition discriminate. }
  unfold inserts. rewrite Fresh, Q.Claim.applied_iff.
  assert (NotRetired : O.retired eqb key evicted = false <-> ~ In key evicted).
  { rewrite <- (O.retired_iff eqb exact). destruct (O.retired _ _ _); intuition discriminate. }
  unfold occupied. rewrite <- NotRetired.
  destruct who, (O.retired _ _ _); simpl; intuition congruence.
Qed.

Theorem occupied_or_unreadable who key evicted read write other :
  who <> O.Operator \/ In key evicted \/ read tt <> H.Stored false ->
  @Q.Claim.claim value error (fun _ => occupied who key evicted read) write =
    Q.Claim.claim (fun _ => occupied who key evicted read) other.
Proof.
  intro Refuse. apply Q.Claim.refused_no_write.
  unfold occupied. destruct (O.available _ _) eqn:A; [|discriminate].
  apply O.available_iff in A. rewrite <- (O.retired_iff eqb exact) in Refuse.
  intuition congruence.
Qed.

(** Lookup in the projected history is by operation id, independent
    of which transition kind the next caller is requesting. A match
    may be exact or conflicting. Neither outcome is a fresh claim. *)
Definition prior_of (h : @O.history id) key (full_ok compact_ok : bool) :=
  if eqb (O.operation (O.last h)) key then
    if full_ok then Q.PD_Current_exact else Q.PD_Current_other
  else if O.retired eqb key (O.compact h) then
    if compact_ok then Q.PD_Projected_exact else Q.PD_Projected_other
  else Q.PD_None.

Theorem absent_iff h key full_ok compact_ok :
  prior_of h key full_ok compact_ok = Q.PD_None <-> ~ O.present key h.
Proof.
  unfold prior_of, O.present.
  rewrite <- (exact _ _), <- (O.retired_iff eqb exact).
  destruct (eqb _ _), (O.retired _ _ _), full_ok, compact_ok; intuition congruence.
Qed.

(** The upper layer has accepted and projected a new operation. The
    queue retains this id across any suffix of other projections, even
    when the newest entry no longer has a compact representation. *)
Theorem no_second_claim kind prior (entry : @O.entry id) evicted read write result
    previous suffix later full_ok compact_ok next_owner drops probe save output :
  inserts kind prior (O.owner entry) (O.operation entry) evicted read write result ->
  let h := fold_left O.advance suffix {| O.last := entry; O.compact := previous |} in
  ~ inserts later (prior_of h (O.operation entry) full_ok compact_ok)
      next_owner (O.operation entry) drops probe save output.
Proof.
  rewrite inserts_iff. intros (_ & Owner & _ & _) h.
  rewrite inserts_iff, absent_iff. intros [Gone _].
  apply Gone. apply O.new_claim_visible with (evicted := false).
  now rewrite Owner.
Qed.
(** The wire format keeps the last full receipt independently of the
    projected ledger. A first-ever operation has [Ledger []]. Restoring
    with an empty full slot can still expose earlier operation ids. *)
Inductive projection :=
| Ledger (older : list id)
| Full (h : @O.history id).

Definition recorded key projection :=
  match projection with
  | Ledger older => In key older
  | Full h => O.present key h
  end.

Definition lookup (outbox : list id) history key (full_ok compact_ok : bool) :=
  if existsb (eqb key) outbox then
    if full_ok then Q.PD_Current_exact else Q.PD_Current_other
  else match history with
  | Ledger older =>
    if O.retired eqb key older then
      if compact_ok then Q.PD_Projected_exact else Q.PD_Projected_other
    else Q.PD_None
  | Full h => prior_of h key full_ok compact_ok
  end.

Theorem lookup_absent rows h key full_ok compact_ok :
  lookup rows h key full_ok compact_ok = Q.PD_None <->
  ~ In key rows /\ ~ recorded key h.
Proof.
  unfold lookup. rewrite <- (O.retired_iff eqb exact).
  unfold O.retired. destruct (existsb (eqb key) rows) eqn:E.
  - destruct full_ok; intuition discriminate.
  - destruct h as [older|prior]; unfold recorded.
    + rewrite <- (O.retired_iff eqb exact).
      unfold O.retired. destruct (existsb (eqb key) older), compact_ok; intuition discriminate.
    + rewrite absent_iff. intuition discriminate.
Qed.

Theorem pending_is_current rows h key full_ok compact_ok :
  In key rows -> lookup rows h key full_ok compact_ok =
    if full_ok then Q.PD_Current_exact else Q.PD_Current_other.
Proof.
  intros Hit. apply (proj2 (O.retired_iff eqb exact _ _)) in Hit.
  unfold lookup, O.retired in *. now rewrite Hit.
Qed.

Definition project_entry history entry :=
  match history with
  | Full h => O.advance h entry
  | Ledger older => {| O.last := entry; O.compact := older |}
  end.

Theorem projection_has_no_gap (entry : @O.entry id) rows h later suffix full_ok compact_ok :
  In (O.operation entry) rows -> O.owner entry = O.Operator ->
  lookup rows h (O.operation entry) full_ok compact_ok <> Q.PD_None /\
  lookup later (Full (fold_left O.advance suffix (project_entry h entry)))
    (O.operation entry) full_ok compact_ok <> Q.PD_None.
Proof.
  intros Seen Owner. rewrite !lookup_absent.
  split; intros [No Missing]; [contradiction|].
  apply Missing. destruct h; cbn [recorded project_entry O.advance].
  all: apply O.new_claim_visible with (evicted := false); now rewrite Owner.
Qed.

Theorem compact_without_full rows older op next suffix later full_ok compact_ok :
  In op older ->
  lookup rows (Ledger older) op full_ok compact_ok <> Q.PD_None /\
  lookup later (Full (fold_left O.advance suffix (project_entry (Ledger older) next)))
    op full_ok compact_ok <> Q.PD_None.
Proof.
  intro Old. rewrite !lookup_absent. split; intros [_ Absent]; apply Absent.
  - exact Old.
  - right. apply O.compact_monotone. exact Old.
Qed.

Theorem pending_no_claim kind rows h op full_ok compact_ok who drops probe save out :
  In op rows ->
  ~ inserts kind (lookup rows h op full_ok compact_ok) who op drops probe save out.
Proof.
  intro Member. rewrite inserts_iff, lookup_absent. intuition.
Qed.
End Admission.
End Operator.

Module Cancellation.
Section Request.
Context {text generation event stamp : Type}.
Variable same : text -> text -> bool.
Variable version : generation -> generation -> bool.
Variable fields : event -> event -> bool.
Variable stamps : event -> list stamp.
Variable clock : stamp -> stamp -> bool.
Variable finite : event -> bool.
Variable address : event -> text.
Variable why : text -> text.
Variable digest : C.request text generation -> text.
Hypothesis string_eq : forall x y, same x y = true <-> x = y.
Hypothesis gen_eq : forall x y, version x y = true <-> x = y.
Hypothesis time_eq : forall x y, clock x y = true <-> x = y.

Definition request op row rev reason :=
  C.Build_request text generation op (address row) rev reason.

(** Project only after validating the original source. The HTTP
    retry names a source reference rather than supplying the clock
    fields. [candidate] below is a source for the supplied address. *)
Theorem projected_retry op recorded candidate rev offered reason supplied :
  finite recorded = true -> finite candidate = true ->
  (address recorded = address candidate <->
   fields recorded candidate = true /\ stamps recorded = stamps candidate) ->
  (why reason = why supplied ->
   digest (request op recorded rev reason) = digest (request op candidate offered supplied) ->
   reason = supplied) ->
  C.compact same version why digest
    (C.project why digest (request op recorded rev reason))
    (request op candidate offered supplied) = true <->
  O.Snapshot.exact fields stamps clock finite recorded candidate = true /\
  Q.selection_decide Q.CC_One (version rev offered) = Q.SEL_Exact /\
  reason = supplied.
Proof.
  intros F G Address Separate.
  rewrite (C.preserves_decision same version why digest string_eq gen_eq
    (request op recorded rev reason) (request op candidate offered supplied) Separate).
  rewrite (C.current_iff same version why string_eq gen_eq).
  rewrite (O.Snapshot.exact_address fields stamps clock finite time_eq address
    recorded candidate F G Address).
  assert (Revision :
    Q.selection_decide Q.CC_One (version rev offered) = Q.SEL_Exact <-> rev = offered).
  { rewrite <- (gen_eq rev offered). destruct (version rev offered); intuition discriminate. }
  rewrite Revision. unfold request. split; [intro Eq; inversion Eq; auto|].
  intros (-> & -> & ->). reflexivity.
Qed.

(** A changed encoded clock rules out replay even if both reason
    digests collide. The address premise is local to the two rows. *)
Theorem changed_clock op recorded candidate rev offered reason supplied :
  stamps recorded <> stamps candidate ->
  (address recorded = address candidate -> stamps recorded = stamps candidate) ->
  C.compact same version why digest
    (C.project why digest (request op recorded rev reason))
    (request op candidate offered supplied) = false.
Proof.
  intros Changed Addr. apply C.other_selection; try assumption.
  right. left. exact (fun E => Changed (Addr E)).
Qed.
End Request.

(** A proof that compared only digests without an explicit separation
    premise could accept a changed reason. *)
Theorem digest_collision_control :
  let r := C.Build_request bool bool false false false in
  let stored := C.project (fun _ => false) (fun _ => true) (r false) in
  C.compact Bool.eqb Bool.eqb (fun _ => false) (fun _ => true) stored (r true) = true /\
  C.current Bool.eqb Bool.eqb (r false) (r true) = false /\
  C.compact Bool.eqb Bool.eqb (fun _ => false) (fun _ => true) stored
    (C.Build_request bool bool false false true false) = false.
Proof. repeat split; reflexivity. Qed.

(** [prior_disposition_by_operation_id] searches the transition outbox,
    then the full slot, then the compact ledger. Track the evidence it
    finds, not just the key. A non-cancellation only needs its key here.
    The full requests in [O.history] are ghost data. [ledger] exposes
    only what the writer actually projects for the HTTP reader. *)
Module Retained.
Section History.
Context {text generation : Type}.
Variable same : text -> text -> bool.
Variable version : generation -> generation -> bool.
Variable why : text -> text.
Variable digest : C.request text generation -> text.
Hypothesis string_eq : forall x y, same x y = true <-> x = y.
Hypothesis gen_eq : forall x y, version x y = true <-> x = y.

Definition full := (C.request text generation + text)%type.
Definition compact := (C.evidence text generation + text)%type.
Definition key (row : full) :=
  match row with inl r => C.operation r | inr op => op end.
Definition address (row : compact) :=
  match row with inl e => C.operation_id e | inr op => op end.
Definition encode (row : full) : compact :=
  match row with inl r => inl (C.project why digest r) | inr op => inr op end.
Definition ledger (h : @O.history full) := map encode (O.compact h).
Definition latest (h : @O.history full) := O.operation (O.last h).
Definition archived op h := find (fun w => same (address w) op) (ledger h).
Definition other op (e : @O.entry full) := key (O.operation e) <> op.

Theorem projection_step h e :
  ledger (O.advance h e) =
    if O.keep (O.owner (O.last h)) then encode (latest h) :: ledger h else ledger h.
Proof.
  unfold ledger, O.advance, latest. simpl. destruct (O.keep _); reflexivity.
Qed.

Theorem carries op h evidence suffix :
  key (latest h) <> op -> archived op h = Some evidence ->
  Forall (other op) suffix ->
  let final := fold_left O.advance suffix h in
  key (latest final) <> op /\ archived op final = Some evidence.
Proof.
  revert h. induction suffix as [|e more IH]; intros h Fresh Hit Different.
  - split; assumption.
  - inversion Different as [|? ? Next Rest]. simpl. apply IH; [exact Next| |exact Rest].
    unfold archived. rewrite projection_step.
    destruct (O.keep _); [|exact Hit]. cbn [find].
    assert (Addr : address (encode (latest h)) = key (latest h)).
    { destruct (latest h); reflexivity. }
    rewrite Addr. destruct (same _ _) eqn:Eq; [|exact Hit].
    apply string_eq in Eq. contradiction.
Qed.

Definition owner r : @O.entry full :=
  {| O.operation := inl r; O.owner := O.Operator; O.kind := O.Cancel |}.

Theorem displaced r h e more :
  Forall (other (C.operation r)) (e :: more) ->
  let final := fold_left O.advance (e :: more) (Operator.project_entry h (owner r)) in
  key (latest final) <> C.operation r /\
  archived (C.operation r) final = Some (inl (C.project why digest r)).
Proof.
  intros Different. inversion Different as [|? ? Next Rest]. simpl.
  apply carries; [exact Next| |exact Rest].
  unfold archived. rewrite projection_step.
  destruct h; cbn [Operator.project_entry O.advance O.last O.owner owner O.keep latest
                   O.operation encode find address C.project C.operation_id];
    now rewrite (proj2 (string_eq _ _) eq_refl).
Qed.

(** As in [projected_retry], the accepted source is finite. Resolution
    of a matching full receipt still has to finish publication. *)
Definition current_kind (candidate : C.request text generation) (row : full) :=
  match row with
  | inl r => if C.current same version r candidate
             then Q.PD_Current_exact else Q.PD_Current_other
  | inr _ => Q.PD_Current_other
  end.
Definition prior queued (history : @Operator.projection full) candidate :=
  let op := C.operation candidate in
  let current := match history with
                 | Operator.Full h => [latest h] | Operator.Ledger _ => []
                 end in
  let earlier := match history with
                 | Operator.Full h => archived op h
                 | Operator.Ledger old => find (fun w => same (address w) op) (map encode old)
                 end in
  match find (fun f => same (key f) op) (queued ++ current) with
  | Some f => current_kind candidate f
  | None =>
    match earlier with
    | Some (inl w) => if C.compact same version why digest w candidate
                      then Q.PD_Projected_exact else Q.PD_Projected_other
    | Some (inr _) => Q.PD_Projected_other
    | None => Q.PD_None
    end
  end.

Theorem skip_unrelated op rows tail :
  Forall (fun row => key row <> op) rows ->
  find (fun f => same (key f) op) (rows ++ tail) =
  find (fun f => same (key f) op) tail.
Proof.
  intro All. induction All as [|row rows Fresh _ IH]; [reflexivity|].
  simpl. destruct (same _ _) eqn:Eq; [|exact IH].
  apply string_eq in Eq. contradiction.
Qed.

Theorem across_history r candidate h prefix rest later suffix :
  C.operation candidate = C.operation r ->
  Forall (fun row => key row <> C.operation r) prefix ->
  Forall (fun row => key row <> C.operation r) later ->
  Forall (other (C.operation r)) suffix ->
  (why (C.reason r) = why (C.reason candidate) ->
   digest r = digest candidate -> C.reason r = C.reason candidate) ->
  let staged := prior (prefix ++ inl r :: rest) h candidate in
  let projected := prior later (Operator.Full (fold_left O.advance suffix (Operator.project_entry h (owner r)))) candidate in
  let verdict := if C.current same version r candidate then Q.RD_Already else Q.RD_Conflict in
  Q.replay_decide Q.TK_Cancel staged = verdict /\
  Q.replay_decide Q.TK_Cancel projected = verdict /\
  (verdict = Q.RD_Already <-> r = candidate) /\ verdict <> Q.RD_Fresh.
Proof.
  intros Op Before After Distinct Separate. cbv zeta.
  unfold prior. rewrite Op, <- app_assoc, (skip_unrelated _ _ _ Before),
    (skip_unrelated _ _ _ After).
  cbn [find app key]. rewrite (proj2 (string_eq _ _) eq_refl).
  rewrite <- (C.current_iff same version why string_eq gen_eq r candidate).
  destruct suffix as [|e more].
  - assert (Head : latest (Operator.project_entry h (owner r)) = inl r).
    { destruct h; reflexivity. }
    cbn [fold_left]. rewrite Head. cbn [key].
    rewrite (proj2 (string_eq _ _) eq_refl).
    unfold current_kind. destruct (C.current _ _ _ _); simpl; intuition discriminate.
  - destruct (displaced r h e more Distinct) as [NotLast First].
    destruct (same _ _) eqn:Last.
    + apply string_eq in Last. contradiction.
    + rewrite First, (C.preserves_decision same version why digest string_eq gen_eq _ _ Separate).
      unfold current_kind. destruct (C.current _ _ _ _); simpl; intuition discriminate.
Qed.
(** Dropping the fresh-ID premise would allow another transition to
    shadow the stored cancellation. First-match lookup must conflict. *)
Theorem shadowed r h rest :
  let op := C.operation r in
  let h' := Operator.Full (Operator.project_entry h (owner r)) in
  Q.replay_decide Q.TK_Cancel (prior (inr op :: rest) h' r) = Q.RD_Conflict.
Proof.
  unfold prior. cbn [find app key]. now rewrite (proj2 (string_eq _ _) eq_refl).
Qed.
End History.
End Retained.
End Cancellation.

(** One attempted turn ACK, from the owner-locked read to the terminal
    reported to the heartbeat. Each member has its own lock acquisition.
    The two counts use the source identity and the encoded address
    respectively. They need not be assumed equal. *)
Module Terminal.
Module S := MascKeeperCycle.Composition.Service.
Module K := KeeperCycleLaws.
Module R := K.Receipt.
Inductive plan := Gone | Reject | Replay | Write.
Inductive commit := No_receipt | Followup_failed | Projectable.

Section Queue.
Context {Id Event Stamp : Type}.
Variable eqb : Id -> Id -> bool.
Variable fields : Event -> Event -> bool.
Variable clocks : Event -> list Stamp.
Variable same : Stamp -> Stamp -> bool.
Variable finite : Event -> bool.
Hypothesis id_ok : forall x y, eqb x y = true <-> x = y.
Hypothesis stamp_ok : forall x y, same x y = true <-> x = y.

Record read := Read {
  key : Id;
  evicted : list Id;
  prior : Q.prior_disposition_kind;
  identities : Q.count_class;
  actual : Event;
  requested : Event;
  (** Structural selection equality and comparison of first admission
      clocks, in addition to the exact source checked by [matches]. *)
  metadata_equal : bool;
  addresses : Q.count_class;
  same_generation : bool
}.

Definition matches r := O.Snapshot.exact fields clocks same finite (actual r) (requested r).
Definition validate r :=
  Q.validate_decide (identities r) (matches r && metadata_equal r) (matches r).
Definition fresh r :=
  match validate r with
  | Q.PV_Not_present => Gone
  | Q.PV_Exact =>
      if O.retired eqb (key r) (evicted r) then Reject else
      match Q.selection_decide (addresses r) (same_generation r) with
      | Q.SEL_Exact => Write
      | _ => Reject
      end
  | _ => Reject
  end.

(** A prior operation prevents the withdrawal shortcut. Both exact
    kinds have already passed payload and receipt comparison. *)
Definition prepare r :=
  match Q.replay_decide Q.TK_Ack_terminal (prior r) with
  | Q.RD_Fresh => fresh r
  | Q.RD_Already => Replay
  | Q.RD_Conflict => Reject
  end.

Definition eligible r :=
  prior r = Q.PD_None /\ ~ In (key r) (evicted r) /\
  identities r = Q.CC_One /\ metadata_equal r = true /\
  finite (actual r) = true /\ finite (requested r) = true /\
  fields (actual r) (requested r) = true /\ clocks (actual r) = clocks (requested r) /\
  addresses r = Q.CC_One /\ same_generation r = true.

Lemma valid r :
  validate r = Q.PV_Exact <->
  identities r = Q.CC_One /\ matches r = true /\ metadata_equal r = true.
Proof.
  unfold validate. destruct (identities r), (matches r), (metadata_equal r);
    cbn; intuition discriminate.
Qed.

Theorem writes_iff r : prepare r = Write <-> eligible r.
Proof.
  assert (W : prepare r = Write <->
    prior r = Q.PD_None /\ validate r = Q.PV_Exact /\
    O.retired eqb (key r) (evicted r) = false /\
    Q.selection_decide (addresses r) (same_generation r) = Q.SEL_Exact).
  { unfold prepare, fresh. destruct (prior r); try (cbn; intuition discriminate).
    destruct (validate r); try (cbn; intuition discriminate).
    destruct (O.retired eqb (key r) (evicted r)),
      (Q.selection_decide (addresses r) (same_generation r)); intuition discriminate. }
  assert (A : Q.selection_decide (addresses r) (same_generation r) = Q.SEL_Exact <->
              addresses r = Q.CC_One /\ same_generation r = true)
    by (destruct (addresses r), (same_generation r); cbn; intuition discriminate).
  unfold eligible. rewrite W, valid, A, <- not_true_iff_false, (O.retired_iff eqb id_ok).
  unfold matches. rewrite (O.Snapshot.exact_iff fields clocks same finite stamp_ok). tauto.
Qed.

Theorem gone_iff r : prepare r = Gone <->
  prior r = Q.PD_None /\ identities r = Q.CC_Zero.
Proof.
  unfold prepare, fresh, validate. destruct (prior r); try (cbn; intuition discriminate).
  destruct (identities r); try (cbn; intuition discriminate).
  destruct (matches r), (metadata_equal r); cbn; try (intuition discriminate).
  destruct (O.retired eqb (key r) (evicted r)),
    (Q.selection_decide (addresses r) (same_generation r)); intuition discriminate.
Qed.

Definition replayable r :=
  prior r = Q.PD_Current_exact \/ prior r = Q.PD_Projected_exact.

Theorem replay_iff r : prepare r = Replay <-> replayable r.
Proof.
  unfold prepare, replayable, fresh. destruct (prior r); try (cbn; intuition discriminate).
  destruct (validate r); try (intuition discriminate).
  destruct (O.retired eqb (key r) (evicted r)),
    (Q.selection_decide (addresses r) (same_generation r)); intuition discriminate.
Qed.

(** [None] covers a missing continuation or an unavailable transaction.
    A successful replay skips the WAL and still crosses ledger projection.
    [persisted] describes the transition WAL and the initial follow-up.
    [projected] covers the ledger append, checkpoint and WAL retirement.
    Failure there does not undo a committed transition. *)
Record attempt := Attempt {
  inspected : option read;
  persisted : commit;
  projected : bool
}.
Definition visible a := if projected a then R.Confirmed else R.Followup_failed.
Definition terminal a :=
  match inspected a with
  | None => R.Retained
  | Some r =>
    match prepare r with
    | Gone => R.Withdrawn
    | Reject => R.Retained
    | Replay => visible a
    | Write =>
      match persisted a with
      | No_receipt => R.Retained
      | Followup_failed => R.Followup_failed
      | Projectable => visible a
      end
    end
  end.

Definition evidence a :=
  exists r, inspected a = Some r /\ projected a = true /\
    (replayable r \/ (eligible r /\ persisted a = Projectable)).

Theorem confirmed_iff a : terminal a = R.Confirmed <-> evidence a.
Proof.
  unfold terminal, visible, evidence.
  destruct (inspected a) as [r|].
  - assert (E : forall P : read -> Prop,
       (exists q, Some r = Some q /\ P q) <-> P r).
    { intro P. split; [intros [q [H Pq]]; now inversion H|eauto]. }
    rewrite E.
    rewrite <- replay_iff, <- writes_iff.
    destruct (prepare r), (persisted a), (projected a); intuition discriminate.
  - split; [discriminate|intros [r [E _]]; discriminate].
Qed.

Record row := Row {
  family : S.family;
  checkpoint_withdrawn : bool;
  observed : attempt
}.
Definition project u :=
  S.Member (family u) (checkpoint_withdrawn u) (terminal (observed u)).

Theorem serves_iff {Meta Route} (x : K.Exit.outcome Meta Route) failed rows :
  S.served x failed (map project rows) = true <->
  (exists meta, x = K.Exit.Completed meta) /\ failed = false /\
  (exists u, In u rows /\ family u = S.Schedule) /\
  (forall u, In u rows -> evidence (observed u)).
Proof.
  rewrite S.service_iff.
  assert (Due : forall u, S.scheduled (project u) = true <-> family u = S.Schedule)
    by (intros [[]]; cbn; intuition discriminate).
  split.
  - intros [Done [Clean [[m [I D]] All]]]. apply in_map_iff in I as [u [<- I]].
    split; [assumption|]. split; [assumption|]. split.
    + exists u. now rewrite <- Due.
    + intros v V. apply confirmed_iff. exact (All _ (in_map _ _ _ V)).
  - intros [Done [Clean [[u [I D]] All]]].
    split; [assumption|]. split; [assumption|]. split.
    + exists (project u). rewrite Due. split; [now apply in_map|exact D].
    + intros m M. apply in_map_iff in M as [v [<- V]].
      now apply confirmed_iff, All.
Qed.

(** Receipt visibility for one scheduled post at one owner, from the
    WAL or exact replay observation onwards. [projected] can fail even
    though the queue already holds the receipt. *)
Definition recorded a :=
  match inspected a with
  | None => false
  | Some r =>
    match prepare r with
    | Replay => true
    | Write =>
      match persisted a with No_receipt => false | _ => true end
    | Gone | Reject => false
    end
  end.

Theorem recorded_iff a :
  recorded a = true <->
    terminal a = R.Confirmed \/ terminal a = R.Followup_failed.
Proof.
  unfold recorded, terminal, visible.
  destruct (inspected a) as [r|]; [|intuition discriminate].
  destruct (prepare r), (persisted a), (projected a); intuition discriminate.
Qed.

Record copies := Copies { local : bool; archived : bool }.
Record replacement := Replace { saved : bool; removed : bool }.

(** The ledger callback confirms the old occurrence before a checkpoint
    can retire the last local copy. An unsuccessful checkpoint can leave
    both copies. The next transaction still checks the local one. *)
Definition displace c d :=
  if local c && saved d then Copies (negb (removed d)) true else c.
Definition ordinary c (readable : bool) :=
  Q.Generation.ordinary
    (fun _ => if readable then H.Stored (if archived c then Some tt else None)
              else H.Failed tt) (local c).

Theorem fresh_after_displacement c history readable :
  ordinary (fold_left displace history c) readable = H.Stored true <->
  local c = false /\ archived c = false /\ readable = true.
Proof.
  revert c. induction history as [|d ds IH]; intros [here there].
  - unfold ordinary. rewrite Q.Generation.fresh_iff.
    destruct here, there, readable; cbn; intuition discriminate.
  - cbn [fold_left]. rewrite IH. destruct d as [written retired].
    destruct here, written, retired; cbn; intuition discriminate.
Qed.

Theorem retained_after_ack a history readable :
  terminal a = R.Confirmed \/ terminal a = R.Followup_failed ->
  ordinary (fold_left displace history (Copies (recorded a) false)) readable
    <> H.Stored true.
Proof.
  rewrite <- recorded_iff. intros Seen Fresh.
  apply fresh_after_displacement in Fresh as [Missing _]. cbn in Missing. congruence.
Qed.

Theorem served_stays_closed {Meta Route} (x : K.Exit.outcome Meta Route) failed rows :
  S.served x failed (map project rows) = true ->
  (exists u, In u rows /\ family u = S.Schedule) /\
  forall u, In u rows -> family u = S.Schedule -> forall history readable,
      ordinary (fold_left displace history (Copies (recorded (observed u)) false)) readable
        <> H.Stored true.
Proof.
  rewrite serves_iff. intros [_ [_ [Due All]]].
  split; [exact Due|]. intros u I _ history readable.
  apply retained_after_ack. left. now apply confirmed_iff, All.
Qed.

(** Keeping the checkpoint and dropping the archive write instead
    would let the same ordinary producer recreate the occurrence. *)
Theorem retirement_order_control :
  let start := Copies true false in
  let unsafe := Copies false (archived start) in
  ordinary (displace start (Replace false true)) true = H.Stored false /\
  ordinary (displace start (Replace true true)) true = H.Stored false /\
  ordinary unsafe true = H.Stored true.
Proof. repeat split; reflexivity. Qed.

Theorem replaced_selection r persistence ledger :
  prior r = Q.PD_None -> identities r = Q.CC_One -> metadata_equal r = false ->
  prepare r = Reject /\
  terminal (Attempt (Some r) persistence ledger) = R.Retained.
Proof.
  intros Empty One Changed.
  assert (P : prepare r = Reject).
  { unfold prepare. rewrite Empty. unfold fresh, validate.
    rewrite One, Changed. destruct (matches r); reflexivity. }
  split; [exact P|]. cbn [terminal inspected]. now rewrite P.
Qed.

(** A good sibling still has a receipt in either order. Treating the
    stale member as withdrawn instead would wrongly release the batch. *)
Theorem siblings r sibling :
  prior r = Q.PD_None -> identities r = Q.CC_One -> metadata_equal r = false ->
  evidence sibling ->
  let stale := Row S.Schedule false (Attempt (Some r) Projectable true) in
  let good := Row S.Schedule false sibling in
  let x := @K.Exit.Completed unit unit tt in
  let result rows := S.terminals x (map project rows) in
  result [stale; good] = [R.Retained; R.Confirmed] /\
  result [good; stale] = [R.Confirmed; R.Retained] /\
  R.settled (R.summarize (result [good; stale])) = false /\
  S.served x false (map project [stale; good]) = false /\
  R.settled (R.summarize [R.Confirmed; R.Withdrawn]) = true.
Proof.
  intros Empty One Changed E. apply confirmed_iff in E.
  pose proof (proj2 (replaced_selection r Projectable true Empty One Changed)) as T.
  cbv zeta. unfold S.served, S.terminals.
  cbn [map project observed family checkpoint_withdrawn K.Exit.batch S.settle S.attempted].
  rewrite E, T. repeat split; reflexivity.
Qed.

(** A retry uses the same generation-bound operation key and event.
    The storage lookup may find the current or the projected receipt,
    or a conflicting disposition. Retention is an explicit premise. *)
Definition retry original now (lookup : Id -> Event -> Q.prior_disposition_kind) :=
  Read (key original) (evicted now) (lookup (key original) (requested original))
       (identities now) (actual now) (requested original)
       (metadata_equal now) (addresses now) (same_generation now).

Theorem committed_then_replayed original now (lookup : Id -> Event -> Q.prior_disposition_kind) :
  eligible original ->
  lookup (key original) (requested original) <> Q.PD_None ->
  let r := retry original now lookup in
  terminal (Attempt (Some original) Followup_failed true) = R.Followup_failed /\
  (terminal (Attempt (Some r) No_receipt true) = R.Confirmed <->
     replayable r) /\
  (terminal (Attempt (Some r) No_receipt false) = R.Followup_failed <->
     replayable r) /\
  (~replayable r -> prepare r = Reject).
Proof.
  intros Before Seen. apply writes_iff in Before.
  cbn [terminal inspected]. rewrite Before. split; [reflexivity|].
  unfold retry, replayable, prepare. cbn [prior].
  destruct (lookup (key original) (requested original));
    cbn [Q.replay_decide visible projected]; intuition discriminate.
Qed.

Theorem displaced r :
  prior r = Q.PD_None -> identities r = Q.CC_Zero ->
  let m := Row S.Schedule false (Attempt (Some r) Projectable true) in
  let x := @K.Exit.Completed unit unit tt in
  let rows := [project m] in
  R.settled (R.summarize (S.terminals x rows)) = true /\
  S.served x false rows = false.
Proof.
  intros Empty Absent.
  assert (P : prepare r = Gone) by (apply gone_iff; auto).
  cbv zeta. unfold S.served, S.terminals.
  cbn [map project observed family checkpoint_withdrawn K.Exit.batch S.settle S.attempted
       terminal inspected]. rewrite P. split; reflexivity.
Qed.
(** A fresh scheduled ACK also checks the history of the selected post.
    The operation receipt path comes first, so exact replays need no
    pending row. The adapter supplies the same target revision as the
    pending selection, and the rows of this post at this owner. *)
Section History.
Context {Revision : Type}.
Variable earlier rev_eq : Revision -> Revision -> bool.
Hypothesis rev_ok : forall x y, rev_eq x y = true <-> x = y.
Inductive phase := Pending | Moved | Finished | Cancelled.
Record observation := Observed {
  revision : Revision;
  stimulus : Event;
  status : phase
}.
Variable binding : observation -> observation -> bool.

Definition before a b := earlier (revision a) (revision b).
Definition forward a := match status a with Moved => true | _ => false end.

Definition check r target first others :=
  match Q.Generation.walk (Q.Generation.compare_rows before forward binding) first others with
  | Q.Generation.Selected current =>
    match status current with
    | Pending =>
      Q.Occurrence.select Q.CC_One
        (O.Snapshot.exact fields clocks same finite (stimulus current) (requested r))
        (rev_eq (revision current) target)
    | _ => Q.SEL_Not_pending
    end
  | Q.Generation.Disputed _ _ => Q.SEL_Not_pending
  end.

Definition authorized r target first others :=
  let current := Q.Generation.newest first others in
  Q.Generation.transfers before forward binding first others /\
  status current = Pending /\ revision current = target /\
  finite (stimulus current) = true /\ finite (requested r) = true /\
  fields (stimulus current) (requested r) = true /\
  clocks (stimulus current) = clocks (requested r).

Theorem history_iff r target first others :
  Q.Generation.ordered before first others ->
  check r target first others = Q.SEL_Exact <-> authorized r target first others.
Proof.
  intro Order. unfold check, authorized.
  destruct (Q.Generation.walk _ _ _) as [current|x y] eqn:Walk.
  - apply Q.Generation.selected_iff in Walk as [Links Tip]; [|exact Order].
    rewrite Tip. destruct (status current); try (intuition discriminate).
    rewrite Q.Occurrence.select_iff, O.Snapshot.exact_iff by exact stamp_ok.
    rewrite rev_ok. intuition.
  - split; [discriminate|]. intros [Links _].
    pose proof (proj2 (Q.Generation.selected_iff before forward binding first others
        (Q.Generation.newest first others) Order) (conj Links eq_refl)) as Chosen.
    congruence.
Qed.

Definition guarded r permit write publish :=
  Attempt (Some r)
    (match permit with Q.SEL_Exact => write | _ => No_receipt end) publish.

Definition single a :=
  S.served (@K.Exit.Completed unit unit tt) false [project (Row S.Schedule false a)].

Lemma single_iff a : single a = true <-> terminal a = R.Confirmed.
Proof.
  unfold single, project. cbn [observed family checkpoint_withdrawn].
  destruct (terminal a); split; (reflexivity || discriminate).
Qed.

Theorem fresh_service_iff r target first others write publish :
  prior r = Q.PD_None ->
  Q.Generation.ordered before first others ->
  single (guarded r (check r target first others) write publish) = true <->
    eligible r /\ authorized r target first others /\
    write = Projectable /\ publish = true.
Proof.
  intros Fresh Order. rewrite single_iff, <- writes_iff, <- history_iff by exact Order.
  assert (NotReplayed : prepare r <> Replay).
  { intro Replayed. apply replay_iff in Replayed.
    unfold replayable in Replayed. intuition congruence. }
  unfold guarded, terminal, visible. cbn [inspected persisted projected].
  destruct (prepare r), (check r target first others), write, publish; intuition discriminate.
Qed.

Theorem replay_without_pending r permit write publish :
  replayable r ->
  single (guarded r permit write publish) = true <-> publish = true.
Proof.
  intro Old. apply replay_iff in Old. rewrite single_iff.
  unfold guarded, terminal, visible. cbn [inspected projected].
  rewrite Old. destruct publish; intuition discriminate.
Qed.

Theorem no_reopening r target old next rest write publish :
  eligible r -> before next old = false ->
  (status old = Finished \/ status old = Cancelled) ->
  let attempt := guarded r (check r target old (next :: rest)) write publish in
  terminal attempt = R.Retained /\ single attempt = false.
Proof.
  intros Valid Order Ended. apply writes_iff in Valid.
  assert (No : forward old = false).
  { unfold forward. destruct Ended as [F|C]; [now rewrite F|now rewrite C]. }
  cbv zeta. unfold check.
  rewrite Q.Generation.prior_terminal_blocks by assumption.
  unfold single, project, terminal, guarded.
  cbn [observed family checkpoint_withdrawn inspected persisted].
  rewrite Valid. split; reflexivity.
Qed.

(** A working-context pocket may mix scheduled and other sources.
    [slot] is the schedule reference, including the snapshot and its
    generation. A storage failure hides that reference, not its peers. *)
Section Pocket.
Context {Key : Type}.
Variable equal : Key -> Key -> bool.
Hypothesis reflexive : forall key, equal key key = true.
Variable slot : Key.
Variable other : Key -> bool.
Definition readable r target first others (available : bool) key :=
  if equal key slot then
    available &&
    match check r target first others with Q.SEL_Exact => true | _ => false end
  else other key.

Theorem pocket_iff r target first others available complete members :
  Q.Generation.ordered before first others -> In slot members ->
  WorkingContextLaws.visible complete
    (readable r target first others available) members = true <->
  complete = true /\ available = true /\ authorized r target first others /\
    (forall k, In k members -> equal k slot = false -> other k = true).
Proof.
  intros Order Member. rewrite WorkingContextLaws.visible_iff.
  rewrite <- history_iff by exact Order.
  unfold readable. split.
  - intros [_ [Full All]]. pose proof (All _ Member) as Here.
    rewrite reflexive, andb_true_iff in Here.
    destruct Here as [Found Current].
    split; [exact Full|]. split; [exact Found|]. split.
    + destruct (check r target first others); congruence.
    + intros k I Diff. specialize (All _ I). now rewrite Diff in All.
  - intros [Full [Found [Current Rest]]].
    split; [intro E; rewrite E in Member; inversion Member|].
    split; [exact Full|]. intros k I.
    destruct (equal k slot) eqn:E; [now rewrite Found, Current|now apply Rest].
Qed.

Theorem held_member r target first others complete members :
  In slot members ->
  WorkingContextLaws.visible complete (readable r target first others false) members = false /\
  (forall k, equal k slot = false -> readable r target first others false k = other k).
Proof.
  intro Member. split.
  - apply WorkingContextLaws.denied_member with (k := slot); [exact Member|].
    unfold readable. now rewrite reflexive.
  - intros k Diff. unfold readable. now rewrite Diff.
Qed.
End Pocket.
End History.

(** One queue read supplies all receiving operations, each with at most
    one local stamp. Matching checks the owner and immutable source of
    both rows. For a pending target the adapter verifies the saved
    arrival even if a priority change has advanced the revision. *)
Section Receiving.
Context {Revision Ticket Transfer : Type}.
Variable earlier rev_eq : Revision -> Revision -> bool.
Hypothesis rev_ok : forall x y, rev_eq x y = true <-> x = y.
Local Abbreviation obs := (@observation Revision).
Variable receipts : list Transfer.
Variable stamp : Transfer -> option (Revision * Ticket).
Variable matches_pair : obs -> obs -> Transfer -> bool.
Variable live : obs -> Ticket -> bool.

Definition link (x y : obs) :=
  Q.Generation.linked earlier (revision x) (revision y) (live y)
    (fun t => if matches_pair x y t then stamp t else None) receipts.

Definition received (x y : obs) t :=
  In t receipts /\ matches_pair x y t = true /\
  exists issued arrival, stamp t = Some (issued, arrival) /\
    Q.Generation.covers earlier (revision x) (revision y) issued = true /\
    live y arrival = true.

Theorem link_iff x y : link x y = true <-> exists t, received x y t.
Proof.
  unfold link, received, Q.Generation.covers.
  rewrite Q.Generation.linked_iff. split.
  - intros [t [r [a [Member [Read [L [H Live]]]]]]].
    destruct (matches_pair x y t) eqn:M; [|discriminate].
    exists t. split; [assumption|]. split; [assumption|].
    exists r, a. rewrite L, H. auto.
  - intros [t [Member [M [r [a [Stored [C Live]]]]]]].
    rewrite andb_true_iff, negb_true_iff in C.
    exists t, r, a. rewrite M. tauto.
Qed.

Fixpoint traced (x : obs) others :=
  match others with
  | [] => True
  | y :: rest =>
    before earlier x y = true /\ status x = Moved /\
    (exists t, received x y t) /\ traced y rest
  end.

Theorem traced_iff x others :
  Q.Generation.transfers (before earlier) forward link x others <-> traced x others.
Proof.
  revert x. induction others as [|y rest IH]; intros x; [reflexivity|].
  cbn [Q.Generation.transfers traced]. rewrite link_iff, IH.
  unfold forward at 1. destruct (status x); intuition discriminate.
Qed.

Definition service r target first others :=
  single (guarded r (check earlier rev_eq link r target first others) Projectable true).

Theorem receiving_service_iff r target first others :
  prior r = Q.PD_None ->
  Q.Generation.ordered (before earlier) first others ->
  service r target first others = true <->
    let tip := Q.Generation.newest first others in
    eligible r /\ traced first others /\
    status tip = Pending /\ revision tip = target /\
    finite (stimulus tip) = true /\ finite (requested r) = true /\
    fields (stimulus tip) (requested r) = true /\
    clocks (stimulus tip) = clocks (requested r).
Proof.
  intros Fresh Order. unfold service.
  rewrite (fresh_service_iff earlier rev_eq rev_ok) by assumption.
  unfold authorized. rewrite traced_iff. tauto.
Qed.


(** If the receiver already used a stamp to explain the transition
    from [x] to [y], losing the projection list cannot license the
    re-issuance of that stamp after the disposition at [y]. The list
    here contains local versions from both queue and archive. *)
Theorem prior_service_blocks_reissue r target x y tail history
    (lt : Ticket -> Ticket -> bool) proposed :
  prior r = Q.PD_None ->
  Q.Generation.ordered (before earlier) x (y :: tail) ->
  service r target x (y :: tail) = true ->
  In (revision y) history ->
  exists t issued arrival, In t receipts /\
    stamp t = Some (issued, arrival) /\
    Q.Generation.reissue earlier lt (issued, arrival) proposed history = false.
Proof.
  intros Fresh Order Served Recorded. destruct proposed as [v b].
  apply (receiving_service_iff _ _ _ _ Fresh Order) in Served.
  destruct Served as [_ [Trace _]]. cbn [traced] in Trace.
  destruct Trace as [_ [_ [[t [Member [_ [i [a [Read [Bound _]]]]]] ] _]]].
  exists t, i, a. split; [exact Member|]. split; [exact Read|].
  unfold Q.Generation.covers in Bound.
  rewrite andb_true_iff, negb_true_iff in Bound.
  exact (Q.Generation.old_receiver_refused earlier lt i a v b history
            (revision y) Recorded (proj2 Bound)).
Qed.

(** Address validation precedes the history check on a new ACK.
    A later priority edit also cannot make an old target current. *)
Theorem post_and_revision r target x others named agrees omitted routed :
  prior r = Q.PD_None ->
  Q.Generation.ordered (before earlier) x others ->
  (Q.Generation.address named agrees omitted routed && service r target x others) = true ->
  named = true /\ (agrees = true \/ (omitted = true /\ routed = false)) /\
  revision (Q.Generation.newest x others) = target.
Proof.
  intros Fresh Order. rewrite andb_true_iff, Q.Generation.address_iff.
  rewrite (receiving_service_iff _ _ _ _ Fresh Order). cbv zeta. tauto.
Qed.

Theorem distinct_receivers r target x y z rest :
  prior r = Q.PD_None ->
  Q.Generation.ordered (before earlier) x (y :: z :: rest) ->
  service r target x (y :: z :: rest) = true ->
  exists a b, received x y a /\ received y z b /\ a <> b.
Proof.
  intros Fresh Order Served.
  apply (receiving_service_iff _ _ _ _ Fresh Order) in Served.
  destruct Served as [_ [Trace _]].
  cbn [traced] in Trace.
  destruct Trace as [_ [_ [[a A] [_ [_ [[b B] _]]]]]].
  exists a, b. split; [exact A|]. split; [exact B|]. intros E; subst b.
  destruct A as [_ [_ [u [i [First [L _]]]]]].
  destruct B as [_ [_ [v [j [Second [R _]]]]]].
  rewrite First in Second. inversion Second; subst.
  apply (Q.Generation.disjoint_intervals earlier (revision x) (revision y)
           (revision z)) in L. congruence.
Qed.

Theorem unbound_copy r target x y rest :
  prior r = Q.PD_None ->
  Q.Generation.ordered (before earlier) x (y :: rest) ->
  (forall t, ~ received x y t) ->
  service r target x (y :: rest) = false.
Proof.
  intros Fresh Order None_bound.
  destruct (service r target x (y :: rest)) eqn:Served; [|reflexivity].
  apply (receiving_service_iff _ _ _ _ Fresh Order) in Served.
  destruct Served as [_ [Trace _]]. cbn [traced] in Trace.
  destruct Trace as [_ [_ [[t H] _]]]. contradiction (None_bound t H).
Qed.

(** A singleton live row restored over a recorded terminal cannot serve
    again. An unreadable terminal or different source must continue to
    hold the clock. The adapter supplies these flags after checking all
    earlier rows and counting the pending entries of this occurrence. *)
Theorem closed_copy r target x y recorded same_source :
  eligible r -> before earlier y x = false ->
  (status x = Finished \/ status x = Cancelled) ->
  let outstanding := negb (Q.Generation.retired earlier (revision x) (revision y)
                             recorded same_source) in
  service r target x [y] = false /\
  (outstanding = false <->
    recorded = true /\ earlier (revision x) (revision y) = true /\ same_source = true).
Proof.
  intros Valid Order Ended. cbv zeta. split.
  - exact (proj2 (no_reopening earlier rev_eq link r target x y [] Projectable true
                    Valid Order Ended)).
  - rewrite negb_false_iff. apply Q.Generation.retired_iff.
Qed.
End Receiving.

End Queue.

(** Each receiver initially got the same stimulus. After the second
    arrival a priority edit advances the selection to revision 6.
    Keeping only the old stamp or restoring at another arrival breaks
    the chain, even though all the stimulus comparisons still match. *)
Theorem return_control :
  let run stamps arrival :=
    service Nat.eqb Nat.eqb (fun n => [n]) Nat.eqb (fun _ => true) Nat.ltb Nat.eqb
      stamps (fun p : nat * nat => Some p) (fun _ _ _ => true)
      (fun row a => match status row with Pending => Nat.eqb arrival a | _ => true end)
      (Read 1 [] Q.PD_None Q.CC_One 8 8 true Q.CC_One true)
      6 (Observed 1 8 Moved) [Observed 3 8 Moved; Observed 6 8 Pending] in
  run [(2, 7); (5, 9)] 9 = true /\
  run [(2, 7)] 9 = false /\
  run [(2, 7); (5, 9)] 10 = false.
Proof. repeat split; reflexivity. Qed.
End Terminal.
