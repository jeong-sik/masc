(** Physical confirmation, the logical journal and the caller's
    receipt describe one write. Only the successful appends and the
    row that can survive a lost acknowledgement advance the journal. *)
From Coq Require Import List Bool Arith Lia.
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
  L.owner s = L.Ready (line old) -> L.serial (line current) <= maximum ->
  at_line < slot -> raw <> now ->
  let file := R.Tail.File slot (Some now) fragment in
  let synced := D.Synced_row at_line slot current in
  let equivalent := same_row current old in
  R.Tail.append same_hash slot (Some raw) file bytes size = (false, file) /\
  confirm same_hash same_row slot raw prior (Some old) candidate synced =
    (if equivalent then D.Need_boot else D.Conflict (Some current)) /\
  L.step same_hash start maximum s (L.rejected s (line current) equivalent).
Proof.
  intros Live Bound N Different file synced equivalent.
  split.
  - apply R.Tail.no_cut_on_replacement; auto. right. cbn. congruence.
  - split; [apply end_unchanged; auto|].
    apply (@L.Replaced_live _ _ same_hash start maximum s (line old) (line current)
      raw now equivalent); auto.
    + cbn. now apply (proj2 (R.different same_hash hash_eq raw now)).
    + unfold equivalent. rewrite row_eq. intros ->. reflexivity.
Qed.

Theorem adopt_uses_new_position s old current :
  old <> current -> L.serial (line current) < maximum ->
  let fresh := line current in
  let stopped := L.rejected s fresh (same_row current old) in
  let accepted := L.next fresh L.Adopt (L.disk stopped) (L.cursor fresh) in
  L.issue start maximum stopped accepted /\
  L.history (L.receive same_hash stopped accepted L.Synced) = [accepted; fresh] /\
  L.cursor accepted = L.cursor fresh /\
  L.prior accepted = Some (snd (L.target fresh)).
Proof.
  intros N Bound. destruct (same_row current old) eqn:E.
  - apply row_eq in E. congruence.
  - intros fresh stopped accepted. split.
    + exact (@L.Accept _ _ start maximum stopped R.Opening.Diverged fresh
               eq_refl eq_refl eq_refl eq_refl Bound).
    + repeat split.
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

Local Notation entry := (@L.entry Hash Position).
Local Notation state := (@L.state Hash Position).
Local Notation reachable := (L.reachable same start maximum).
Local Notation step := (L.step same start maximum).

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
