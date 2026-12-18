(** Progress of repeated failures in one chain.

    A group check's failures in one chain (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3) and a
    Task's rejections that carry flaws (D5) follow one rule:

    - The baseline is the newest counted failure after the last pass.
    - A failure with no baseline is the first.
    - A failure whose items form a proper subset of the baseline's items has
      shrunk.
    - Any other failure has not shrunk.
    - The first and the shrunk failures are counted, and each becomes the
      baseline. A failure that has not shrunk leaves the baseline as it was.
    - When the chain's record did not read, the progress is unread, and the
      failure is not counted.

    Items are compared by [key] alone, and [eqb] is equality of keys. A check
    step is its own key. A flaw's key is its id, so a flaw described in other
    words is the same item, while the baseline still gives the flaws whole.

    A record holds entries. A pass clears the baseline. A counted failure is
    the baseline. Every other entry leaves it: a stopped verdict, an output
    that is no verdict, a failure that did not shrink, a failure whose
    progress is unread. Reading stored rows into entries, in the order they
    were written, and saying that a record did not read, are the caller's. So
    is deciding a failure only from a record that holds every earlier ending of
    the chain, and writing no other ending before this failure's row: two
    failures decided from the same record can both count for the same item. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

Section Progress.

Variable A : Type.
Variable K : Type.
Variable key : A -> K.
Variable eqb : K -> K -> bool.
Hypothesis eqb_spec : forall x y, eqb x y = true <-> x = y.

(** What a failure names. A failure names at least one item. *)
Inductive items : Type :=
| Items (head : A) (tail : list A).

Definition named (failed : items) : list A :=
  match failed with
  | Items head tail => head :: tail
  end.

Definition keys (failed : items) : list K := map key (named failed).

Inductive progress : Type :=
| First
| Shrunk
| Not_shrinking (previous : items)
| Unread.

Inductive entry : Type :=
| Cleared
| Counted (failed : items)
| Uncounted.

(** A chain's record as the caller read it, oldest entry first. A record with
    a row that did not read is [Record_unread]: the missing row may be the
    baseline, or the pass that clears it. *)
Inductive record : Type :=
| Record_unread
| Record_read (history : list entry).

Definition mem (x : K) (l : list K) : bool := existsb (eqb x) l.

Definition subset (l l' : list K) : bool := forallb (fun x => mem x l') l.

Definition proper_subset (l l' : list K) : bool := subset l l' && negb (subset l' l).

(** The progress of a failure over the baseline. *)
Definition classify (base : option items) (failed : items) : progress :=
  match base with
  | None => First
  | Some previous =>
      if proper_subset (keys failed) (keys previous)
      then Shrunk
      else Not_shrinking previous
  end.

Definition next_baseline (base : option items) (e : entry) : option items :=
  match e with
  | Cleared => None
  | Counted failed => Some failed
  | Uncounted => base
  end.

(** The baseline of a chain's entries, oldest entry first. *)
Definition baseline (history : list entry) : option items :=
  fold_left next_baseline history None.

(** The progress of a failure, from the chain's record before it. *)
Definition progress_of (chain : record) (failed : items) : progress :=
  match chain with
  | Record_unread => Unread
  | Record_read history => classify (baseline history) failed
  end.

(** The entry that a failure's row is, once its progress is known. *)
Definition entry_of (failed : items) (p : progress) : entry :=
  match p with
  | First => Counted failed
  | Shrunk => Counted failed
  | Not_shrinking _ => Uncounted
  | Unread => Uncounted
  end.

(** * What the functions decide *)

Lemma mem_spec : forall x l, mem x l = true <-> In x l.
Proof.
  intros x l. unfold mem. rewrite existsb_exists. split.
  - intros [y [Hin Heq]]. apply eqb_spec in Heq. subst y. exact Hin.
  - intros Hin. exists x. split; [exact Hin | apply eqb_spec; reflexivity].
Qed.

Lemma subset_spec : forall l l', subset l l' = true <-> incl l l'.
Proof.
  intros l l'. unfold subset, incl. rewrite forallb_forall. split.
  - intros H x Hin. apply mem_spec. apply H. exact Hin.
  - intros H x Hin. apply mem_spec. apply H. exact Hin.
Qed.

Lemma proper_subset_spec :
  forall l l', proper_subset l l' = true <-> incl l l' /\ ~ incl l' l.
Proof.
  intros l l'. unfold proper_subset.
  destruct (subset l l') eqn:E1; destruct (subset l' l) eqn:E2; simpl.
  - split; [intros H; discriminate H |].
    intros [_ H]. exfalso. apply H. apply subset_spec. exact E2.
  - split; [| intros _; reflexivity]. intros _. split.
    + apply subset_spec. exact E1.
    + intros H. apply subset_spec in H. rewrite H in E2. discriminate E2.
  - split; [intros H; discriminate H |].
    intros [H _]. apply subset_spec in H. rewrite H in E1. discriminate E1.
  - split; [intros H; discriminate H |].
    intros [H _]. apply subset_spec in H. rewrite H in E1. discriminate E1.
Qed.

Theorem unread_iff_the_record_did_not_read :
  forall chain failed, progress_of chain failed = Unread <-> chain = Record_unread.
Proof.
  intros chain failed. destruct chain as [| history]; cbn [progress_of].
  - split; intros _; reflexivity.
  - unfold classify. destruct (baseline history) as [previous |].
    + destruct (proper_subset (keys failed) (keys previous));
        split; intros H; discriminate H.
    + split; intros H; discriminate H.
Qed.

Theorem first_iff_no_baseline :
  forall history failed,
    progress_of (Record_read history) failed = First <-> baseline history = None.
Proof.
  intros history failed. cbn [progress_of]. unfold classify.
  destruct (baseline history) as [previous |].
  - destruct (proper_subset (keys failed) (keys previous));
      split; intros H; discriminate H.
  - split; intros _; reflexivity.
Qed.

Theorem shrunk_iff_proper_subset :
  forall history failed,
    progress_of (Record_read history) failed = Shrunk <->
    exists previous,
      baseline history = Some previous /\
      incl (keys failed) (keys previous) /\ ~ incl (keys previous) (keys failed).
Proof.
  intros history failed. cbn [progress_of]. unfold classify.
  destruct (baseline history) as [previous |].
  - destruct (proper_subset (keys failed) (keys previous)) eqn:E; split; intros H.
    + exists previous. split; [reflexivity | apply proper_subset_spec; exact E].
    + reflexivity.
    + discriminate H.
    + destruct H as [other [Hbase Hsets]]. injection Hbase as Hbase. subst other.
      apply proper_subset_spec in Hsets. rewrite Hsets in E. discriminate E.
  - split; intros H; [discriminate H |].
    destruct H as [previous [Hbase _]]. discriminate Hbase.
Qed.

(** A failure that has not shrunk names the baseline it was compared with. *)
Theorem not_shrinking_names_the_baseline :
  forall history failed previous,
    progress_of (Record_read history) failed = Not_shrinking previous <->
    baseline history = Some previous /\
    ~ (incl (keys failed) (keys previous) /\ ~ incl (keys previous) (keys failed)).
Proof.
  intros history failed previous. cbn [progress_of]. unfold classify.
  destruct (baseline history) as [found |].
  - destruct (proper_subset (keys failed) (keys found)) eqn:E; split; intros H.
    + discriminate H.
    + destruct H as [Hbase Hsets]. injection Hbase as Hbase. subst found.
      exfalso. apply Hsets. apply proper_subset_spec. exact E.
    + injection H as H. subst found. split; [reflexivity |].
      intros Hsets. apply proper_subset_spec in Hsets. rewrite Hsets in E. discriminate E.
    + destruct H as [Hbase _]. injection Hbase as Hbase. subst found. reflexivity.
  - split; intros H; [discriminate H |].
    destruct H as [Hbase _]. discriminate Hbase.
Qed.

(** The order and the repeats of the items do not decide whether a failure
    has shrunk. *)
Theorem shrunk_respects_sets :
  forall previous previous' failed failed',
    (forall x, In x (keys previous) <-> In x (keys previous')) ->
    (forall x, In x (keys failed) <-> In x (keys failed')) ->
    classify (Some previous) failed = Shrunk ->
    classify (Some previous') failed' = Shrunk.
Proof.
  intros previous previous' failed failed' Hprevious Hfailed. unfold classify.
  destruct (proper_subset (keys failed) (keys previous)) eqn:E;
    [| intros H; discriminate H].
  intros _. apply proper_subset_spec in E. destruct E as [Hincl Hnot].
  assert (E' : proper_subset (keys failed') (keys previous') = true).
  { apply proper_subset_spec. split.
    - intros x Hx. apply Hprevious, Hincl, Hfailed, Hx.
    - intros Hback. apply Hnot. intros x Hx. apply Hfailed, Hback, Hprevious, Hx. }
  rewrite E'. reflexivity.
Qed.

(** No failure shrinks a baseline of one item. *)
Theorem one_item_never_shrinks :
  forall x failed, classify (Some (Items x [])) failed = Not_shrinking (Items x []).
Proof.
  intros x [head tail]. unfold classify.
  destruct (proper_subset (keys (Items head tail)) (keys (Items x []))) eqn:E;
    [| reflexivity].
  apply proper_subset_spec in E. destruct E as [Hincl Hnot]. exfalso. apply Hnot.
  assert (Hhead : In (key head) (keys (Items x []))) by (apply Hincl; left; reflexivity).
  destruct Hhead as [Hhead | []].
  intros y Hy. destruct Hy as [Hy | []]. subst y. left. symmetry. exact Hhead.
Qed.

(** * What the record holds *)

Definition counted (p : progress) : bool :=
  match p with
  | First => true
  | Shrunk => true
  | Not_shrinking _ => false
  | Unread => false
  end.

Lemma baseline_snoc :
  forall history e, baseline (history ++ [e]) = next_baseline (baseline history) e.
Proof.
  intros history e. unfold baseline. rewrite fold_left_app. reflexivity.
Qed.

Theorem an_empty_record_has_no_baseline : baseline [] = None.
Proof. reflexivity. Qed.

Theorem a_pass_clears_the_baseline :
  forall history, baseline (history ++ [Cleared]) = None.
Proof. intros history. apply baseline_snoc. Qed.

Theorem an_uncounted_entry_keeps_the_baseline :
  forall history, baseline (history ++ [Uncounted]) = baseline history.
Proof. intros history. apply baseline_snoc. Qed.

Theorem a_counted_failure_becomes_the_baseline :
  forall history failed p,
    counted p = true -> baseline (history ++ [entry_of failed p]) = Some failed.
Proof.
  intros history failed p H. rewrite baseline_snoc.
  destruct p as [| | previous |]; [reflexivity | reflexivity | |]; discriminate H.
Qed.

Theorem an_uncounted_failure_keeps_the_baseline :
  forall history failed p,
    counted p = false -> baseline (history ++ [entry_of failed p]) = baseline history.
Proof.
  intros history failed p H. rewrite baseline_snoc.
  destruct p as [| | previous |]; [| | reflexivity | reflexivity]; discriminate H.
Qed.

(** * The bound *)

(** How one attempt in the chain ended. [Fail_unread] is a failure written
    while the chain's record did not read. [Other] is every ending that is
    neither a pass nor a failure. *)
Inductive outcome : Type :=
| Pass
| Fail (failed : items)
| Fail_unread (failed : items)
| Other.

Definition write (history : list entry) (o : outcome) : list entry :=
  match o with
  | Pass => history ++ [Cleared]
  | Fail failed => history ++ [entry_of failed (progress_of (Record_read history) failed)]
  | Fail_unread failed => history ++ [entry_of failed (progress_of Record_unread failed)]
  | Other => history ++ [Uncounted]
  end.

(** The record once the outcomes are written in order. *)
Definition after (history : list entry) (outcomes : list outcome) : list entry :=
  fold_left write outcomes history.

(** The progress written with each failure. *)
Fixpoint written (history : list entry) (outcomes : list outcome) : list progress :=
  match outcomes with
  | [] => []
  | Pass :: rest => written (write history Pass) rest
  | Fail failed :: rest =>
      progress_of (Record_read history) failed
      :: written (write history (Fail failed)) rest
  | Fail_unread failed :: rest =>
      progress_of Record_unread failed
      :: written (write history (Fail_unread failed)) rest
  | Other :: rest => written (write history Other) rest
  end.

Definition count (ps : list progress) : nat := length (filter counted ps).

Definition not_pass (o : outcome) : Prop :=
  match o with
  | Pass => False
  | Fail _ => True
  | Fail_unread _ => True
  | Other => True
  end.

(** The first failure written while the record read. *)
Fixpoint first_failure (outcomes : list outcome) : option items :=
  match outcomes with
  | [] => None
  | Pass :: rest => first_failure rest
  | Fail failed :: _ => Some failed
  | Fail_unread _ :: rest => first_failure rest
  | Other :: rest => first_failure rest
  end.

Definition key_dec (x y : K) : {x = y} + {x <> y}.
Proof.
  destruct (eqb x y) eqn:E.
  - left. apply eqb_spec. exact E.
  - right. intros H. apply eqb_spec in H. rewrite H in E. discriminate E.
Defined.

(** How many different items a failure names. *)
Definition size (failed : items) : nat := length (nodup key_dec (keys failed)).

Lemma size_at_least_one : forall failed, 1 <= size failed.
Proof.
  intros [head tail]. unfold size.
  assert (H : In (key head) (nodup key_dec (keys (Items head tail)))).
  { apply nodup_In. left. reflexivity. }
  destruct (nodup key_dec (keys (Items head tail))) as [| x xs];
    [destruct H | simpl; lia].
Qed.

Lemma size_within :
  forall failed l, incl (keys failed) l -> size failed <= length l.
Proof.
  intros failed l H. apply NoDup_incl_length.
  - apply NoDup_nodup.
  - intros x Hx. apply H. apply nodup_In in Hx. exact Hx.
Qed.

Lemma size_at_most_named : forall failed, size failed <= length (named failed).
Proof.
  intros failed. rewrite <- (length_map key). apply size_within. apply incl_refl.
Qed.

Lemma a_proper_subset_is_smaller :
  forall failed previous,
    proper_subset (keys failed) (keys previous) = true -> size failed < size previous.
Proof.
  intros failed previous H. apply proper_subset_spec in H. destruct H as [Hincl Hnot].
  assert (Hset : incl (nodup key_dec (keys failed)) (nodup key_dec (keys previous))).
  { intros x Hx. apply nodup_In. apply Hincl. apply nodup_In in Hx. exact Hx. }
  assert (Hle : size failed <= size previous).
  { apply NoDup_incl_length; [apply NoDup_nodup | exact Hset]. }
  destruct (Nat.eq_dec (size failed) (size previous)) as [Heq | Hne]; [| lia].
  exfalso. apply Hnot. intros x Hx.
  assert (Hback : incl (nodup key_dec (keys previous)) (nodup key_dec (keys failed))).
  { apply NoDup_length_incl; [apply NoDup_nodup | | exact Hset].
    unfold size in Heq. lia. }
  apply (nodup_In key_dec). apply Hback. apply nodup_In. exact Hx.
Qed.

Lemma counted_below_size :
  forall outcomes history previous,
    baseline history = Some previous ->
    Forall not_pass outcomes ->
    count (written history outcomes) < size previous.
Proof.
  induction outcomes as [| o rest IH]; intros history previous Hbase Hnp.
  - pose proof (size_at_least_one previous). unfold count. simpl. lia.
  - pose proof (Forall_inv Hnp) as Hno. pose proof (Forall_inv_tail Hnp) as Hrest.
    destruct o as [| failed | failed |]; cbn [written].
    + destruct Hno.
    + destruct (progress_of (Record_read history) failed) as [| | found |] eqn:Hp;
        unfold write; rewrite Hp.
      * apply first_iff_no_baseline in Hp. rewrite Hbase in Hp. discriminate Hp.
      * assert (Hnext : baseline (history ++ [entry_of failed Shrunk]) = Some failed)
          by (apply a_counted_failure_becomes_the_baseline; reflexivity).
        specialize (IH _ _ Hnext Hrest).
        apply shrunk_iff_proper_subset in Hp. destruct Hp as [other [Hother Hsets]].
        rewrite Hbase in Hother. injection Hother as Hother. subst other.
        apply proper_subset_spec in Hsets. apply a_proper_subset_is_smaller in Hsets.
        unfold count in *. cbn [filter counted length]. lia.
      * assert (Hnext :
          baseline (history ++ [entry_of failed (Not_shrinking found)]) = Some previous).
        { rewrite an_uncounted_failure_keeps_the_baseline; [exact Hbase | reflexivity]. }
        specialize (IH _ _ Hnext Hrest).
        unfold count in *. cbn [filter counted]. exact IH.
      * apply unread_iff_the_record_did_not_read in Hp. discriminate Hp.
    + assert (Hnext : baseline (write history (Fail_unread failed)) = Some previous).
      { unfold write. rewrite an_uncounted_failure_keeps_the_baseline;
          [exact Hbase | reflexivity]. }
      specialize (IH _ _ Hnext Hrest).
      unfold count in *. cbn [progress_of filter counted]. exact IH.
    + assert (Hnext : baseline (write history Other) = Some previous).
      { unfold write. rewrite an_uncounted_entry_keeps_the_baseline. exact Hbase. }
      exact (IH _ _ Hnext Hrest).
Qed.

Lemma counted_within_size :
  forall outcomes history,
    baseline history = None ->
    Forall not_pass outcomes ->
    match first_failure outcomes with
    | None => count (written history outcomes) = 0
    | Some first => count (written history outcomes) <= size first
    end.
Proof.
  induction outcomes as [| o rest IH]; intros history Hbase Hnp; [reflexivity |].
  pose proof (Forall_inv Hnp) as Hno. pose proof (Forall_inv_tail Hnp) as Hrest.
  destruct o as [| failed | failed |]; cbn [written first_failure].
  - destruct Hno.
  - assert (Hp : progress_of (Record_read history) failed = First)
      by (apply first_iff_no_baseline; exact Hbase).
    unfold write. rewrite Hp.
    assert (Hnext : baseline (history ++ [entry_of failed First]) = Some failed)
      by (apply a_counted_failure_becomes_the_baseline; reflexivity).
    pose proof (counted_below_size rest _ _ Hnext Hrest) as Hlt.
    unfold count in *. cbn [filter counted length]. lia.
  - assert (Hnext : baseline (write history (Fail_unread failed)) = None).
    { unfold write. rewrite an_uncounted_failure_keeps_the_baseline;
        [exact Hbase | reflexivity]. }
    specialize (IH _ Hnext Hrest). unfold count in *. cbn [progress_of filter counted]. exact IH.
  - assert (Hnext : baseline (write history Other) = None).
    { unfold write. rewrite an_uncounted_entry_keeps_the_baseline. exact Hbase. }
    exact (IH _ Hnext Hrest).
Qed.

(** Take a record with no baseline: no failure has counted since its last
    pass. Until the chain passes, the failures that count are no more than the
    items that the first of them names. *)
Theorem counted_within_first_failure :
  forall history outcomes first,
    baseline history = None ->
    Forall not_pass outcomes ->
    first_failure outcomes = Some first ->
    count (written history outcomes) <= length (named first).
Proof.
  intros history outcomes first Hbase Hnp Hfirst.
  pose proof (counted_within_size outcomes history Hbase Hnp) as H.
  rewrite Hfirst in H. pose proof (size_at_most_named first). lia.
Qed.

(** Take a record with a baseline. Until the chain passes, the failures that
    count are fewer than the items that the baseline names. *)
Theorem counted_below_baseline :
  forall history outcomes previous,
    baseline history = Some previous ->
    Forall not_pass outcomes ->
    count (written history outcomes) < length (named previous).
Proof.
  intros history outcomes previous Hbase Hnp.
  pose proof (counted_below_size outcomes history previous Hbase Hnp).
  pose proof (size_at_most_named previous). lia.
Qed.

Definition within (steps : list K) (o : outcome) : Prop :=
  match o with
  | Pass => True
  | Fail failed => incl (keys failed) steps
  | Fail_unread failed => incl (keys failed) steps
  | Other => True
  end.

Lemma first_failure_within :
  forall outcomes steps first,
    Forall (within steps) outcomes ->
    first_failure outcomes = Some first ->
    incl (keys first) steps.
Proof.
  induction outcomes as [| o rest IH]; intros steps first Hin Hfirst.
  - discriminate Hfirst.
  - pose proof (Forall_inv Hin) as Hio. pose proof (Forall_inv_tail Hin) as Hrest.
    destruct o as [| failed | failed |]; cbn [first_failure] in Hfirst;
      [exact (IH _ _ Hrest Hfirst) | | exact (IH _ _ Hrest Hfirst)
      | exact (IH _ _ Hrest Hfirst)].
    injection Hfirst as Hfirst. subst first. exact Hio.
Qed.

(** D3: a check's failures name steps of its definition. Until the chain
    passes, the failures that count are no more than the definition's steps. *)
Theorem counted_within_definition_steps :
  forall history outcomes steps,
    baseline history = None ->
    Forall not_pass outcomes ->
    Forall (within steps) outcomes ->
    count (written history outcomes) <= length steps.
Proof.
  intros history outcomes steps Hbase Hnp Hin.
  pose proof (counted_within_size outcomes history Hbase Hnp) as H.
  destruct (first_failure outcomes) as [first |] eqn:Hfirst; [| lia].
  pose proof (size_within first steps (first_failure_within _ _ _ Hin Hfirst)). lia.
Qed.

(** * After the bound *)

Lemma written_app :
  forall outcomes more history,
    written history (outcomes ++ more) =
    written history outcomes ++ written (after history outcomes) more.
Proof.
  induction outcomes as [| o rest IH]; intros more history; [reflexivity |].
  destruct o as [| failed | failed |]; cbn [app written]; rewrite IH; reflexivity.
Qed.

Lemma first_failure_app :
  forall outcomes more first,
    first_failure outcomes = Some first -> first_failure (outcomes ++ more) = Some first.
Proof.
  induction outcomes as [| o rest IH]; intros more first H; [discriminate H |].
  destruct o as [| failed | failed |]; cbn [app first_failure] in *;
    [exact (IH _ _ H) | exact H | exact (IH _ _ H) | exact (IH _ _ H)].
Qed.

Lemma an_uncounted_failure_of_a_read_record_has_not_shrunk :
  forall history failed,
    counted (progress_of (Record_read history) failed) = false ->
    exists previous, progress_of (Record_read history) failed = Not_shrinking previous.
Proof.
  intros history failed.
  destruct (progress_of (Record_read history) failed) as [| | previous |] eqn:Hp;
    intros H; [discriminate H | discriminate H | exists previous; reflexivity |].
  apply unread_iff_the_record_did_not_read in Hp. discriminate Hp.
Qed.

Lemma count_with_one_more :
  forall history outcomes failed,
    count (written history (outcomes ++ [Fail failed])) =
    count (written history outcomes) +
    (if counted (progress_of (Record_read (after history outcomes)) failed) then 1 else 0).
Proof.
  intros history outcomes failed. rewrite written_app. unfold count.
  rewrite filter_app, length_app. cbn [written filter].
  destruct (counted (progress_of (Record_read (after history outcomes)) failed)); reflexivity.
Qed.

Lemma a_failure_past_the_bound_has_not_shrunk :
  forall history outcomes more failed bound,
    count (written history outcomes) = bound ->
    count (written history ((outcomes ++ more) ++ [Fail failed])) <= bound ->
    exists previous,
      progress_of (Record_read (after history (outcomes ++ more))) failed =
      Not_shrinking previous.
Proof.
  intros history outcomes more failed bound Hcount Hle.
  apply an_uncounted_failure_of_a_read_record_has_not_shrunk.
  rewrite count_with_one_more, written_app in Hle. unfold count in Hcount, Hle.
  rewrite filter_app, length_app in Hle.
  destruct (counted (progress_of (Record_read (after history (outcomes ++ more))) failed));
    [lia | reflexivity].
Qed.

(** D5: once as many rejections count as the first of them names different
    flaws, no later rejection that names flaws has shrunk. *)
Theorem after_the_first_failures_items_none_has_shrunk :
  forall history outcomes more first failed,
    baseline history = None ->
    Forall not_pass (outcomes ++ more) ->
    first_failure outcomes = Some first ->
    count (written history outcomes) = size first ->
    exists previous,
      progress_of (Record_read (after history (outcomes ++ more))) failed =
      Not_shrinking previous.
Proof.
  intros history outcomes more first failed Hbase Hnp Hfirst Hcount.
  apply (a_failure_past_the_bound_has_not_shrunk _ _ _ _ _ Hcount).
  assert (Hnp' : Forall not_pass ((outcomes ++ more) ++ [Fail failed])).
  { apply Forall_app. split; [exact Hnp | constructor; [exact I | constructor]]. }
  pose proof (counted_within_size _ _ Hbase Hnp') as H.
  rewrite (first_failure_app _ [Fail failed] _ (first_failure_app _ more _ Hfirst)) in H.
  exact H.
Qed.

(** D3: once as many failures count as the definition has steps, no later
    failure has shrunk. *)
Theorem after_the_definitions_steps_none_has_shrunk :
  forall history outcomes more steps failed,
    baseline history = None ->
    Forall not_pass (outcomes ++ more) ->
    Forall (within steps) (outcomes ++ more) ->
    incl (keys failed) steps ->
    count (written history outcomes) = length steps ->
    exists previous,
      progress_of (Record_read (after history (outcomes ++ more))) failed =
      Not_shrinking previous.
Proof.
  intros history outcomes more steps failed Hbase Hnp Hin Hfailed Hcount.
  apply (a_failure_past_the_bound_has_not_shrunk _ _ _ _ _ Hcount).
  apply counted_within_definition_steps; [exact Hbase | |];
    (apply Forall_app; split; [assumption | constructor; [| constructor]]);
    [exact I | exact Hfailed].
Qed.

End Progress.
