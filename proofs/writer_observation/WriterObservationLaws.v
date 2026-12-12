(** An observation covers the read, including time spent ranking the
    snapshot or walking the removal history. A quiet interval is fresh
    every time the writer returns to its mailbox. *)
From Coq Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Inductive notice (Stop : Type) :=
| Offline | Not_started | Booting | Busy | Retired
| Stopped (why : Stop)
| Changed | Mismatch.
Arguments Offline {Stop}.
Arguments Not_started {Stop}.
Arguments Booting {Stop}.
Arguments Busy {Stop}.
Arguments Retired {Stop}.
Arguments Stopped {Stop} _.
Arguments Changed {Stop}.
Arguments Mismatch {Stop}.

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
