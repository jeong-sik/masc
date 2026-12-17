(** Physical confirmation, the logical journal and the caller's
    receipt describe one write. Only the successful appends and the
    row that can survive a lost acknowledgement advance the journal. *)
From Stdlib Require Import List Bool Arith Lia.
From MascTurnDelivery Require TurnDeliveryLaws.
From MascWriterRegistry Require WriterRegistryLaws.
From MascWriterRecovery Require WriterRecoveryLaws.
Import ListNotations.
Set Implicit Arguments.
Module D := TurnDeliveryLaws.
Module W := WriterRegistryLaws.
Module M := W.Mailbox.
Module R := WriterRecoveryLaws.
Module L := R.Ledger.

Section File.
Context {Hash Row : Type}
  (same_hash : Hash -> Hash -> bool)
  (hash_eq : forall x y, same_hash x y = true <-> x = y)
  (same_row : Row -> Row -> bool)
  (row_eq : forall x y, same_row x y = true <-> x = y).

(** These are different equalities. The holding writer hashes the
    actual row. When a complete candidate may have made it to disk,
    recovery compares the fully decoded candidate. The two reads
    and the comparison of the predecessor occur under one lock. *)
Definition guard slot prior before (e : @D.observation Row) :=
  match e with
  | D.Synced_row at_line _ _ =>
    if R.Receipt.check same_hash slot prior at_line before
    then e else D.Unconfirmed
  | _ => e
  end.

Definition confirm slot prior before old candidate evidence :=
  D.reconcile same_row slot old candidate (guard slot prior before evidence).

Theorem receipt_iff slot prior before old candidate evidence past :
  confirm slot prior before old candidate evidence = D.Committed past <->
  evidence = D.Synced_row slot past candidate /\
  slot < past /\ before = Some prior.
Proof.
  unfold confirm. rewrite D.requires_sync.
  split.
  - intros [row [E [N A]]]. apply row_eq in A. subst row.
    destruct evidence as [| | |at_line stop seen]; cbn in E; try discriminate.
    destruct (R.Receipt.check _ _ _ _ _) eqn:K; [|discriminate].
    inversion E; subst. now apply (R.Receipt.same_slot same_hash hash_eq) in K.
  - intros [-> [N ->]]. exists candidate. cbn.
    rewrite (proj2 (R.Receipt.same_slot same_hash hash_eq _ _ _) eq_refl).
    rewrite row_eq. auto.
Qed.

Theorem unconfirmed_if_prior_changed slot prior before old candidate current past :
  before <> Some prior ->
  confirm slot prior before old candidate (D.Synced_row slot past current) = D.Need_boot.
Proof.
  intros N. unfold confirm, guard.
  destruct (R.Receipt.check _ _ _ _ _) eqn:K; [|reflexivity].
  apply (R.Receipt.same_slot same_hash hash_eq) in K. congruence.
Qed.

(** With an unchanged end the observed last row is the predecessor
    itself. Its re-encoding is not a receipt for the candidate. *)
Theorem end_unchanged slot prior before old candidate current at_line :
  at_line < slot ->
  confirm slot prior before (Some old) candidate (D.Synced_row at_line slot current) =
  if same_row current old then D.Need_boot else D.Conflict (Some current).
Proof.
  intros H. unfold confirm, guard.
  rewrite R.Receipt.other_slot by lia. cbn. unfold D.resolve.
  rewrite Nat.ltb_irrefl, andb_false_r, Nat.eqb_refl. destruct (same_row current old); reflexivity.
Qed.

End File.

Section Replacement.
Context {Hash Row Position : Type}
  (same_hash : Hash -> Hash -> bool)
  (hash_eq : forall x y, same_hash x y = true <-> x = y)
  (same_row : Row -> Row -> bool)
  (row_eq : forall x y, same_row x y = true <-> x = y)
  (line : Row -> @L.entry Hash Position)
  (start : Position -> Prop) (maximum : nat).

(** The full decoded row carries more than the ledger projection.
    Equality projects forward. Two entries with the same position and
    sequence could still differ in effects, time or the operator. *)
Theorem same_size_swap s old current candidate raw now bytes slot fragment size prior at_line :
  L.owner s = L.Ready (line old) -> L.serial (line old) < maximum ->
  L.disk s = L.target (line old) -> L.serial (line current) <= maximum ->
  at_line < slot -> raw <> now ->
  let file := R.Tail.File slot (Some now) fragment in
  let synced := D.Synced_row at_line slot current in
  let equivalent := same_row current old in
  R.Tail.append same_hash slot (Some raw) file bytes size = (false, file) /\
  confirm same_hash same_row slot raw prior (Some old) candidate synced =
    (if equivalent then D.Need_boot else D.Conflict (Some current)) /\
  L.step same_hash start maximum s (L.rejected s (line current) equivalent).
Proof.
  intros Live Capacity Bytes Bound N Different file synced equivalent.
  split.
  - apply R.Tail.no_cut_on_replacement; auto. right. cbn. congruence.
  - split; [apply end_unchanged; auto|].
    apply (@L.Replaced_live _ _ same_hash start maximum s (line old) (line current)
      raw now equivalent); auto.
    + cbn. now apply (proj2 (R.different same_hash hash_eq raw now)).
    + unfold equivalent. rewrite row_eq. intros ->. reflexivity.
Qed.

(** [disk] projects the revision and digest of the observed snapshot.
    Decode is partial. A successful result carries the revision. The
    operator supplied [wanted] independently of the bytes on disk. *)
Definition request (s : @L.state Hash Position) wanted
    (decoded : option nat) synced reread :=
  let why := match L.owner s with L.Stopped reason => Some reason | _ => None end in
  let sealed :=
    match R.Opening.inspect same_hash wanted (snd (L.disk s)) (fun _ => decoded) with
    | R.Opening.Checked _ => R.Snapshot.confirm same_hash wanted synced reread
    | _ => false
    end in
  R.Opening.attempt why sealed (L.observed s).

Theorem denied_adoption s wanted decoded synced reread :
  (wanted <> snd (L.disk s) \/ decoded = None \/ synced = false \/ reread <> Some wanted) ->
  request s wanted decoded synced reread = R.Opening.No_write.
Proof.
  intros Bad. unfold request. destruct (L.owner s) as [| | |reason|]; try reflexivity.
  destruct (R.Opening.inspect _ _ _ _) eqn:Checked;
    try apply (proj2 (proj2 (R.Opening.uncertain_or_running _ true _))).
  destruct (R.Snapshot.confirm _ _ _ _) eqn:Sync.
  - apply (R.Opening.inspect_exact same_hash hash_eq) in Checked.
    apply (R.Snapshot.current_only same_hash hash_eq) in Sync. intuition congruence.
  - apply (proj2 (proj2 (R.Opening.uncertain_or_running _ true _))).
Qed.

Theorem adopt_uses_new_position s old current wanted decoded synced reread :
  let fresh := line current in
  let stopped := L.rejected s fresh (same_row current old) in
  let accepted := L.next fresh L.Adopt (L.disk stopped) (L.cursor fresh) in
  (forall n, decoded = Some n -> n = fst (L.disk stopped)) ->
  L.serial fresh < maximum ->
  request stopped wanted decoded synced reread <> R.Opening.No_write ->
  old <> current /\ wanted = snd (L.disk stopped) /\
  decoded = Some (fst (L.disk stopped)) /\ synced = true /\ reread = Some wanted /\
  L.issue start maximum stopped accepted /\
  L.history (L.receive same_hash stopped accepted L.Synced) = [accepted; fresh] /\
  L.cursor accepted = L.cursor fresh /\
  L.prior accepted = Some (snd (L.target fresh)).
Proof.
  intros fresh stopped accepted Codec Bound Use.
  assert (Good : wanted = snd (L.disk stopped) /\
        decoded = Some (fst (L.disk stopped)) /\ synced = true /\ reread = Some wanted).
  { unfold request in Use. destruct (R.Opening.inspect _ _ _ _) eqn:Check;
      try (exfalso; apply Use; apply (proj2 (proj2 (R.Opening.uncertain_or_running _ true _)))).
    apply (R.Opening.inspect_exact same_hash hash_eq) in Check as [Dg Dec].
    apply R.Opening.adopt_only_in_two_stops in Use as [_ [Seal _]].
    apply (R.Snapshot.current_only same_hash hash_eq) in Seal. specialize (Codec _ Dec). intuition congruence. }
  assert (Eq : same_row current old = false).
  { unfold request,stopped,L.rejected in Use.
    destruct (same_row current old); [contradiction Use; reflexivity|reflexivity]. }
  assert (N : old <> current).
  { intros ->. now rewrite (proj2 (row_eq current current) eq_refl) in Eq. }
  split; [exact N|]. destruct Good as [G1 [G2 [G3 G4]]].
  unfold accepted,stopped in *. rewrite Eq in *.
  repeat split; try assumption.
  apply L.Accept with (reason:=R.Opening.Diverged); auto.
Qed.

Theorem reencoding_blocks_adoption s row :
  let stopped := L.rejected s (line row) (same_row row row) in
  forall t, L.before_boot same_hash start maximum stopped t ->
  forall x, ~L.issue start maximum t x.
Proof.
  rewrite (proj2 (row_eq row row) eq_refl).
  intros stopped t H. assert (B : L.blocked stopped) by (left; reflexivity).
  exact (proj2 (proj2 (L.blocked_until_boot B H))).
Qed.
End Replacement.

(** One taken direct write can leave zero or one row behind. This is
    the path where the append succeeded or its only error was I/O.
    An observed conflicting row has the separate stop above. *)
Inductive ending :=
  | Not_confirmed (survived : bool)
  | Durable (publication : L.publication).

Definition kept e := match e with Not_confirmed false => false | _ => true end.

Section Commit.
Context {Hash Position : Type}
  (same : Hash -> Hash -> bool)
  (equal : forall x y, same x y = true <-> x = y)
  (start : Position -> Prop) (maximum : nat).

Local Abbreviation entry := (@L.entry Hash Position).
Local Abbreviation state := (@L.state Hash Position).
Local Abbreviation reachable := (L.reachable same start maximum).
Local Abbreviation step := (L.step same start maximum).

Definition after s (r : entry) e :=
  match e with
  | Not_confirmed true => L.receive same s r L.Unknown
  | Not_confirmed false => L.switch s (L.Stopped R.Opening.Unwritable)
  | Durable publication => L.publish (L.receive same s r L.Synced) r publication
  end.

Definition failure (r : entry) e : option (W.recovery R.Opening.stop entry) :=
  match e with
  | Not_confirmed _ => Some (W.Append_unconfirmed R.Opening.Unwritable)
  | Durable L.Installed => None
  | Durable _ => Some (W.Snapshot_pending r)
  end.

Definition reply r e :=
  match failure r e with
  | None => M.Committed
  | Some error => W.result_of error
  end.

Definition count e := if kept e then 1 else 0.

Theorem mailbox_agrees r e :
  M.trace (M.Taken M.Running) 1 0 ->
  M.trace (M.Done (reply r e)) 1 (count e).
Proof.
  intro T. pose proof (M.Later T (M.Append true)) as Written.
  assert (E : forall result, M.step true M.Collect (M.Answer result) (M.Done result)).
  { intro. apply M.Observe with (won:=None); auto. }
  destruct e as [[]|[]].
  - exact (M.Later (M.Later Written (M.After_line true)) (E _)).
  - exact (M.Later (M.Later T (M.Fail true M.Running)) (E _)).
  - exact (M.Later (M.Later Written (M.Acknowledge true)) (E _)).
  - exact (M.Later (M.Later Written (M.Snapshot_failure true)) (E _)).
  - exact (M.Later (M.Later Written (M.Snapshot_failure true)) (E _)).
Qed.

(** A Direct which made it past the planner changes the digest.
    In particular, its journal receipt must precede publication. *)
Lemma needs_publication (s : state) h r :
  L.owner s = L.Ready h -> L.issue start maximum s r -> L.why r = L.Direct ->
  L.owner (L.receive same s r L.Synced) = L.Publishing r.
Proof.
  intros Owner I Cause. destruct I as [| | |old row O _ _ _ Disk Change]; try congruence.
  destruct Change as [tag p Tags|tag p d Tags _ _ Changed]; cbn in Cause.
  - intuition congruence.
  - unfold L.receive. cbn. destruct (R.matches _ _ _) eqn:E; [|reflexivity].
    apply (R.matches_iff same equal) in E. rewrite Disk in E.
    apply (f_equal (@snd nat Hash)) in E. cbn in E. contradiction.
Qed.

Theorem ledger_agrees s h r e :
  L.owner s = L.Ready h -> L.issue start maximum s r -> L.why r = L.Direct ->
  (step s (after s r e) \/ exists u, step s u /\ step u (after s r e)) /\
  L.history (after s r e) =
    if kept e then r :: L.history s else L.history s.
Proof.
  intros Owner I Cause. split.
  - destruct e as [[]|p].
    + left. apply L.Store. auto.
    + left. apply L.LostWrite with (r:=r). auto.
    + right. exists (L.receive same s r L.Synced). split; [now apply L.Store|].
      apply L.Finish. now apply needs_publication with (h:=h).
  - destruct e as [[]|[]]; reflexivity.
Qed.

Theorem simultaneous s h r e :
  L.owner s = L.Ready h -> L.issue start maximum s r -> L.why r = L.Direct ->
  reachable s -> M.trace (M.Taken M.Running) 1 0 ->
  reachable (after s r e) /\
  M.trace (M.Done (reply r e)) 1 (count e) /\
  length (L.history (after s r e)) = count e + length (L.history s) /\
  (forall b event phase why, M.step b event (M.Done (reply r e)) phase ->
    event <> M.Depart why /\ event <> M.Send /\ event <> M.Take).
Proof.
  intros H I D Alive Taken. destruct (ledger_agrees e H I D) as [Steps Rows].
  pose proof (mailbox_agrees r e Taken) as T. split.
  - destruct Steps as [S|[u [A B]]]; eauto using L.Take.
  - split; [exact T|]. split.
    + rewrite Rows. unfold count. destruct (kept e); reflexivity.
    + exact (M.no_resend_after_take T ltac:(lia)).
Qed.

Theorem confirmed_receipt s h r e rec :
  reachable s -> L.owner s = L.Ready h -> L.issue start maximum s r ->
  L.why r = L.Direct -> failure r e = Some rec -> W.recovered_line rec = Some r ->
  L.head (after s r e) = Some r /\ L.serial r = S (L.serial h) /\
  L.prior r = Some (snd (L.target h)) /\ L.cursor r = L.cursor h /\
  L.owner (after s r e) = L.Stopped R.Opening.Unwritable /\
  (L.disk (after s r e) = L.target h \/ L.disk (after s r e) = L.target r).
Proof.
  intros H Live I Why F Row.
  destruct (L.ordinary_commit_serial equal H Live I) as [Tip [Basis [Seq Old]]].
  pose proof (L.stable_cursor equal H Tip I (or_introl Why)) as Cursor.
  destruct e as [[]|[]]; cbn in F; try discriminate; injection F as E; subst rec;
    cbn in Row; try discriminate; cbn; intuition.
Qed.

Theorem reported_failure_blocks s r e rec t :
  failure r e = Some rec ->
  L.before_boot same start maximum (after s r e) t ->
  forall x, ~L.issue start maximum t x.
Proof.
  intros F H. assert (B : L.blocked (after s r e)).
  { destruct e as [[]|[]]; try discriminate; left; reflexivity. }
  exact (proj2 (proj2 (L.blocked_until_boot B H))).
Qed.

Theorem unknown_has_two_histories s h r :
  reachable s -> L.owner s = L.Ready h -> L.issue start maximum s r ->
  L.why r = L.Direct -> M.trace (M.Taken M.Running) 1 0 ->
  forall survives,
    let e := Not_confirmed survives in
    reply r e = M.Unknown /\
    reachable (after s r e) /\ M.trace (M.Done M.Unknown) 1 (count e) /\
    L.history (after s r e) = if survives then r :: L.history s else L.history s.
Proof.
  intros H Live I Why Q b e. destruct (simultaneous e Live I Why H Q) as [A [B _]].
  destruct b; cbn in e; auto.
Qed.

Theorem boot_after_effect s h r e :
  reachable s -> L.owner s = L.Ready h -> L.issue start maximum s r ->
  L.why r = L.Direct -> M.trace (M.Taken M.Running) 1 0 -> kept e = true ->
  let boot := L.switch (after s r e) L.Booting in
  let live := L.State (r :: L.history s) (L.target r) (L.Ready r) true in
  reachable boot /\ (step boot live \/ exists u, step boot u /\ step u live).
Proof.
  intros H Live I Why Q Kept boot live.
  pose proof (proj1 (simultaneous e Live I Why H Q)) as After.
  assert (B : reachable boot) by (eapply L.Take; [exact After|apply L.Restart]).
  assert (T : L.trusted boot = true /\ L.history boot = r :: L.history s).
  { destruct e as [[]|[]]; [|discriminate|..]; split; reflexivity. }
  destruct T as [Trust Rows]. split; [auto|].
  assert (Tip : L.head boot = Some r) by (unfold L.head; rewrite Rows; reflexivity).
  pose proof (L.recover_without_append equal B Trust eq_refl Tip) as Reopen.
  cbv zeta in Reopen. now rewrite Rows in Reopen.
Qed.

End Commit.

Section Confirmed.
Context {Hash Row Position : Type}
  (same : Hash -> Hash -> bool) (equal : forall x y, same x y = true <-> x = y)
  (same_row : Row -> Row -> bool) (row_eq : forall x y, same_row x y = true <-> x = y)
  (line : Row -> @L.entry Hash Position)
  (start : Position -> Prop) (maximum : nat).

(** The append initially returned an error. If re-confirmation succeeds
    but the snapshot replacement fails, what exactly did the caller's
    Journaled receipt buy? Both choices of the publication boundary are
    allowed. Neither removes the row, nor can either issue another one. *)
Theorem sync_to_caller s old candidate slot prior before evidence past result :
  let h := line old in let r := line candidate in
  let e := Durable result in let out := after same s r e in
  L.reachable same start maximum s -> L.owner s = L.Ready h ->
  L.issue start maximum s r -> L.why r = L.Direct ->
  M.trace (M.Taken M.Running) 1 0 -> result <> L.Installed ->
  confirm same same_row slot prior before (Some old) candidate evidence = D.Committed past ->
  evidence = D.Synced_row slot past candidate /\ before = Some prior /\ slot < past /\
  M.trace (M.Done M.Journaled) 1 1 /\
  L.reachable same start maximum out /\
  L.head out = Some r /\ L.serial r = S (L.serial h) /\
  L.prior r = Some (snd (L.target h)) /\ L.cursor r = L.cursor h /\
  (L.disk out = L.target h \/ L.disk out = L.target r) /\
  (forall t, L.before_boot same start maximum out t -> forall x, ~L.issue start maximum t x).
Proof.
  intros h r e out H Ready I Why Q Failed C.
  apply (receipt_iff same equal same_row row_eq) in C as [E [G B]].
  pose proof (simultaneous equal e Ready I Why H Q) as [A [T _]].
  assert (F : failure r e = Some (W.Snapshot_pending r)) by
    (destruct result; [contradiction|reflexivity|reflexivity]).
  pose proof (confirmed_receipt equal e H Ready I Why F eq_refl) as
    [Head [Seq [Basis [Cursor [_ Images]]]]].
  assert (J : M.trace (M.Done M.Journaled) 1 1) by
    (destruct result; [contradiction|exact T|exact T]).
  repeat split; try assumption. intros t U.
  eapply reported_failure_blocks; eauto.
Qed.
End Confirmed.

(** The preceding statements exhibit matching projections. The relation
    below follows one invocation all the way to the actual first reply,
    including failure during publication of the in-memory state. *)
Module Call.
Inductive completion :=
| Clean
| Failure (before_reply reserved : bool).
Inductive progress :=
  Taken | Appended | Published | Settled (how : completion) | Collected (how : completion).

Section Job.
Context {Hash Row Position : Type}
  (same : Hash -> Hash -> bool) (equal : forall x y, same x y = true <-> x = y)
  (same_row : Row -> Row -> bool) (row_eq : forall x y, same_row x y = true <-> x = y)
  (decode : list nat -> option Row) (digest : list nat -> Hash)
  (line : Row -> @L.entry Hash Position)
  (start : Position -> Prop) (maximum : nat).

Record handle := Handle {
  frozen : @L.state Hash Position;
  old : Row;
  at_line : nat;
  bytes : list nat }.

Definition slot h := at_line h + length (bytes h) + 1.
Definition valid h :=
  decode (bytes h) = Some (old h) /\
  L.owner (frozen h) = L.Ready (line (old h)) /\
  L.reachable same start maximum (frozen h).

(** The evidence from sync is a single read. The byte list of the
    preceding row excludes its newline, as does the held byte list. *)
Record readback := Readback {
  previous : option (list nat);
  found : nat;
  raw : list nat }.
Definition past b := found b + length (raw b) + 1.
Definition observation b :=
  match decode (raw b) with
  | None => D.Unreadable
  | Some r => D.Synced_row (found b) (past b) r
  end.

Variable h : handle.
Variable candidate : Row.
Variable b : readback.
Variable publication : L.publication.

Definition recheck :=
  confirm same same_row (slot h) (digest (bytes h)) (option_map digest (previous b))
    (Some (old h)) candidate (observation b).

Definition pending := L.receive same (frozen h) (line candidate) L.Synced.
(** [out] is the store outcome immediately after the snapshot step.
    [cleanup] separately projects the owner after its exception handler
    and any switch teardown finish. The caller can observe the promise
    before teardown. The two activities need not finish in that order. *)
Definition out := L.publish pending (line candidate) publication.
Definition cleanup (s : @L.state Hash Position) how :=
  match how with
  | Clean => s
  | Failure _ false => L.switch s (L.Stopped R.Opening.Raised)
  | Failure _ true => L.switch s L.Gone
  end.
Definition early how :=
  match how with Clean => false | Failure before _ => before end.
Definition answer := reply (line candidate) (Durable publication).

(** Publish and follow run before resolve. An exception there can
    produce Unknown even for a committed row. Once resolved, a later
    notification exception only tries to fill the occupied promise.
    Collect either wins on the reply itself or peeks after termination. *)
Definition first (already : option M.result) :=
  match already with Some r => r | None => M.Unknown end.

Inductive joint : progress -> @L.state Hash Position -> M.phase -> Prop :=
| Take :
    valid h -> L.issue start maximum (frozen h) (line candidate) ->
    L.why (line candidate) = L.Direct -> M.trace (M.Taken M.Running) 1 0 ->
    joint Taken (frozen h) (M.Taken M.Running)
| Append :
    joint Taken (frozen h) (M.Taken M.Running) ->
    recheck = D.Committed (past b) -> joint Appended pending M.Changed
| Publish s :
    joint Appended s M.Changed ->
    joint Published (L.publish s (line candidate) publication) M.Changed
| Settle s : joint Published s M.Changed ->
    joint (Settled Clean) s (M.Answer answer)
| Interrupt s reserved : joint Published s M.Changed ->
    joint (Settled (Failure true reserved)) (cleanup s (Failure true reserved))
      (M.Answer (first None))
| Try_again s r reserved :
    publication = L.Installed ->
    joint (Settled Clean) s (M.Answer r) ->
    joint (Settled (Failure false reserved)) (cleanup s (Failure false reserved))
      (M.Answer (first (Some r)))
| Collect how s r won observed :
    joint (Settled how) s (M.Answer r) ->
    (won = Some r \/ won = None) ->
    W.first_answer won (fun _ => M.receipt (M.Answer r)) = Some observed ->
    joint (Collected how) s (M.Done observed).

Definition answered how := if early how then M.Unknown else answer.
Definition shape p s m :=
  match p with
  | Taken => s = frozen h /\ m = M.Taken M.Running
  | Appended => s = pending /\ m = M.Changed
  | Published => s = out /\ m = M.Changed
  | Settled how => s = cleanup out how /\ m = M.Answer (answered how)
  | Collected how => s = cleanup out how /\ m = M.Done (answered how)
  end.

Theorem one_call p s m :
  joint p s m ->
  valid h /\ L.issue start maximum (frozen h) (line candidate) /\
  L.why (line candidate) = L.Direct /\ M.trace (M.Taken M.Running) 1 0 /\
  (p <> Taken -> recheck = D.Committed (past b)) /\ shape p s m.
Proof.
  intro J. induction J; unfold shape in *; unfold out in *; cbn [first answered early cleanup] in *;
    try solve [intuition congruence].
  all: try solve [destruct reserved; intuition congruence].
  destruct H as [->| ->]; cbn in H0; intuition congruence.
Qed.


Theorem checked_bytes :
  recheck = D.Committed (past b) ->
  found b = slot h /\ decode (raw b) = Some candidate /\
  exists prev, previous b = Some prev /\ digest prev = digest (bytes h).
Proof.
  unfold recheck,observation. rewrite (receipt_iff same equal same_row row_eq).
  intros [E [_ B]].
  destruct (decode (raw b)) as [r|]; [|discriminate].
  injection E as Offset RowEq. subst r. destruct (previous b) as [prev|]; [|discriminate].
  cbn in B. injection B as HashEq. eauto.
Qed.

(** The projected phases follow the same actual row. The reply can be
    interrupted until settlement. No late exception changes its value. *)
Lemma cleanup_reachable :
  L.reachable same start maximum out ->
  forall how, L.reachable same start maximum (cleanup out how).
Proof.
  intros Live [|before []]; cbn [cleanup]; eauto using L.Take, L.Raise_event, L.Crash.
Qed.

Theorem first_reply s how actual :
  joint (Collected how) s (M.Done actual) ->
  s = cleanup out how /\ actual = answered how /\
  found b = slot h /\ decode (raw b) = Some candidate /\
  (exists prev, previous b = Some prev /\ digest prev = digest (bytes h)) /\
  L.head s = Some (line candidate) /\ L.history s = line candidate :: L.history (frozen h) /\
  L.reachable same start maximum s /\
  M.trace (M.Done actual) 1 1.
Proof.
  intro J.
  destruct (one_call J) as [[Decoded [Live A]] [I [C [T [Ok [S E]]]]]].
  injection E as Answer. subst s actual.
  destruct (checked_bytes (Ok ltac:(discriminate))) as [Found [Bytes Prev]].
  pose proof (simultaneous equal (Durable publication) Live I C A T) as [B [Sent _]].
  assert (Rows : L.history (cleanup out how) = line candidate :: L.history (frozen h)).
  { unfold out. destruct how as [|before []],publication; reflexivity. }
  repeat split; try assumption.
  - unfold L.head. rewrite Rows. reflexivity.
  - exact (cleanup_reachable B how).
  - unfold answered. destruct (early how); [|exact Sent].
    pose proof (M.Later T (M.Append true)) as Change.
    exact (M.Later (M.Later Change (M.After_line true))
      (@M.Observe true M.Unknown None (or_introl eq_refl) eq_refl)).
Qed.

Theorem journaled_exactly_after_settle s how actual :
  publication <> L.Installed ->
  joint (Collected how) s (M.Done actual) ->
  (actual = M.Journaled <-> early how = false) /\
  (actual = M.Unknown <-> early how = true) /\
  (forall x a t why, M.step x a (M.Done actual) t ->
    t = M.Done actual /\ a <> M.Depart why /\ a <> M.Send /\ a <> M.Take).
Proof.
  intros NotInstalled J. destruct (first_reply J) as [_ [Actual [_ [_ [_ [_ [_ [_ T]]]]]]]].
  unfold answered,answer in Actual.
  split; [destruct publication,(early how); cbn in Actual; intuition congruence|].
  split; [destruct publication,(early how); cbn in Actual; intuition congruence|].
  intros x a t why N. split; [now apply M.end_is_final in N|].
  exact (M.no_resend_after_take T ltac:(lia) why N).
Qed.

Theorem handler_exit s before reserved actual :
  joint (Collected (Failure before reserved)) s (M.Done actual) ->
  L.owner s = (if reserved then L.Gone else L.Stopped R.Opening.Raised) /\
  L.disk s = L.disk out /\ actual = (if before then M.Unknown else answer) /\
  (forall t, L.before_boot same start maximum s t -> forall x, ~L.issue start maximum t x).
Proof.
  intro J. destruct (first_reply J) as [-> [-> _]].
  assert (B : L.blocked (cleanup out (Failure before reserved))).
  { destruct reserved; [right; left|right; right]; reflexivity. }
  split; [destruct reserved; reflexivity|].
  split; [destruct reserved; reflexivity|].
  split; [reflexivity|]. intros t Steps.
  exact (proj2 (proj2 (L.blocked_until_boot B Steps))).
Qed.

Theorem both_races :
  valid h -> L.issue start maximum (frozen h) (line candidate) ->
  L.why (line candidate) = L.Direct -> M.trace (M.Taken M.Running) 1 0 ->
  recheck = D.Committed (past b) ->
  joint (Collected Clean) out (M.Done answer) /\
  joint (Collected (Failure true false)) (L.switch out (L.Stopped R.Opening.Raised))
    (M.Done M.Unknown) /\
  (publication = L.Installed ->
    joint (Collected (Failure false true)) (L.switch out L.Gone) (M.Done answer)).
Proof.
  intros Valid I Cause T Confirm.
  pose proof (Publish (Append (Take Valid I Cause T) Confirm)) as Finish.
  split.
  - exact (Collect (Settle Finish) (won:=None) (or_intror eq_refl) eq_refl).
  - split.
    + exact (Collect (Interrupt false Finish) (won:=Some M.Unknown)
        (or_introl eq_refl) eq_refl).
    + intro Installed. exact (Collect (Try_again true Installed (Settle Finish))
        (won:=None) (or_intror eq_refl) eq_refl).
Qed.

End Job.
End Call.
