(** A receipt may publish counts only for the whole ordered registry.
    The caller validates JSON, the clock, and natural-number inputs.
    A successful source comparison returns the bytes read from the
    publication path again after hashing and checking the inventory. *)

From Stdlib Require Import List Bool Arith.
Import ListNotations.

Record descriptor (Text : Type) := {
  suite_name : Text;
  logical_name : Text;
  proof_path : Text;
  extraction_path : Text;
  listed : nat
}.

Inductive observation (Text : Type) :=
| Source_unreadable | Inventory_drift | Digest_drift
| Compared (published : option Text).

Inductive failure := Bad_report | Different_inventory | Unreadable | Different_inputs.
Inductive verdict (Suite : Type) :=
| Reject (reason : failure)
| Accept (counts : list (Suite * nat)).

Arguments listed {_} _.
Arguments Reject {_} _.
Arguments Accept {_} _.
Arguments Source_unreadable {_}.
Arguments Inventory_drift {_}.
Arguments Digest_drift {_}.
Arguments Compared {_} _.

Section Admission.
Context {Text Suite : Type} (same : Text -> Text -> bool)
        (describe : Suite -> descriptor Text) (limit : nat).
Hypothesis equality : forall x y, same x y = true <-> x = y.

Definition agrees (x y : descriptor Text) :=
  same (suite_name _ x) (suite_name _ y) &&
  same (logical_name _ x) (logical_name _ y) &&
  same (proof_path _ x) (proof_path _ y) &&
  same (extraction_path _ x) (extraction_path _ y) &&
  (listed x =? listed y).

Lemma agrees_iff x y : agrees x y = true <-> x = y.
Proof.
  destruct x, y. unfold agrees. simpl.
  rewrite !andb_true_iff, !equality, Nat.eqb_eq.
  split; [intros [[[[-> ->] ->] ->] ->] | intro H; inversion H]; auto.
Qed.

Definition row := (descriptor Text * nat)%type.

Definition valid (item : row) :=
  (0 <? listed (fst item)) && (listed (fst item) <=? snd item)
    && (snd item <=? limit).

Definition matches (s : Suite) (item : row) :=
  describe s = fst item /\ 0 < listed (fst item) /\
  listed (fst item) <= snd item /\ snd item <= limit.

Lemma matches_iff s item :
  valid item = true /\ agrees (describe s) (fst item) = true <-> matches s item.
Proof.
  unfold valid, matches.
  rewrite !andb_true_iff, Nat.ltb_lt, !Nat.leb_le, agrees_iff. tauto.
Qed.

Fixpoint align (suites : list Suite) (rows : list row) acc :=
  match suites, rows with
  | [], [] => Accept (rev acc)
  | s :: more, item :: rest =>
    if valid item then
      if agrees (describe s) (fst item)
      then align more rest ((s, snd item) :: acc)
      else Reject Different_inventory
    else Reject Bad_report
  | _, _ => Reject Different_inventory
  end.

Lemma cons_iff s item more rest :
  Forall2 matches (s :: more) (item :: rest) <->
  matches s item /\ Forall2 matches more rest.
Proof.
  split; [intro H; inversion H; auto | intros [H T]; constructor; assumption].
Qed.

Lemma align_iff suites rows acc counts :
  align suites rows acc = Accept counts <->
  Forall2 matches suites rows /\
  counts = rev acc ++ combine suites (map snd rows).
Proof.
  revert rows acc.
  induction suites as [|s more IH]; intros [|item rest] acc; cbn [align combine map].
  - rewrite app_nil_r. split.
    + intro H. inversion H; auto.
    + intros [_ ->]; reflexivity.
  - split; [discriminate | intros [H _]; inversion H].
  - split; [discriminate | intros [H _]; inversion H].
  - rewrite cons_iff, <- matches_iff.
    destruct (valid item), (agrees (describe s) (fst item)).
    + rewrite IH. cbn [rev]. rewrite <- app_assoc. simpl. tauto.
    + split; [discriminate | intros [[[_ H] _] _]; discriminate].
    + split; [discriminate | intros [[[H _] _] _]; discriminate].
    + split; [discriminate | intros [[[H _] _] _]; discriminate].
Qed.

Definition settle (original : Text) counts (observed : observation Text) : verdict Suite :=
  match observed with
  | Source_unreadable => Reject Unreadable
  | Inventory_drift => Reject Different_inventory
  | Digest_drift => Reject Different_inputs
  | Compared None => Reject Bad_report
  | Compared (Some current) =>
    if same original current then Accept counts else Reject Bad_report
  end.

Lemma settle_iff original before observed after :
  settle original before observed = Accept after <->
  observed = Compared (Some original) /\ after = before.
Proof.
  destruct observed as [| | |[current|]]; simpl;
    try solve [split; [discriminate | intros [H _]; discriminate]].
  destruct (same original current) eqn:E.
  - apply equality in E. subst current.
    split; [intro H; inversion H; auto | intros [_ ->]; reflexivity].
  - split; [discriminate|]. intros [H _]. inversion H; subst.
    rewrite (proj2 (equality _ _) eq_refl) in E. discriminate.
Qed.

(** The callback performs I/O only once and only after the cheap checks.
    The theorems concern the observations, not atomicity across files. *)
Definition review (suites : list Suite) rows original
    (compare_inputs : unit -> observation Text) : verdict Suite :=
  match suites with
  | [] => Reject Different_inventory
  | _ :: _ =>
    match align suites rows [] with
    | Reject reason => Reject reason
    | Accept counts => settle original counts (compare_inputs tt)
    end
  end.

Theorem review_iff suites rows original compare_inputs counts :
  review suites rows original compare_inputs = Accept counts <->
  suites <> [] /\ Forall2 matches suites rows /\
  counts = combine suites (map snd rows) /\
  compare_inputs tt = Compared (Some original).
Proof.
  unfold review. destruct suites as [|s more].
  - split; [discriminate | tauto].
  - destruct (align (s :: more) rows []) as [reason|before] eqn:A.
    + split; [discriminate|]. intros [_ [M [E _]]].
      assert (B : align (s :: more) rows [] = Accept counts).
      { apply align_iff; auto. }
      congruence.
    + apply align_iff in A. cbn [rev app] in A.
      destruct A as [M ->]. rewrite settle_iff.
      assert (s :: more <> []) by discriminate. tauto.
Qed.

Theorem exact_projection suites rows original compare_inputs counts :
  review suites rows original compare_inputs = Accept counts ->
  map fst counts = suites /\ map snd counts = map snd rows.
Proof.
  rewrite review_iff. intros [_ [H [-> _]]].
  clear original compare_inputs.
  induction H as [|s item more rest _ _ IH]; simpl.
  - auto.
  - destruct IH as [A B]. rewrite A, B. auto.
Qed.

Theorem no_mixed_report suites rows original compare_inputs current :
  compare_inputs tt = Compared (Some current) -> original <> current ->
  forall counts, review suites rows original compare_inputs <> Accept counts.
Proof.
  intros H N counts A. apply review_iff in A.
  destruct A as [_ [_ [_ E]]]. congruence.
Qed.

Theorem reject_misalignment suites rows original compare_inputs :
  ~ Forall2 matches suites rows ->
  exists reason, review suites rows original compare_inputs = Reject reason.
Proof.
  intros N. destruct (review suites rows original compare_inputs) eqn:R.
  - eauto.
  - apply review_iff in R. tauto.
Qed.

End Admission.

Module Publication.
(** Separate alignment from the expensive source observation. The
    second report read is between hashing and confirming the input
    inventory. The third follows confirmation. *)
Section Decisions.
Context {Text Suite : Type} (same : Text -> Text -> bool)
        (describe : Suite -> descriptor Text) (limit : nat).
Hypothesis equality : forall x y, same x y = true <-> x = y.

Definition prepare suites rows :=
  match suites with
  | [] => Reject Different_inventory
  | _ :: _ => align same describe limit suites rows []
  end.

Definition finish (original : Text) (counts : list (Suite * nat))
    (published : option Text) (confirm : unit -> observation Text) :=
  match published with
  | None => Reject Bad_report
  | Some bytes =>
    if same original bytes then settle same original counts (confirm tt)
    else Reject Bad_report
  end.

Definition complete suites rows original published confirm :=
  match prepare suites rows with
  | Reject reason => Reject reason
  | Accept counts => finish original counts published confirm
  end.

Theorem prepare_iff suites rows counts :
  prepare suites rows = Accept counts <->
  suites <> [] /\ Forall2 (matches describe limit) suites rows /\
  counts = combine suites (map snd rows).
Proof.
  destruct suites as [|s more]; [cbn; intuition discriminate|].
  unfold prepare. rewrite (align_iff same describe limit equality).
  cbn [rev app]. intuition discriminate.
Qed.

Theorem finish_iff original counts published confirm result :
  finish original counts published confirm = Accept result <->
  published = Some original /\ confirm tt = Compared (Some original) /\ result = counts.
Proof.
  unfold finish. destruct published as [bytes|]; [|intuition discriminate].
  destruct (same original bytes) eqn:E.
  - apply equality in E. subst bytes. rewrite (settle_iff same equality). tauto.
  - split; [discriminate|]. intros [H _]. inversion H; subst.
    rewrite (proj2 (equality _ _) eq_refl) in E. discriminate.
Qed.

Theorem agrees_with_review suites rows original confirm :
  complete suites rows original (Some original) confirm =
  review same describe limit suites rows original confirm.
Proof.
  unfold complete, prepare, review. destruct suites; [reflexivity|].
  destruct (align _ _ _ _ _ _); [reflexivity|].
  unfold finish. now rewrite (proj2 (equality _ _) eq_refl).
Qed.

Theorem complete_iff suites rows original published confirm counts :
  complete suites rows original published confirm = Accept counts <->
  published = Some original /\ suites <> [] /\
  Forall2 (matches describe limit) suites rows /\
  counts = combine suites (map snd rows) /\
  confirm tt = Compared (Some original).
Proof.
  unfold complete. destruct (prepare suites rows) as [reason|before] eqn:A.
  - split; [discriminate|]. intros [_ [N [F [E _]]]].
    assert (B : prepare suites rows = Accept counts) by (apply prepare_iff; tauto).
    congruence.
  - apply prepare_iff in A. destruct A as [N [F E]]. subst before.
    rewrite finish_iff. tauto.
Qed.

Theorem changed_publication suites rows original published confirm :
  published <> Some original -> forall counts,
  complete suites rows original published confirm <> Accept counts.
Proof. intros D counts A. apply complete_iff in A. tauto. Qed.

Theorem changed_inputs suites rows original published confirm :
  confirm tt <> Compared (Some original) -> forall counts,
  complete suites rows original published confirm <> Accept counts.
Proof. intros D counts A. apply complete_iff in A. tauto. Qed.

End Decisions.

Theorem transient_replacement :
  finish Nat.eqb 1 [(true, 2)] (Some 2) (fun _ => Compared (Some 1)) = Reject Bad_report /\
  finish Nat.eqb 1 [(true, 2)] (Some 1) (fun _ => Digest_drift) = Reject Different_inputs.
Proof. split; reflexivity. Qed.
End Publication.

Module Refresh.
(** A generation is a sealed set of native bindings with the inventory
    used to choose them. An arm carries the result of checking the
    inventory again after registration. A batch distinguishes proof input
    writes from directory notifications and records binding or roster drift.
    Neither counts writes nor promises a snapshot across files. *)
Inductive notification := Invalidate | Unchanged.

Section Worker.
Context {Generation Failure : Type}.

Inductive event :=
| Armed (fresh : Generation) (confirmed : bool)
| Batch (affected : notification) (drift : bool)
| Lost
| Failed (why : Failure).

Inductive action :=
| Listen (live : Generation) (announce : notification)
| Rebind
| Retry (why : Failure).

Definition decide (current : option Generation) (e : event) :=
  match e with
  | Armed fresh true => Listen fresh Invalidate
  | Batch affected false =>
    match current with
    | Some live => Listen live affected
    | None => Rebind
    end
  | Armed _ false | Batch _ true | Lost => Rebind
  | Failed why => Retry why
  end.

Definition active (a : action) :=
  match a with
  | Listen live _ => Some live
  | Rebind | Retry _ => None
  end.

Definition run (start : option Generation) (trace : list event) :=
  fold_left (fun current e => active (decide current e)) trace start.

Theorem listen_iff current e live notice :
  decide current e = Listen live notice <->
  (e = Armed live true /\ notice = Invalidate) \/
  (current = Some live /\ e = Batch notice false).
Proof.
  destruct current, e; try destruct confirmed; try destruct drift;
    simpl; intuition congruence.
Qed.

Theorem no_invalidation_iff current e live :
  decide current e = Listen live Unchanged <->
  current = Some live /\ e = Batch Unchanged false.
Proof.
  rewrite listen_iff. intuition congruence.
Qed.

Theorem retry_iff current e why :
  decide current e = Retry why <-> e = Failed why.
Proof.
  destruct current, e; try destruct confirmed; try destruct drift;
    simpl; intuition congruence.
Qed.

Theorem rebind_iff current e :
  decide current e = Rebind <->
  (exists fresh, e = Armed fresh false) \/
  (exists affected, e = Batch affected true) \/
  (current = None /\ exists affected, e = Batch affected false) \/ e = Lost.
Proof.
  destruct current, e; try destruct confirmed; try destruct drift; simpl; split.
  all: try solve [intros; discriminate | intros; eauto 8].
  all: intros [[? H]|[[? H]|[[? [? H]]|H]]]; congruence.
Qed.

Definition held e := exists notice, e = Batch notice false.

Lemma run_app start first more :
  run start (first ++ more) = run (run start first) more.
Proof. apply fold_left_app. Qed.

Lemma hold_live live trace :
  Forall held trace -> run (Some live) trace = Some live.
Proof.
  induction 1 as [|e tail [notice E] _ IH]; [reflexivity|].
  subst e. exact IH.
Qed.

Theorem coverage_iff trace live :
  run None trace = Some live <->
  exists prefix suffix,
    trace = prefix ++ Armed live true :: suffix /\ Forall held suffix.
Proof.
  split.
  - induction trace as [|e trace IH] using rev_ind; [discriminate|].
    rewrite run_app. intros E. change (active (decide (run None trace) e) = Some live) in E.
    destruct (decide _ _) as [g notice| |why] eqn:A; try discriminate.
    inversion E; subst g. apply listen_iff in A.
    destruct A as [[-> _]|[H ->]].
    + exists trace, []. split; [reflexivity|constructor].
    + destruct (IH H) as [prefix [suffix [-> F]]].
      exists prefix, (suffix ++ [Batch notice false]).
      split.
      * rewrite <- app_assoc. reflexivity.
      * apply Forall_app. split; [exact F|]. constructor; [eexists; reflexivity|constructor].
  - intros [prefix [suffix [-> F]]]. rewrite run_app. exact (hold_live live suffix F).
Qed.

Theorem unconfirmed_never_live prefix candidate suffix :
  Forall held suffix ->
  run None (prefix ++ Armed candidate false :: suffix) = None.
Proof.
  intros F. rewrite run_app.
  change (run None suffix = None).
  induction F as [|e tail [notice E] _ IH]; [reflexivity|].
  subst e. exact IH.
Qed.

Theorem recovery_invalidates prefix fresh :
  decide (run None prefix) (Armed fresh true) = Listen fresh Invalidate.
Proof. reflexivity. Qed.

End Worker.
End Refresh.

Module Reply.
(** Abstract client freshness. [Fresh] means a current comparison was
    received, even when the comparison itself says STALE or NOT_RUN.
    A ticket pairs the workspace epoch with the request generation.
    Tickets must be distinct while older answers can still arrive. *)
Section Client.
Context {Ticket : Type} (same : Ticket -> Ticket -> bool).
Hypothesis equality : forall x y, same x y = true <-> x = y.

Inductive slot := Idle | Reading (ticket : Ticket) (changed : bool) | Fresh (ticket : Ticket).
Inductive event := Issued (ticket : Ticket) | Invalidated | Answer (ticket : Ticket) (ok : bool).

Definition accepts (pending : option Ticket) (incoming : Ticket) :=
  match pending with
  | Some ticket => same ticket incoming
  | None => false
  end.

Definition outstanding state :=
  match state with
  | Reading ticket _ => Some ticket
  | Idle | Fresh _ => None
  end.

Definition step state e :=
  match e with
  | Issued ticket => Reading ticket false
  | Invalidated =>
    match state with
    | Reading ticket _ => Reading ticket true
    | Idle | Fresh _ => Idle
    end
  | Answer ticket ok =>
    if accepts (outstanding state) ticket then
      match state with
      | Reading _ false => if ok then Fresh ticket else Idle
      | Idle | Reading _ true | Fresh _ => Idle
      end
    else state
  end.

Definition run trace := fold_left step trace Idle.
Definition foreign ticket e :=
  exists other ok, e = Answer other ok /\ ticket <> other.
Definition answer e := exists ticket ok, e = Answer ticket ok.

Theorem accepts_iff pending incoming :
  accepts pending incoming = true <-> pending = Some incoming.
Proof.
  destruct pending; simpl; [rewrite equality; intuition congruence|intuition discriminate].
Qed.

Theorem consumed_once state ticket ok :
  outstanding (step state (Answer ticket ok)) <> Some ticket.
Proof.
  destruct state as [|t changed|]; simpl; try discriminate.
  destruct (same t ticket) eqn:E.
  - destruct changed, ok; discriminate.
  - simpl. intros H. inversion H; subst.
    rewrite (proj2 (equality _ _) eq_refl) in E. discriminate.
Qed.

Theorem repeated_answer state ticket first second :
  step (step state (Answer ticket first)) (Answer ticket second) =
  step state (Answer ticket first).
Proof.
  remember (step state (Answer ticket first)) as after.
  assert (H : outstanding after <> Some ticket) by (subst; apply consumed_once).
  unfold step at 1. destruct (accepts _ _) eqn:E; [apply accepts_iff in E; contradiction|reflexivity].
Qed.

Theorem invalidated_reply state ticket ok :
  step (step state Invalidated) (Answer ticket ok) <> Fresh ticket.
Proof.
  destruct state as [|t changed|]; simpl; try discriminate.
  destruct (same t ticket); discriminate.
Qed.

Lemma run_snoc trace e : run (trace ++ [e]) = step (run trace) e.
Proof. unfold run. rewrite fold_left_app. reflexivity. Qed.

Lemma foreign_keeps ticket tail :
  Forall (foreign ticket) tail ->
  fold_left step tail (Reading ticket false) = Reading ticket false.
Proof.
  induction 1 as [|e rest [other [ok [-> N]]] _ IH]; [reflexivity|].
  simpl. destruct (same ticket other) eqn:E; [apply equality in E; contradiction|exact IH].
Qed.

Theorem waiting_iff trace ticket :
  run trace = Reading ticket false <->
  exists prefix tail, trace = prefix ++ Issued ticket :: tail /\ Forall (foreign ticket) tail.
Proof.
  split.
  - induction trace as [|e trace IH] using rev_ind; [discriminate|].
    rewrite run_snoc. destruct e as [t| |t ok].
    + simpl. intros H. inversion H; subst. exists trace, []. split; [reflexivity|constructor].
    + destruct (run trace); discriminate.
    + destruct (run trace) as [|g changed|g]; simpl; try discriminate.
      destruct (same g t) eqn:E; [destruct changed, ok; discriminate|].
      intros H. inversion H; subst. destruct (IH eq_refl) as [prefix [tail [-> F]]].
      exists prefix, (tail ++ [Answer t ok]). split.
      * rewrite <- app_assoc. reflexivity.
      * apply Forall_app. split; [exact F|]. constructor; [|constructor].
        exists t, ok. split; [reflexivity|]. intros ->.
        rewrite (proj2 (equality _ _) eq_refl) in E. discriminate.
  - intros [prefix [tail [-> F]]]. unfold run. rewrite fold_left_app.
    exact (foreign_keeps ticket tail F).
Qed.

Lemma answers_keep ticket tail :
  Forall answer tail ->
  fold_left step tail (Fresh ticket) = Fresh ticket.
Proof.
  induction 1 as [|e rest [other [ok ->]] _ IH]; [reflexivity|exact IH].
Qed.

Theorem fresh_iff trace ticket :
  run trace = Fresh ticket <->
  exists prefix early late,
    trace = prefix ++ Issued ticket :: early ++ Answer ticket true :: late /\
    Forall (foreign ticket) early /\ Forall answer late.
Proof.
  split.
  - induction trace as [|e trace IH] using rev_ind; [discriminate|].
    rewrite run_snoc. destruct e as [t| |t ok]; [discriminate|destruct (run trace); discriminate|].
    destruct (run trace) as [|g changed|g] eqn:R; simpl; [discriminate| |].
    + destruct (same g t) eqn:E; [|discriminate].
      destruct changed, ok; try discriminate.
      intros H. inversion H; subst. apply equality in E. subst g.
      apply waiting_iff in R. destruct R as [prefix [early [-> F]]].
      exists prefix, early, []. rewrite <- app_assoc. simpl. auto.
    + intros H. destruct (IH H) as [prefix [early [late [-> [F L]]]]].
      exists prefix, early, (late ++ [Answer t ok]). split.
      * rewrite <- app_assoc. simpl. rewrite <- app_assoc. reflexivity.
      * split; [exact F|]. apply Forall_app. split; [exact L|].
        constructor; [exists t, ok; reflexivity|constructor].
  - intros [prefix [early [late [-> [F L]]]]]. unfold run.
    rewrite fold_left_app. simpl. rewrite fold_left_app, (foreign_keeps ticket early F).
    simpl. rewrite (proj2 (equality _ _) eq_refl). exact (answers_keep ticket late L).
Qed.
End Client.
End Reply.
