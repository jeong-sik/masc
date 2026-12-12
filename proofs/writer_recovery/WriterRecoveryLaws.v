(** One Keeper's Memory journal, including the interval between the
    durable append and publication of its snapshot. A snapshot identity
    is the revision decoded from its bytes and the digest of those bytes. *)
From Coq Require Import List Bool Arith Lia.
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

Definition position (p : point) (offset : nat) :=
  match p with Origin => offset =? 0
  | Complete line => line <? offset
  | Inside line => line =? offset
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
  | Inside line => offset = line
  | Complete line => line < offset
  end.
Proof.
  rewrite valid. unfold place. rewrite andb_true_iff. intros [_ [[P _] _]].
  destruct p; cbn in P; [apply Nat.eqb_eq in P|apply Nat.ltb_lt in P|apply Nat.eqb_eq in P]; auto.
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

Record state := State {
  history : list entry;
  disk : image D;
  owner : phase;
  trusted : bool }.

Definition head s := hd_error (history s).
Definition switch s phase := State (history s) (disk s) phase (trusted s).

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
    owner s = Booting -> history s = [] -> at_start origin ->
    issue s (Line Started 0 None (disk s) origin)
| Accept reason h :
    owner s = Stopped reason -> Opening.permitted reason = true ->
    head s = Some h -> serial h < maximum ->
    issue s (next h Adopt (disk s) (cursor h))
| StartOver reason origin (now : Opening.evidence D entry) previous :
    owner s = Stopped reason -> Opening.permitted reason = true ->
    Opening.adopt now = Opening.From_start previous -> at_start origin ->
    (previous = None -> history s = []) ->
    issue s (Line AdoptStart 0 None (disk s) origin)
| Write h row :
    owner s = Ready h -> serial h < maximum ->
    disk s = target h -> change h row ->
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

Inductive step : state -> state -> Prop :=
| Store s r ack : issue s r -> step s (receive s r ack)
| LostWrite s r : issue s r -> step s (switch s (Stopped Opening.Unwritable))
| Finish s r result : owner s = Publishing r -> step s (publish s r result)
| Reuse_tip s r :
    owner s = Booting -> head s = Some r -> classify s r = Reuse ->
    step s (State (history s) (disk s) (Ready r) true)
| Replay_tip s r :
    owner s = Booting -> head s = Some r -> classify s r = Replay ->
    step s (switch s (Publishing r))
| Mismatch s r :
    owner s = Booting -> head s = Some r -> classify s r = Conflict ->
    step s (switch s (Stopped Opening.Diverged))
| Bad_revision s r :
    owner s = Booting -> head s = Some r -> classify s r = Invalid_revision ->
    step s (switch s (Stopped Opening.Lost))
| Broken_tip s :
    history s <> [] -> step s (switch s (Stopped Opening.Lost))
| Stop_io s : step s (switch s (Stopped Opening.Unwritable))
| Restart s : step s (switch s Booting)
| Crash s : step s (switch s Gone)
| Lost_file s : step s (State [] (disk s) Booting true)
| Outside_edit s replacement :
    step s (State (history s) replacement (owner s) false)
| Detect_edit s :
    trusted s = false -> step s (switch s (Stopped Opening.Diverged))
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
  | Ready h => head s = Some h /\ (trusted s = true -> disk s = target h)
  | Publishing r => head s = Some r
  | _ => True
  end.

Definition lag s :=
  trusted s = true ->
  forall r, head s = Some r -> classify s r = Reuse \/ classify s r = Replay.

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
  intros I C. destruct I as [|why|why|h r _ _ _ W]; cbn in C.
  - intuition discriminate.
  - rewrite Opening.only_two_stops in *. intuition congruence.
  - rewrite Opening.only_two_stops in *. intuition congruence.
  - destruct W; cbn in C; intuition congruence.
Qed.

Theorem damaged_start_never_guesses s r :
  issue s r -> why r = AdoptStart -> at_start (cursor r) /\ serial r = 0.
Proof.
  intros I C. destruct I as [| | |h r _ _ _ W]; cbn in C; try discriminate.
  - cbn; auto.
  - destruct W; cbn in C; intuition congruence.
Qed.

Lemma active s h : attached s -> owner s = Ready h -> head s = Some h.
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
  intros A I H. destruct I as [o _ N|reason p _ _ E| |held r R _ _ W].
  - unfold head in H. rewrite N in H. discriminate.
  - assert (p = h) by congruence. subst; cbn; auto.
  - cbn; auto.
  - apply (active s A) in R. assert (held = h) by congruence. subst. now apply changed_link.
Qed.

Lemma chained s r :
  chain (history s) -> attached s -> issue s r -> chain (r :: history s).
Proof.
  intros C A I [|x xs] row h rest H; cbn in H; injection H as K J; subst.
  - apply issued_link with (s:=s); auto. unfold head. now rewrite J.
  - eapply C; eauto.
Qed.

Lemma advance_lag s r :
  issue s r -> classify s r = Reuse \/ classify s r = Replay.
Proof.
  intro I. unfold classify.
  rewrite (current_iff same equal).
  destruct I as [| | |h row _ _ E W]; try (left; reflexivity).
  destruct W as [|tag p digest T F L N].
  - left; cbn; auto.
  - right. rewrite E. cbn. destruct (target h) as [n d] eqn:B. cbn in *.
    apply (replay_iff same equal). auto.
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
  - unfold lag,head; cbn. intros _ x E. injection E as E. subst x.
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
  - unfold lag,head,classify; cbn. intros _ x E. assert (x = r) by congruence.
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

Lemma external_safe s value :
  safe s -> safe (State (history s) value (owner s) false).
Proof.
  intros [C [A _]]. unfold safe,attached,lag,head in *; cbn.
  destruct (owner s); intuition discriminate.
Qed.

Theorem preserves s t : safe s -> step s t -> safe t.
Proof.
  intros S E. pose proof S as [C [A [L _]]].
  destruct E as [s r ack I |s r I|s r result H|s r _ H R|s r _ H R|
                 s r _ H R|s r _ H R|s _|s|s|s|s|s value|s U|s].
  - eapply received; eauto.
  - apply stationary; [exact S|constructor|discriminate].
  - apply publish_safe; auto.
  - unfold classify in R. apply (current_iff same equal) in R.
    rewrite <- R. apply known_image; auto.
  - apply stationary; [exact S|exact H|discriminate].
  - apply stationary; [exact S|constructor|]. intro T. specialize (L T r H). intuition congruence.
  - apply stationary; [exact S|constructor|discriminate].
  - apply stationary; [exact S|constructor|discriminate].
  - apply stationary; [exact S|constructor|discriminate].
  - apply stationary; [exact S|constructor|discriminate].
  - apply stationary; [exact S|constructor|discriminate].
  - apply empty_safe.
  - apply external_safe; auto.
  - apply stationary; [exact S|constructor|congruence].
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
  head s = Some h /\ (trusted s = true -> disk s = target h).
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
  specialize (L T r Head). unfold classify in L.
  rewrite (current_iff same equal) in L.
  destruct (target r) as [n d], (disk s) as [k q].
  rewrite (replay_iff same equal) in L. cbn. intuition congruence.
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
  specialize (L T r Head). cbv zeta. split.
  - apply Replay_tip; auto. destruct L; auto. unfold classify in *.
    apply (current_iff same equal) in H0. congruence.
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
  intro I. destruct I as [| | |h r _ M _ W]; cbn; try lia.
  destruct W; cbn; lia.
Qed.

Theorem bounded_numbers s :
  reachable s -> Forall (fun r => serial r <= maximum) (history s).
Proof.
  intro H. induction H as [|s t H IH E]; [constructor|].
  destruct E; cbn; auto; try constructor; auto.
  - eapply cap_respected; eauto.
  - destruct result; cbn; auto.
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
  destruct (L T r Head) as [R|R].
  - left. pose proof R as M. unfold classify in M. apply (current_iff same equal) in M.
    rewrite M. apply Reuse_tip; auto.
  - right. exists (switch s (Publishing r)). split.
    + apply Replay_tip; auto.
    + exact (@Finish (switch s (Publishing r)) r Installed eq_refl).
Qed.

Theorem ordinary_commit_serial s h row :
  reachable s -> owner s = Ready h -> issue s row ->
  head s = Some h /\ prior row = Some (snd (target h)) /\
  serial row = S (serial h) /\ disk s = target h.
Proof.
  intros H R I. pose proof (proj1 (running_has_line H R)) as A.
  destruct I as [| | |g r O M V W]; try congruence.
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
  { eapply Write with (h:=start); cbn; auto; try lia.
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
    (eapply Take; [exact Re|apply Replay_tip; auto]).
  assert (A1 : reachable (publish pending c After_rename)) by
    (eapply Take; [exact P1|apply Finish; reflexivity]).
  set (again := switch (publish pending c After_rename) Booting).
  assert (B2 : reachable again) by (eapply Take; [exact A1|apply Restart]).
  assert (reuse : classify again c = Reuse).
  { unfold classify. apply (current_iff same equal). reflexivity. }
  exact (Take B2 (@Reuse_tip again c eq_refl eq_refl reuse)).
Qed.
End Runs.
End Ledger.
