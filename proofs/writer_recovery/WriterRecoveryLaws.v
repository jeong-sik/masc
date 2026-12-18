(** One Keeper's Memory journal, including the interval between the
    durable append and publication of its snapshot. A snapshot identity
    is the revision decoded from its bytes and the digest of those bytes. *)
From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Definition image (D : Type) := (nat * D)%type.
Definition matches {D} (same : D -> D -> bool) (left right : image D) :=
  Nat.eqb (fst left) (fst right) && same (snd left) (snd right).

Inductive resolution := Reuse | Replay | Conflict | Invalid_revision.

(** A Started has no basis. A rewrite can advance one revision from
    the observed basis. Compare against the predecessor of the named
    revision to avoid computing the successor of a native maximum. *)
Definition recover {D} (same : D -> D -> bool)
    (basis : option D) (named observed : image D) :=
  if same (snd named) (snd observed)
  then if Nat.eqb (fst named) (fst observed) then Reuse else Invalid_revision
  else match basis, fst named with
  | Some prior, S previous =>
    if same prior (snd observed) && Nat.eqb previous (fst observed)
    then Replay else Conflict
  | _, _ => Conflict
  end.

Section Recovery.
Context {D : Type} (same : D -> D -> bool)
  (equal : forall a b, same a b = true <-> a = b).

Theorem matches_iff (a b : image D) : matches same a b = true <-> a = b.
Proof. destruct a,b. unfold matches. cbn. rewrite andb_true_iff,Nat.eqb_eq,equal.
  split; [intros [-> ->]|intros E; inversion E]; auto.
Qed.

Lemma different a b : same a b = false <-> a <> b.
Proof. rewrite <- equal. destruct (same a b); intuition discriminate. Qed.

Theorem current_iff basis named observed :
  recover same basis named observed = Reuse <-> named = observed.
Proof.
  destruct named as [n a],observed as [p b]. unfold recover; cbn.
  destruct (same a b) eqn:E.
  - apply equal in E. subst. destruct (Nat.eqb n p) eqn:F.
    + apply Nat.eqb_eq in F. subst. tauto.
    + apply Nat.eqb_neq in F. intuition congruence.
  - apply different in E. destruct basis,n; try intuition congruence.
    destruct (_ && _); intuition congruence.
Qed.

Theorem replay_iff basis n after p before :
  recover same basis (n,after) (p,before) = Replay <->
  after <> before /\ basis = Some before /\ n = S p.
Proof.
  unfold recover; cbn. destruct (same after before) eqn:E.
  - apply equal in E. destruct (Nat.eqb n p); intuition congruence.
  - apply different in E. destruct basis as [prior|], n as [|k]; try intuition congruence.
    destruct (_ && _) eqn:F.
    + rewrite andb_true_iff,equal,Nat.eqb_eq in F. intuition congruence.
    + split; [discriminate|]. intros [_ [B N]]. inversion B; inversion N; subst.
      rewrite (proj2 (equal _ _) eq_refl), Nat.eqb_refl in F. discriminate.
Qed.

Theorem revision_disagrees basis n p digest :
  n <> p -> recover same basis (n,digest) (p,digest) = Invalid_revision.
Proof.
  intros N. apply Nat.eqb_neq in N. unfold recover; cbn.
  now rewrite (proj2 (equal _ _) eq_refl), N.
Qed.

Theorem started_never_replays named observed :
  recover same None named observed <> Replay.
Proof.
  destruct named,observed. rewrite replay_iff. intuition congruence.
Qed.

(** Reconstruction and I/O are inputs. Refusing a replay, or being
    unable to publish it, never releases a store. *)
Definition open_image basis named observed (rebuild : option (image D)) (saved : bool) :=
  match recover same basis named observed with
  | Reuse => Some observed
  | Replay =>
    match rebuild with
    | Some made => if matches same named made && saved then Some made else None
    | None => None
    end
  | Invalid_revision | Conflict => None
  end.

Theorem ready_exact basis named observed made saved actual :
  open_image basis named observed made saved = Some actual ->
  actual = named.
Proof.
  unfold open_image. destruct (recover _ _ _ _) eqn:R; try discriminate.
  - apply current_iff in R. congruence.
  - destruct made as [rebuilt|]; [|discriminate].
    destruct (_ && _) eqn:E; [|discriminate].
    apply andb_true_iff in E as [M _]. apply matches_iff in M. congruence.
Qed.

Theorem recovery_idempotent basis named observed made saved actual other success :
  open_image basis named observed made saved = Some actual ->
  open_image basis named actual other success = Some actual.
Proof.
  intro E. apply ready_exact in E. unfold open_image.
  now rewrite (proj2 (current_iff _ _ _) (eq_sym E)).
Qed.

Theorem publication_required basis named observed made saved :
  recover same basis named observed = Replay ->
  (open_image basis named observed made saved = Some named <->
   made = Some named /\ saved = true).
Proof.
  intro R. unfold open_image. rewrite R. destruct made as [rebuilt|]; [|intuition congruence].
  destruct (_ && _) eqn:E.
  - rewrite andb_true_iff, matches_iff in E. intuition congruence.
  - split; [discriminate|]. intros [M S]. inversion M; subst.
    rewrite (proj2 (matches_iff _ _) eq_refl) in E. discriminate.
Qed.
End Recovery.

Theorem boot_table :
  recover Nat.eqb None (7,90) (7,90) = Reuse /\
  recover Nat.eqb None (7,90) (6,90) = Invalid_revision /\
  recover Nat.eqb None (7,90) (6,80) = Conflict /\
  recover Nat.eqb (Some 80) (7,90) (6,80) = Replay /\
  recover Nat.eqb (Some 80) (7,90) (5,80) = Conflict /\
  recover Nat.eqb (Some 80) (7,90) (6,81) = Conflict /\
  open_image Nat.eqb (Some 80) (7,90) (6,80) (Some (7,91)) true = None /\
  open_image Nat.eqb (Some 80) (7,90) (6,80) (Some (7,90)) false = None.
Proof. repeat split. Qed.

(** End offsets are checked by the private storage transaction.
    Replacing a row can leave the offset unchanged. Its raw digest
    must be compared before cutting a fragment or appending a line. *)
Module Tail.
Definition accepts {D} (same : D -> D -> bool) (expected : D) (observed : option D) :=
  match observed with None => false | Some actual => same expected actual end.

Record file (D : Type) :=
  File { past : nat; tip : option D; incomplete : nat }.
Arguments File {D} _ _ _.
Definition prior {D} (same : D -> D -> bool)
    (offset : nat) (last : option D) (disk : file D) :=
  Nat.eqb offset (past disk) &&
  match last with
  | None => Nat.eqb offset 0
  | Some digest => accepts same digest (tip disk)
  end.

Definition append {D} (same : D -> D -> bool)
    (offset : nat) (last : option D) (disk : file D) (candidate : D) (size : nat) :=
  if prior same offset last disk
  then (true, File (offset + size) (Some candidate) 0)
  else (false, disk).

Section Guard.
Context {D : Type} (same : D -> D -> bool)
    (eq : forall a b, same a b = true <-> a = b).

Theorem accepts_iff expected current :
  accepts same expected current = true <-> current = Some expected.
Proof. destruct current; cbn; [rewrite eq|]; intuition congruence. Qed.

Theorem held_slot offset last disk candidate size after :
  append same offset (Some last) disk candidate size = (true, after) <->
  past disk = offset /\ tip disk = Some last /\
  after = File (offset + size) (Some candidate) 0.
Proof.
  unfold append, prior. destruct (_ && _) eqn:E.
  - rewrite andb_true_iff, Nat.eqb_eq, accepts_iff in E. intuition congruence.
  - split; [discriminate|]. intros [P [T _]]. rewrite P,T,Nat.eqb_refl in E.
    unfold accepts in E. now rewrite (proj2 (eq _ _) eq_refl) in E.
Qed.

Theorem no_cut_on_replacement offset last disk candidate size :
  past disk <> offset \/ tip disk <> Some last ->
  append same offset (Some last) disk candidate size = (false, disk).
Proof.
  intro M. unfold append. destruct (prior _ _ _ _) eqn:E; [|reflexivity].
  unfold prior in E. rewrite andb_true_iff,Nat.eqb_eq,accepts_iff in E. intuition congruence.
Qed.

Theorem fresh_only_at_zero offset disk candidate size after :
  append same offset None disk candidate size = (true,after) ->
  offset = 0 /\ past disk = 0 /\ incomplete after = 0.
Proof.
  unfold append, prior. destruct (_ && _) eqn:E; [|discriminate].
  rewrite andb_true_iff,!Nat.eqb_eq in E. intros H. inversion H; subst; cbn; lia.
Qed.

Theorem refused_then_restored offset held swapped fragment next n :
  held <> swapped ->
  let broken := File offset (Some swapped) fragment in
  let restored := File offset (Some held) fragment in
  append same offset (Some held) broken next n = (false,broken) /\
  append same offset (Some held) restored next n =
    (true, File (offset + n) (Some next) 0).
Proof.
  intros H; cbn. split.
  - apply no_cut_on_replacement. right. cbn. congruence.
  - apply held_slot. repeat split.
Qed.
End Guard.
End Tail.

(** A negative append result can mean "installed, acknowledgement lost".
    The receipt must concern the same journal, even if a different prefix
    ends exactly where the candidate starts. Check inside the sync lock.
    A different slot cannot establish delivery and has its own treatment
    (the tail may simply be the old row). *)
Module Receipt.
Definition check {D} (same : D -> D -> bool) (offset : nat) (prior : D)
    (found : nat) (previous : option D) :=
  if Nat.eqb offset found then Tail.accepts same prior previous else true.

(** The replacement of the live file is a one-row checkpoint, not a
    suffix. Reconfirm after failure by comparing all three coordinates. *)
Definition baseline {D} (same : D -> D -> bool)
    (expected : image D) (start : nat) (found : image D) :=
  Nat.eqb start 0 && matches same expected found.

Section Sync.
Context {D : Type} (same : D -> D -> bool)
  (equal : forall a b, same a b = true <-> a = b).

Theorem same_slot offset prior previous :
  check same offset prior offset previous = true <-> previous = Some prior.
Proof.
  unfold check. rewrite Nat.eqb_refl. now apply Tail.accepts_iff.
Qed.

Theorem other_slot offset prior found previous :
  found <> offset -> check same offset prior found previous = true.
Proof.
  intro H. unfold check. apply not_eq_sym, Nat.eqb_neq in H. now rewrite H.
Qed.

Theorem confirmed_predecessor offset prior found previous :
  check same offset prior found previous = true ->
  found = offset -> previous = Some prior.
Proof. intros H ->. apply (same_slot offset). exact H. Qed.

Theorem exact_baseline expected start found :
  baseline same expected start found = true <-> start = 0 /\ found = expected.
Proof.
  unfold baseline. rewrite andb_true_iff, Nat.eqb_eq, matches_iff by assumption.
  intuition congruence.
Qed.

Theorem suffix_is_not_a_checkpoint expected start found :
  start <> 0 -> baseline same expected start found = false.
Proof. intro H. unfold baseline. now rewrite (proj2 (Nat.eqb_neq _ _) H). Qed.

Theorem no_false_receipt offset prior other :
  prior <> other -> check same offset prior offset (Some other) = false.
Proof.
  intro H. destruct (check same offset prior offset (Some other)) eqn:E; auto.
  apply same_slot in E. congruence.
Qed.
End Sync.
End Receipt.

(** Checks possible from a single parsed row. These are local conditions:
    ordered movement from a previous position is proved in TurnDelivery.
    The decoder has already checked nonnegative integers. *)
Module Row.
Inductive point := Origin | Complete (at_line : nat) | Inside (at_line : nat).
Inductive cause :=
  | Direct
  | Answer (reading : bool)
  | Adoption (observed_after : bool)
  | Checkpoint
  | Skip (restart : bool) (reason_matches : bool).
Record effects := Effects {
  facts : bool; notes : bool; promotions : bool }.
Inductive fault := Bad_sequence | Bad_position | Bad_effects | Bad_snapshot.

(** Byte zero belongs to Log_started. As in TurnReaderLaws.consistent,
    only a later row can contain a complete or partial unit. *)
Definition position (p : point) (offset : nat) :=
  match p with Origin => offset =? 0
  | Complete line => (0 <? line) && (line <? offset)
  | Inside line => (0 <? line) && (line =? offset)
  end.

Definition first (p : point) := match p with Origin => true | _ => false end.

Definition place why p offset :=
  position p offset &&
  match why with
  | Answer true => negb (first p)
  | Skip restart allowed => allowed && Bool.eqb (first p) restart
  | _ => true
  end.

Definition empty e := negb (facts e || notes e || promotions e).
Definition allowed why e :=
  match why with
  | Skip _ _ | Adoption _ => empty e
  | Checkpoint => negb (facts e || notes e)
  | Direct | Answer _ => true
  end.

Definition digest why e unchanged :=
  match why with
  | Direct => negb unchanged
  | Answer _ => Bool.eqb unchanged (negb (facts e))
  | Adoption consistent => consistent
  | Checkpoint | Skip _ _ => unchanged
  end.

Definition check seq why e unchanged p offset :=
  if seq =? 0 then Some Bad_sequence
  else if negb (place why p offset) then Some Bad_position
  else if negb (allowed why e) then Some Bad_effects
  else if negb (digest why e unchanged) then Some Bad_snapshot
  else None.

Theorem valid seq why e unchanged p offset :
  check seq why e unchanged p offset = None <->
    0 < seq /\ place why p offset = true /\
    allowed why e = true /\ digest why e unchanged = true.
Proof.
  unfold check. destruct (seq =? 0) eqn:H.
  - apply Nat.eqb_eq in H. split; [discriminate|intros; lia].
  - apply Nat.eqb_neq in H. assert (0 < seq) by lia.
    destruct (place why p offset), (allowed why e), (digest why e unchanged);
    cbn; intuition discriminate.
Qed.

Theorem at_origin offset : position Origin offset = true <-> offset = 0.
Proof. apply Nat.eqb_eq. Qed.

Theorem well_positioned seq why e unchanged p offset :
  check seq why e unchanged p offset = None ->
  match p with
  | Origin => offset = 0
  | Inside line => 0 < line /\ offset = line
  | Complete line => 0 < line < offset
  end.
Proof.
  rewrite valid. unfold place. rewrite andb_true_iff. intros [_ [[P _] _]].
  destruct p; unfold position in P.
  - now apply Nat.eqb_eq.
  - now rewrite andb_true_iff, !Nat.ltb_lt in P.
  - rewrite andb_true_iff, Nat.ltb_lt, Nat.eqb_eq in P. intuition.
Qed.

Theorem nonempty_read seq e unchanged offset :
  check seq (Answer true) e unchanged Origin offset = Some Bad_position \/ seq = 0.
Proof. destruct seq; [right|left]; auto. unfold check,place; cbn. destruct (offset =? 0); auto. Qed.

Theorem answer_updates seq read e unchanged p offset :
  check seq (Answer read) e unchanged p offset = None ->
  unchanged = negb (facts e).
Proof. rewrite valid. cbn. intros [_ [_ [_ H]]]. now apply Bool.eqb_true_iff. Qed.

Theorem adoption_exact seq ok e unchanged p offset :
  check seq (Adoption ok) e unchanged p offset = None ->
  ok = true /\ e = Effects false false false.
Proof.
  rewrite valid. intros [_ [_ [E H]]]. destruct e as [f n r].
  destruct f,n,r; cbn in *; intuition discriminate.
Qed.

Theorem baseline_only_receipts seq e unchanged p offset :
  check seq Checkpoint e unchanged p offset = None ->
  unchanged = true /\ facts e = false /\ notes e = false.
Proof.
  rewrite valid. intros [_ [_ [E H]]]. destruct e as [f n r].
  destruct f,n; cbn in *; intuition discriminate.
Qed.

Theorem skip_exact seq reset ok e unchanged p offset :
  check seq (Skip reset ok) e unchanged p offset = None ->
  ok = true /\ first p = reset /\ unchanged = true /\
  e = Effects false false false.
Proof.
  rewrite valid. intros [_ [P [E H]]].
  unfold place in P. rewrite !andb_true_iff in P. destruct P as [_ [K W]].
  rewrite Bool.eqb_true_iff in W. destruct e as [f n r].
  destruct f,n,r; cbn in *; intuition discriminate.
Qed.

Theorem restart_at_first seq ok e unchanged p offset :
  check seq (Skip true ok) e unchanged p offset = None ->
  p = Origin /\ offset = 0.
Proof.
  intro H. pose proof (well_positioned _ _ _ _ _ _ H) as P.
  apply skip_exact in H as [_ [F _]]. destruct p; cbn in F; intuition discriminate.
Qed.
End Row.

(** Manage snapshot publication separately from physical journal
    receipt. Imported snapshots keep their original bytes. A file
    that was already published when a previous writer lost sync
    acknowledgement must be re-confirmed before the journal advances. *)
Module Snapshot.
Inductive presence (A : Type) := Missing | Present (value : A) | Uncertain.
Arguments Missing {A}.
Arguments Present {A} _.
Arguments Uncertain {A}.

Definition read {A} (entry_absent : bool) (bytes : option A) :=
  match bytes with
  | Some data => Present data
  | None => if entry_absent then Missing else Uncertain
  end.

Definition confirm {D} (same : D -> D -> bool) (expected : D)
    (synced : bool) (after : option D) :=
  synced && Tail.accepts same expected after.

Theorem only_missing_creates {A} absent (bytes : option A) :
  read absent bytes = Missing <-> absent = true /\ bytes = None.
Proof. destruct absent, bytes; cbn; intuition congruence. Qed.

Theorem dangling_binding {A} : @read A false None = Uncertain.
Proof. reflexivity. Qed.

Section Check.
Context {D : Type} (same : D -> D -> bool)
  (equal : forall a b, same a b = true <-> a = b).

Theorem current_only expected synced after :
  confirm same expected synced after = true <->
  synced = true /\ after = Some expected.
Proof.
  unfold confirm. rewrite andb_true_iff. now rewrite Tail.accepts_iff.
Qed.

Theorem mismatch_stops expected after :
  after <> expected -> confirm same expected true (Some after) = false.
Proof. intro H. cbn. apply different; auto. Qed.

Theorem no_unconfirmed_open expected after :
  confirm same expected false after = false.
Proof. reflexivity. Qed.

(** A codec check is an executable input, including full fact support
    and invalidation consistency. No round-trip axiom is needed. *)
Context {A B : Type} (decode : B -> option A) (digest : B -> D).
Definition receipt (bytes : B) synced actual :=
  match decode bytes with
  | Some value =>
    if confirm same (digest bytes) synced actual then Some value else None
  | None => None
  end.

Theorem opens_decoded bytes synced actual value :
  receipt bytes synced actual = Some value <->
  decode bytes = Some value /\ synced = true /\ actual = Some (digest bytes).
Proof.
  unfold receipt. destruct (decode bytes) as [x|]; [|intuition discriminate].
  rewrite <- current_only. destruct (confirm _ _ _ _); intuition congruence.
Qed.

Theorem no_bad_image bytes synced actual :
  decode bytes = None -> receipt bytes synced actual = None.
Proof. unfold receipt. now intros ->. Qed.
End Check.
End Snapshot.

(** A stop records why reading ended. It gives permission to try an
    adoption, but the position to carry must come from a new confirmed
    observation of the file. Damage retains the offset and digest of
    the undecodable row. The unconfirmed case is never a new journal. *)
Module Opening.
Inductive stop := Diverged | Lost | Bad_memory | Unwritable | Raised.
Definition permitted reason :=
  match reason with Diverged | Lost => true | Bad_memory | Unwritable | Raised => false end.

Inductive evidence (A B : Type) :=
  | Absent
  | Damaged (end_and_hash : A)
  | Readable (last : B)
  | Unconfirmed.
Arguments Absent {A B}.
Arguments Damaged {A B} _.
Arguments Readable {A B} _.
Arguments Unconfirmed {A B}.

Inductive startup (B : Type) :=
  | Start
  | Restore (from : B)
  | Unreadable
  | Retry.
Arguments Start {B}.
Arguments Restore {B} _.
Arguments Unreadable {B}.
Arguments Retry {B}.

Definition boot {A B} (now : evidence A B) :=
  match now with
  | Absent => Start
  | Damaged _ => Unreadable
  | Readable row => Restore row
  | Unconfirmed => Retry
  end.

Inductive adoption (A B : Type) :=
  | From_start (previous : option A)
  | Continue (from : B)
  | No_write.
Arguments From_start {A B} _.
Arguments Continue {A B} _.
Arguments No_write {A B}.

Definition adopt {A B} (now : evidence A B) :=
  match now with
  | Absent => From_start None
  | Damaged tip => From_start (Some tip)
  | Readable row => Continue row
  | Unconfirmed => No_write
  end.

Inductive inspection (T : Type) :=
  | Mismatch
  | Rejected
  | Checked (memory : T).
Arguments Mismatch {T}.
Arguments Rejected {T}.
Arguments Checked {T} _.

Definition inspect {D T} (same : D -> D -> bool) wanted actual
    (decode : unit -> option T) :=
  if same actual wanted then
    match decode tt with None => Rejected | Some m => Checked m end
  else Mismatch.

Section Select.
Context {A B : Type}.

Theorem only_two_stops reason :
  permitted reason = true <-> reason = Diverged \/ reason = Lost.
Proof. destruct reason; cbn; intuition discriminate. Qed.

Theorem first_boot (now : evidence A B) :
  boot now = Start <-> now = Absent.
Proof. destruct now; cbn; intuition discriminate. Qed.

Theorem restore_tail (now : evidence A B) row :
  boot now = Restore row <-> now = Readable row.
Proof. destruct now; cbn; intuition congruence. Qed.

Theorem lost_tail (now : evidence A B) :
  boot now = Unreadable <-> exists bad, now = Damaged bad.
Proof. destruct now; cbn; split; try discriminate;
  try (intros [? H]; discriminate); eauto.
Qed.

Theorem use_live_position (now : evidence A B) row :
  adopt now = Continue row <-> now = Readable row.
Proof. destruct now; cbn; intuition congruence. Qed.

Theorem start_retains_damage (now : evidence A B) bad :
  adopt now = From_start (Some bad) <-> now = Damaged bad.
Proof. destruct now; cbn; intuition congruence. Qed.

Theorem start_without_predecessor (now : evidence A B) :
  adopt now = From_start None <-> now = Absent.
Proof. destruct now; cbn; intuition congruence. Qed.

Theorem io_is_never_absence (now : evidence A B) :
  boot now = Retry <-> adopt now = No_write.
Proof. destruct now; cbn; intuition discriminate. Qed.

(** [None] is a running writer. Reading the current row is a later
    step than observing the stopped reason. *)
Definition attempt (state : option stop) sealed (now : evidence A B) :=
  match state with
  | Some why => if permitted why && sealed then adopt now else No_write
  | None => No_write
  end.

Theorem adopt_only_in_two_stops state sealed now :
  attempt state sealed now <> No_write ->
  (state = Some Diverged \/ state = Some Lost) /\ sealed = true /\ now <> Unconfirmed.
Proof.
  destruct state as [reason|]; cbn; [|tauto].
  destruct (_ && _) eqn:E; [|tauto].
  rewrite andb_true_iff,only_two_stops in E. destruct now; cbn; intuition congruence.
Qed.

Theorem repaired_position wins (row : B) :
  attempt (Some Lost) true (Readable row) = Continue row /\
  attempt (Some Diverged) true (Damaged wins) = From_start (Some wins).
Proof. split; reflexivity. Qed.

Theorem uncertain_or_running (state : option stop) sealed now :
  attempt state sealed Unconfirmed = No_write /\
  attempt None sealed now = No_write /\
  attempt state false now = No_write.
Proof. destruct state as [[| | | |]|],sealed; repeat split. Qed.
End Select.

Theorem inspect_exact {D T} (same : D -> D -> bool)
    (equal : forall a b, same a b = true <-> a = b)
    wanted actual decode (m : T) :
  inspect same wanted actual decode = Checked m <->
  actual = wanted /\ decode tt = Some m.
Proof.
  unfold inspect. rewrite <- equal. destruct (same actual wanted),(decode tt); intuition congruence.
Qed.

Theorem wrong_digest {D T} (same : D -> D -> bool)
    (equal : forall a b, same a b = true <-> a = b)
    wanted actual (decode : unit -> option T) :
  inspect same wanted actual decode = Mismatch <-> actual <> wanted.
Proof.
  unfold inspect. rewrite <- (different same equal).
  destruct (same actual wanted),(decode tt); intuition discriminate.
Qed.
End Opening.

(** Journal traces. A D identifies the bytes and therefore the decoded
    Memory. P is the complete reading coordinate (including held work).
    Rows here are logical, newest first. A confirmed checkpoint keeps
    old history in this model even when it replaces the physical file.
    File loss starts a new trace of rows. A successfully decoded existing
    snapshot or an initialized empty one is the initial image. *)
Module Ledger.
Inductive cause := Started | AdoptStart | Adopt | Checkpoint | Direct | Read | Room | Skip.
Inductive outcome := Synced | Unknown.
Inductive publication := Installed | Before_rename | After_rename.

Section Runs.
Context {D P : Type} (same : D -> D -> bool)
  (equal : forall a b, same a b = true <-> a = b)
  (at_start : P -> Prop) (maximum : nat).

Record entry := Line {
  why : cause; serial : nat; prior : option D; target : image D; cursor : P }.

Inductive phase :=
  | Booting
  | Ready (held : entry)
  | Publishing (pending : entry)
  | Stopped (reason : Opening.stop)
  | Gone.

Record state := Frame {
  history : list entry;
  disk : image D;
  owner : phase;
  trusted : bool;
  damage : option D }.

(** History is the logical sequence of product lines. Damage stands for
    an unreadable suffix. Deletion can detach a live handle, without
    releasing that handle, rebooting it or changing its stop reason. *)
Definition State rows value phase clean := Frame rows value phase clean None.

Definition head s := hd_error (history s).
Definition switch s phase := Frame (history s) (disk s) phase (trusted s) (damage s).
Definition observed s : Opening.evidence D entry :=
  match damage s, head s with
  | Some d, _ => Opening.Damaged d
  | None, Some row => Opening.Readable row
  | None, None => Opening.Absent
  end.

Definition between s := forall r, owner s <> Publishing r.
Definition inspecting s := owner s = Booting \/ exists h, owner s = Ready h.
Definition lose s := State [] (disk s) (owner s) false.
Definition corrupt s mark := Frame (history s) (disk s) (owner s) false mark.

(** A new line obtains the basis and sequence from the held store, not
    from the logical history. That the two agree is a trace invariant. *)
Definition next h tag value p :=
  Line tag (S (serial h)) (Some (snd (target h))) value p.

Inductive change (h : entry) : entry -> Prop :=
| Touch tag p :
    tag = Read \/ tag = Room \/ tag = Skip \/ tag = Checkpoint ->
    (tag = Checkpoint -> p = cursor h) ->
    change h (next h tag (target h) p)
| Rewrite tag p digest :
    tag = Direct \/ tag = Read \/ tag = Room ->
    (tag = Direct -> p = cursor h) ->
    fst (target h) < maximum ->
    digest <> snd (target h) ->
    change h (next h tag (S (fst (target h)), digest) p).

(** Reopening a repaired file uses the actual tip, which can be
    different from what the writer saw on entering either stop. *)
Inductive issue (s : state) : entry -> Prop :=
| Begin origin :
    owner s = Booting -> damage s = None -> history s = [] -> at_start origin ->
    issue s (Line Started 0 None (disk s) origin)
| Accept reason h :
    owner s = Stopped reason -> Opening.permitted reason = true ->
    damage s = None -> head s = Some h -> serial h < maximum ->
    issue s (next h Adopt (disk s) (cursor h))
| StartOver reason origin previous :
    owner s = Stopped reason -> Opening.permitted reason = true ->
    Opening.adopt (observed s) = Opening.From_start previous -> at_start origin ->
    issue s (Line AdoptStart 0 None (disk s) origin)
| Write h row :
    owner s = Ready h -> serial h < maximum ->
    damage s = None -> history s <> [] -> disk s = target h -> change h row ->
    issue s row.

(** A torn row or a successful rollback closes the owner without a
    complete append. If a complete row survives a lost acknowledgement
    we take the [Unknown] branch. A later loss before confirmation is
    represented by the rollback branch. There is no second write in
    that ambiguity interval. *)
Definition receive s row result :=
  let phase' :=
    match result with
    | Unknown => Stopped Opening.Unwritable
    | Synced =>
      if matches same (target row) (disk s)
      then Ready row else Publishing row
    end in
  State (row :: history s) (disk s) phase' true.

Definition publish s row result :=
  match result with
  | Installed => State (history s) (target row) (Ready row) true
  | Before_rename => switch s (Stopped Opening.Unwritable)
  | After_rename => State (history s) (target row) (Stopped Opening.Unwritable) true
  end.

Definition classify s r := recover same (prior r) (target r) (disk s).

(** A successful replay of the snapshot needs a cause which can
    rewrite it. [made] is the output of reconstruction. A stable codec
    reproduces the target of an uninterrupted, trusted rewrite. *)
Definition rewrites r :=
  match why r with Direct | Read | Room => true | _ => false end.

Definition rebuild s r made :=
  open_image same (prior r) (target r) (disk s)
    (if rewrites r then made else None) true.

(** External replacement of the readable tip takes effect at the
    next observation, just like tail damage. With an open handle the
    attempted append fails the byte check. Its reconciliation then
    distinguishes a changed decoded row from a re-encoding. A boot
    or adoption can observe a new tip directly. Start a fresh logical
    segment, making no claims about the prefix supplied externally. *)
Definition replaced s row phase := State [row] (disk s) phase false.
Definition rejected s row equivalent :=
  replaced s row
    (Stopped (if equivalent : bool then Opening.Unwritable else Opening.Diverged)).

Inductive step : state -> state -> Prop :=
| Store s r ack : issue s r -> step s (receive s r ack)
| LostWrite s r : issue s r -> step s (switch s (Stopped Opening.Unwritable))
| Finish s r result : owner s = Publishing r -> step s (publish s r result)
| Reuse_tip s r :
    owner s = Booting -> damage s = None -> head s = Some r -> classify s r = Reuse ->
    step s (State (history s) (disk s) (Ready r) true)
| Replay_tip s r made :
    owner s = Booting -> damage s = None -> head s = Some r -> classify s r = Replay ->
    rebuild s r made = Some (target r) ->
    step s (switch s (Publishing r))
| Failed_rebuild s r made :
    owner s = Booting -> damage s = None -> head s = Some r -> classify s r = Replay ->
    (trusted s = true -> made = Some (target r)) -> rebuild s r made = None ->
    step s (switch s (Stopped Opening.Diverged))
| Mismatch s r :
    owner s = Booting -> damage s = None -> head s = Some r -> classify s r = Conflict ->
    step s (switch s (Stopped Opening.Diverged))
| Bad_revision s r :
    owner s = Booting -> damage s = None -> head s = Some r -> classify s r = Invalid_revision ->
    step s (switch s (Stopped Opening.Lost))
| Broken_tip s :
    inspecting s -> damage s <> None -> step s (switch s (Stopped Opening.Lost))
| Stop_io s : step s (switch s (Stopped Opening.Unwritable))
| Restart s : step s (switch s Booting)
| Crash s : step s (switch s Gone)
| Lost_file s : between s -> step s (lose s)
| Outside_edit s replacement :
    between s -> step s (Frame (history s) replacement (owner s) false (damage s))
| Change_tail s mark : between s -> step s (corrupt s mark)
| Detect_edit s h :
    owner s = Ready h -> disk s <> target h ->
    step s (switch s (Stopped Opening.Diverged))
| Detect_missing s h :
    owner s = Ready h -> serial h < maximum -> disk s = target h ->
    history s = [] -> damage s = None ->
    step s (switch s (Stopped Opening.Diverged))
| Replaced_live s h r raw current equivalent :
    owner s = Ready h -> serial h < maximum -> disk s = target h ->
    serial r <= maximum -> Tail.accepts same raw (Some current) = false ->
    (equivalent = true -> h = r) ->
    step s (rejected s r equivalent)
| Replaced_on_open s r :
    owner s = Booting -> serial r <= maximum ->
    step s (replaced s r Booting)
| Replaced_on_adopt s reason r :
    owner s = Stopped reason -> Opening.permitted reason = true -> serial r <= maximum ->
    step s (replaced s r (Stopped reason))
| Raise_event s : step s (switch s (Stopped Opening.Raised))
| Other_event s : step s s.

Definition follows (h r : entry) :=
  match why r with
  | AdoptStart => serial r = 0 /\ prior r = None /\ at_start (cursor r)
  | Started => False
  | _ =>
    serial r = S (serial h) /\ prior r = Some (snd (target h)) /\
    (why r = Adopt \/ why r = Direct \/ why r = Checkpoint -> cursor r = cursor h)
  end.

Definition chain rows :=
  forall prefix r h suffix,
    rows = prefix ++ r :: h :: suffix -> follows h r.

Definition attached s :=
  match owner s with
  | Ready h =>
    (history s <> [] -> head s = Some h) /\
    (trusted s = true -> head s = Some h /\ disk s = target h)
  | Publishing r => head s = Some r
  | _ => True
  end.

Definition lag s :=
  trusted s = true ->
  damage s = None /\
  forall r, head s = Some r ->
    classify s r = Reuse \/ (classify s r = Replay /\ rewrites r = true).

Definition safe s :=
  chain (history s) /\ attached s /\ lag s /\
  (trusted s = true -> owner s <> Stopped Opening.Diverged).

Theorem only_started_while_booting s r :
  owner s = Booting -> issue s r ->
  why r = Started /\ history s = [] /\ at_start (cursor r).
Proof. intros B I. destruct I; cbn; intuition congruence. Qed.

Theorem only_adopt_while_stopped s r :
  issue s r -> why r = Adopt \/ why r = AdoptStart ->
  owner s = Stopped Opening.Diverged \/ owner s = Stopped Opening.Lost.
Proof.
  intros I C. destruct I as [|why|why|h r _ _ _ _ _ W]; cbn in C.
  - intuition discriminate.
  - rewrite Opening.only_two_stops in *. intuition congruence.
  - rewrite Opening.only_two_stops in *. intuition congruence.
  - destruct W; cbn in C; intuition congruence.
Qed.

Theorem damaged_start_never_guesses s r :
  issue s r -> why r = AdoptStart -> at_start (cursor r) /\ serial r = 0.
Proof.
  intros I C. destruct I as [| | |h r _ _ _ _ _ W]; cbn in C; try discriminate.
  - cbn; auto.
  - destruct W; cbn in C; intuition congruence.
Qed.

Lemma active s h : attached s -> owner s = Ready h -> history s <> [] -> head s = Some h.
Proof. unfold attached. intros H E. rewrite E in H; tauto. Qed.

Lemma changed_link h r : change h r -> follows h r.
Proof.
  intros C. destruct C as [tag p Tags | tag p d Tags].
  - destruct Tags as [->|[->|[->| ->]]]; cbn; intuition congruence.
  - destruct Tags as [->|[->| ->]]; cbn; intuition congruence.
Qed.

Theorem issued_link s r h :
  attached s -> issue s r -> head s = Some h -> follows h r.
Proof.
  intros A I H. destruct I as [o _ _ N|reason p _ _ _ E| |held r R _ _ NE _ W].
  - unfold head in H. rewrite N in H. discriminate.
  - assert (p = h) by congruence. subst; cbn; auto.
  - cbn; auto.
  - apply (active s A) in R; [|exact NE]. assert (held = h) by congruence. subst. now apply changed_link.
Qed.

Lemma chained s r :
  chain (history s) -> attached s -> issue s r -> chain (r :: history s).
Proof.
  intros C A I [|x xs] row h rest H; cbn in H; injection H as K J; subst.
  - apply issued_link with (s:=s); auto. unfold head. now rewrite J.
  - eapply C; eauto.
Qed.

Lemma advance_lag s r :
  issue s r -> classify s r = Reuse \/ (classify s r = Replay /\ rewrites r = true).
Proof.
  intro I. unfold classify.
  rewrite (current_iff same equal).
  destruct I as [| | |h row _ _ _ _ E W]; try (left; reflexivity).
  destruct W as [|tag p digest T F L N].
  - left; cbn; auto.
  - right. split.
    + rewrite E. cbn. destruct (target h) as [n d] eqn:B. cbn in *.
      apply (replay_iff same equal). auto.
    + destruct T as [->|[->| ->]]; reflexivity.
Qed.

Lemma received s r ack :
  safe s -> issue s r -> safe (receive s r ack).
Proof.
  intros [C [A _]] I.
  split; [apply chained; auto|].
  split; [|split].
  - unfold receive,attached,head; cbn.
    destruct ack; cbn; auto.
    destruct (matches _ _ _) eqn:M; cbn; auto.
    apply (matches_iff same equal) in M. intuition congruence.
  - unfold lag,head; cbn. intros _. split; [reflexivity|]. intros x E. injection E as E. subst x.
    exact (advance_lag I).
  - unfold receive; cbn. destruct ack; try discriminate.
    destruct (matches _ _ _); discriminate.
Qed.

Lemma known_image rows r q :
  chain rows -> hd_error rows = Some r ->
  (q = Ready r \/ q = Stopped Opening.Unwritable) ->
  safe (State rows (target r) q true).
Proof.
  intros C H Q. split; [exact C|]. split; [|split].
  - destruct Q as [->| ->]; unfold attached,head; cbn; auto.
  - unfold lag,head,classify; cbn. intros _. split; [reflexivity|]. intros x E. assert (x = r) by congruence.
    subst. left. now apply (current_iff same equal).
  - destruct Q as [->| ->]; cbn; discriminate.
Qed.

Lemma stationary s p :
  safe s -> attached (switch s p) ->
  (trusted s = true -> p <> Stopped Opening.Diverged) ->
  safe (switch s p).
Proof. unfold safe,lag,head,classify,switch. cbn. intuition. Qed.

Lemma publish_safe s r result :
  safe s -> owner s = Publishing r -> safe (publish s r result).
Proof.
  intros S H. pose proof S as [C [A _]]. unfold attached in A. rewrite H in A.
  destruct result; cbn.
  - apply known_image; auto.
  - apply stationary; [exact S|constructor|discriminate].
  - apply known_image; auto.
Qed.

Lemma empty_safe value : safe (State [] value Booting true).
Proof.
  unfold safe,chain,attached,lag,head. cbn. split.
  - intros [|x xs] r h suffix; discriminate.
  - intuition discriminate.
Qed.

Lemma external_safe s value mark :
  safe s -> safe (Frame (history s) value (owner s) false mark).
Proof.
  intros [C [A _]]. unfold safe,attached,lag,head in *; cbn.
  destruct (owner s); intuition discriminate.
Qed.

Lemma lost_safe s : between s -> safe (lose s).
Proof.
  intro B. unfold safe,chain,attached,lose,lag,head. cbn. split.
  - intros [|x xs] r h suffix; discriminate.
  - destruct (owner s) eqn:E; intuition (congruence || eapply B; eauto).
Qed.

Lemma segment_safe s r p :
  (p = Booting \/ exists reason, p = Stopped reason) ->
  safe (replaced s r p).
Proof.
  intros Q. unfold safe,chain,lag,attached,replaced. cbn. split.
  - intros [|x [|y ys]] row h suffix; discriminate.
  - destruct Q as [->|[reason ->]]; intuition discriminate.
Qed.

Lemma faithful s r :
  classify s r = Replay -> rewrites r = true ->
  rebuild s r (Some (target r)) = Some (target r).
Proof.
  intros C W. unfold rebuild. rewrite W.
  apply (publication_required same equal); auto.
Qed.

Theorem preserves s t : safe s -> step s t -> safe t.
Proof.
  intros S E. pose proof S as [C [A [L _]]].
  destruct E as [s r ack I |s r I|s r result H|s r _ _ H R|s r made _ _ H R F|
                 s r made _ _ H R Stable N|s r _ _ H R|s r _ _ H R|s _ _|s|s|s|s B|
                 s value B|s mark B|s h H U|s h H _ _ M _|s h r x y equivalent H _ _ _ _ _|s r _ _|s reason r _ _ _|s|s].
  - eapply received; eauto.
  - apply stationary; [exact S|constructor|discriminate].
  - apply publish_safe; auto.
  - unfold classify in R. apply (current_iff same equal) in R.
    rewrite <- R. apply known_image; auto.
  - apply stationary; [exact S|exact H|discriminate].
  - apply stationary; [exact S|constructor|]. intros T _.
    destruct (proj2 (L T) r H) as [Q|[_ W]]; [congruence|].
    rewrite (Stable T), (faithful s r R W) in N. discriminate.
  - apply stationary; [exact S|constructor|]. intro T.
    pose proof (proj2 (L T) r H). intuition congruence.
  - apply stationary; [exact S|constructor|discriminate].
  - apply stationary; [exact S|constructor|discriminate].
  - apply stationary; [exact S|constructor|discriminate].
  - apply stationary; [exact S|constructor|discriminate].
  - apply stationary; [exact S|constructor|discriminate].
  - apply lost_safe; auto.
  - apply external_safe; auto.
  - apply external_safe; auto.
  - apply stationary; [exact S|constructor|]. intros T _.
    unfold attached in A. rewrite H in A. now apply U, (proj2 (proj2 A T)).
  - apply stationary; [exact S|constructor|]. intros T _.
    unfold attached in A. rewrite H in A. pose proof (proj1 (proj2 A T)) as E.
    unfold head in E. rewrite M in E. discriminate.
  - apply segment_safe. right. eauto.
  - apply segment_safe. auto.
  - apply segment_safe. right. eauto.
  - apply stationary; [exact S|constructor|discriminate].
  - exact S.
Qed.

Inductive reachable : state -> Prop :=
  | Init value : reachable (State [] value Booting true)
  | Take s t : reachable s -> step s t -> reachable t.

Theorem invariant s : reachable s -> safe s.
Proof.
  intro H. induction H; [apply empty_safe|]. eapply preserves; eauto.
Qed.

Theorem chain_all s newer r h older :
  reachable s -> history s = newer ++ r :: h :: older ->
  (why r = AdoptStart /\ at_start (cursor r) /\ serial r = 0) \/
  (prior r = Some (snd (target h)) /\ serial r = S (serial h)).
Proof.
  intros H E. destruct (invariant H) as [C _].
  specialize (C newer r h older E). unfold follows in C. destruct (why r); tauto.
Qed.

Theorem running_has_line s h :
  reachable s -> owner s = Ready h ->
  (history s <> [] -> head s = Some h) /\
  (trusted s = true -> head s = Some h /\ disk s = target h).
Proof.
  intros H E. destruct (invariant H) as [_ [A _]].
  unfold attached in A. now rewrite E in A.
Qed.

Theorem snapshot_lag s r :
  reachable s -> trusted s = true -> head s = Some r ->
  disk s = target r \/
  (prior r = Some (snd (disk s)) /\ fst (target r) = S (fst (disk s)) /\
   snd (target r) <> snd (disk s)).
Proof.
  intros H T Head. destruct (invariant H) as [_ [_ [L _]]].
  destruct (L T) as [_ Lag]. specialize (Lag r Head). unfold classify in Lag.
  rewrite (current_iff same equal) in Lag.
  destruct (target r) as [n d], (disk s) as [k q].
  rewrite (replay_iff same equal) in Lag. cbn. intuition congruence.
Qed.

Theorem clean_cannot_diverge s :
  reachable s -> trusted s = true -> owner s <> Stopped Opening.Diverged.
Proof. intros H. now destruct (invariant H) as [_ [_ [_ L]]]. Qed.

Theorem replay_repairs s r :
  reachable s -> trusted s = true -> owner s = Booting -> head s = Some r ->
  disk s <> target r ->
  let pending := switch s (Publishing r) in
  step s pending /\ step pending (publish pending r Installed) /\
  disk (publish pending r Installed) = target r /\
  history (publish pending r Installed) = history s.
Proof.
  intros H T B Head N. destruct (invariant H) as [_ [_ [L _]]].
  destruct (L T) as [I Lag]. cbv zeta. split.
  - destruct (Lag r Head) as [C|[C W]].
    + unfold classify in C. apply (current_iff same equal) in C. congruence.
    + apply Replay_tip with (made:=Some (target r)); auto using faithful.
  - split; [apply Finish|split]; reflexivity.
Qed.

Theorem publication_cannot_advance_twice s r x :
  owner s = Publishing r -> ~issue s x.
Proof. intros H I. destruct I; congruence. Qed.

Theorem lost_ack_does_not_allow_retry s r x :
  ~issue (receive s r Unknown) x.
Proof.
  intro I. destruct I; cbn in *; try discriminate.
  all: match goal with H : Stopped _ = Stopped _ |- _ =>
    injection H as E; subst; discriminate end.
Qed.

Theorem no_rollback_after_publish s r :
  history (publish s r After_rename) = history s /\
  disk (publish s r After_rename) = target r /\
  owner (publish s r After_rename) = Stopped Opening.Unwritable.
Proof. repeat split. Qed.

Theorem cap_respected s r :
  issue s r -> serial r <= maximum.
Proof.
  intro I. destruct I as [| | |h r _ M _ _ _ W]; cbn; try lia.
  destruct W; cbn; lia.
Qed.

Theorem bounded_numbers s :
  reachable s -> Forall (fun r => serial r <= maximum) (history s).
Proof.
  intro H. induction H as [|s t H IH E]; [constructor|].
  destruct E; cbn; auto; try constructor; auto.
  - eapply cap_respected; eauto.
  - destruct result; cbn; auto.
  all: constructor.
Qed.

(** A fair host need not repair a broken device. Once a clean boot
    can read, re-sync, reconstruct and publish, there is a one- or
    two-step recovery that never appends a second journal row. *)
Theorem recover_without_append s r :
  reachable s -> trusted s = true -> owner s = Booting -> head s = Some r ->
  let live := State (history s) (target r) (Ready r) true in
  step s live \/ exists pending, step s pending /\ step pending live.
Proof.
  intros H T B Head. cbv zeta.
  destruct (invariant H) as [_ [_ [L _]]].
  destruct (L T) as [I Lag]. destruct (Lag r Head) as [R|[R W]].
  - left. pose proof R as M. unfold classify in M. apply (current_iff same equal) in M.
    rewrite M. apply Reuse_tip; auto.
  - right. exists (switch s (Publishing r)). split.
    + apply Replay_tip with (made:=Some (target r)); auto using faithful.
    + exact (@Finish (switch s (Publishing r)) r Installed eq_refl).
Qed.

Theorem ordinary_commit_serial s h row :
  reachable s -> owner s = Ready h -> issue s row ->
  head s = Some h /\ prior row = Some (snd (target h)) /\
  serial row = S (serial h) /\ disk s = target h.
Proof.
  intros H R I. pose proof (proj1 (running_has_line H R)) as A.
  destruct I as [| | |g r O M _ NE V W]; try congruence. specialize (A NE).
  assert (g = h) by congruence. subst g. destruct W; cbn; auto.
Qed.

Theorem stable_cursor s h row :
  reachable s -> head s = Some h -> issue s row ->
  why row = Direct \/ why row = Adopt \/ why row = Checkpoint ->
  cursor row = cursor h.
Proof.
  intros H E I Tags.
  destruct (invariant H) as [_ [A _]].
  pose proof (issued_link A I E) as F.
  unfold follows in F. destruct (why row); intuition congruence.
Qed.

(** A complete write with lost acknowledgement, a crash, a reopened
    journal one revision ahead, a second interruption after rename and
    a final clean boot are jointly realizable. *)
Theorem lost_receipts origin n before after :
  at_start origin -> n < maximum -> after <> before ->
  let start := Line Started 0 None (n,before) origin in
  let c := next start Direct (S n,after) origin in
  reachable (State [c;start] (S n,after) (Ready c) true).
Proof.
  intros O F N start c.
  set (initial := State [] (n,before) Booting true).
  assert (B : issue initial start) by (apply Begin; auto).
  assert (A : reachable (receive initial start Synced)) by
    (eapply Take; [apply Init|apply Store; exact B]).
  assert (M : receive initial start Synced = State [start] (n,before) (Ready start) true).
  { unfold receive. rewrite (proj2 (matches_iff same equal _ _) eq_refl). reflexivity. }
  rewrite M in A.
  set (first := State [start] (n,before) (Ready start) true) in *.
  assert (W : issue first c).
  { eapply Write with (h:=start); cbn; auto; try discriminate; try lia.
    apply Rewrite; cbn; auto. }
  assert (U : reachable (receive first c Unknown)) by
    (eapply Take; [exact A|apply Store; exact W]).
  set (dead := switch (receive first c Unknown) Gone).
  assert (Died : reachable dead) by (eapply Take; [exact U|apply Crash]).
  set (boot := switch dead Booting).
  assert (Re : reachable boot) by (eapply Take; [exact Died|apply Restart]).
  assert (RP : classify boot c = Replay).
  { unfold classify. apply (replay_iff same equal (Some before) (S n) after n before). auto. }
  set (pending := switch boot (Publishing c)).
  assert (P1 : reachable pending) by
    (eapply Take; [exact Re|apply Replay_tip with (made:=Some (target c)); auto; apply faithful; auto]).
  assert (A1 : reachable (publish pending c After_rename)) by
    (eapply Take; [exact P1|apply Finish; reflexivity]).
  set (again := switch (publish pending c After_rename) Booting).
  assert (B2 : reachable again) by (eapply Take; [exact A1|apply Restart]).
  assert (reuse : classify again c = Reuse).
  { unfold classify. apply (current_iff same equal). reflexivity. }
  exact (Take B2 (@Reuse_tip again c eq_refl eq_refl eq_refl reuse)).
Qed.
(** The caller with an uncertain result cannot unblock the writer by
    editing the snapshot or removing or damaging the log. A whole
    stretch of execution that never reopens contains no new issue.
    The history may disappear during that stretch, but cannot grow. *)
Inductive before_boot (s : state) : state -> Prop :=
| Now : before_boot s s
| Next t u : before_boot s t -> step t u -> owner u <> Booting -> before_boot s u.

Definition blocked s :=
  owner s = Stopped Opening.Unwritable \/ owner s = Gone \/ owner s = Stopped Opening.Raised.

Lemma blocked_no_issue s t : blocked s -> ~issue s t.
Proof.
  unfold blocked. intros B I. destruct I; try rewrite Opening.only_two_stops in *; intuition congruence.
Qed.

Lemma remains_blocked s t :
  blocked s -> step s t -> owner t <> Booting ->
  blocked t /\ (history t = [] \/ history t = history s).
Proof.
  unfold blocked. intros B E. destruct E; cbn; try intuition congruence.
  all: match goal with
       | I : issue _ _ |- _ => exfalso; exact (blocked_no_issue B I)
       | H : inspecting _ |- _ => destruct H as [|[h H]]; intuition congruence
       | O : owner _ = Stopped ?reason |- _ =>
         rewrite Opening.only_two_stops in *; intuition congruence
       end.
Qed.

Theorem blocked_until_boot s t :
  blocked s -> before_boot s t ->
  blocked t /\ (history t = [] \/ history t = history s) /\ (forall x, ~issue t x).
Proof.
  intros B Path.
  assert (Keep : blocked t /\ (history t = [] \/ history t = history s)).
  { induction Path as [|x y Path IH E No]; [auto|].
    destruct (remains_blocked (proj1 IH) E No); intuition congruence. }
  destruct Keep as [N H]. split; [exact N|]. split; [exact H|].
  intros x. now apply blocked_no_issue.
Qed.

Theorem lost_receipt_needs_boot s r t :
  before_boot (receive s r Unknown) t ->
  (history t = [] \/ history t = r :: history s) /\ (forall x, ~issue t x).
Proof.
  intro H. assert (B : blocked (receive s r Unknown)) by (left; reflexivity).
  exact (proj2 (blocked_until_boot B H)).
Qed.

Theorem lost_publication_needs_boot s r t result :
  result <> Installed -> before_boot (publish s r result) t -> forall x, ~issue t x.
Proof.
  intros N H. assert (B : blocked (publish s r result)).
  { destruct result; [congruence|left|left]; reflexivity. }
  exact (proj2 (proj2 (blocked_until_boot B H))).
Qed.

Theorem cannot_rebuild_adoption s r made :
  classify s r = Replay -> why r = Adopt ->
  rebuild s r made = None.
Proof.
  unfold rebuild, rewrites, open_image, classify. intros C W. now rewrite W, C.
Qed.

Theorem old_basis_after_adoption s r :
  owner s = Booting -> damage s = None -> head s = Some r -> why r = Adopt ->
  classify s r = Replay ->
  step s (switch s (Stopped Opening.Diverged)) /\
  ~ step s (switch s (Publishing r)).
Proof.
  intros B Ok H A C. split.
  - apply Failed_rebuild with (r:=r) (made:=Some (target r)); auto using cannot_rebuild_adoption.
  - intro E. remember (switch s (Publishing r)) as t eqn:T.
    assert (O : owner t = Publishing r) by (subst; reflexivity).
    destruct E; cbn in O; try congruence.
    + destruct (only_started_while_booting B H0) as [_ [N _]].
      unfold head in H. rewrite N in H. discriminate.
    + injection O as F. subst. pose proof (cannot_rebuild_adoption s r made C A). congruence.
Qed.

Theorem no_write_into_gap s h :
  owner s = Ready h -> serial h < maximum -> disk s = target h ->
  step s (lose s) /\
  step (lose s) (switch (lose s) (Stopped Opening.Diverged)) /\
  (forall x, ~issue (lose s) x).
Proof.
  intros R Capacity Bytes. split.
  - apply Lost_file. unfold between. congruence.
  - split; [apply Detect_missing with (h:=h); cbn; auto|].
    intros x I. destruct I; cbn in *; intuition congruence.
Qed.

Theorem adopt_after_loss s reason origin :
  owner s = Stopped reason -> Opening.permitted reason = true -> at_start origin ->
  step s (lose s) /\ owner (lose s) = Stopped reason /\
  issue (lose s) (Line AdoptStart 0 None (disk s) origin).
Proof.
  intros O C B. split.
  - apply Lost_file. unfold between. congruence.
  - split; [exact O|]. apply (@StartOver (lose s) reason origin None O C eq_refl B).
Qed.

(** The rollback case is reachable even if both files are independently
    well formed. The adopted revision can be exactly one greater. *)
Theorem adoption_rollback origin n a b :
  at_start origin -> 0 < maximum -> b <> a ->
  let first := Line Started 0 None (n,a) origin in
  let adopted := next first Adopt (S n,b) origin in
  let boot := State [adopted; first] (n,a) Booting false in
  reachable boot /\ classify boot adopted = Replay /\
  reachable (switch boot (Stopped Opening.Diverged)) /\
  ~step boot (switch boot (Publishing adopted)).
Proof.
  intros Origin M N first adopted boot.
  set (init := State [] (n,a) Booting true).
  set (live := State [first] (n,a) (Ready first) true).
  assert (Start : issue init first) by (apply Begin; auto).
  assert (Live : reachable live).
  { replace live with (receive init first Synced).
    - eapply Take; [apply Init|apply Store; exact Start].
    - unfold receive. rewrite (proj2 (matches_iff same equal _ _) eq_refl). reflexivity. }
  set (foreign := State [first] (S n,b) (Ready first) false).
  assert (Foreign : reachable foreign).
  { eapply Take; [exact Live|]. apply Outside_edit. intros x; discriminate. }
  set (stop := switch foreign (Stopped Opening.Diverged)).
  assert (Halt : reachable stop).
  { eapply Take; [exact Foreign|]. apply (@Detect_edit foreign first); [reflexivity|].
    cbn. congruence. }
  assert (Ack : issue stop adopted).
  { apply (@Accept stop Opening.Diverged first); auto. }
  set (after := State [adopted;first] (S n,b) (Ready adopted) true).
  assert (Adopted : reachable after).
  { replace after with (receive stop adopted Synced).
    - eapply Take; [exact Halt|apply Store; exact Ack].
    - unfold receive. rewrite (proj2 (matches_iff same equal _ _) eq_refl). reflexivity. }
  set (back := State [adopted;first] (n,a) (Ready adopted) false).
  assert (Back : reachable back).
  { eapply Take; [exact Adopted|]. apply Outside_edit. intros x; discriminate. }
  assert (Boot : reachable boot) by (eapply Take; [exact Back|apply Restart]).
  assert (C : classify boot adopted = Replay).
  { unfold classify. apply (replay_iff same equal (Some a) (S n) b n a). auto. }
  destruct (@old_basis_after_adoption boot adopted eq_refl eq_refl eq_refl eq_refl C) as [F I].
  exact (conj Boot (conj C (conj (Take Boot F) I))).
Qed.

Theorem undecodable_cannot_continue s reason origin mark :
  owner s = Stopped reason -> Opening.permitted reason = true -> at_start origin ->
  step s (corrupt s (Some mark)) /\
  issue (corrupt s (Some mark)) (Line AdoptStart 0 None (disk s) origin) /\
  (forall r, issue (corrupt s (Some mark)) r -> why r = AdoptStart).
Proof.
  intros O C B. split.
  - apply Change_tail. unfold between. congruence.
  - split.
    + exact (@StartOver (corrupt s (Some mark)) reason origin (Some mark) O C eq_refl B).
    + intros r I. inversion I; cbn in *; congruence.
Qed.

End Runs.
End Ledger.

(** A failed open with ENOENT is not enough to authorize empty state.
    [reachable] means that the closest existing parent resolves to a
    directory. The host distinguishes a new directory tree from a
    dangling link. A newly appeared file requires a new descriptor. *)
Module Sampling.
Inductive leaf := Gone | Appeared | Obstructed.
Inductive observation (A E : Type) :=
  | Found (bytes : A)
  | Empty
  | Changed
  | Fault (reason : E).
Arguments Found {A E} _.
Arguments Empty {A E}.
Arguments Changed {A E}.
Arguments Fault {A E} _.

Section Reads.
Context {A E : Type}.

Definition miss entry (reachable : bool) (reason : E) : observation A E :=
  match entry with
  | Gone => if reachable then Empty else Fault reason
  | Appeared => Changed
  | Obstructed => Fault reason
  end.

Theorem absence_requires_parent entry reachable reason :
  miss entry reachable reason = Empty <-> entry = Gone /\ reachable = true.
Proof. destruct entry, reachable; cbn; intuition congruence. Qed.

Theorem broken_link_stops reachable reason :
  miss Obstructed reachable reason = Fault reason.
Proof. reflexivity. Qed.

Theorem recheck_only_regular entry reachable reason :
  miss entry reachable reason = Changed <-> entry = Appeared.
Proof. destruct entry, reachable; cbn; intuition congruence. Qed.

(** The callback argument is the remaining retry count. Each index is
    sampled once, in descending order. No repeatability of I/O between
    two different attempts is assumed. *)
Variable take : nat -> observation A E.

Fixpoint poll fuel :=
  match take fuel with
  | Changed =>
    match fuel with
    | O => Changed
    | S remaining => poll remaining
    end
  | final => final
  end.

Theorem settled_first fuel result :
  take fuel = result -> result <> Changed -> poll fuel = result.
Proof.
  intros H N. subst result. destruct fuel; cbn; destruct (take _); congruence.
Qed.

Theorem exhausted fuel :
  poll fuel = Changed <-> forall n, n <= fuel -> take n = Changed.
Proof.
  induction fuel as [|fuel IH].
  - cbn. split.
    + intros H n L. assert (n = 0) by lia. subst n. destruct (take 0); congruence.
    + intros H. rewrite (H 0) by lia. reflexivity.
  - split.
    + cbn. destruct (take (S fuel)) eqn:T; try discriminate.
      intros P n L. destruct (Nat.eq_dec n (S fuel)) as [->|D]; auto.
      apply IH; auto. lia.
    + intros H. cbn. rewrite (H (S fuel)) by lia. apply IH.
      intros n L. apply H. lia.
Qed.

Theorem first_observation fuel result :
  result <> Changed ->
  (poll fuel = result <->
   exists n, n <= fuel /\ take n = result /\
     forall i, n < i <= fuel -> take i = Changed).
Proof.
  intro N. split.
  - induction fuel as [|fuel IH].
    + intro H. exists 0. repeat split; try lia.
      cbn in H. destruct (take 0); congruence.
    + intro H. destruct (take (S fuel)) eqn:T.
      * exists (S fuel). cbn in H. rewrite T in H. repeat split; try lia; congruence.
      * exists (S fuel). cbn in H. rewrite T in H. repeat split; try lia; congruence.
      * cbn in H. rewrite T in H.
        destruct (IH H) as [n [L [R P]]]. exists n. repeat split; auto; try lia.
        intros i B. destruct (Nat.eq_dec i (S fuel)) as [->|D]; auto. apply P. lia.
      * exists (S fuel). cbn in H. rewrite T in H. repeat split; try lia; congruence.
  - intros [n [L [R P]]]. induction fuel as [|fuel IH].
    + assert (n = 0) by lia. subst n. now apply settled_first.
    + destruct (Nat.eq_dec n (S fuel)) as [->|D].
      * now apply settled_first.
      * cbn. rewrite P by lia. apply IH; try lia. intros i B. apply P. lia.
Qed.

Theorem no_false_absence fuel :
  (forall n, n <= fuel -> take n <> Empty) -> poll fuel <> Empty.
Proof.
  intros Never Answer.
  apply first_observation in Answer; [|discriminate].
  destruct Answer as [n [L [T _]]]. exact (Never n L T).
Qed.

Theorem no_hidden_fault fuel n reason :
  n <= fuel -> take n = Fault reason ->
  (forall i, n < i <= fuel -> take i = Changed) ->
  poll fuel = Fault reason.
Proof.
  intros L R P. apply first_observation; [discriminate|]. now exists n.
Qed.

Theorem repeated_appearance fuel reason :
  (forall n, n <= fuel -> take n = miss Appeared true reason) ->
  poll fuel = Changed.
Proof. intro H. apply exhausted. exact H. Qed.
End Reads.
End Sampling.

(** The timestamp of a new row and both coordinates of every addition
    must be representable. Existing rows and removed facts are historical
    evidence, even when their timestamps cannot be displayed. *)
Module Clock.
Inductive problem := Row_time | First_seen | Last_seen.

Section Times.
Context {T : Type}.
Variable valid : T -> bool.

Definition boot {A B} at_time (journal : Opening.evidence A B) :=
  match Opening.boot journal with
  | Opening.Start => if valid at_time then Opening.Start else Opening.Retry
  | state => state
  end.

Theorem start_exactly {A B} at_time (journal : Opening.evidence A B) :
  boot at_time journal = Opening.Start <->
  journal = Opening.Absent /\ valid at_time = true.
Proof. destruct journal; unfold boot; cbn; destruct (valid at_time); intuition congruence. Qed.

Theorem always_restore {A B} at_time (row : B) :
  boot (A:=A) at_time (Opening.Readable row) = Opening.Restore row.
Proof. reflexivity. Qed.

Theorem bad_clock_keeps_evidence {A B} at_time (journal : Opening.evidence A B) :
  journal <> Opening.Absent -> boot at_time journal = Opening.boot journal.
Proof. destruct journal; intuition congruence. Qed.

Context {F : Type}.
Variables first last : F -> T.

Fixpoint inspect (added : list F) : option problem :=
  match added with
  | [] => None
  | fact :: rest =>
    if valid (first fact) then
      if valid (last fact) then inspect rest else Some Last_seen
    else Some First_seen
  end.

Definition check at_time added :=
  if valid at_time then inspect added else Some Row_time.

Definition displayable fact := valid (first fact) = true /\ valid (last fact) = true.

Theorem additions_exactly added :
  inspect added = None <-> Forall displayable added.
Proof.
  induction added as [|a added IH]; cbn.
  - split; constructor.
  - rewrite Forall_cons_iff, <- IH. unfold displayable.
    destruct (valid (first a)), (valid (last a)); intuition congruence.
Qed.

Theorem accept_exactly at_time added :
  check at_time added = None <->
  valid at_time = true /\ Forall displayable added.
Proof. unfold check. rewrite <- additions_exactly. destruct (valid at_time); intuition congruence. Qed.

Theorem later_fault at_time prefix a rest :
  valid at_time = true -> Forall displayable prefix -> ~ displayable a ->
  check at_time (prefix ++ a :: rest) =
    Some (if valid (first a) then Last_seen else First_seen).
Proof.
  intros V P B. unfold check. rewrite V. unfold displayable in B.
  induction P as [|f l [X Y] _ IH]; cbn.
  - destruct (valid (first a)), (valid (last a)); intuition congruence.
  - now rewrite X, Y.
Qed.

Theorem no_changes_still_needs_time at_time :
  check at_time [] = None <-> valid at_time = true.
Proof. rewrite accept_exactly. split; [tauto | auto]. Qed.

(** Publication may fail before, during, or after IO. This relation only
    tracks rows that reach the journal. Its initial prefix is unconstrained.
    Admitted writes may also leave it unchanged. *)
Definition row := (T * list F)%type.
Definition good (r : row) :=
  valid (fst r) = true /\ Forall displayable (snd r).

Inductive append (old : list row) (attempt : row) : list row -> Prop :=
  | No_row : append old attempt old
  | Visible : check (fst attempt) (snd attempt) = None ->
              append old attempt (old ++ [attempt]).

Theorem rejected_unchanged old attempt after why :
  check (fst attempt) (snd attempt) = Some why ->
  append old attempt after -> after = old.
Proof. intros H E. inversion E; congruence. Qed.

Inductive trace (initial : list row) : list row -> Prop :=
  | Existing : trace initial initial
  | More : forall before attempt after,
    trace initial before -> append before attempt after -> trace initial after.

Theorem new_suffix initial final :
  trace initial final ->
  exists suffix, final = initial ++ suffix /\ Forall good suffix.
Proof.
  intro H. induction H as [|before attempt after _ [suffix [E G]] step].
  - exists []. rewrite app_nil_r. auto.
  - inversion step; subst.
    + exists suffix. auto.
    + exists (suffix ++ [attempt]). rewrite app_assoc.
      split; [reflexivity|]. apply Forall_app. split; [assumption|].
      constructor; [unfold good; apply accept_exactly; assumption|constructor].
Qed.

End Times.
End Clock.

(** A replacement can preserve an observation that predates the clock
    policy. The host supplies just the removed rows with a matching target
    and held source. Fresh evidence resets only the last observation. *)
Module Inheritance.

Section Span.
Context {T : Type}.
Variable earlier later : T -> T -> T.

Definition extend (a b : T * T) :=
  (earlier (fst a) (fst b), later (snd a) (snd b)).

Definition expected current (fresh : bool) (sources : list (T * T)) :=
  match sources with
  | [] => None
  | head :: rest =>
    let span := fold_left extend rest head in
    Some (earlier (fst span) current,
      if fresh then current else earlier (snd span) current)
  end.

Theorem no_origin current fresh : expected current fresh [] = None.
Proof. reflexivity. Qed.

Theorem fresh_resets_last current sources pair :
  expected current true sources = Some pair -> snd pair = current.
Proof. destruct sources as [|h t]; cbn; intro H; inversion H; reflexivity. Qed.

Theorem no_refresh current sources pair :
  expected current false sources = Some pair ->
  expected current true sources = Some (fst pair, current).
Proof. destruct sources as [|h t]; cbn; intro H; inversion H; reflexivity. Qed.

Hypothesis pick_first : forall x y, earlier x y = x \/ earlier x y = y.
Hypothesis pick_last : forall x y, later x y = x \/ later x y = y.

Lemma span_member rest head :
  let span := fold_left extend rest head in
  In (fst span) (map fst (head :: rest)) /\
  In (snd span) (map snd (head :: rest)).
Proof.
  revert head. induction rest as [|a tail IH]; intro head; cbn.
  - auto.
  - specialize (IH (extend head a)). cbn in IH.
    destruct (pick_first (fst head) (fst a)), (pick_last (snd head) (snd a));
      rewrite H, H0 in IH; intuition.
Qed.

Theorem only_from_origin current fresh sources pair :
  expected current fresh sources = Some pair ->
  (fst pair = current \/ In (fst pair) (map fst sources)) /\
  (snd pair = current \/ In (snd pair) (map snd sources)).
Proof.
  destruct sources as [|head rest]; [discriminate|].
  pose proof (span_member rest head) as [X Y].
  unfold expected. intro H. inversion H. subst. simpl fst. simpl snd.
  split.
  - destruct (pick_first (fst (fold_left extend rest head)) current) as [P|P];
      rewrite P; auto.
  - destruct fresh; [auto|].
    destruct (pick_first (snd (fold_left extend rest head)) current) as [P|P];
      rewrite P; auto.
Qed.
End Span.

Section Coordinate.
Context {T : Type}.
Variable valid : T -> bool.
Variable same : T -> T -> bool.

(** Do not reconstruct history on the common path. *)
Definition accepts (value : T) (previous : unit -> option T) :=
  if valid value then true else
  match previous tt with
  | None => false
  | Some origin => same value origin
  end.

Hypothesis exact : forall a b, same a b = true <-> a = b.

Theorem accepts_exactly value previous :
  accepts value previous = true <->
  valid value = true \/ previous tt = Some value.
Proof.
  unfold accepts. destruct (valid value); [intuition|].
  destruct (previous tt); [rewrite exact|]; intuition congruence.
Qed.

Theorem inherited_only value previous :
  valid value = false -> accepts value previous = true ->
  previous tt = Some value.
Proof. rewrite accepts_exactly. intuition congruence. Qed.
End Coordinate.

Section Admission.
Context {F : Type}.
Variable first last : F -> bool.

Definition check (row_time : bool) (added : list F) :=
  Clock.check (fun b : bool => b) first last row_time added.

Theorem check_exactly row_time added :
  check row_time added = None <->
  row_time = true /\ Forall (fun f => first f = true /\ last f = true) added.
Proof. apply Clock.accept_exactly. Qed.

Theorem no_inherited_clock added : check false added = Some Clock.Row_time.
Proof. reflexivity. Qed.

End Admission.
End Inheritance.
