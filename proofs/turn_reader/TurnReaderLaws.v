(** Unread Keeper turn log. A commit is a cursor in one particular
    file. It can narrow the roots only when the scan starts on a row. *)
From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Definition root_from {Id : Type} (eq : Id -> Id -> bool) (id : Id)
  (hint : option (Id * nat)) :=
  match hint with
  | Some (file,offset) => if eq file id then offset else 0
  | None => 0
  end.

Inductive scan_error := Misaligned | Unreadable.
Definition retry_from_start from failure :=
  match failure with
  | Misaligned => 0 <? from
  | Unreadable => false
  end.

Theorem matching_file {Id} eq (id : Id) hint :
  (forall x y, eq x y = true <-> x = y) ->
  root_from eq id hint <> 0 ->
  hint = Some (id, root_from eq id hint).
Proof.
  intros E. destruct hint as [[file n]|]; cbn; [|congruence].
  destruct (eq file id) eqn:S; [apply E in S; congruence|congruence].
Qed.

Theorem absent_tail {Id} eq (id : Id) : root_from eq id None = 0.
Proof. reflexivity. Qed.

Theorem changed_file {Id} eq (id file : Id) n :
  (forall x y, eq x y = true <-> x = y) ->
  file <> id -> root_from eq id (Some (file,n)) = 0.
Proof. intros E N. cbn. destruct (eq file id) eqn:S; [apply E in S; congruence|reflexivity]. Qed.

Theorem only_invalid_position from reason :
  retry_from_start from reason = true <-> reason = Misaligned /\ 0 < from.
Proof. destruct reason; unfold retry_from_start; [rewrite Nat.ltb_lt|]; intuition congruence. Qed.

Inductive line (Session Bundle : Type) :=
| Invalid
| Metadata
| Closed (after : Session) (unattributed own : list Bundle)
| Reset (before after : Session) (named : list Bundle).
Arguments Invalid {Session Bundle}.
Arguments Metadata {Session Bundle}.
Arguments Closed {Session Bundle} _ _ _.
Arguments Reset {Session Bundle} _ _ _.

Section Sweep.
Context {S B R : Type}.
Variable root : S -> B -> R.

Definition roots (row : line S B) :=
  match row with
  | Invalid | Metadata => []
  | Closed after prior own => map (root after) (prior ++ own)
  | Reset before _ named => map (root before) named
  end.

Definition sweep_row acc row :=
  match row with
  | Invalid => None
  | _ => Some (roots row ++ acc)
  end.

Fixpoint scan rows acc :=
  match rows with
  | [] => Some acc
  | row :: rest =>
    match sweep_row acc row with
    | None => None
    | Some more => scan rest more
    end
  end.

Theorem closed_roots after prior own b :
  In b prior \/ In b own ->
  In (root after b) (roots (Closed after prior own)).
Proof. intro I. cbn. apply in_map. now apply in_app_iff. Qed.

Theorem reset_roots before after named :
  roots (Reset before after named) = map (root before) named.
Proof. reflexivity. Qed.

Theorem undecodable_stops rows acc :
  scan rows acc = None <-> In Invalid rows.
Proof.
  revert acc. induction rows as [|r rows IH]; intros acc; [cbn; intuition congruence|].
  destruct r; cbn; try rewrite IH; intuition congruence.
Qed.

Theorem scan_complete rows acc live :
  scan rows acc = Some live ->
  forall r, In r live <-> In r acc \/ exists row, In row rows /\ In r (roots row).
Proof.
  revert acc. induction rows as [|row rows IH]; intros acc H r.
  - cbn in H. inversion H. cbn. firstorder.
  - cbn [scan] in H. destruct (sweep_row acc row) as [more|] eqn:E; [|discriminate].
    assert (M : more = roots row ++ acc) by (destruct row; inversion E; auto).
    rewrite (IH _ H), M, in_app_iff. cbn [In].
    split.
    + intros [[I|I]|[x [I K]]]; firstorder.
    + intros [I|[x [[<-|I] K]]]; firstorder.
Qed.

Definition eligible {Id} eq (id : Id) hint (aligned : bool) (rows : list (line S B)) :=
  if aligned then skipn (root_from eq id hint) rows else rows.

(** Offsets here are decoded complete-row indices. Production performs
    the byte-to-row check in the scanner before returning any roots. *)
Theorem fallback_all {Id} eq (id : Id) hint aligned rows :
  (forall x y, eq x y = true <-> x = y) ->
  (aligned = false \/ forall n, hint <> Some (id,n)) ->
  eligible eq id hint aligned rows = rows.
Proof.
  intros E N. unfold eligible. destruct aligned; [|reflexivity].
  assert (Z : root_from eq id hint = 0).
  { destruct (Nat.eq_dec (root_from eq id hint) 0) as [Z|Z]; [exact Z|].
    destruct N as [D|D]; [discriminate|].
    exfalso. eapply D. eapply matching_file; eauto. }
  now rewrite Z.
Qed.

Definition preserve (rows : list (line S B)) (other : list R)
    (stored : R -> Prop) (x : R) :=
  stored x /\ match scan rows other with
              | None => True
              | Some keep => In x keep
              end.

Theorem nothing_on_failure rows other stored x :
  In Invalid rows -> (preserve rows other stored x <-> stored x).
Proof. intro H. unfold preserve. rewrite (proj2 (undecodable_stops _ _) H). tauto. Qed.

Theorem unread_readable rows other stored x :
  stored x ->
  (In x other \/ exists row, In row rows /\ In x (roots row)) ->
  preserve rows other stored x.
Proof.
  intros S0 I. unfold preserve. split; [exact S0|].
  destruct (scan rows other) as [live|] eqn:E; [|trivial].
  apply (proj2 (scan_complete _ _ E x)). exact I.
Qed.

Theorem head_cannot_replace_unread rows x other stored :
  stored x -> ~In x other ->
  (exists row, In row rows /\ In x (roots row)) ->
  preserve rows other stored x /\ ~preserve [] other stored x.
Proof.
  intros S0 N B0. split; [apply unread_readable; auto|].
  unfold preserve. cbn. tauto.
Qed.

Theorem no_early_deletion rows prefix other stored x :
  preserve rows other stored x -> preserve (prefix ++ rows) other stored x.
Proof.
  unfold preserve. intros [S0 H]. split; [exact S0|].
  destruct (scan (prefix ++ rows) other) as [all|] eqn:A; [|trivial].
  destruct (scan rows other) as [kept|] eqn:E.
  - apply (proj2 (scan_complete _ _ A x)).
    apply (proj1 (scan_complete _ _ E x)) in H.
    destruct H as [I|[r [I P]]]; [now left|].
    right. exists r. split; [apply in_or_app; now right|exact P].
  - apply undecodable_stops in E. assert (J : In Invalid (prefix ++ rows)).
    { apply in_or_app. now right. }
    apply (proj2 (undecodable_stops _ other)) in J. congruence.
Qed.

Theorem undelivered_readable {Id} eq (id : Id) hint aligned rows prefix suffix other stored x :
  eligible eq id hint aligned rows = prefix ++ suffix ->
  stored x -> (exists row, In row suffix /\ In x (roots row)) ->
  preserve (eligible eq id hint aligned rows) other stored x.
Proof.
  intros E S0 I. rewrite E. apply no_early_deletion. apply unread_readable; auto.
Qed.
End Sweep.

(** A writer publishes the old bundle on its reset/close line before
    retiring the head. A sweep can observe the two sources at different
    instants. [taken] is when the writer of the *commit log* passes that
    line. Times describe the relative order of these events for a single
    occurrence, with no bound on the number of intervening operations. *)
Definition protected_at (head log published retired taken : nat) :=
  head < retired \/ (published <= log /\ log < taken).

Theorem handoff_order head log :
  head <= log <->
  forall published retired taken,
    published <= retired -> log < taken ->
    protected_at head log published retired taken.
Proof.
  split.
  - intros. unfold protected_at. lia.
  - intro H. specialize (H head head (S log)). unfold protected_at in H. lia.
Qed.

Theorem old_snapshot_gap : ~ protected_at 3 0 1 2 4.
Proof. unfold protected_at. lia. Qed.

Definition take_lock busy gate_unchanged := negb busy && gate_unchanged.
Definition allow_sweep busy canonical_unchanged retained_unchanged :=
  negb busy && canonical_unchanged && retained_unchanged.

Theorem locked_sweep busy gate saving canonical retained :
  take_lock busy gate && allow_sweep saving canonical retained = true <->
  busy = false /\ gate = true /\ saving = false /\ canonical = true /\ retained = true.
Proof.
  unfold take_lock, allow_sweep. rewrite !andb_true_iff, !negb_true_iff. tauto.
Qed.

Theorem handoff_preserved {S B R} (root : S -> B -> R) rows other stored x
    head log published retired taken :
  stored x ->
  head <= log -> published <= retired -> log < taken ->
  (head < retired -> In x other) ->
  (published <= log -> log < taken -> exists row, In row rows /\ In x (roots root row)) ->
  preserve root rows other stored x.
Proof.
  intros E O P T H L. apply unread_readable; [assumption|].
  destruct (proj1 (handoff_order head log) O _ _ _ P T) as [I|[I J]]; auto.
Qed.

(** The same byte offset can be just past one unit or the beginning of
    a unit whose last item has not been read. [First] refers to the
    Log_started row. Every unit starts strictly after it. *)
Inductive coverage (I : Type) :=
| First
| Entire (at_byte : nat)
| Inside (at_byte : nat) (name : I).
Arguments First {I}.
Arguments Entire {I} _.
Arguments Inside {I} _ _.

Definition consistent {I} (through : coverage I) (offset : nat) :=
  match through with
  | First => offset =? 0
  | Entire row => (0 <? row) && (row <? offset)
  | Inside row _ => (0 <? row) && (row =? offset)
  end.

Definition needs_row {I} (through : coverage I) :=
  match through with Inside _ _ => true | _ => false end.

Definition usable {I} (through : coverage I) offset (present : bool) :=
  consistent through offset && (negb (needs_row through) || present).

Definition resume {I} (through : coverage I) row :=
  match through with
  | Inside start name => if start =? row then Some name else None
  | First | Entire _ => None
  end.

Definition advance {M : Type} (row past : nat) (before after : M) (whole : bool) :=
  if whole then (past,after) else (row,before).

Theorem exact_cursor {I} (through : coverage I) offset present :
  usable through offset present = true <->
    match through with
    | First => offset = 0
    | Entire row => 0 < row < offset
    | Inside row _ => 0 < row /\ row = offset /\ present = true
    end.
Proof.
  destruct through; unfold usable, consistent, needs_row;
    cbn [negb orb]; rewrite ?andb_true_iff, ?Nat.eqb_eq, ?Nat.ltb_lt; tauto.
Qed.

Theorem resume_iff {I} (through : coverage I) row name :
  resume through row = Some name <-> through = Inside row name.
Proof.
  destruct through as [|at0|at0 item]; cbn; try (split; congruence).
  destruct (at0 =? row) eqn:E.
  - apply Nat.eqb_eq in E. split; congruence.
  - apply Nat.eqb_neq in E. split; congruence.
Qed.

Theorem reach_whole {I M} (before after : M) row past :
  0 < row < past ->
  let '(offset,covered) := advance row past before after true in
  usable (@Entire I row) offset false = true /\ covered = after /\ row < offset.
Proof. intros H. unfold advance. rewrite exact_cursor. tauto. Qed.

Theorem reach_inside {I M} (before after : M) (name : I) row past :
  0 < row < past ->
  let '(offset,covered) := advance row past before after false in
  usable (Inside row name) offset true = true /\ covered = before /\
  resume (Inside row name) offset = Some name /\ offset < past.
Proof. intros H. unfold advance. rewrite exact_cursor, resume_iff. intuition. Qed.

Theorem partial_at_end {I} row offset (i : I) :
  usable (Inside row i) offset false = false.
Proof. unfold usable, needs_row. now rewrite andb_false_r. Qed.

(** The locked scanner accepts offsets at complete row boundaries only.
    Width counts the newline even for a damaged row with an empty body. *)
Fixpoint byte_length (widths : list nat) :=
  match widths with [] => 0 | w :: rest => S w + byte_length rest end.

Theorem boundary_unique prefix suffix :
  byte_length (prefix ++ suffix) = byte_length prefix + byte_length suffix /\
  (byte_length (prefix ++ suffix) = byte_length prefix <-> suffix = []).
Proof.
  assert (H : byte_length (prefix ++ suffix) = byte_length prefix + byte_length suffix).
  { induction prefix; cbn; lia. }
  split; [assumption|]. rewrite H. destruct suffix; cbn; [intuition|].
  split; [lia|discriminate].
Qed.

Theorem precise_boundary rows left unread left' unread' :
  rows = left ++ unread -> rows = left' ++ unread' ->
  byte_length left = byte_length left' -> left = left' /\ unread = unread'.
Proof.
  intros -> E. revert left' E. induction left as [|w left IH]; intros [|w' left'] E L;
    cbn in L; try lia.
  - intuition.
  - inversion E; subst. specialize (IH left' ltac:(congruence) ltac:(lia)). intuition congruence.
Qed.

(** Reconstruct a turn whose opening precedes the resume offset. The
    payload of an opening survives an unreadable row in the same turn,
    but the split may be stale: the skipped row could have been a reset. *)
Inductive opening (O M : Type) :=
| Seen (opened : O) (baseline : M)
| Uncertain (opened : O)
| Absent.
Arguments Seen {O M} _ _.
Arguments Uncertain {O M} _.
Arguments Absent {O M}.

Definition passed {O M} (o : opening O M) :=
  match o with
  | Seen opened _ => Uncertain opened
  | _ => o
  end.

Definition split {O M} (o : opening O M) (reset : bool) :=
  match o with
  | Seen opened m => (Some opened, if reset then None else Some m)
  | Uncertain opened => (Some opened,None)
  | Absent => (None,None)
  end.

Inductive intervening := Reset_seen | Passed_row.
Fixpoint replay {O M} (o : opening O M) reset rows :=
  match rows with
  | [] => split o reset
  | Reset_seen :: rest => replay o true rest
  | Passed_row :: rest => replay (passed o) reset rest
  end.

Theorem replay_metadata {O M} (o : opening O M) reset rows :
  fst (replay o reset rows) = fst (split o false).
Proof.
  revert o reset. induction rows as [|r rows IH]; intros o reset.
  - destruct o; reflexivity.
  - destruct r; cbn; rewrite IH; destruct o; reflexivity.
Qed.

Theorem trustworthy_only {O M} (o : opening O M) reset rows m :
  snd (replay o reset rows) = Some m <->
  (exists payload, o = Seen payload m) /\ reset = false /\ rows = [].
Proof.
  revert o reset. induction rows as [|r rows IH]; intros o reset.
  - destruct o, reset; cbn; split; try discriminate;
      try (intros [[a E] [H _]]; congruence).
    intros E. inversion E. eauto.
  - destruct r; cbn; rewrite IH; destruct o; cbn; firstorder congruence.
Qed.

Definition earlier row start := row <? start.
Inductive boundary := More | Found_close | Moved.
Definition replay_boundary row closed (same_bytes : bool) :=
  if row <? closed then More
  else if (row =? closed) && same_bytes then Found_close else Moved.

Theorem no_pass_from_here row start :
  earlier row start = true <-> row < start.
Proof. apply Nat.ltb_lt. Qed.

Theorem same_close row closed same :
  replay_boundary row closed same = Found_close <->
  row = closed /\ same = true.
Proof.
  unfold replay_boundary. destruct (row <? closed) eqn:E.
  - apply Nat.ltb_lt in E. intuition (discriminate || lia).
  - destruct ((row =? closed) && same) eqn:K.
    + rewrite andb_true_iff, Nat.eqb_eq in K. tauto.
    + rewrite andb_false_iff, Nat.eqb_neq in K. intuition congruence.
Qed.

Theorem no_later_row row closed same :
  closed < row -> replay_boundary row closed same = Moved.
Proof.
  intro H. unfold replay_boundary. rewrite (proj2 (Nat.ltb_ge row closed) ltac:(lia)).
  rewrite (proj2 (Nat.eqb_neq row closed) ltac:(lia)). reflexivity.
Qed.

Definition cut start stop at_byte := Nat.max start (Nat.min stop at_byte).
Definition attribute {B} (trusted : bool) (before owned : list B) :=
  if trusted then (before,owned) else (before ++ owned, []).

Theorem each_byte_once start stop at_byte i :
  start <= i < stop ->
  let mid := cut start stop at_byte in
  (start <= i < mid \/ mid <= i < stop) /\
  ~(start <= i < mid /\ mid <= i < stop) /\
  (mid <= i < stop <-> at_byte <= i).
Proof. unfold cut; lia. Qed.

Theorem cut_empty start stop at_byte :
  stop <= start -> cut start stop at_byte = start.
Proof. unfold cut; lia. Qed.

Theorem every_slice_in_order {B} trust (before owned : list B) :
  let '(lefts,rights) := attribute trust before owned in lefts ++ rights = before ++ owned.
Proof. destruct trust; cbn; auto using app_nil_r. Qed.

Theorem no_claim_on_replay {O M B} (o : opening O M) reset rows (before owned : list B) :
  (rows <> [] \/ reset = true \/ o = Absent) ->
  attribute (if snd (replay o reset rows) is Some _ then true else false) before owned =
    (before ++ owned,[]).
Proof.
  intro H. destruct (snd (replay o reset rows)) eqn:P; [|reflexivity].
  apply trustworthy_only in P. firstorder congruence.
Qed.

(** A successful window compares the entire start row of this file
    including the newline, even for a scan at EOF. The prefix and
    offset are checked on the descriptor that supplies those rows.
    A changed file during a scan yields no usable scan. *)
Inductive admission := Read_rows | Wrong_file | Lost.
Definition check_cursor {I Id} (eq : Id -> Id -> bool) (expected : Id)
    (observed : option Id) (through : coverage I) offset :=
  match observed with
  | None => Wrong_file
  | Some actual =>
    if eq expected actual then if consistent through offset then Read_rows else Lost
    else Wrong_file
  end.

Theorem identity_first {Id I} eq (file : Id) observed (through : coverage I) offset :
  (forall x y, eq x y = true <-> x = y) ->
  (check_cursor eq file observed through offset = Wrong_file <-> observed <> Some file).
Proof.
  intros E. destruct observed as [f|]; cbn; [|intuition congruence].
  destruct (eq file f) eqn:B.
  - apply E in B. destruct (consistent through offset); intuition congruence.
  - assert (file <> f) by (intros H; rewrite <- E in H; congruence). intuition congruence.
Qed.

Theorem accepted_cursor {Id I} eq (file : Id) observed (through : coverage I) offset present :
  (forall x y, eq x y = true <-> x = y) ->
  (check_cursor eq file observed through offset = Read_rows /\
   (needs_row through = true -> present = true) <->
   observed = Some file /\ usable through offset present = true).
Proof.
  intro E. destruct observed as [f|]; [|cbn; intuition congruence].
  unfold check_cursor, usable. destruct (eq file f) eqn:B.
  - apply E in B. subst. destruct (consistent through offset), (needs_row through), present;
      cbn; intuition congruence.
  - assert (file <> f) by (intros H; rewrite <- E in H; congruence). intuition congruence.
Qed.

Section Windows.
Context {Prefix Row : Type}.
Variable prefix : Prefix.

Inductive gathered : list (Prefix * list Row) -> list Row -> Prop :=
| At_end : gathered [] []
| More_rows xs windows seen :
    gathered windows seen -> gathered ((prefix,xs) :: windows) (xs ++ seen).

Theorem one_file windows seen :
  gathered windows seen ->
  (forall p xs, In (p,xs) windows -> p = prefix) /\
  seen = concat (map snd windows).
Proof.
  intro H. induction H; cbn; [firstorder|].
  destruct IHgathered as [E ->]. split; [|reflexivity].
  intros p ys [K|K]; [congruence|eauto].
Qed.

Theorem swapped_at_eof old new bytes :
  old <> prefix -> ~ gathered [(old,[])] new /\
    forall more, ~ gathered ((prefix,bytes)::(old,[])::more) new.
Proof.
  intro N. split.
  - intro H. inversion H. congruence.
  - intros more H. destruct (one_file H) as [E _].
    specialize (E old [] (or_intror (or_introl eq_refl))). contradiction.
Qed.
End Windows.

(** An item coordinate orders one store. It does not order all stores
    until the unit's two segments are known. A committed partition is
    compared before taking any suffix, including a now-empty suffix. *)
Definition same_partition {D : Type} (eq : D -> D -> bool)
    (saved : option D) (current : D) (intact : bool) :=
  match saved with None => intact | Some key => eq key current end.

Theorem legacy_hole {D} eq (now : D) :
  same_partition eq None now false = false.
Proof. reflexivity. Qed.

Theorem stable_hole {D} eq (key : D) intact :
  (forall x y, eq x y = true <-> x = y) ->
  same_partition eq (Some key) key intact = true.
Proof. intros E. apply E. reflexivity. Qed.

Theorem verified_suffix {D I} eq (key current : D) intact
    (items : D -> list I) before name after :
  (forall x y, eq x y = true <-> x = y) ->
  same_partition eq (Some key) current intact = true ->
  items key = before ++ name :: after ->
  skipn (S (length before)) (items current) = after.
Proof.
  intros E H P. unfold same_partition in H. apply E in H. subst.
  rewrite P. clear P. induction before; cbn; auto.
Qed.

Theorem changed_order {D I} eq (key current : D) intact (items : D -> list I) :
  (forall x y, eq x y = true <-> x = y) ->
  items key <> items current -> same_partition eq (Some key) current intact = false.
Proof.
  intros E N. unfold same_partition. destruct (eq key current) eqn:H; auto.
  apply E in H. congruence.
Qed.

(** Both units have a legal partial position at History. The remaining
    checkpoint item moves *before* that position after merging. *)
Theorem flattened_history {I : Type} (history checkpoint : I) rest :
  skipn 1 ([history;checkpoint] ++ rest) = checkpoint :: rest /\
  skipn 2 ([checkpoint;history] ++ rest) = rest /\
  checkpoint :: rest <> rest.
Proof. cbn. repeat split. intro H. apply (f_equal (@length I)) in H. cbn in H. lia. Qed.

(** A legacy cursor carries no partition. Even a readable opening
    today could have been unreadable when the item was committed. The
    caller enumerates every nonempty store BEFORE hiding a history
    duplicated by an owned checkpoint. Its flag says whether the item
    names a coordinate of that store. *)
Definition legacy_turn reset (sources : list bool) :=
  match sources with
  | [true] => true
  | _ => reset && existsb (fun x => x) sources
  end.

Theorem legacy_single sources :
  legacy_turn false sources = true <-> sources = [true].
Proof.
  destruct sources as [|[] [|b rest]]; cbn; intuition congruence.
Qed.

Theorem legacy_reset sources :
  legacy_turn true sources = true <-> In true sources.
Proof.
  assert (E : legacy_turn true sources = existsb (fun x => x) sources).
  { destruct sources as [|[] [|b rest]]; reflexivity. }
  rewrite E, existsb_exists. firstorder congruence.
Qed.

Theorem one_store_exact {A} (items : list A) cut_at :
  firstn cut_at items ++ skipn cut_at items = items.
Proof. apply firstn_skipn. Qed.

Theorem one_store_resume {A} (items : list A) left right offset :
  skipn offset (firstn left items ++ skipn left items) =
  skipn offset (firstn right items ++ skipn right items).
Proof. now rewrite !one_store_exact. Qed.

(** The file lock establishes identity and the first usable byte.
    The content reader can additionally reject a formerly partial
    position: row alignment alone does not validate its partition.
    Missing or unconfirmed journals supply no cursor. *)
Module Collector.
Definition start {Id I} (same : Id -> Id -> bool) current
    (cursor : option (Id * nat * coverage I)) (intact : bool) :=
  match cursor with
  | None => (0,false)
  | Some (file,offset,through) =>
    let from := if usable through offset intact
                then root_from same current (Some (file,offset))
                else 0 in
    (from, (0 <? from) && needs_row through)
  end.

Theorem partial_cannot_release {Id I} eq (id f : Id) offset row (item : I) :
  start eq id (Some (f,offset,Inside row item)) false = (0,false).
Proof. unfold start. now rewrite partial_at_end. Qed.

Theorem unconfirmed_all {Id I} eq (id : Id) intact :
  @start Id I eq id None intact = (0,false).
Proof. reflexivity. Qed.

Theorem positive_start {Id I} (eq : Id -> Id -> bool)
    (spec : forall x y, eq x y = true <-> x = y)
    id (cursor : option (Id * nat * coverage I)) intact offset check :
  start eq id cursor intact = (offset,check) -> 0 < offset ->
  exists through, cursor = Some (id,offset,through) /\
    usable through offset intact = true /\ check = needs_row through.
Proof.
  destruct cursor as [[[file n] through]|]; cbn [start].
  - destruct (usable through n intact) eqn:U; [|intros H; inversion H; lia].
    cbn [root_from]. destruct (eq file id) eqn:E; [apply spec in E|intros H; inversion H; lia].
    intros H L. inversion H; subst. exists through.
    rewrite (proj2 (Nat.ltb_lt 0 offset) L). cbn. auto.
  - intros H. inversion H. lia.
Qed.

Theorem all_valid {Id I} (eq : Id -> Id -> bool)
    (spec : forall x y, eq x y = true <-> x = y) id n (through : coverage I) intact :
  0 < n -> usable through n intact = true ->
  start eq id (Some (id,n,through)) intact = (n,needs_row through).
Proof.
  intros P U. unfold start. rewrite U. cbn [root_from].
  rewrite (proj2 (spec _ _) eq_refl), (proj2 (Nat.ltb_lt _ _) P). reflexivity.
Qed.

Theorem partial_file_swapped {Id I} (eq : Id -> Id -> bool)
    (spec : forall x y, eq x y = true <-> x = y) id file n (through : coverage I) intact :
  id <> file -> start eq id (Some (file,n,through)) intact = (0,false).
Proof.
  intro H. unfold start. destruct (usable through n intact); [|reflexivity].
  rewrite changed_file by (auto || congruence). reflexivity.
Qed.

(** A retired checkpoint names neither bundle. The two lines are
    rooted in the old session even after the reset switched sessions. *)
Definition pair (s b : nat) := (s,b).
Definition log := [Closed 1 [] [7]; Reset 1 2 [8]].

Theorem head_only_loses_unread :
  scan pair log [] = Some [(1,8);(1,7)] /\
  ~preserve pair [] [] (fun _ => True) (1,7) /\
  preserve pair log [] (fun _ => True) (1,7).
Proof. cbn. unfold preserve. cbn. tauto. Qed.

Theorem unchecked_offset_loses_unread :
  let wrong := start Nat.eqb 2 (Some (1,1,Inside 1 4)) true in
  scan pair (skipn 1 log) [] = Some [(1,8)] /\
  scan pair (skipn (fst wrong) log) [] = Some [(1,8);(1,7)].
Proof. repeat split. Qed.

Theorem all_after_damage :
  let damaged := start Nat.eqb 2 (Some (2,1,Inside 1 4)) false in
  let intact := start Nat.eqb 2 (Some (2,1,Inside 1 4)) true in
  scan pair (skipn (fst damaged) log) [] = Some [(1,8);(1,7)] /\
  scan pair (skipn (fst intact) log) [] = Some [(1,8)].
Proof. repeat split. Qed.

Theorem stopped_on_bad_line :
  let failed := start Nat.eqb 2 (Some (1,1,Inside 1 4)) true in
  let rows := skipn (fst failed) (Invalid :: log) in
  scan pair rows [] = None /\
  preserve pair rows [] (fun _ => True) (99,42).
Proof. repeat split. Qed.
End Collector.
