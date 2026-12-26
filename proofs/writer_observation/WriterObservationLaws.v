(** An observation covers the read, including time spent ranking the
    snapshot or walking the removal history. A quiet interval is fresh
    every time the writer returns to its mailbox. *)
From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Inductive notice (Stop : Type) :=
| Offline | Not_started | Booting | Busy | Retired
| Stopped (why : Stop)
| Changed | Mismatch | Journal_mismatch.
Arguments Offline {Stop}.
Arguments Not_started {Stop}.
Arguments Booting {Stop}.
Arguments Busy {Stop}.
Arguments Retired {Stop}.
Arguments Stopped {Stop} _.
Arguments Changed {Stop}.
Arguments Mismatch {Stop}.
Arguments Journal_mismatch {Stop}.

Inductive observation (Stop Stamp : Type) :=
| Unchecked (why : notice Stop)
| Published (at_rest : Stamp).
Arguments Unchecked {Stop Stamp} _.
Arguments Published {Stop Stamp} _.

Record assessment (Stop : Type) :=
  Assess { warning : option (notice Stop); incomplete : bool }.
Arguments Assess {Stop} _ _.

Definition warn {S} (n : notice S) := Assess (Some n) true.

(** Absence in a stable standalone snapshot is still a local query
    result. It always carries the unchecked notice. An in-flight write
    or an inconsistent read cannot supply a conclusive negative. *)
Definition decide {S T} (same : T -> T -> bool) (matches : T -> bool)
    (before after : observation S T) :=
  match before,after with
  | _, Unchecked (Stopped reason) => warn (Stopped reason)
  | Unchecked (Stopped reason), _ => warn (Stopped reason)
  | Unchecked Offline, Unchecked Offline => Assess (Some Offline) false
  | Unchecked Not_started, Unchecked Not_started => Assess (Some Not_started) false
  | _, Unchecked n => warn n
  | Unchecked n, _ => warn n
  | Published earlier, Published later =>
    if same earlier later
    then if matches earlier then Assess None false else warn Mismatch
    else warn Changed
  end.

Definition checked {Digest} (same : Digest -> Digest -> bool)
    (revision : nat) expected (seen : option (nat * Digest)) :=
  match seen with
  | None => false
  | Some (read_revision, actual) =>
    Nat.eqb revision read_revision && same expected actual
  end.

Theorem named_bytes {D} (eq : D -> D -> bool)
    (spec : forall a b, eq a b = true <-> a = b) v expected seen :
  checked eq v expected seen = true <-> seen = Some (v,expected).
Proof.
  destruct seen as [[n digest]|]; cbn; [|intuition discriminate].
  rewrite andb_true_iff,Nat.eqb_eq,spec. intuition congruence.
Qed.

Theorem same_revision_other_bytes {D} eq (expected other : D) v :
  eq expected other = false -> checked eq v expected (Some (v,other)) = false.
Proof. intros E. cbn. now rewrite E,andb_false_r. Qed.

Section Labels.
Context {S T : Type}.
Variables (same : T -> T -> bool) (matches : T -> bool).
Implicit Types (before after : observation S T) (n : notice S).

Theorem unmarked_iff before after :
  warning (decide same matches before after) = None <->
  exists a b, before = Published a /\ after = Published b /\
    same a b = true /\ matches a = true.
Proof.
  destruct before as [e|a],after as [f|b].
  - split; [destruct e,f; discriminate|intros (? & ? & H & _); discriminate].
  - split; [destruct e; discriminate|intros (? & ? & H & _); discriminate].
  - split; [destruct f; discriminate|intros (? & ? & _ & H & _); discriminate].
  - split.
    + cbn. destruct (same a b) eqn:E; [destruct (matches a) eqn:M|]; try discriminate.
      intros _. exists a,b. auto.
    + intros (x & y & A & B & E & M). inversion A; inversion B; subst.
      now cbn; rewrite E,M.
Qed.

Theorem stopped_result before why :
  decide same matches before (Unchecked (Stopped why)) = warn (Stopped why).
Proof. destruct before as [[]|]; reflexivity. Qed.

Theorem marked_at_boot before :
  warning (decide same matches before (Unchecked Booting)) <> None /\
  incomplete (decide same matches before (Unchecked Booting)) = true.
Proof. destruct before as [[]|]; split; congruence || discriminate || reflexivity. Qed.

Theorem finishing_boot n t :
  decide same matches (Unchecked n) (Published t) = warn n.
Proof. destruct n; reflexivity. Qed.

Theorem unavailable_during_read before after :
  before = Unchecked Busy \/ after = Unchecked Busy ->
  warning (decide same matches before after) <> None /\
  incomplete (decide same matches before after) = true.
Proof.
  intros [->| ->]; [destruct after as [[]|]|destruct before as [[]|]];
  split; discriminate || reflexivity.
Qed.

Theorem conclusive before after :
  incomplete (decide same matches before after) = false <->
  warning (decide same matches before after) = None \/
  (before = Unchecked Offline /\ after = Unchecked Offline) \/
  (before = Unchecked Not_started /\ after = Unchecked Not_started).
Proof.
  destruct before as [[]|a],after as [[]|b]; cbn;
    try destruct (same a b); try destruct (matches a); cbn; intuition congruence.
Qed.

Theorem changing_snapshot a b :
  same a b = false ->
  decide same matches (Published (Stop:=S) a) (Published b) = warn Changed.
Proof. intros H. cbn. now rewrite H. Qed.

Theorem mismatch a b : same a b = true -> matches a = false ->
  decide same matches (Published (Stop:=S) a) (Published b) = warn Mismatch.
Proof. intros E M. cbn. now rewrite E,M. Qed.
End Labels.

Module Window.
(** The number names an interval, not the disk revision. It is the
    allocation order of fresh tokens in a history of this Keeper.
    No bound or counter arithmetic is needed in the extracted code. *)
Definition file := (nat * nat)%type.
Inductive phase :=
| Hidden (why : notice nat)
| Quiet (named : file).
Record state := State { issued : nat; mode : phase }.

Definition sample s : observation nat (nat * file) :=
  match mode s with
  | Hidden why => Unchecked why
  | Quiet line => Published (issued s, line)
  end.

Inductive step : state -> state -> Prop :=
| Idle s : step s s
| Begin n line e : step (State n (Quiet line)) (State n (Hidden e))
| Advance n a b : step (State n (Hidden a)) (State n (Hidden b))
| Publish n e line : step (State n (Hidden e)) (State (S n) (Quiet line)).

Inductive path : state -> state -> Prop :=
| Here s : path s s
| Then a b c : step a b -> path b c -> path a c.

Lemma issued_grows a b : step a b -> issued a <= issued b.
Proof. destruct 1; cbn; lia. Qed.

Lemma monotone a b : path a b -> issued a <= issued b.
Proof.
  induction 1; [lia|]. pose proof (issued_grows H). lia.
Qed.

(** Once a quiet interval ends, no later publication can reuse
    its name, even if the same bytes and revision come back. *)
Lemma published_at_end a b :
  path a b -> issued a = issued b ->
  forall line, mode b = Quiet line -> a = b.
Proof.
  induction 1 as [|a b c F G IH]; [auto|].
  intros E line Q. pose proof (issued_grows F). pose proof (monotone G).
  assert (b = c) by (eapply IH; [lia|exact Q]). subst b.
  destruct F; cbn in *; congruence || lia.
Qed.

Theorem quiet_throughout a read b :
  path a read -> path read b -> issued a = issued b ->
  forall line, mode b = Quiet line -> a = read /\ read = b.
Proof.
  intros A B E line Q. pose proof (monotone A). pose proof (monotone B).
  assert (R : read = b) by (eapply published_at_end; eauto; lia).
  subst read. split; eauto using published_at_end.
Qed.

Definition inspect (first last : state) seen :=
  decide
    (fun a b => Nat.eqb (fst a) (fst b))
    (fun p => checked Nat.eqb (fst (snd p)) (snd (snd p)) seen)
    (sample first) (sample last).

Theorem unmarked_read_is_checked first read last seen :
  path first read -> path read last ->
  warning (inspect first last seen) = None ->
  first = read /\ read = last /\
  exists line, mode read = Quiet line /\ seen = Some line.
Proof.
  intros A B H. apply unmarked_iff in H.
  destruct H as [[n [r h]] [[m l] [U [V [I C]]]]].
  cbn in I,C. apply Nat.eqb_eq in I.
  apply (named_bytes Nat.eqb Nat.eqb_eq) in C.
  unfold sample in U,V.
  destruct (mode first) eqn:S0; [discriminate|].
  destruct (mode last) eqn:S1; [discriminate|].
  inversion U; inversion V; subst.
  assert (E : issued first = issued last) by congruence.
  destruct (quiet_throughout A B E S1) as [F G]. subst.
  repeat split. exists (r,h); auto.
Qed.

Theorem end_of_boot e n line seen :
  inspect (State n (Hidden e)) (State (S n) (Quiet line)) seen = warn e.
Proof. apply finishing_boot. Qed.

Theorem same_bytes_new_writer n line :
  let a := State n (Quiet line) in
  let r := State n (Hidden Retired) in
  let b := State (S n) (Quiet line) in
  path a b /\ inspect a b (Some line) = warn Changed /\
  inspect b b (Some line) = Assess None false.
Proof.
  intros a r b. split.
  - eapply Then with (b:=r); [constructor|].
    eapply Then with (b:=b); constructor.
  - destruct line as [v d]. unfold a,b,inspect. cbn.
    rewrite (proj2 (Nat.eqb_neq n (S n)) ltac:(lia)), !Nat.eqb_refl. auto.
Qed.

(** A boot can replace the snapshot after the read but before
    collecting the answer. Looking at the final state alone would
    wrongly omit the notice. *)
Definition old_unmarked s :=
  match mode s with Quiet _ => true | Hidden _ => false end.

Theorem booting_read_flagged :
  let a := State 3 (Hidden Booting) in
  let b := State 4 (Quiet (5,42)) in
  step a b /\ old_unmarked b = true /\
  inspect a b (Some (4,41)) = warn Booting /\
  inspect b b (Some (4,41)) = warn Mismatch /\
  inspect b b (Some (5,41)) = warn Mismatch /\
  inspect b b None = warn Mismatch /\
  inspect b b (Some (5,42)) = Assess None false.
Proof. intros a b. split; [constructor|]. repeat split. Qed.

Theorem missing_writer_marked n line :
  let local := State n (Hidden Offline) in
  let retiring := State n (Hidden Retired) in
  let absent := State n (Hidden Not_started) in
  let stopped := State n (Hidden (Stopped 1)) in
  let loaded := State (S n) (Quiet line) in
  inspect local local (Some line) = Assess (Some Offline) false /\
  inspect absent absent None = Assess (Some Not_started) false /\
  inspect retiring loaded (Some line) = warn Retired /\
  inspect stopped loaded (Some line) = warn (Stopped 1).
Proof. repeat split. Qed.
End Window.

(** The evaluator runs outside the writer. Each of its two reads
    has its own interval. Events in between are immaterial provided
    the exact snapshot is still current and both reads were sound. *)
Definition reconcile {S} (first last : assessment S) (same_file : bool) :=
  if incomplete first then
    match warning last with Some (Stopped s) => warn (Stopped s) | _ => first end
  else if incomplete last then last else
  if same_file then
    match warning first with Some _ => first | None => last end
  else warn Changed.

Theorem two_reads_required {S} (a b : assessment S) same :
  incomplete (reconcile a b same) = false <->
  incomplete a = false /\ incomplete b = false /\ same = true.
Proof.
  destruct a as [[u|] []],b as [[v|] []],same; unfold reconcile; cbn;
    try destruct v; unfold warn; cbn; intuition congruence.
Qed.

Theorem both_checked {S} (a b : assessment S) same :
  reconcile a b same = Assess None false <->
  a = Assess None false /\ b = Assess None false /\ same = true.
Proof.
  destruct a as [[u|] []],b as [[v|] []],same; unfold reconcile; cbn;
    try destruct v; unfold warn; cbn; intuition congruence.
Qed.

Theorem restored_after_mismatch {S} :
  @reconcile S (warn Mismatch) (Assess None false) false = warn Mismatch /\
  @reconcile S (Assess None false) (warn Mismatch) false = warn Mismatch /\
  @reconcile S (Assess None false) (Assess None false) false = warn Changed /\
  @reconcile S (Assess (Some Offline) false) (Assess None false) true =
    Assess (Some Offline) false.
Proof. repeat split. Qed.

(** The snapshot reader may fail independently of the writer. A
    verified file-bound row is independent of both. *)
Definition admission {S} (a : assessment S) (read_ok ordinary : bool) :=
  if ordinary then read_ok && negb (incomplete a) else true.

Theorem no_unchecked_evaluation {S} (first last : assessment S) read_ok same :
  admission first read_ok true = false ->
  read_ok = false \/ incomplete (reconcile first last same) = true.
Proof.
  unfold admission. destruct read_ok; [|auto].
  cbn. intros H. right. apply negb_false_iff in H.
  unfold reconcile. rewrite H. destruct (warning last) as [[]|]; auto.
Qed.

Theorem independent_source {S} (a : assessment S) read_ok :
  admission a read_ok false = true.
Proof. reflexivity. Qed.

Theorem checked_for_delivery {S} (first last : assessment S) same :
  incomplete (reconcile first last same) = false ->
  admission first true true = true /\ admission last true true = true /\ same = true.
Proof. rewrite two_reads_required. intros (F & L & E). unfold admission. now rewrite F,L,E. Qed.

Theorem stop_survives_error {S} (why : S) :
  reconcile (warn (Stopped why)) (warn Mismatch) false = warn (Stopped why) /\
  reconcile (warn Mismatch) (warn (Stopped why)) false = warn (Stopped why).
Proof. split; reflexivity. Qed.

(** The archive may have folded a prefix and may temporarily hold a
    copy of live changes. Check the ordered, deduplicated suffix. Use
    the predecessor of the actual value to avoid incrementing max_int. *)
Fixpoint covers {A} (number : A -> nat) (prev last : nat) (rows : list A) :=
  match rows with
  | [] => Nat.eqb prev last
  | row :: more =>
    match number row with
    | 0 => false
    | S p =>
      if Nat.eqb prev p then covers number (number row) last more else false
    end
  end.

Theorem whole_suffix {A} (number : A -> nat) rows prev last :
  covers number prev last rows = true <->
  map number rows = seq (S prev) (length rows) /\ last = prev + length rows.
Proof.
  revert prev. induction rows as [|r more IH]; intro prev.
  - cbn. rewrite Nat.eqb_eq. intuition lia.
  - cbn. destruct (number r) as [|n] eqn:E; [intuition discriminate|].
    destruct (Nat.eqb prev n) eqn:F.
    + apply Nat.eqb_eq in F. subst n. rewrite IH. split.
      * intros [M L]. split; [now rewrite M|lia].
      * intros [M L]. split; [now inversion M|lia].
    + apply Nat.eqb_neq in F. split; [discriminate|intros [M L]; congruence].
Qed.

Theorem no_missing_change {A} (number : A -> nat) rows prev last i :
  covers number prev last rows = true ->
  prev < i <= last -> exists r, number r = i /\ In r rows.
Proof.
  rewrite whole_suffix. intros [M L] B. apply in_map_iff.
  rewrite M,in_seq. lia.
Qed.

Definition exact_tail {L} (equal : L -> L -> bool) (end_pos : nat)
    (expected : L) (observed : option (nat * L)) :=
  match observed with
  | None => false
  | Some (pos,line) => if Nat.eqb end_pos pos then equal expected line else false
  end.

Theorem same_line_and_end {L} (eq : L -> L -> bool)
    (spec : forall x y, eq x y = true <-> x = y) pos line seen :
  exact_tail eq pos line seen = true <-> seen = Some (pos,line).
Proof.
  destruct seen as [[p l]|]; cbn; [|intuition discriminate].
  destruct (Nat.eqb pos p) eqn:E.
  - rewrite spec. apply Nat.eqb_eq in E. intuition congruence.
  - apply Nat.eqb_neq in E. intuition congruence.
Qed.

Definition with_history {S} (a : assessment S) (valid : bool) :=
  if incomplete a then a else if valid then a else warn Journal_mismatch.

Theorem history_requires_both {S} (a : assessment S) valid :
  incomplete (with_history a valid) = false <->
  incomplete a = false /\ valid = true.
Proof. destruct a as [why []],valid; cbn; intuition congruence. Qed.

Theorem history_coverage {L A S} (eq : L -> L -> bool)
    (spec : forall x y, eq x y = true <-> x = y)
    (a : assessment S) (number : A -> nat) rows prev last pos line seen :
  let valid := covers number prev last rows && exact_tail eq pos line seen in
  incomplete (with_history a valid) = false ->
  seen = Some (pos,line) /\
  forall i, prev < i <= last -> exists r, number r = i /\ In r rows.
Proof.
  cbn. rewrite history_requires_both, andb_true_iff, (same_line_and_end eq spec).
  intros [_ [C E]]. split; eauto using no_missing_change.
Qed.

Theorem journal_witnesses :
  covers (fun x => x) 0 3 [1;2;3] = true /\
  covers (fun x => x) 0 3 [1;3] = false /\
  covers (fun x => x) 0 3 [1;2] = false /\
  covers (fun x => x) 2 3 [3] = true /\
  exact_tail Nat.eqb 70 5 (Some (70,4)) = false /\
  exact_tail Nat.eqb 70 5 (Some (69,5)) = false /\
  exact_tail Nat.eqb 70 5 None = false.
Proof. repeat split. Qed.

(** Publishing a new footer must not repair a gap by summarizing
    across it. If corruption is already durably retained, an absence
    claim is still impossible after checkpointing. *)
Definition may_fold {A} (number : A -> nat) (through frontier : nat)
    (prefix : list A) (counts_ok retained_damage : bool) :=
  retained_damage || (counts_ok && covers number through frontier prefix).

Lemma covers_parts {A} (number : A -> nat) front back through frontier last :
  covers number through frontier front = true ->
  covers number through last (front ++ back) = covers number frontier last back.
Proof.
  revert through. induction front as [|r rest IH]; intro t; cbn.
  - rewrite Nat.eqb_eq. now intros ->.
  - destruct (number r); [discriminate|]. destruct (Nat.eqb t n); [apply IH|discriminate].
Qed.

Theorem folding_cannot_hide_loss {A} (number : A -> nat) front back through
    frontier last counts_ok retained :
  may_fold number through frontier front counts_ok retained = true ->
  retained = false ->
  covers number frontier last back = true ->
  counts_ok = true /\ covers number through last (front ++ back) = true.
Proof.
  intros F R B. unfold may_fold in F. rewrite R in F. cbn in F.
  apply andb_true_iff in F as [C F]. split; [auto|].
  now rewrite (covers_parts number front back through frontier last F).
Qed.

Theorem fold_over_hole :
  may_fold (fun n => n) 0 3 [1;3] true false = false /\
  may_fold (fun n => n) 0 3 [1;2;3] false false = false /\
  may_fold (fun n => n) 0 3 [1;2;3] true false = true /\
  may_fold (fun n => n) 0 3 [1;3] true true = true.
Proof. repeat split. Qed.

(** The workspace curator has no right to turn a partial history into
    a claim that a Keeper deliberately dropped support. A standalone
    snapshot may show current facts, but cannot establish departures. *)
Inductive inventory :=
| Joined
| Current_only
| Split_store.

Definition inventory_read {D} (eq : D -> D -> bool)
    (current named : option (nat * D)) (continuous : bool) (unreadable : nat) :=
  let complete := if continuous && Nat.eqb unreadable 0 then Joined else Current_only in
  match named with
  | None => match current with None => complete | Some _ => Current_only end
  | Some (revision, hash) =>
    if checked eq revision hash current then complete else Split_store
  end.

Theorem evidence_for_departure {D} (eq : D -> D -> bool)
    (spec : forall a b, eq a b = true <-> a = b) current named ok unreadable :
  inventory_read eq current named ok unreadable = Joined <->
  current = named /\ ok = true /\ unreadable = 0.
Proof.
  unfold inventory_read. destruct named as [[r h]|].
  - destruct (checked eq r h current) eqn:C.
    + apply (named_bytes eq spec) in C. subst current.
      destruct ok, unreadable; cbn; intuition congruence.
    + split; [discriminate|]. intros [E _]. apply (named_bytes eq spec) in E. congruence.
  - destruct current,ok,unreadable; cbn; intuition congruence.
Qed.

Theorem no_verdict_on_damaged_rows {D} (eq : D -> D -> bool) file named ok errors :
  ok = false \/ errors <> 0 ->
  inventory_read eq file named ok errors <> Joined.
Proof.
  intros E.
  assert (F : ok && Nat.eqb errors 0 = false) by (destruct ok,errors; cbn; intuition congruence).
  unfold inventory_read. rewrite F. destruct named as [[r h]|].
  - destruct (checked eq r h file); discriminate.
  - destruct file; discriminate.
Qed.

Theorem inconsistent_inventory {D} (eq : D -> D -> bool)
    (spec : forall a b, eq a b = true <-> a = b) file r h ok errors :
  inventory_read eq file (Some (r,h)) ok errors = Split_store <->
  file <> Some (r,h).
Proof.
  unfold inventory_read. destruct (checked eq r h file) eqn:C.
  - apply (named_bytes eq spec) in C. destruct ok, errors; cbn; intuition congruence.
  - split; [|auto]. intros _ E. apply (named_bytes eq spec) in E. congruence.
Qed.

Theorem collect_lost_support :
  inventory_read Nat.eqb (Some (4,4)) (Some (3,3)) true 0 = Split_store /\
  inventory_read Nat.eqb None (Some (4,4)) true 0 = Split_store /\
  inventory_read Nat.eqb (Some (4,4)) None true 0 = Current_only /\
  inventory_read Nat.eqb (Some (4,4)) (Some (4,4)) false 0 = Current_only /\
  inventory_read Nat.eqb (Some (4,4)) (Some (4,4)) true 1 = Current_only /\
  inventory_read Nat.eqb (Some (4,4)) (Some (4,4)) true 0 = Joined /\
  inventory_read Nat.eqb None None true 0 = Joined.
Proof. repeat split. Qed.

(** Re-creating a lost log with a surviving snapshot is allowed. It
    does not reconstruct the earlier removals. Keep that uncertainty
    through subsequent appends and checkpoints, while allowing a
    later positive retraction of the same fact to end its support.
    An adopted snapshot is a new origin in the middle of a journal:
    the rows before it do not say what it lacks. *)
Definition inherit_origin (known_before first_line empty_origin : bool) :=
  known_before && first_line && empty_origin.

Definition may_vanish (current kept unreadable prior_changes_known observed_exit : bool) :=
  negb current && negb kept && negb unreadable &&
  (prior_changes_known || observed_exit).

Theorem no_loss_on_import current kept unreadable :
  may_vanish current kept unreadable (inherit_origin true true false) false = false.
Proof. unfold may_vanish. now rewrite andb_false_r. Qed.

Theorem keep_absent_without_witness current kept unreadable :
  may_vanish current kept unreadable false false = false.
Proof. unfold may_vanish. now rewrite andb_false_r. Qed.

Theorem evidence_after_cut known :
  may_vanish false false false known true = true /\
  may_vanish true false false known true = false /\
  may_vanish false true false known true = false /\
  may_vanish false false true known true = false.
Proof. destruct known; repeat split. Qed.

Theorem loss_iff current kept error prefix witness :
  may_vanish current kept error prefix witness = true <->
  current = false /\ kept = false /\ error = false /\
  (prefix = true \/ witness = true).
Proof.
  unfold may_vanish. rewrite !andb_true_iff,!negb_true_iff,orb_true_iff. tauto.
Qed.

Inductive prefix_event := Restart (initial : bool) | Write | Fold | Adoption.
Definition advance_origin (known : bool) (event : prefix_event) :=
  match event with
  | Restart empty => inherit_origin known true empty
  | Write | Fold => known
  | Adoption => inherit_origin known false false
  end.

Theorem lost_origin_stays_unknown events :
  fold_left advance_origin events false = false.
Proof.
  induction events as [|[[]| | |] rest IH]; cbn; auto.
Qed.

Theorem loss_and_later_retraction events :
  let known := fold_left advance_origin (Restart false :: events) true in
  may_vanish false false false known false = false /\
  may_vanish false false false known true = true.
Proof. cbn. rewrite lost_origin_stays_unknown. split; reflexivity. Qed.

(** Whatever came before an adoption and whatever follows it, a fact
    that is merely absent keeps its support. A recorded exit ends it. *)
Theorem adoption_and_recorded_exit earlier later :
  let known := fold_left advance_origin (earlier ++ Adoption :: later) true in
  may_vanish false false false known false = false /\
  may_vanish false false false known true = true.
Proof.
  assert (K : fold_left advance_origin (earlier ++ Adoption :: later) true = false).
  { rewrite fold_left_app. cbn [fold_left].
    replace (advance_origin (fold_left advance_origin earlier true) Adoption) with false
      by (destruct (fold_left advance_origin earlier true); reflexivity).
    apply lost_origin_stays_unknown. }
  cbn zeta. rewrite K. split; reflexivity.
Qed.

(** A compacted sidecar has older inherited removals followed by
    removals witnessed in this journal. The scanner accumulates rows
    newest first. Losing the boundary never authorizes an older exit. *)
Definition witnessed {A} (restarted : bool) (count : option nat)
    (backwards : list A) :=
  match count with
  | Some n =>
    if negb restarted && Nat.leb n (length backwards)
    then rev (firstn n backwards)
    else []
  | None => []
  end.

Theorem discard_old_exits {A} (prior recent : list A) :
  witnessed false (Some (length recent)) (rev (prior ++ recent)) = recent.
Proof.
  unfold witnessed. rewrite rev_app_distr, length_app, !length_rev.
  assert (B : Nat.leb (length recent) (length recent + length prior) = true)
    by (apply Nat.leb_le; lia).
  rewrite B. cbn. rewrite <- (length_rev recent) at 1.
  now rewrite firstn_app, Nat.sub_diag, firstn_all, app_nil_r, rev_involutive.
Qed.

Theorem restart_forgets_removals {A} count (rows : list A) :
  witnessed true count rows = [] /\ witnessed false None rows = [].
Proof. destruct count; split; reflexivity. Qed.

Theorem short_sidecar_withholds_exits {A} n (rows : list A) :
  length rows < n -> witnessed false (Some n) rows = [].
Proof. intro H. apply Nat.leb_gt in H. unfold witnessed. now rewrite H. Qed.

Definition covered_after (through : nat) (cut : option nat) :=
  match cut with None => through | Some first => Nat.max through first end.

Theorem surviving_sequence {A} (number : A -> nat) through cut last (rows : list A) :
  covers number (covered_after through (Some cut)) last rows = true ->
  cut <= last /\ through <= last /\
  map number rows = seq (Nat.max through cut + 1) (last - Nat.max through cut).
Proof.
  unfold covered_after. rewrite whole_suffix. intros [M H].
  split; [lia|]. split; [lia|]. rewrite M. f_equal; lia.
Qed.

(** The writer's read end and the Keeper's next request have to
    describe the same file and message numbering. A byte offset
    alone survives a replacement by an unrelated turn log. *)
Module Front.
Inductive row := Closes | Resets | Opens | Broken.
Inductive inspection := Pass | Reset | Reject.

Definition start (unit_at : nat) (request : option nat) :=
  match request with None => unit_at | Some r => Nat.min unit_at r end.

Definition reached (unit_at : nat) (request : option nat) (past : nat) :=
  Nat.ltb unit_at past &&
  match request with None => true | Some r => Nat.leb r past end.

Definition spans (pos begin_ past : nat) := Nat.ltb begin_ pos && Nat.ltb pos past.

Definition inspect (unit_at : nat) (partial : bool) (request : option nat)
    (begin_ past : nat) (event : row) : inspection :=
  if negb (Nat.ltb begin_ past) || spans unit_at begin_ past ||
     match request with None => false | Some r => spans r begin_ past end
  then Reject
  else
    match event with
    | Broken => Reject
    | Opens => if Nat.eqb unit_at begin_ then Reject else Pass
    | Closes => Pass
    | Resets =>
      if Nat.eqb unit_at begin_ && negb partial &&
         match request with None => true | Some r => Nat.ltb begin_ r end
      then Pass else Reset
    end.

Definition anchor {Id} (same : Id -> Id -> bool) (expected : Id) (file : option Id) :=
  match file with None => false | Some found => same expected found end.

Theorem anchored {Id} (same : Id -> Id -> bool)
    (spec : forall a b, same a b = true <-> a = b) expected file :
  anchor same expected file = true <-> file = Some expected.
Proof.
  destruct file; cbn; [rewrite spec|]; intuition congruence.
Qed.

Theorem passed_row unit_at partial request a b kind :
  inspect unit_at partial request a b kind = Pass ->
  a < b /\ ~ (a < unit_at < b) /\
  (forall r, request = Some r -> ~ (a < r < b)) /\
  kind <> Broken /\ (kind = Opens -> a <> unit_at) /\
  (kind = Resets -> a = unit_at /\ partial = false /\
      forall r, request = Some r -> unit_at < r).
Proof.
  unfold inspect.
  destruct (_ || _) eqn:F; [discriminate|].
  apply orb_false_iff in F as [F R]. apply orb_false_iff in F as [L U].
  apply negb_false_iff, Nat.ltb_lt in L.
  assert (out : forall pos, spans pos a b = false -> ~ (a < pos < b)).
  { intros x E [A B]. unfold spans in E. apply Nat.ltb_lt in A, B.
    now rewrite A,B in E. }
  split; [exact L|]. split; [now apply out|]. split.
  - intros r E. subst request. now apply out.
  - destruct kind; try discriminate; try (intuition discriminate).
    + destruct (_ && _) eqn:E; try discriminate.
      apply andb_true_iff in E as [E P]. apply andb_true_iff in E as [E K].
      apply Nat.eqb_eq in E. apply negb_true_iff in K. subst.
      split; [discriminate|]. split; [discriminate|].
      intros _. split; [auto|]. split; [auto|]. intros r D. subst. now apply Nat.ltb_lt.
    + destruct (Nat.eqb unit_at a) eqn:E; try discriminate.
      apply Nat.eqb_neq in E. intuition congruence.
Qed.

(** The locked scanner delivers contiguous complete lines. This is
    the trace whose rows were all passed, before returning No_reset. *)
Inductive scan (line : nat) (partial : bool) (request : option nat)
    : nat -> list (nat * row) -> nat -> Prop :=
| Done offset : scan line partial request offset [] offset
| More a b last kind rest :
    inspect line partial request a b kind = Pass ->
    scan line partial request b rest last ->
    scan line partial request a ((a,kind) :: rest) last.

Theorem no_intervening_reset u part req first rows last offset :
  scan u part req first rows last ->
  In (offset,Resets) rows ->
  offset = u /\ part = false /\ (forall r, req = Some r -> u < r).
Proof.
  intro S. induction S as [|a b end_ event rest P _ IH]; cbn; [tauto|].
  intros [E|I]; [|auto]. inversion E; subst.
  apply passed_row in P. destruct P as (_&_&_&_&_&R). now apply R.
Qed.

Theorem unit_present u part req first rows last :
  scan u part req first rows last -> first <= u -> u < last ->
  In (u,Closes) rows \/ In (u,Resets) rows.
Proof.
  intro S. induction S as [|a b end_ event rest P _ IH]; intros A B; [lia|].
  destruct (Nat.eq_dec a u) as [E|E].
  - subst. apply passed_row in P. destruct P as (_&_&_&K&O&_).
    destruct event; cbn; intuition congruence.
  - apply passed_row in P. destruct P as (_&U&_).
    destruct (IH ltac:(lia) B); cbn; auto.
Qed.

Theorem complete_window u part req rows last :
  scan u part req (start u req) rows last -> reached u req last = true ->
  (In (u,Closes) rows \/ In (u,Resets) rows) /\
  (forall pos, In (pos,Resets) rows -> pos = u /\ part = false /\
     forall r, req = Some r -> u < r) /\
  (forall r, req = Some r -> r <= last).
Proof.
  intros S E. unfold reached in E. apply andb_true_iff in E as [U L].
  apply Nat.ltb_lt in U. split.
  - eapply unit_present; [exact S| |exact U]. destruct req; cbn; lia.
  - split; [intros p; now apply (no_intervening_reset p S)|].
    intros r Eq. subst req. now apply Nat.leb_le.
Qed.

Theorem crossed_reset_never_covered u part r rows last pos :
  r <= pos ->
  scan u part (Some r) (start u (Some r)) rows last ->
  ~ In (pos,Resets) rows.
Proof.
  intros B S I. destruct (no_intervening_reset pos S I) as [E [_ F]].
  specialize (F r eq_refl). lia.
Qed.

Theorem past_eof_and_partial_reset :
  reached 20 None 20 = false /\
  reached 10 (Some 30) 29 = false /\
  inspect 10 true None 10 20 Resets = Reset /\
  inspect 10 false (Some 10) 10 20 Resets = Reset /\
  inspect 10 false (Some 20) 10 20 Resets = Pass /\
  inspect 10 false (Some 11) 10 20 Closes = Reject /\
  inspect 10 false (Some 5) 5 20 Closes = Reject /\
  inspect 10 false None 10 20 Opens = Reject.
Proof. repeat split. Qed.

Definition behind (sends_from read_end : nat) := Nat.ltb read_end sends_from.

Theorem message_gap sends read_end :
  behind sends read_end = true <->
  exists index, read_end <= index /\ index < sends.
Proof. unfold behind. rewrite Nat.ltb_lt. split; [intro; exists read_end|intros [i B]]; lia. Qed.

(** A missing writer, boot, stop or retirement never needs a future
    publish to choose the fallback. A present read end authorizes a
    summary only after the local scan returned cleanly. *)
Inductive view (Id : Type) :=
| Unavailable
| At (file : Id) (line : nat) (partial : bool).
Arguments Unavailable {Id}.
Arguments At {Id} _ _ _.

Inductive reply := Continue | Carry.

Definition resolve {Id} (same : Id -> Id -> bool) (seen : view Id)
    (current : option Id) (clean : bool) :=
  match seen with
  | Unavailable => Continue
  | At id _ _ => if anchor same id current && clean then Carry else Continue
  end.

Inductive turn {Id} (same : Id -> Id -> bool) (current : option Id)
    : view Id -> bool -> reply -> Prop :=
| WithoutView clean : turn same current Unavailable clean Continue
| Replaced id pos part clean : anchor same id current = false ->
    turn same current (At id pos part) clean Continue
| FailedRead id pos part : turn same current (At id pos part) false Continue
| ValidRead id pos part : anchor same id current = true ->
    turn same current (At id pos part) true Carry.

Theorem reply_given_observation {Id} (same : Id -> Id -> bool) seen current clean :
  turn same current seen clean (resolve same seen current clean).
Proof.
  destruct seen as [|id p k]; cbn; [constructor|].
  destruct (anchor same id current) eqn:E.
  - destruct clean; cbn; [apply ValidRead|apply FailedRead]; auto.
  - now apply Replaced.
Qed.

Theorem carry_verified_unit {Id} (same : Id -> Id -> bool)
    (spec : forall a b, same a b = true <-> a = b) id file line part rows last :
  scan line part None (start line None) rows last ->
  resolve same (At id line part) file (reached line None last) = Carry ->
  file = Some id /\
  (In (line,Closes) rows \/ In (line,Resets) rows) /\
  (forall p, In (p,Resets) rows -> p = line /\ part = false).
Proof.
  intros S. unfold resolve. destruct (_ && _) eqn:E; [|discriminate].
  apply andb_true_iff in E as [A R]. apply (anchored same spec) in A.
  destruct (complete_window S R) as (I & K & _). intros _. split; [exact A|].
  split; [exact I|]. intros p H. specialize (K p H). tauto.
Qed.

(** Whole units advance past the line to its next mark. Partial
    units keep the prior mark and require the same partition. *)
Definition joins {Mark} (same : Mark -> Mark -> bool)
    (line past expected : nat) (covered after : Mark)
    (partial partition_ok : bool) :=
  if partial then Nat.eqb expected line && partition_ok
  else Nat.eqb expected past && same covered after.

Theorem whole_still_present {Mark} (same : Mark -> Mark -> bool)
    (spec : forall a b, same a b = true <-> a = b) line past expected covered after k :
  joins same line past expected covered after false k = true <->
  expected = past /\ covered = after.
Proof. unfold joins. now rewrite andb_true_iff, Nat.eqb_eq, spec. Qed.

Theorem resume_same_partition {Mark} (same : Mark -> Mark -> bool)
    line past expected covered after k :
  joins same line past expected covered after true k = true <->
  expected = line /\ k = true.
Proof. unfold joins. now rewrite andb_true_iff, Nat.eqb_eq. Qed.

Theorem unit_cut_at_same_start :
  inspect 10 false None 10 40 Resets = Pass /\
  joins Nat.eqb 10 40 30 8 0 false true = false /\
  joins Nat.eqb 10 30 30 8 0 false true = false /\
  joins Nat.eqb 10 40 40 0 0 false true = true.
Proof. repeat split. Qed.

End Front.

(** The turn driver needs a range, even on a failed read. The two
    boundary functions below are the projections of the driver:
    use a valid atom with its summary, or retain a reason for falling
    back to the seed / turn start. Neither has a writer continuation. *)
Module Turn.
Inductive location (Problem : Type) :=
| No_unit
| Unresolved (why : Problem)
| Covered (atom : nat).
Arguments No_unit {Problem}.
Arguments Unresolved {Problem} _.
Arguments Covered {Problem} _.

Inductive observed (Failure Problem Summary : Type) :=
| No_view (why : Failure)
| View (place : location Problem) (state : option Summary).
Arguments No_view {Failure Problem Summary} _.
Arguments View {Failure Problem Summary} _ _.

Inductive note (Failure Problem : Type) :=
| Unavailable (why : Failure)
| Nothing_read
| Invalid (why : Problem).
Arguments Unavailable {Failure Problem} _.
Arguments Nothing_read {Failure Problem}.
Arguments Invalid {Failure Problem} _.

Definition send {F P S Out} (fallback : note F P -> Out)
    (carry : nat -> option S -> Out) (input : observed F P S) : Out :=
  match input with
  | No_view reason => fallback (Unavailable reason)
  | View No_unit _ => fallback Nothing_read
  | View (Unresolved reason) _ => fallback (Invalid reason)
  | View (Covered point) state => carry point state
  end.

Inductive route (Failure Problem Summary : Type) :=
| Seed (why : note Failure Problem)
| Memory (point : nat) (summary : option Summary).
Arguments Seed {Failure Problem Summary} _.
Arguments Memory {Failure Problem Summary} _ _.

Definition delivered {F P S} (input : observed F P S) :=
  send (@Seed F P S) Memory input.

Inductive step {F P S} : observed F P S -> route F P S -> Prop :=
| Down e : step (No_view e) (Seed (Unavailable e))
| Empty s : step (View No_unit s) (Seed Nothing_read)
| Stale e s : step (View (Unresolved e) s) (Seed (Invalid e))
| Ready p s : step (View (Covered p) s) (Memory p s).

Theorem keeper_never_waits {F P S} (input : observed F P S) :
  step input (delivered input).
Proof. destruct input as [|[]]; constructor. Qed.

Theorem carry_iff {F P S} (input : observed F P S) atom summary :
  delivered input = Memory atom summary <->
  input = View (Covered atom) summary.
Proof.
  destruct input as [|[]]; unfold delivered; cbn; split; intro E;
    try discriminate; injection E; intros; subst; reflexivity.
Qed.

Theorem no_summary_on_failure {F P S Out}
    (fallback : note F P -> Out) (carry : nat -> option S -> Out) input reason :
  delivered input = Seed reason -> send fallback carry input = fallback reason.
Proof.
  destruct input as [|[]]; unfold delivered; cbn; intro E; inversion E; reflexivity.
Qed.

(** Writer events may occur between any two requests. Each request
    only samples the current availability. In particular starting and
    stopped writers need no event to release a Keeper. *)
Inductive unavailable (Stop : Type) :=
| No_table | Unregistered | Booting | Stopped (why : Stop).
Arguments No_table {Stop}.
Arguments Unregistered {Stop}.
Arguments Booting {Stop}.
Arguments Stopped {Stop} _.

Inductive event (Stop P S : Type) :=
| Published (point : observed (unavailable Stop) P S)
| Request.
Arguments Published {Stop P S} _.
Arguments Request {Stop P S}.

Fixpoint turns {Stop P S} (point : observed (unavailable Stop) P S)
    (events : list (event Stop P S)) :=
  match events with
  | [] => []
  | Published next :: more => turns next more
  | Request :: more => delivered point :: turns point more
  end.

Theorem all_requests_run {Stop P S} (events : list (event Stop P S)) point :
  length (turns point events) =
  length (filter (fun e => match e with Request => true | Published _ => false end) events).
Proof. revert point. induction events as [|[next|] more IH]; intro p; cbn; auto. Qed.

Theorem no_writer_event_required {Stop P S} (failure : unavailable Stop) count :
  @turns Stop P S (No_view failure) (repeat Request count) =
  repeat (Seed (Unavailable failure)) count.
Proof. induction count; cbn; congruence. Qed.

Theorem boot_and_stop {Stop P S} (stop : Stop) p s :
  @turns Stop P S (No_view Booting)
    [Request; Published (No_view (Stopped stop)); Request;
     Published (View (Covered p) s); Request; Published (No_view Unregistered); Request] =
  [Seed (Unavailable Booting); Seed (Unavailable (Stopped stop)); Memory p s;
   Seed (Unavailable Unregistered)].
Proof. reflexivity. Qed.
(** A seed or a turn boundary can happen to open at precisely the
    old window's position. The cached summary requires a usable
    Librarian point even when those two coordinates coincide. *)
Definition working_state {Point Text} (render : Point -> option Text)
    (point : option Point) (staying : option (option Text)) :=
  match point with
  | None => None
  | Some place =>
    match staying with
    | Some held => held
    | None => render place
    end
  end.

Theorem no_old_message_after_fallback {F P S Text}
    (input : observed F P S) reason (render : nat * option S -> option Text) held :
  delivered input = Seed reason ->
  working_state render (send (fun _ => None) (fun n s => Some (n,s)) input) held = None.
Proof.
  intro E. rewrite (no_summary_on_failure _ _ input E). reflexivity.
Qed.

Theorem active_window {Point Text} (render : Point -> option Text) p held :
  working_state render (Some p) (Some held) = held /\
  working_state render (Some p) None = render p /\
  working_state render None (Some held) = None.
Proof. repeat split. Qed.

Theorem same_opening_after_stop :
  let render := fun n : nat => Some n in
  working_state render (Some 2) (Some (Some 1)) = Some 1 /\
  working_state render None (Some (Some 1)) = None /\
  working_state render (Some 2) (Some None) = None /\
  working_state render (Some 2) None = Some 2.
Proof. repeat split. Qed.
End Turn.

(** When a local history search has no live journal it can still
    describe an empty store or a standalone first snapshot. An
    advanced revision is evidence that earlier changes are missing. *)
Definition standalone (revision : option nat) (prior : bool) :=
  match revision with
  | None => true
  | Some n => Nat.eqb n 1 && negb prior
  end.

Theorem standalone_snapshot n prior :
  standalone (Some n) prior = true <-> n = 1 /\ prior = false.
Proof. unfold standalone. now rewrite andb_true_iff, Nat.eqb_eq, negb_true_iff. Qed.

Theorem missing_journal n prior :
  standalone (Some (S (S n))) prior = false /\
  standalone (Some 1) true = false /\
  standalone (Some 1) false = true /\
  standalone None false = true.
Proof. repeat split. Qed.

(** A folded counter prefix and the retained detail must partition
    the current journal. A copy of an unconfirmed future generation
    cannot even supply a lower bound for this one. *)
Module Counts.
Definition foreign (live : option nat) (archived folded counted : nat) :=
  (folded <? counted) ||
  match live with Some tip => tip <? archived | None => false end.

Theorem foreign_iff live archived folded counted :
  foreign live archived folded counted = true <->
  folded < counted \/ exists tip, live = Some tip /\ tip < archived.
Proof.
  unfold foreign. rewrite orb_true_iff, Nat.ltb_lt.
  destruct live as [tip|]; [rewrite Nat.ltb_lt|].
  - split; intros [H|H]; [now left|right; now exists tip|now left|].
    destruct H as [n [E H]]. inversion E. now right.
  - split; intros [H|H]; [now left|discriminate|now left|].
    destruct H as [? [E _]]. discriminate.
Qed.

Inductive plan := Live_only | Lower_bound | Complete.
Definition select {A} (number : A -> nat) (detached intact : bool)
    through tip (changes : list A) :=
  if detached then Live_only
  else if intact && covers number through tip changes then Complete else Lower_bound.

Theorem detached_only {A} number detached intact through tip (rows : list A) :
  select number detached intact through tip rows = Live_only <-> detached = true.
Proof.
  unfold select. destruct detached; [tauto|].
  destruct (_ && _); intuition discriminate.
Qed.

Theorem exact_iff {A} number detached intact through tip (rows : list A) :
  select number detached intact through tip rows = Complete <->
  detached = false /\ intact = true /\
  map number rows = seq (S through) (length rows) /\ tip = through + length rows.
Proof.
  rewrite <- (whole_suffix number rows through tip). unfold select.
  destruct detached, intact, (covers number through tip rows); cbn; intuition discriminate.
Qed.

Theorem every_detail {A} number detached intact through tip (rows : list A) i :
  select number detached intact through tip rows = Complete ->
  through < i <= tip -> exists r, number r = i /\ In r rows.
Proof.
  rewrite exact_iff. intros [_ [_ Suf]].
  apply no_missing_change. now apply whole_suffix.
Qed.

Theorem gap_persists {A} number through tip (rows : list A) i :
  through < i <= tip -> ~ In i (map number rows) ->
  select number false true through tip rows = Lower_bound.
Proof.
  intros B E. unfold select. cbn.
  destruct (covers number through tip rows) eqn:C; [|reflexivity].
  destruct (@no_missing_change A number rows through tip i C B) as [r [F G]].
  exfalso. apply E. apply in_map_iff. now exists r.
Qed.
End Counts.

(** A new Started can follow an unreadable physical tail when an
    operator adopts a surviving snapshot. Offsets and sequence numbers
    are different coordinates. A damaged line breaks the ledger's
    witness, but can never move the last known sequence forward. *)
Module Generation.
Record span := Span { first : nat; tip : nat }.
Inductive entry :=
  | Started (past : nat)
  | Commit (number : nat)
  | Damage.
Definition next s row :=
  match row with
  | Started past => Span past 0
  | Commit number => Span (first s) number
  | Damage => s
  end.
Definition contains s offset := first s <=? offset.

Theorem reset old past later :
  fold_left next (Started past :: later) old =
  fold_left next later (Span past 0).
Proof. reflexivity. Qed.
Theorem damaged_tail s last folded counted :
  Counts.foreign (Some (tip (next s Damage))) last folded counted =
  Counts.foreign (Some (tip s)) last folded counted.
Proof. reflexivity. Qed.
Theorem future_excluded s last folded counted :
  tip s < last ->
  Counts.foreign (Some (tip (next s Damage))) last folded counted = true.
Proof.
  intro H. apply Counts.foreign_iff. right. exists (tip s). now split.
Qed.
Theorem boundary_monotone s row :
  (match row with Started past => first s <= past | _ => True end) ->
  first s <= first (next s row).
Proof. destruct row; cbn; auto. Qed.
Theorem active_suffix past later offset :
  Forall (fun e => match e with Started _ => False | _ => True end) later ->
  contains (fold_left next later (Span past 0)) offset = true <-> past <= offset.
Proof.
  intro H. unfold contains. rewrite Nat.leb_le.
  generalize 0 as n. induction H as [|e rest E _ IH]; intro n.
  - reflexivity.
  - destruct e; cbn in *; [contradiction|apply IH|apply IH].
Qed.
End Generation.

(** Rebuilding an old sidecar may start from witnessed removals. Rows
    without a header never establish a count on their own. *)
Module Counters.
Inductive header := Missing | Legacy | Sealed (matches : bool) | Duplicate.
Inductive decision := Empty | Use | Partial | Reconstruct | Refuse.

Definition decide stamp (has_rows matches_seed : bool) :=
  match stamp with
  | Missing =>
    if has_rows then if matches_seed then Reconstruct else Refuse else Empty
  | Legacy => Partial
  | Sealed true => Use
  | Sealed false | Duplicate => Refuse
  end.

Theorem verified_only stamp rows seed :
  decide stamp rows seed = Use <-> stamp = Sealed true.
Proof.
  destruct stamp as [| |[|]|], rows, seed; cbn; intuition congruence.
Qed.
Theorem orphan_without_seed : decide Missing true false = Refuse.
Proof. reflexivity. Qed.
Theorem no_unwitnessed_rebuild stamp rows seed :
  decide stamp rows seed = Reconstruct <->
  stamp = Missing /\ rows = true /\ seed = true.
Proof. destruct stamp as [| |[|]|], rows, seed; cbn; intuition congruence. Qed.
Theorem broken_header rows seed :
  decide (Sealed false) rows seed = Refuse /\ decide Duplicate rows seed = Refuse.
Proof. split; reflexivity. Qed.

(** Increment one field of a monotone counter. A saturated value is a
    lower bound. Never compute a successor at the representable limit. *)
Definition increment limit n partial :=
  if n <? limit then (S n, partial) else (limit, true).

Theorem value limit n partial :
  fst (increment limit n partial) = Nat.min limit (S n).
Proof. unfold increment. destruct (n <? limit) eqn:E; cbn;
  [apply Nat.ltb_lt in E | apply Nat.ltb_ge in E]; lia. Qed.
Theorem remains_partial limit n : snd (increment limit n true) = true.
Proof. unfold increment. destruct (n <? limit); reflexivity. Qed.
Theorem exact_iff limit n partial :
  snd (increment limit n partial) = false <-> n < limit /\ partial = false.
Proof.
  unfold increment. destruct (n <? limit) eqn:E; cbn;
    [apply Nat.ltb_lt in E | apply Nat.ltb_ge in E]; intuition lia.
Qed.
Theorem saturates limit partial : increment limit limit partial = (limit, true).
Proof. unfold increment. now rewrite Nat.ltb_irrefl. Qed.
End Counters.

(** Only one row per id can be a snapshot. Even a legacy lower
    bound cannot count more insertions than the commits it covers.
    Removal counts may also contain exits inherited at sequence zero. *)
Module Recovery.
Definition possible (through inserted : nat) := inserted <=? through.

Definition decide rows keys possible_rows stamp seed :=
  if (rows =? keys) && possible_rows
  then Counters.decide stamp (0 <? rows) seed
  else Counters.Refuse.

Theorem accepted rows keys possible_rows stamp seed :
  decide rows keys possible_rows stamp seed <> Counters.Refuse ->
  rows = keys /\ possible_rows = true.
Proof.
  unfold decide. destruct (_ && _) eqn:E; [|contradiction].
  apply andb_true_iff in E. now rewrite Nat.eqb_eq in E.
Qed.

Theorem headerless rows keys valid seed :
  0 < rows ->
  decide rows keys valid Counters.Missing seed = Counters.Reconstruct
    <-> rows = keys /\ valid = true /\ seed = true.
Proof.
  intros H. apply Nat.ltb_lt in H. unfold decide. rewrite H.
  destruct (rows =? keys) eqn:E; [apply Nat.eqb_eq in E|apply Nat.eqb_neq in E];
    destruct valid, seed; cbn; intuition congruence.
Qed.

Theorem inserted_at_most_once through prior (seen : bool) :
  possible through prior = true ->
  possible (S through) (if seen then S prior else prior) = true.
Proof. unfold possible. rewrite !Nat.leb_le. destruct seen; lia. Qed.

(** Only a fresh journal still holding the whole prefix can replay
    a legacy fold without a witness footer. The caller checks that
    the candidate is identical to the replay before publication. *)
Definition candidate {A : Type} (fresh cut : bool) boundary
  (stated removed : list A) :=
  if fresh && negb cut && (0 <? boundary) then removed else stated.

Theorem retry {A} boundary (prior removed : list A) :
  0 < boundary ->
  candidate true false boundary prior removed = removed /\
  candidate true true boundary removed prior = removed.
Proof. intro H. apply Nat.ltb_lt in H. unfold candidate. rewrite H. auto. Qed.

Theorem inherited {A} boundary cut (prior removed : list A) :
  candidate false cut boundary prior removed = prior /\
  candidate true cut 0 prior removed = prior.
Proof. destruct cut; split; reflexivity. Qed.
End Recovery.

(** An interrupted publication may leave both representations.
    A fold or a coverage footer separates old withdrawals from details.
    Only the earlier bare sidecar may duplicate a detailed record. *)
Module Replay.
Definition keep (folded published copy : bool) :=
  folded || published || negb copy.

Theorem discard_only_bare folded published copy :
  keep folded published copy = false <->
  folded = false /\ published = false /\ copy = true.
Proof. destruct folded, published, copy; cbn; intuition congruence. Qed.

(** [backwards] has the same order as the decoder. An imported
    snapshot may also hold withdrawals from a previous generation. *)
Definition previous {A} (fresh : bool) (backwards implied : list A) :=
  if fresh then rev backwards
  else witnessed false (Some (length implied)) backwards.

Theorem inherited {A} (old live : list A) :
  previous false (rev (old ++ live)) live = live.
Proof. apply discard_old_exits. Qed.
Theorem fresh_all {A} (old live : list A) :
  previous true (rev old) live = old.
Proof. cbn. apply rev_involutive. Qed.

Inductive test := Exact | At_most | Inserts_only.
Definition compare (fresh cut lower : bool) :=
  if fresh && negb cut then if lower then At_most else Exact
  else Inserts_only.

Theorem limit_removals fresh cut lower :
  compare fresh cut lower <> Inserts_only <-> fresh = true /\ cut = false.
Proof. destruct fresh, cut, lower; cbn; intuition congruence. Qed.

Theorem exact_or_partial lower :
  compare true false lower = if lower then At_most else Exact.
Proof. reflexivity. Qed.
End Replay.

(** A completed v1 checkpoint has already replaced the original
    journal. Its unsealed counts are still lower bounds. Preserve only
    the explicit withdrawals backed by an intact, uncut, same-frontier
    fold. Never promote a seeded import to complete history. *)
Module LegacyFold.
Definition exits {A : Type} (completed intact : bool)
    (declared : option nat) (boundary : nat) (rows : list A) :=
  match declared with
  | Some last =>
    if completed && intact && (0 <? boundary) && (last =? boundary)
    then rows else []
  | None => []
  end.

Theorem retained {A} completed intact declared boundary (rows : list A) :
  exits completed intact declared boundary rows <> [] ->
  completed = true /\ intact = true /\ 0 < boundary /\ declared = Some boundary.
Proof.
  destruct declared as [n|]; unfold exits; [|contradiction].
  destruct (_ && _) eqn:E; [|contradiction].
  rewrite !andb_true_iff, Nat.ltb_lt, Nat.eqb_eq in E.
  destruct E as [[[C H] B] N]. subst. auto.
Qed.

Theorem complete_publication {A} n (rows : list A) :
  0 < n -> exits true true (Some n) n rows = rows.
Proof.
  intro H. apply Nat.ltb_lt in H. unfold exits. now rewrite H, Nat.eqb_refl.
Qed.

Theorem never_inherit {A} completed intact boundary (rows : list A) :
  exits completed intact None boundary rows = [].
Proof. reflexivity. Qed.

Theorem republish {A} n (rows : list A) :
  0 < n ->
  let kept := exits true true (Some n) n rows in
  witnessed false (Some (length kept)) (rev rows) = rows.
Proof.
  intro H. rewrite complete_publication by exact H.
  apply (discard_old_exits [] rows).
Qed.
End LegacyFold.
