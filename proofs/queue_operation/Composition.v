(** Operator admission and replay, at one Keeper. A compact operation
    and an evicted transition are different records. Only the former
    can establish a replay. The evicted list is the one still present
    at the time of this lookup. *)
From Coq Require Import List Bool.
From MascEventQueueTransition Require EventQueueTransitionLaws.
From MascCompactCancellation Require CompactCancellationLaws.
From MascQueueOperation Require QueueOperationLaws.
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
End Cancellation.
