(** Keeper turn log and the Librarian's reader. A point is a unit
    boundary. A later Opened witnesses the head without consuming it.
    That witness is valid until the next Reset. *)
From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Definition witness := option (bool * nat).
Definition replacement (same_trace : bool) point (opening : witness) through :=
  negb same_trace || (through <? point) ||
  match opening with
  | Some (same,baseline) => negb same || (through <? baseline)
  | None => false
  end.

Definition named_below same_trace point opening through :=
  if replacement same_trace point opening through then 0 else point.

Definition split_at reset start baseline through :=
  if reset : bool then through else Nat.max start (Nat.min baseline through).

Theorem same_history trace point opening n :
  replacement trace point opening n = false <->
  trace = true /\ point <= n /\
  match opening with Some (same,b) => same = true /\ b <= n | None => True end.
Proof.
  unfold replacement. destruct opening as [[same b]|];
    rewrite !orb_false_iff, !negb_false_iff, !Nat.ltb_ge; tauto.
Qed.

Theorem unseen_shrink p b n :
  p <= n < b ->
  replacement true p None n = false /\
  replacement true p (Some (true,b)) n = true /\
  named_below true p (Some (true,b)) n = 0.
Proof.
  intro L. assert (E : replacement true p (Some (true,b)) n = true).
  { rewrite <- not_false_iff_true, same_history. lia. }
  unfold named_below. rewrite E, same_history. intuition lia.
Qed.

Theorem reset_discards_opening same point b n :
  point <= n ->
  named_below true point None n = point /\
  (same = false \/ n < b -> replacement true point (Some (same,b)) n = true).
Proof.
  intro H. split.
  - unfold named_below. rewrite (proj2 (same_history true point None n) (conj eq_refl (conj H I))).
    reflexivity.
  - rewrite <- not_false_iff_true, same_history. intuition (congruence || lia).
Qed.

Theorem protect_new_head t p o n :
  replacement t p o n = true -> named_below t p o n = 0.
Proof. intro E. unfold named_below. now rewrite E. Qed.

Theorem writable_prefix t p o n :
  named_below t p o n <= n.
Proof.
  unfold named_below. destruct (replacement t p o n) eqn:E; [lia|].
  apply same_history in E. lia.
Qed.

Theorem named_stable t p o n :
  replacement t p o n = false ->
  named_below t p o n = p /\ t = true /\ p <= n.
Proof. intro H. unfold named_below. rewrite H. apply same_history in H. tauto. Qed.

Theorem no_second_gap n :
  replacement true 0 None n = false.
Proof. rewrite same_history. auto with arith. Qed.

Theorem split_bounds reset p b n :
  p <= n -> p <= split_at reset p b n <= n.
Proof. intro H. unfold split_at. destruct reset; lia. Qed.

Theorem reset_owns_nothing p b n :
  split_at true p b n = n.
Proof. reflexivity. Qed.

(** Each index of the unit is in exactly one slice. The messages
    closed at admission stop strictly before the baseline. Open messages
    at admission can belong to the admitted turn if the save closes them. *)
Theorem own_exact reset p b n i :
  p <= i < n ->
  (split_at reset p b n <= i <-> reset = false /\ b <= i).
Proof. intro I. unfold split_at. destruct reset; intuition (discriminate || lia). Qed.

Theorem closed_before_excluded reset p b n i :
  i < b -> ~(split_at reset p b n <= i < n).
Proof. intros H. unfold split_at. destruct reset; lia. Qed.

Theorem held_included p b n i :
  p <= b -> b <= i < n -> split_at false p b n <= i.
Proof. unfold split_at. lia. Qed.

Theorem partition_exact reset p b n i :
  p <= n ->
  ((p <= i < n) <-> (p <= i < split_at reset p b n) \/ (split_at reset p b n <= i < n)) /\
  ~ (p <= i < split_at reset p b n /\ split_at reset p b n <= i < n).
Proof. intro H. pose proof (split_bounds reset b H). lia. Qed.

Theorem monotone_no_reset same point b n :
  replacement same point (Some (true,b)) n = false ->
  b <= n /\ point <= split_at false point b n <= n.
Proof. rewrite same_history. unfold split_at. lia. Qed.

(** One automaton for validation and writing. The open offset is the
    identity of an Opened within this append-only log incarnation. *)
Inductive phase :=
| Blank
| Between
| In_turn (opened : nat) (reset : bool).

Inductive row :=
| Start
| Admission (at_byte : nat)
| End_turn (turn : nat) (has_own : bool)
| Reset.

Inductive fault :=
| Missing_start
| Duplicate_start
| Duplicate_open (opened : nat)
| Missing_open
| Wrong_turn (opened closed : nat)
| Claim_after_reset (opened : nat).

Definition advance (p : phase) (r : row) : phase + fault :=
  match p,r with
  | Blank,Start => inl Between
  | Blank,_ => inr Missing_start
  | _,Start => inr Duplicate_start
  | Between,Admission k => inl (In_turn k false)
  | In_turn k _,Admission _ => inr (Duplicate_open k)
  | Between,End_turn _ _ => inr Missing_open
  | In_turn k reset,End_turn j own =>
      if k =? j then
        if reset && own then inr (Claim_after_reset k) else inl Between
      else inr (Wrong_turn k j)
  | Between,Reset => inl Between
  | In_turn k _,Reset => inl (In_turn k true)
  end.

Inductive legal : phase -> row -> phase -> Prop :=
| Begin_log : legal Blank Start Between
| Admit_turn : forall k, legal Between (Admission k) (In_turn k false)
| Close_turn : forall k reset own,
    (reset = true -> own = false) ->
    legal (In_turn k reset) (End_turn k own) Between
| Reset_closed : legal Between Reset Between
| Reset_open : forall k reset, legal (In_turn k reset) Reset (In_turn k true).

Theorem order_exact p r p' :
  advance p r = inl p' <-> legal p r p'.
Proof.
  split.
  - destruct p as [| |k b], r as [|j|j o|]; cbn; try discriminate;
      try (intros E; inversion E; constructor).
    destruct (k =? j) eqn:E; [apply Nat.eqb_eq in E; subst|discriminate].
    destruct b,o; intro H; inversion H; constructor; intuition discriminate.
  - intro H. destruct H; cbn; try reflexivity.
    rewrite Nat.eqb_refl. destruct reset,own; simpl; intuition discriminate.
Qed.

Theorem rejection_exact p r :
  (exists f, advance p r = inr f) <-> ~exists q, legal p r q.
Proof.
  split.
  - intros [f E] [q L]. apply order_exact in L. congruence.
  - destruct (advance p r) as [q|f] eqn:E; [|eauto].
    intro H. exfalso. apply H. exists q. now apply order_exact.
Qed.

Inductive writes : phase -> list row -> phase -> Prop :=
| Kept : forall p, writes p [] p
| Appended : forall p r q rs f,
    legal p r q -> writes q rs f -> writes p (r::rs) f.

Theorem every_prefix p rs tail q :
  writes p (rs ++ tail) q ->
  exists m, writes p rs m /\ writes m tail q.
Proof.
  revert p. induction rs as [|r rs IH]; cbn; intros p H.
  - exists p. split; [constructor|assumption].
  - inversion H; subst. destruct (IH _ H5) as [m [M E]].
    exists m. split; [econstructor; eauto|exact E].
Qed.

Theorem only_written_order p rs q tail f :
  writes p rs q -> writes q tail f -> writes p (rs ++ tail) f.
Proof. intros H T. induction H; cbn; [exact T|econstructor; eauto]. Qed.

Theorem no_open_lost k b rs q :
  writes (In_turn k b) rs q ->
  (forall own, ~ In (End_turn k own) rs) ->
  exists b', q = In_turn k b'.
Proof.
  revert b. induction rs as [|r rs IH]; intros b H N; inversion H; subst; [eauto|].
  match goal with H : legal _ _ _ |- _ => inversion H; subst end.
  - exfalso. eapply N. now left.
  - eapply IH; [eassumption|]. intros o I. apply (N o). now right.
Qed.

(** The writer decides on the tail of the file, without manufacturing
    opening offsets. A finish carries the receipt of the actual append.
    Materializing rows and offsets is left to the storage adapter. *)
Inductive file (T : Type) :=
| Empty
| Written (pending : option T).
Arguments Empty {T}.
Arguments Written {T} _.

Inductive event (Entry Change Outcome : Type) :=
| Admit (e : Entry)
| Finish (admitted : option nat) (reason : Outcome)
| Process_start
| Announce (c : Change).
Arguments Admit {Entry Change Outcome} _.
Arguments Finish {Entry Change Outcome} _ _.
Arguments Process_start {Entry Change Outcome}.
Arguments Announce {Entry Change Outcome} _.

Inductive instruction (T Entry Change Outcome : Type) :=
| Begin
| Gap
| Open (e : Entry)
| Close (pending : T) (reason : Outcome)
| Announced (c : Change).
Arguments Begin {T Entry Change Outcome}.
Arguments Gap {T Entry Change Outcome}.
Arguments Open {T Entry Change Outcome} _.
Arguments Close {T Entry Change Outcome} _ _.
Arguments Announced {T Entry Change Outcome} _.

Definition empty_file {T} (log : file T) :=
  match log with Empty => true | Written _ => false end.

Section Schedule.
Context {T Entry Change Outcome : Type}.
Variable offset : T -> nat.
Variables missing exited : Outcome.

Definition schedule (log : file T) (replaced : bool)
    (act : event Entry Change Outcome) : list (instruction T Entry Change Outcome) :=
  let pre := if replaced then [Gap] else [] in
  match log,act with
  | Empty,Admit e => [Begin; Open e]
  | Empty,Process_start => [Begin]
  | Empty,Announce c => [Begin; Announced c]
  | Written None,Admit e => pre ++ [Open e]
  | Written (Some t),Admit e => pre ++ [Close t missing; Open e]
  | Written (Some t),Finish (Some k) why =>
      if offset t =? k then pre ++ [Close t why] else []
  | Written (Some t),Process_start => pre ++ [Close t exited]
  | Written _,Announce c => pre ++ [Announced c]
  | _,_ => []
  end.

Variable retired : T -> bool.
Variable byte : nat.
Variable names_own : T -> bool.

Definition phase_of (log : file T) :=
  match log with
  | Empty => Blank
  | Written None => Between
  | Written (Some t) => In_turn (offset t) (retired t)
  end.

Definition row_of (gap : bool) (i : instruction T Entry Change Outcome) :=
  match i with
  | Begin => Start
  | Gap | Announced _ => Reset
  | Open _ => Admission byte
  | Close t _ => End_turn (offset t) (negb (gap || retired t) && names_own t)
  end.

Definition output log gap act :=
  map (row_of gap) (schedule log gap act).

Theorem schedule_valid log gap act :
  exists final, writes (phase_of log) (output log gap act) final.
Proof.
  destruct log as [|[t|]], act as [a|[k|] why| |c], gap;
    unfold output; cbn;
    try destruct (offset t =? k); cbn;
    eexists; repeat (eapply Appended; [constructor|]); try constructor;
    try (intros E; rewrite E; reflexivity).
Qed.

Theorem interrupted_append log gap act prefix rest :
  output log gap act = prefix ++ rest ->
  exists here, writes (phase_of log) prefix here.
Proof.
  intro H. destruct (schedule_valid log gap act) as [final W]. rewrite H in W.
  destruct (every_prefix _ _ W) as [m [M _]]. eauto.
Qed.

Theorem opened_is_last log gap (e : Entry) :
  exists front, schedule log gap (Admit e) = front ++ [Open e].
Proof.
  destruct log as [|[t|]],gap; cbn.
  all: repeat match goal with
       | |- exists _, ?x :: ?y :: ?z :: [] = _ => exists [x;y]
       | |- exists _, ?x :: ?y :: [] = _ => exists [x]
       | |- exists _, ?x :: [] = _ => exists []
       end; reflexivity.
Qed.

Theorem only_recorded_finish log gap receipt why :
  schedule log gap (Finish receipt why) <> [] <->
    exists t, log = Written (Some t) /\ receipt = Some (offset t).
Proof.
  destruct log as [|[t|]], receipt as [k|]; cbn;
    try (split; [congruence|intros [? [? ?]]; congruence]).
  destruct (offset t =? k) eqn:E.
  - apply Nat.eqb_eq in E. subst. split; [eauto|destruct gap; discriminate].
  - apply Nat.eqb_neq in E. split; [congruence|].
    intros [u [A B]]. inversion A; subst. congruence.
Qed.

Theorem recovery_closes_open t gap :
  schedule (Written (Some t)) gap Process_start =
    (if gap then [Gap] else []) ++ [Close t exited].
Proof. reflexivity. Qed.

Theorem admit_after_crash t gap e :
  schedule (Written (Some t)) gap (Admit e) =
    (if gap then [Gap] else []) ++ [Close t missing; Open e].
Proof. reflexivity. Qed.

Theorem reset_keeps_open t gap c :
  writes (phase_of (Written (Some t))) (output (Written (Some t)) gap (Announce c))
    (In_turn (offset t) true).
Proof.
  destruct gap; unfold output; cbn;
    repeat (eapply Appended; [constructor|]); constructor.
Qed.

Theorem gap_precedes_write pending act :
  schedule (Written pending) true act <> [] ->
  schedule (Written pending) true act = Gap :: schedule (Written pending) false act.
Proof.
  destruct pending as [t|], act as [e|[k|] why| |c]; cbn;
    try destruct (offset t =? k); congruence.
Qed.

Theorem store_start_safe log :
  let lines := if empty_file log then [Start] else [] in
  writes (phase_of log) lines (if empty_file log then Between else phase_of log).
Proof. destruct log; cbn; [eapply Appended; constructor|constructor]. Qed.

End Schedule.

(** Independent projection reconstructed by the tail reader. It notices
    the newest Opened or Closed, and any Reset since that Opened. *)
Definition observe p r :=
  match r with
  | Start | End_turn _ _ => Between
  | Admission k => In_turn k false
  | Reset => match p with In_turn k _ => In_turn k true | _ => p end
  end.

Theorem read_back p rs q :
  writes p rs q -> fold_left observe rs p = q.
Proof.
  intro W. induction W; cbn; [reflexivity|].
  destruct H; exact IHW.
Qed.

Theorem unique_readback p rs q f :
  writes p rs q -> writes p rs f -> q = f.
Proof. intros W V. rewrite <- (read_back W). exact (read_back V). Qed.

(** A planned append either lands, loses a suffix (including the
    entire append), or is retried against a newly observed tail. *)
Section History.
Context {T Entry Change Outcome : Type}.
Variable offset : T -> nat.
Variables missing exited : Outcome.
Variable retired : T -> bool.

Inductive installed : list row -> Prop :=
| No_file : installed []
| Append_prefix : forall rs log gap (act : event Entry Change Outcome) byte own front lost,
    installed rs ->
    fold_left observe rs Blank = phase_of offset retired log ->
    output offset missing exited retired byte own log gap act = front ++ lost ->
    installed (rs ++ front)
| Initialize_store : forall rs, installed rs ->
    fold_left observe rs Blank = Blank ->
    installed (rs ++ [Start]).

Theorem written_order rs :
  installed rs -> writes Blank rs (fold_left observe rs Blank).
Proof.
  intro I. induction I.
  - constructor.
  - rewrite H in IHI.
    destruct (interrupted_append offset missing exited retired byte own log gap act front lost H0)
      as [q P].
    rewrite fold_left_app, H, (read_back P).
    exact (only_written_order IHI P).
  - rewrite H in IHI. rewrite fold_left_app, H. eapply only_written_order.
    + exact IHI.
    + eapply Appended; constructor.
Qed.

Theorem order_at_every_cut front rest :
  installed (front ++ rest) ->
  writes Blank front (fold_left observe front Blank).
Proof.
  intro H. destruct (every_prefix _ _ (written_order H)) as [m [P _]].
  now rewrite (read_back P).
Qed.
End History.

(** Counts in a referenced segment can be untrusted even when the
    history header on disk has already passed its own overflow check. *)
Definition predecessor first width previous :=
  if (0 <? width) && (width <=? first) && Bool.eqb (width <? first) previous
  then Some (first - width) else None.

Theorem predecessor_exact first n previous k :
  predecessor first n previous = Some k <->
  0 < n /\ first = k + n /\ (previous = true <-> 0 < k).
Proof.
  unfold predecessor. destruct (_ && _) eqn:G.
  - rewrite !andb_true_iff, Nat.ltb_lt, Nat.leb_le, Bool.eqb_true_iff in G.
    destruct G as [[N L] <-]. rewrite Nat.ltb_lt.
    split; [intros H; inversion H; lia|intros _H; f_equal; lia].
  - split; [discriminate|intros [N [F P]]].
    assert (E : (n <? first) = previous).
    { apply Bool.eq_true_iff_eq. rewrite Nat.ltb_lt, P. lia. }
    rewrite E, Bool.eqb_reflx, andb_true_r in G.
    rewrite andb_false_iff,Nat.ltb_ge,Nat.leb_gt in G. lia.
Qed.

Theorem load_decreases first n prev k :
  predecessor first n prev = Some k -> k < first.
Proof. rewrite predecessor_exact. lia. Qed.

Section Bundles.
Context {T : Type}.
Variable size : T -> nat.

Fixpoint total (xs : list T) :=
  match xs with
  | [] => 0
  | x :: rest => size x + total rest
  end.

Fixpoint count (limit base : nat) (xs : list T) :=
  match xs with
  | [] => Some base
  | x::rest =>
      let n := size x in
      if (0 <? n) && (n <=? limit - base)
      then count limit (base + n) rest
      else None
  end.

Theorem bounded_count limit base xs last :
  base <= limit ->
  (count limit base xs = Some last <->
   Forall (fun x => 0 < size x) xs /\ last = base + total xs /\ last <= limit).
Proof.
  revert base. induction xs as [|x xs IH]; cbn [total count]; intros base B.
  - split; [intros H; inversion H; subst; repeat split; try constructor; lia|].
    intros [_ [-> _]]. now rewrite Nat.add_0_r.
  - rewrite Forall_cons_iff.
    destruct ((0 <? size x) && (size x <=? limit - base)) eqn:G.
    + rewrite andb_true_iff, Nat.ltb_lt, Nat.leb_le in G. rewrite IH by lia.
      intuition lia.
    + rewrite andb_false_iff, Nat.ltb_ge, Nat.leb_gt in G.
      split; [discriminate|lia].
Qed.

Theorem count_failed limit base xs :
  base <= limit ->
  count limit base xs = None <->
  (exists x, In x xs /\ size x = 0) \/ limit < base + total xs.
Proof.
  intro B. destruct (count limit base xs) as [n|] eqn:E.
  - apply bounded_count in E; [|assumption]. rewrite Forall_forall in E.
    split; [discriminate|intros [[x [I Z]]|L]; [specialize (proj1 E x I)|]; lia].
  - split; [intros _|trivial]. destruct (le_lt_dec (base + total xs) limit); [|auto].
    destruct (in_dec Nat.eq_dec 0 (map size xs)) as [Y|N].
    + rewrite in_map_iff in Y. destruct Y as [x [Z I]]. left. now exists x.
    + assert (A : Forall (fun x => 0 < size x) xs).
      { rewrite Forall_forall. intros x H. destruct (size x) eqn:Z; [|lia].
        exfalso. apply N. rewrite <- Z. now apply in_map. }
      assert (C : count limit base xs = Some (base + total xs)).
      { apply bounded_count; auto. }
      congruence.
Qed.

Theorem total_app front back :
  total (front ++ back) = total front + total back.
Proof. induction front; cbn; lia. Qed.

Theorem prepend_same_end limit first earlier turns previous k n :
  count limit 0 earlier = Some n ->
  predecessor first n previous = Some k ->
  k + total (earlier ++ turns) = first + total turns /\ k < first.
Proof.
  intros N P. apply bounded_count in N; [|lia].
  apply predecessor_exact in P. rewrite total_app. lia.
Qed.

Context {Piece : Type}.
Variable make : T -> nat -> nat -> Piece.

(** Materialize each intersection once. Both indices are relative to
    the next bundle; subtractions saturate at zero. *)
Fixpoint collect (xs : list T) lo hi (acc : list Piece) :=
  match xs with
  | [] => acc
  | x::rest =>
    let n := size x in
    let end_at := Nat.min n hi in
    let acc' := if lo <? end_at then make x lo (end_at - lo) :: acc else acc in
    collect rest (lo - n) (hi - n) acc'
  end.

Definition slices xs lo hi := rev (collect xs lo hi []).

Context {Message : Type}.
Variable contents : T -> list Message.
Variable decode : Piece -> list Message.
Hypothesis length_ok : forall x, length (contents x) = size x.
Hypothesis faithful : forall x lo n,
  0 < n -> lo + n <= size x ->
  decode (make x lo n) = firstn n (skipn lo (contents x)).

Definition excerpt (xs : list Message) lo hi := skipn lo (firstn hi xs).

Lemma excerpt_app x xs lo hi :
  excerpt (contents x ++ xs) lo hi =
  excerpt (contents x) lo hi ++ excerpt xs (lo - size x) (hi - size x).
Proof.
  unfold excerpt. rewrite firstn_app,skipn_app,length_firstn,length_ok.
  destruct (le_dec (size x) hi).
  - now rewrite Nat.min_r by lia.
  - replace (hi - size x) with 0 by lia. now rewrite !firstn_O,!skipn_nil.
Qed.

Lemma within_bundle x lo hi :
  excerpt (contents x) lo hi =
  if lo <? Nat.min (size x) hi
  then decode (make x lo (Nat.min (size x) hi - lo))
  else [].
Proof.
  unfold excerpt. destruct (lo <? Nat.min (size x) hi) eqn:E.
  - apply Nat.ltb_lt in E. rewrite faithful by lia.
    replace (firstn (Nat.min (size x) hi - lo) (skipn lo (contents x))) with
      (skipn lo (firstn (Nat.min (size x) hi) (contents x))) by apply skipn_firstn_comm.
    destruct (le_dec hi (size x)).
    + now rewrite Nat.min_r by lia.
    + rewrite Nat.min_l by lia. rewrite !firstn_all2 by (rewrite length_ok; lia). reflexivity.
  - apply Nat.ltb_ge in E. apply skipn_all2. rewrite length_firstn,length_ok. lia.
Qed.

Lemma collect_exposes xs lo hi acc :
  flat_map decode (rev (collect xs lo hi acc)) =
  flat_map decode (rev acc) ++ excerpt (flat_map contents xs) lo hi.
Proof.
  revert lo hi acc. induction xs as [|x xs IH]; intros lo hi acc.
  - cbn. unfold excerpt. now rewrite firstn_nil,skipn_nil,app_nil_r.
  - cbn [collect flat_map]. rewrite IH,excerpt_app,within_bundle.
    destruct (lo <? Nat.min (size x) hi).
    + cbn [rev]. rewrite flat_map_app. cbn. now rewrite app_nil_r,app_assoc.
    + reflexivity.
Qed.

Theorem exact_slices xs lo hi :
  flat_map decode (slices xs lo hi) =
  firstn (hi - lo) (skipn lo (flat_map contents xs)).
Proof.
  unfold slices. rewrite collect_exposes. apply skipn_firstn_comm.
Qed.

Theorem contents_count xs :
  length (flat_map contents xs) = total xs.
Proof. induction xs; cbn; [reflexivity|]. now rewrite length_app,length_ok,IHxs. Qed.

Theorem count_sliced xs lo hi :
  hi <= total xs ->
  length (flat_map decode (slices xs lo hi)) = hi - lo.
Proof.
  intro H. rewrite exact_slices,length_firstn,length_skipn,contents_count. lia.
Qed.

Theorem split_same_run xs lo mid hi :
  lo <= mid <= hi ->
  flat_map decode (slices xs lo mid ++ slices xs mid hi) =
  flat_map decode (slices xs lo hi).
Proof.
  intro B. rewrite flat_map_app,!exact_slices.
  replace (skipn mid (flat_map contents xs)) with
    (skipn (mid - lo) (skipn lo (flat_map contents xs)))
    by (rewrite skipn_skipn; f_equal; lia).
  rewrite (firstn_skipn_comm (hi - mid) (mid - lo)).
  replace (mid - lo + (hi - mid)) with (hi - lo) by lia.
  pose proof (firstn_skipn (mid - lo)
    (firstn (hi - lo) (skipn lo (flat_map contents xs)))) as E.
  rewrite firstn_firstn, Nat.min_l in E by lia. exact E.
Qed.

Theorem folded_same_messages xs ys lo hi :
  flat_map contents xs = flat_map contents ys ->
  flat_map decode (slices xs lo hi) = flat_map decode (slices ys lo hi).
Proof. intros E. now rewrite !exact_slices, E. Qed.

Definition valid_in (xs : list T) (piece : Piece) :=
  exists x lo n, In x xs /\ piece = make x lo n /\ 0 < n /\ lo + n <= size x.

Lemma collect_origin xs lo hi acc piece :
  In piece (collect xs lo hi acc) -> In piece acc \/ valid_in xs piece.
Proof.
  revert lo hi acc. induction xs as [|x xs IH]; intros lo hi acc I; [now left|].
  cbn [collect] in I. apply IH in I. destruct I as [I | [y [a [n [Y P]]]]].
  - destruct (lo <? Nat.min (size x) hi) eqn:E; [|auto].
    destruct I as [<-|I]; [|auto]. apply Nat.ltb_lt in E.
    right. exists x,lo,(Nat.min (size x) hi - lo). repeat split; [now left|lia|lia].
  - right. exists y,a,n. split; [now right|exact P].
Qed.

Theorem slice_origin xs lo hi piece :
  In piece (slices xs lo hi) -> valid_in xs piece.
Proof.
  unfold slices. rewrite <- in_rev. intro I. apply collect_origin in I. now destruct I.
Qed.

Theorem after_segment_loaded first prior xs lo hi :
  total prior <= first -> first <= lo <= hi ->
  flat_map decode (slices (prior ++ xs) (lo - (first - total prior)) (hi - (first - total prior))) =
  flat_map decode (slices xs (lo - first) (hi - first)).
Proof.
  intros P I. rewrite !exact_slices, flat_map_app, skipn_app, contents_count,
    skipn_all2 by (rewrite contents_count; lia).
  rewrite app_nil_l. f_equal; [lia|f_equal; lia].
Qed.
End Bundles.

(** A reset is ordered against the installed checkpoint. Plans and
    writes are data; the OCaml interpreter runs only the next effect.
    A successful closing save invalidates both the plan and its write. *)
Inductive requirement (Job : Type) :=
| Unchanged
| Remove (job : Job)
| Shrink (job : Job).
Arguments Unchanged {Job}.
Arguments Remove {Job} _.
Arguments Shrink {Job} _.

Inductive directive (Plan Job : Type) :=
| Recheck
| Seal (p : Plan) (job : Job)
| Write_line (p : Plan) (job : Job)
| Install (p : Plan).
Arguments Recheck {Plan Job}.
Arguments Seal {Plan Job} _ _.
Arguments Write_line {Plan Job} _ _.
Arguments Install {Plan Job} _.

Section Changes.
Context {P J : Type}.

Definition prepare_change (closed : bool) (p : P) (r : requirement J) : directive P J :=
  match r with
  | Unchanged => Install p
  | Remove job => Write_line p job
  | Shrink job => if closed then Write_line p job else Seal p job
  end.

Definition sealed (p : P) (job : J) (saved : bool) : directive P J :=
  if saved then Recheck else Write_line p job.

Inductive action :=
| Prepared (p : P) (r : requirement J)
| No_open
| Closed_open
| Recorded (job : J).

Inductive valid : list action -> directive P J -> Prop :=
| Planned : forall p r, valid [Prepared p r] (prepare_change false p r)
| Nothing_open : forall log p j,
    valid log (Seal p j) -> valid (No_open :: log) (sealed p j false)
| Saved : forall log p j,
    valid log (Seal p j) -> valid (Closed_open :: log) Recheck
| New_plan : forall log p r,
    valid log Recheck -> valid (Prepared p r :: log) (prepare_change true p r)
| Appended_change : forall log p j,
    valid log (Write_line p j) -> valid (Recorded j :: log) (Install p).

Theorem must_close log p j :
  valid log (Seal p j) -> log = [Prepared p (Shrink j)].
Proof.
  intro H. inversion H; subst; try (destruct r; cbn in *; congruence).
Qed.

Theorem seal_once log :
  valid log Recheck ->
  exists p j, log = [Closed_open;Prepared p (Shrink j)].
Proof.
  intro H. inversion H; subst; try (destruct r; discriminate).
  match goal with H : valid _ (Seal _ _) |- _ => apply must_close in H; subst end.
  eauto.
Qed.

Definition recent log p r :=
  log = [Prepared p r] \/
  exists old j, log = [Prepared p r;Closed_open;Prepared old (Shrink j)].

Theorem before_write log p j :
  valid log (Write_line p j) ->
  recent log p (Remove j) \/
  log = [No_open;Prepared p (Shrink j)] \/
  exists old k, log = [Prepared p (Shrink j);Closed_open;Prepared old (Shrink k)].
Proof.
  intro H. inversion H; subst.
  - destruct r; cbn in *; try discriminate. left. unfold recent. left. congruence.
  - match goal with H : valid _ (Seal _ _) |- _ => apply must_close in H; subst end.
    cbn in *. right. left. congruence.
  - match goal with H : valid _ Recheck |- _ =>
      destruct (seal_once H) as [old [k ->]] end.
    destruct r; cbn in *; try discriminate.
    + left. right. exists old,k. congruence.
    + right. right. exists old,k. congruence.
Qed.

Theorem line_first log p :
  valid log (Install p) ->
  recent log p Unchanged \/
  exists j tail, log = Recorded j :: tail /\ valid tail (Write_line p j).
Proof.
  intro H. inversion H; subst.
  - destruct r; cbn in *; try discriminate. left. left. congruence.
  - match goal with H : valid _ Recheck |- _ =>
      destruct (seal_once H) as [old [k ->]] end.
    destruct r; cbn in *; try discriminate. left. right. exists old,k. congruence.
  - right. eauto.
Qed.

Theorem required_receipt log p :
  valid log (Install p) ->
  ~ recent log p Unchanged ->
  exists j tail, log = Recorded j :: tail /\
    (recent tail p (Remove j) \/
     tail = [No_open;Prepared p (Shrink j)] \/
     exists old k, tail = [Prepared p (Shrink j);Closed_open;Prepared old (Shrink k)]).
Proof.
  intros H N. destruct (line_first H) as [X|[j [tail [A W]]]]; [contradiction|].
  exists j,tail. split; [exact A|now apply before_write].
Qed.

Theorem discard_stays_discard (p : P) (job : J) closed :
  prepare_change closed p (Remove job) = Write_line p job.
Proof. reflexivity. Qed.

Theorem saved_rereads (p : P) job :
  sealed p job true = Recheck /\
  forall fresh fresh_job,
    prepare_change true fresh (Shrink fresh_job) = Write_line fresh fresh_job.
Proof. split; reflexivity. Qed.
End Changes.

(** An ordinary purge may only rewrite a prefix that the turn log no
    longer reads from this head. For a shrinking repair the Reset must
    instead cover the old head before any rewrite can be installed. *)
Definition recovering dropped := 0 <? dropped.

Definition rewrite_below kept dropped named :=
  if recovering dropped then kept
  else match named with
    | None => kept
    | Some n => if (0 <? n) && (n <=? kept) then n else 0
    end.

Theorem no_rewrite_past_point kept n :
  rewrite_below kept 0 (Some n) <= n /\
  rewrite_below kept 0 (Some n) <= kept.
Proof.
  unfold rewrite_below. change (recovering 0) with false.
  destruct ((0 <? n) && (n <=? kept)) eqn:E; [apply andb_true_iff in E|]; cbn;
    try rewrite Nat.leb_le in E; lia.
Qed.

Theorem named_only kept n :
  n <= kept -> rewrite_below kept 0 (Some n) = n.
Proof.
  intro H. unfold rewrite_below. change (recovering 0) with false.
  rewrite (proj2 (Nat.leb_le n kept) H). destruct n; reflexivity.
Qed.

Theorem misplaced_count kept n :
  kept < n -> rewrite_below kept 0 (Some n) = 0.
Proof.
  intro H. unfold rewrite_below. change (recovering 0) with false.
  rewrite (proj2 (Nat.leb_gt n kept) H), andb_false_r. reflexivity.
Qed.

Theorem enlarged_purge_records_loss kept dropped n i :
  n <= i < rewrite_below kept dropped (Some n) ->
  recovering dropped = true /\ 0 < dropped.
Proof.
  unfold rewrite_below,recovering. destruct (0 <? dropped) eqn:E.
  - rewrite Nat.ltb_lt in E. auto.
  - destruct (_ && _); lia.
Qed.

Theorem protect_unseen retained trace point observation closed :
  replacement trace point observation closed = true ->
  rewrite_below retained 0 (Some (named_below trace point observation closed)) = 0.
Proof. intro H. now rewrite (protect_new_head trace point observation closed H). Qed.

(** The history selection keeps System messages wherever they occur.
    The checked caller supplies the role predicate and the source. *)
Definition preserve_system {A : Type} (preserve : bool) (is_system : A -> bool) xs :=
  if preserve then filter is_system xs else [].

Theorem kept_exact {A : Type} b (role : A -> bool) xs x :
  In x (preserve_system b role xs) <-> b = true /\ In x xs /\ role x = true.
Proof. destruct b; unfold preserve_system; [rewrite filter_In|cbn]; intuition congruence. Qed.

(** A MaxTokens rejection is permitted to withdraw just the last
    Assistant message. Other messages remain in their original order. *)
Definition before_rejected {A : Type} (assistant : A -> bool) xs :=
  match rev xs with
  | [] => None
  | x :: rest => if assistant x then Some (rev rest) else None
  end.

Theorem withdrawn_exact {A : Type} (assistant : A -> bool) xs ys :
  before_rejected assistant xs = Some ys <->
  exists x, xs = ys ++ [x] /\ assistant x = true.
Proof.
  split.
  - unfold before_rejected. destruct (rev xs) as [|x rest] eqn:R; [discriminate|].
    destruct (assistant x) eqn:E; [|discriminate]. intro H. inversion H; subst.
    exists x. split; [|exact E]. rewrite <- (rev_involutive xs),R. reflexivity.
  - intros [x [-> E]]. unfold before_rejected. rewrite rev_app_distr. cbn.
    now rewrite E,rev_involutive.
Qed.

Module Ledger.
(** Ids distinguish message occurrences, including identical bytes.
    [prefix ++ due] is the closed history, [live] is still open. The
    line and gap lists are ghost observations; the actual wire formats
    contain bundle slices and typed holes, not occurrence numbers. *)
Record state := {
  prefix : list nat;
  due : list nat;
  live : list nat;
  lines : list nat;
  gaps : list nat;
  replays : list nat;
  seen : list nat;
  withdrawn : list nat
}.

Definition blank := Build_state [] [] [] [] [] [] [] [].
Definition closed s := prefix s ++ due s.
Definition head s := closed s ++ live s.
Definition record s := lines s ++ gaps s.

(** Shared transitions. An open append may be followed by a closing
    save, or may survive the turn that issued it. A closing save and
    the append naming those messages need not both succeed. *)
Definition add s x := Build_state (prefix s) (due s) (live s ++ [x])
  (lines s) (gaps s) (replays s) (x :: seen s) (withdrawn s).
Definition save s := Build_state (prefix s) (due s ++ live s) []
  (lines s) (gaps s) (replays s) (seen s) (withdrawn s).
Definition partial s n := Build_state (prefix s) (due s ++ firstn n (live s))
  (skipn n (live s)) (lines s) (gaps s) (replays s) (seen s) (withdrawn s).
Definition reject s xs x := Build_state (prefix s) (due s) xs
  (lines s) (gaps s) (replays s) (seen s) (x :: withdrawn s).
Definition name s := Build_state (closed s) [] (live s)
  (lines s ++ due s) (gaps s) (replays s) (seen s) (withdrawn s).
Definition begin_file s := Build_state (closed s) [] (live s)
  [] (gaps s ++ lines s ++ due s) (replays s) (seen s) (withdrawn s).
Definition remove s := Build_state [] [] [] (lines s)
  (gaps s ++ due s ++ live s) (replays s) (seen s) (withdrawn s).

(** An unannounced drop can fail after its line, before any
    deletion. Unlike a readable reset it did not first close the tail. *)
Definition drop_failed s := Build_state [] (closed s) (live s) (lines s)
  (gaps s) (replays s ++ prefix s) (seen s) (withdrawn s).

(** A reset line commits a mark before its checkpoint write. If that
    write fails, the old suffix becomes due for a second reading.
    A clear filters the history. Already matching closed bundles may
    survive, and the remaining selection is written open. Both parts
    start after a reset to zero. *)
Inductive result :=
| Recovered (kept : nat)
| Cleared (keep : bool) (closed_prefix : nat)
| Not_applied (after : nat).

Section Roles.
Variables is_system is_assistant : nat -> bool.

Definition apply_reset (s : state) how :=
  let whole := head s in
  let named := lines s ++ due s ++ live s in
  match how with
  | Recovered n => Build_state (firstn n whole) [] [] named (gaps s) (replays s) (seen s) (withdrawn s)
  | Cleared keep n =>
      let kept := preserve_system keep is_system whole in
      Build_state [] (firstn n kept) (skipn n kept) named
        (gaps s) (replays s ++ kept) (seen s) (withdrawn s)
  | Not_applied n => Build_state (firstn n whole) (skipn n whole) [] named
      (gaps s) (replays s ++ skipn n whole) (seen s) (withdrawn s)
  end.

(** A detectable external loss invalidates the comparison point. A
    retained prefix is read again. External edits already past all
    observations on the same trace are not detectable. *)
Definition cut s k := Build_state [] (firstn k (closed s)) [] (lines s)
  (gaps s ++ due s ++ live s)
  (replays s ++ firstn k (prefix s)) (seen s) (withdrawn s).

(** An owned retained checkpoint can be newer than the readable
    canonical, or the sole source after removal. In the latter case
    the old head is empty, so there are no slices to name. The retained
    payload contributes only its System occurrences. Replays are
    credited only for those that were already observed in this log. *)
Definition appeared s x := existsb (Nat.eqb x) (seen s).

Definition retained_clear s source keep n :=
  let kept := preserve_system keep is_system source in
  Build_state [] (firstn n kept) (skipn n kept)
    (lines s ++ due s ++ live s) (gaps s)
    (replays s ++ filter (appeared s) kept)
    (seen s ++ filter (fun x => negb (appeared s x)) kept) (withdrawn s).

Inductive kind :=
| Normal
| Rejected (x : nat)
| After_reset (how : result)
| Stop_or_unreadable
| External.

Inductive transition : kind -> state -> state -> Prop :=
| Idle : forall s, transition Normal s s
| Introduce : forall s x, ~In x (seen s) -> transition Normal s (add s x)
| Save : forall s, transition Normal s (save s)
| Rollover : forall s n, transition Normal s (partial s n)
| Max_tokens : forall s earlier x,
    live s = earlier ++ [x] -> is_assistant x = true ->
    transition (Rejected x) s (reject s earlier x)
| Named : forall s, transition Normal s (name s)
| New_file : forall s, transition Normal s (begin_file s)
| Reset_installed : forall s how, transition (After_reset how) s (apply_reset s how)
| From_retained : forall s source keep n,
    NoDup source -> transition (After_reset (Cleared keep n)) s (retained_clear s source keep n)
| Discarded : forall s, transition Stop_or_unreadable s (remove s)
| Drop_interrupted : forall s, transition Stop_or_unreadable s (drop_failed s)
| Detected_edit : forall s k, transition External s (cut s k).

Inductive reachable : state -> Prop :=
| Init : reachable blank
| Step : forall s t k, reachable s -> transition k s t -> reachable t.

Definition copies k xs := count_occ Nat.eq_dec xs k.
Definition accounted s k :=
  copies k (head s) <= 1 /\
  copies k (prefix s) <= copies k (record s) /\
  copies k (seen s) <= copies k (record s) + copies k (due s) + copies k (live s) + copies k (withdrawn s) /\
  copies k (lines s) + copies k (due s) + copies k (live s) <= 1 + copies k (replays s) /\
  (copies k (seen s) = 0 -> copies k (head s) + copies k (record s) = 0).

Lemma parts k n xs :
  copies k (firstn n xs) + copies k (skipn n xs) = copies k xs.
Proof. unfold copies. now rewrite <- count_occ_app, firstn_skipn. Qed.

Lemma retained k n xs :
  copies k (firstn n xs) <= copies k xs.
Proof. pose proof (parts k n xs). lia. Qed.

Lemma filtered k b system xs :
  copies k (preserve_system b system xs) <= copies k xs.
Proof.
  destruct b; [|apply Nat.le_0_l].
  unfold copies,preserve_system. induction xs as [|x xs IH]; [reflexivity|].
  cbn [filter]. destruct (system x); cbn [count_occ]; destruct (Nat.eq_dec x k); lia.
Qed.

Lemma copies_filter k f xs :
  copies k (filter f xs) = if f k then copies k xs else 0.
Proof.
  unfold copies. induction xs as [|x xs IH]; cbn [filter count_occ].
  - destruct (f k); reflexivity.
  - destruct (Nat.eq_dec x k) as [->|N].
    + destruct (f k); cbn [count_occ]; destruct (Nat.eq_dec k k); auto; congruence.
    + destruct (f x); cbn [count_occ]; destruct (Nat.eq_dec x k); auto; congruence.
Qed.

Lemma appeared_iff k s :
  appeared s k = true <-> copies k (seen s) > 0.
Proof.
  unfold appeared,copies. rewrite existsb_exists, <- count_occ_In.
  split; [intros [x [I E]]; now apply Nat.eqb_eq in E; subst|].
  intro I. exists k. split; [assumption|apply Nat.eqb_refl].
Qed.

Ltac counts :=
  unfold accounted, head, closed, record, copies in *;
  cbn [add save partial reject name begin_file remove drop_failed prefix due live lines gaps replays seen withdrawn] in *;
  try unfold closed in *;
  repeat rewrite count_occ_app in *;
  cbn [count_occ] in *.

Lemma transition_preserves k s t what :
  transition what s t -> accounted s k -> accounted t k.
Proof.
  intros E A. destruct E.
  - exact A.
  - apply (proj1 (count_occ_not_In Nat.eq_dec _ _)) in H.
    counts. destruct (Nat.eq_dec x k); subst; lia.
  - counts; lia.
  - pose proof (parts k n (live s)). counts; lia.
  - counts. rewrite H in A. repeat rewrite count_occ_app in A.
    cbn [count_occ] in *. destruct (Nat.eq_dec x k); lia.
  - counts; lia.
  - counts; lia.
  - destruct how as [n|b n|n]; cbn [apply_reset].
    + pose proof (parts k n (head s)). counts; lia.
    + pose proof (parts k n (preserve_system b is_system (head s))).
      pose proof (filtered k b is_system (head s)). counts; lia.
    + pose proof (parts k n (head s)). counts; lia.
  - unfold retained_clear. pose proof (parts k n (preserve_system keep is_system source)).
    pose proof (filtered k keep is_system source).
    pose proof (proj1 (NoDup_count_occ Nat.eq_dec _) H k) as U.
    pose proof (copies_filter k (appeared s) (preserve_system keep is_system source)).
    pose proof (copies_filter k (fun x => negb (appeared s x)) (preserve_system keep is_system source)).
    pose proof (appeared_iff k s).
    cbn beta in *.
    destruct (appeared s k); cbn [negb] in *; counts; intuition lia.
  - counts; lia.
  - counts; lia.
  - pose proof (retained k k0 (closed s)).
    assert (B : copies k (firstn k0 (closed s)) <=
               copies k (firstn k0 (prefix s)) + copies k (due s)).
    { unfold closed. rewrite firstn_app. pose proof (retained k (k0 - length (prefix s)) (due s)).
      unfold copies in *. rewrite count_occ_app. lia. }
    unfold cut. counts; lia.
Qed.

Theorem ledger_holds s : reachable s -> forall k, accounted s k.
Proof.
  intros R k. induction R.
  - unfold blank. counts. lia.
  - eapply transition_preserves; eauto.
Qed.

Theorem head_holds_each_once s : reachable s -> NoDup (head s).
Proof. intro R. rewrite (NoDup_count_occ Nat.eq_dec). exact (fun k => proj1 (ledger_holds R k)). Qed.

Theorem no_silent_skip s k :
  reachable s -> In k (seen s) ->
  In k (lines s) \/ In k (gaps s) \/ In k (due s) \/ In k (live s) \/ In k (withdrawn s).
Proof.
  intro R. pose proof (ledger_holds R k) as A.
  repeat rewrite (count_occ_In Nat.eq_dec). counts. lia.
Qed.

Theorem no_skip_of_head_message s k :
  reachable s -> In k (closed s) ->
  In k (lines s) \/ In k (gaps s) \/ In k (due s).
Proof.
  intro R. pose proof (ledger_holds R k) as A.
  repeat rewrite (count_occ_In Nat.eq_dec). counts. lia.
Qed.

Theorem every_closed_in_one_unit s k :
  reachable s -> In k (seen s) -> ~In k (live s) -> ~In k (withdrawn s) ->
  copies k (lines s) = 1 \/
  (copies k (lines s) = 0 /\ (In k (gaps s) \/ In k (due s))) \/
  (2 <= copies k (lines s) /\ In k (replays s)).
Proof.
  intro R. pose proof (ledger_holds R k) as A.
  repeat rewrite (count_occ_In Nat.eq_dec). counts. lia.
Qed.

Theorem no_double_name s :
  reachable s -> replays s = [] -> NoDup (lines s).
Proof.
  intros R N. rewrite (NoDup_count_occ Nat.eq_dec). intro k.
  pose proof (ledger_holds R k) as A. rewrite <- (Nat.add_0_r 1).
  unfold accounted in A. rewrite N in A. unfold copies in *. cbn [count_occ] in A. lia.
Qed.

Theorem purge_only_rewrites_named s i x :
  reachable s ->
  i < rewrite_below (length (head s)) 0 (Some (length (prefix s))) ->
  nth_error (head s) i = Some x ->
  In x (lines s) \/ In x (gaps s).
Proof.
  intros R L H. pose proof (no_rewrite_past_point (length (head s)) (length (prefix s))) as B.
  unfold head,closed in H. rewrite <- app_assoc, nth_error_app1 in H by lia.
  apply nth_error_In in H. pose proof (ledger_holds R x) as A.
  apply (proj1 (count_occ_In Nat.eq_dec _ _)) in H.
  repeat rewrite (count_occ_In Nat.eq_dec). counts. lia.
Qed.

Theorem no_open_lost s t k how :
  transition how s t -> In k (live s) ->
  In k (head t) \/ In k (lines t) \/ In k (gaps t) \/ how = Rejected k.
Proof.
  intros E L. destruct E; try destruct how; unfold head, closed;
    cbn [add save partial reject name begin_file apply_reset retained_clear cut remove drop_failed
      prefix due live lines gaps]; repeat rewrite in_app_iff; try tauto.
  - rewrite <- (firstn_skipn n (live s)), in_app_iff in L. tauto.
  - rewrite H, in_app_iff in L. cbn in L. intuition congruence.
Qed.

Theorem shrink_only_named_paths s t how :
  transition how s t -> length (closed t) < length (closed s) ->
  (exists r, how = After_reset r) \/ how = Stop_or_unreadable \/ how = External.
Proof.
  intro E. destruct E; intros L; try solve [eauto].
  all: unfold closed in L; cbn [add save partial reject name begin_file prefix due] in L;
    try unfold closed in L; repeat rewrite length_app in L; cbn in L; lia.
Qed.

Theorem names_exactly_the_debt s :
  lines (name s) = lines s ++ due s /\
  closed (name s) = closed s /\ due (name s) = [] /\ live (name s) = live s.
Proof. cbn [lines name closed due live prefix]. unfold closed. now rewrite app_nil_r. Qed.

Theorem interrupted_change s n :
  let t := apply_reset s (Not_applied n) in
  closed t = head s /\ due t = skipn n (head s) /\
  lines (name t) = lines t ++ skipn n (head s).
Proof. unfold closed. cbn [apply_reset prefix name lines due]. now rewrite firstn_skipn. Qed.

Theorem named_bytes {T P : Type} (size : T -> nat) (make : T -> nat -> nat -> P)
    (contents : T -> list nat) (decode : P -> list nat)
    (len : forall x, length (contents x) = size x)
    (bytes : forall x lo n, 0 < n -> lo + n <= size x ->
       decode (make x lo n) = firstn n (skipn lo (contents x)))
    s xs reset baseline :
  flat_map contents xs = closed s ->
  let lo := length (prefix s) in
  let hi := length (closed s) in
  let mid := split_at reset lo baseline hi in
  lines (name s) =
    lines s ++ flat_map decode (slices size make xs lo mid ++ slices size make xs mid hi).
Proof.
  intro H. cbn zeta. assert (B : length (prefix s) <= length (closed s)).
  { unfold closed. rewrite length_app. lia. }
  rewrite (@split_same_run T size P make _ contents decode len bytes)
    by now apply split_bounds.
  rewrite (@exact_slices T size P make _ contents decode len bytes), H,
    <- skipn_firstn_comm, firstn_all.
  unfold closed. rewrite skipn_app, skipn_all, Nat.sub_diag. reflexivity.
Qed.

Theorem reset_covers_open s how x :
  In x (live s) -> In x (lines (apply_reset s how)).
Proof. intro H. destruct how; cbn; rewrite !in_app_iff; tauto. Qed.

Theorem dropped_must_be_recorded s x :
  In x (due s ++ live s) -> In x (gaps (remove s)).
Proof. intro H. apply in_app_iff. auto. Qed.

Theorem change_after_save s r :
  apply_reset (save s) r = apply_reset s r.
Proof.
  assert (H : head (save s) = head s).
  { unfold head,closed. cbn. now rewrite app_nil_r,app_assoc. }
  destruct r; unfold apply_reset; rewrite H; cbn; now rewrite app_nil_r.
Qed.

Theorem saved_prefix s n :
  head (partial s n) = head s /\
  length (closed (partial s n)) = length (closed s) + Nat.min n (length (live s)) /\
  live (partial s n) = skipn n (live s).
Proof.
  unfold head,closed. cbn [partial prefix due live]. split.
  - now rewrite <- !app_assoc, firstn_skipn.
  - rewrite !length_app, length_firstn. auto with arith.
Qed.

Theorem drop_without_install s :
  head (drop_failed s) = head s /\
  due (drop_failed s) = closed s /\ live (drop_failed s) = live s /\
  lines (drop_failed s) = lines s /\
  lines (name (drop_failed s)) = lines s ++ closed s.
Proof. repeat split. Qed.

Theorem roles_survive_clear s b n :
  let selected := preserve_system b is_system (head s) in
  let t := apply_reset s (Cleared b n) in
  head t = selected /\ due t = firstn n selected /\ live t = skipn n selected /\
  replays t = replays s ++ selected.
Proof.
  cbn zeta. unfold head at 1. unfold closed at 1.
  cbn [apply_reset prefix due live replays app]. now rewrite firstn_skipn.
Qed.

Theorem owned_input_survives_clear s xs b n x :
  In x (head (retained_clear s xs b n)) <->
  b = true /\ In x xs /\ is_system x = true.
Proof.
  unfold head,closed. cbn [retained_clear prefix due live app].
  rewrite firstn_skipn. apply kept_exact.
Qed.

Theorem only_temporary_reply_removed s t x :
  transition (Rejected x) s t ->
  closed t = closed s /\ live s = live t ++ [x] /\
  before_rejected is_assistant (live s) = Some (live t) /\
  withdrawn t = x :: withdrawn s.
Proof.
  intro T. inversion T; subst. rewrite withdrawn_exact.
  cbn [reject live withdrawn]. repeat split; auto; now exists x.
Qed.

Theorem deliberate_withdrawal_only s t k how :
  transition how s t -> In k (live s) ->
  ~In k (head t) -> ~In k (lines t) -> ~In k (gaps t) ->
  how = Rejected k /\ is_assistant k = true /\ live s = live t ++ [k].
Proof.
  intros E L A B C. pose proof (no_open_lost k E L) as N.
  assert (R : how = Rejected k) by tauto. subst how.
  pose proof (only_temporary_reply_removed E) as [_ [S [D _]]].
  rewrite withdrawn_exact in D. destruct D as [x [X T]].
  rewrite S in X. apply app_inv_head in X. inversion X; subst. auto.
Qed.

End Roles.
End Ledger.

(** A store file can be replaced between admission and completion.
    A byte offset only identifies a turn within its own log. *)
Definition admitted_offset {Id : Type} (eq : Id -> Id -> bool)
  (current admitted : Id) opened :=
  if eq current admitted then Some (opened : nat) else None.

Theorem finish_same_file {Id T Entry Change Outcome : Type}
    (eq : Id -> Id -> bool) (exact_id : forall a b, eq a b = true <-> a = b)
    (offset : T -> nat) (missing exited why : Outcome)
    log gap (current admitted : Id) k :
  @schedule T Entry Change Outcome offset missing exited log gap
    (Finish (admitted_offset eq current admitted k) why) <> [] <->
  current = admitted /\ exists t, log = Written (Some t) /\ k = offset t.
Proof.
  rewrite only_recorded_finish. unfold admitted_offset.
  destruct (eq current admitted) eqn:E.
  - apply exact_id in E. split.
    + intros [t [L R]]. split; [exact E|]. exists t. split; congruence.
    + intros [_ [t [L ->]]]. exists t. auto.
  - split; [intros [t [_ H]]; discriminate|].
    intros [H _]. apply exact_id in H. congruence.
Qed.

Inductive saved (Outcome : Type) :=
| Nothing_saved
| Left_open
| Closing_save (done : Outcome).
Arguments Nothing_saved {Outcome}.
Arguments Left_open {Outcome}.
Arguments Closing_save {Outcome} _.

Inductive end_action (O : Type) :=
| Seal_exit
| Finish_with (outcome : option O).
Arguments Seal_exit {O}.
Arguments Finish_with {O} _.

Definition close_at_exit {O : Type} (s : saved O) (resumable : bool) :=
  match s with
  | Left_open => if resumable then Finish_with None else Seal_exit
  | Nothing_saved => Finish_with None
  | Closing_save o => Finish_with (Some o)
  end.

Theorem seal_left_open_only {O : Type} (s : saved O) resume :
  close_at_exit s resume = Seal_exit <-> s = Left_open /\ resume = false.
Proof. destruct s, resume; cbn; intuition congruence. Qed.

Theorem closing_outcome {O : Type} (s : saved O) resume o :
  close_at_exit s resume = Finish_with (Some o) <-> s = Closing_save o.
Proof. destruct s,resume; cbn; intuition congruence. Qed.

(** A start finds a turn that never reached its own end. [resumable] says
    what that end would have known: whether something goes on with the
    turn's run. *)
Definition close_at_boot {T : Type} (log : file T) (resumable : bool) :=
  match log with Written (Some _) => negb resumable | _ => false end.

Theorem boot_closes_as_exit {T O : Type} (t : T) resume :
  close_at_boot (Written (Some t)) resume = true <->
    @close_at_exit O Left_open resume = Seal_exit.
Proof. destruct resume; cbn; intuition congruence. Qed.

Theorem process_closes_before_record {T E C O : Type} (log : file T) resume
    (offset : T -> nat) (missing exited : O) gap :
  close_at_boot log resume = true <->
    resume = false /\ exists t, In (Close t exited)
      (@schedule T E C O offset missing exited log gap Process_start).
Proof.
  destruct resume, log as [|[t|]], gap; cbn; split;
    try discriminate; try (intros [H [x I]]; intuition discriminate);
    intros _; (split; [reflexivity|exists t; auto]).
Qed.

(** Track the provenance of bytes across any number of rewrite-only
    purges and replays. Each pair names an occurrence. The bit marks
    payload that may differ from its first version. A log row is a
    group of pairs. Newer rows are at the front. *)
Module Origin.
Definition atom := (nat * bool)%type.
Definition earlier (rows : list (list atom)) key :=
  exists row, In row rows /\ In (key,false) row.
Definition safe rows (a : atom) := snd a = false \/ earlier rows (fst a).
Definition known rows (a : atom) := earlier rows (fst a).
Definition valid rows :=
  forall newer row older, rows = newer ++ row :: older ->
  forall key, In (key,true) row -> earlier older key.

Definition rewrite_at (xs : list atom) i :=
  firstn i xs ++
    map (fun a => (fst a,true)) (firstn 1 (skipn i xs)) ++
    skipn (S i) xs.

(** The write targets the full buffer. Split at the original boundary
    after the write, even if the admission rule was too permissive. *)
Definition purge before pending i :=
  let xs := rewrite_at (before ++ pending) i in
  (firstn (length before) xs, skipn (length before) xs).

(** [before] ends at the most recent unit boundary. [pending] includes
    both closed data owed to a future unit and the open tail. *)
Inductive history : list (list atom) -> list atom -> list atom -> Prop :=
| Empty : history [] [] []
| Message rows before pending x :
    history rows before pending ->
    history rows before (pending ++ [(x,false)])
| Expose rows before pending n :
    history rows before pending ->
    history (firstn n pending :: rows) (before ++ firstn n pending) (skipn n pending)
| Purge rows before pending i :
    history rows before pending ->
    i < rewrite_below (length (before ++ pending)) 0 (Some (length before)) ->
    history rows (fst (purge before pending i)) (snd (purge before pending i))
| Replay rows before pending keep later :
    history rows before pending ->
    incl keep before -> incl later (before ++ pending) ->
    history rows keep later.

Lemma earlier_more rows row key : earlier rows key -> earlier (row :: rows) key.
Proof.
  intros [r [I A]]. exists r. cbn. auto.
Qed.

Lemma exposed rows row a :
  In a row -> safe rows a -> known (row :: rows) a.
Proof.
  destruct a as [key modified]. unfold safe,known. cbn.
  intros I [H|H]; [subst; exists row; cbn; auto|now apply earlier_more].
Qed.

Lemma rows_valid rows row :
  valid rows -> Forall (safe rows) row -> valid (row :: rows).
Proof.
  intros V F [|r newer] x older E key I; cbn in E; inversion E; subst.
  - apply Forall_forall with (x:=(key,true)) in F; auto.
    unfold safe in F. cbn in F. intuition discriminate.
  - eapply V; eauto.
Qed.

Lemma parts {A} (xs : list A) n y :
  In y (firstn n xs) \/ In y (skipn n xs) -> In y xs.
Proof.
  intro H. apply in_app_iff in H. now rewrite firstn_skipn in H.
Qed.

Theorem prefix_only {A : Type} (before pending : list A) i :
  i < rewrite_below (length (before ++ pending)) 0 (Some (length before)) ->
  i < length before /\
  firstn i (before ++ pending) = firstn i before /\
  skipn (S i) (before ++ pending) = skipn (S i) before ++ pending.
Proof.
  intro I. pose proof (no_rewrite_past_point (length (before ++ pending)) (length before)).
  split; [lia|]. rewrite firstn_app, skipn_app.
  replace (i - length before) with 0 by lia.
  replace (S i - length before) with 0 by lia.
  cbn. now rewrite app_nil_r.
Qed.

Theorem purge_split before pending i :
  i < rewrite_below (length (before ++ pending)) 0 (Some (length before)) ->
  purge before pending i = (rewrite_at before i,pending).
Proof.
  intro I. destruct (prefix_only before pending I) as [L [F S]].
  assert (P : firstn 1 (skipn i (before ++ pending)) = firstn 1 (skipn i before)).
  { rewrite skipn_app, firstn_app, length_skipn.
    replace (1 - (length before - i)) with 0 by lia. now rewrite firstn_O,app_nil_r. }
  assert (N : length (rewrite_at before i) = length before).
  { unfold rewrite_at. rewrite !length_app,length_map,!length_firstn,!length_skipn. lia. }
  unfold purge. assert (A : rewrite_at (before ++ pending) i = rewrite_at before i ++ pending).
  { unfold rewrite_at. now rewrite P,F,S,!app_assoc. }
  rewrite A, <- N, firstn_app,skipn_app,Nat.sub_diag,firstn_all,skipn_all.
  cbn. now rewrite app_nil_r.
Qed.

Theorem origins rows before pending :
  history rows before pending ->
  valid rows /\ Forall (known rows) before /\ Forall (safe rows) pending.
Proof.
  induction 1 as [|r b p x H [V [B P]]|r b p n H [V [B P]]
                 |r b p i H [V [B P]] I|r b p keep later H [V [B P]] K L].
  - split; [intros newer row older E; destruct newer; discriminate|auto].
  - split; auto. split; [exact B|]. apply Forall_app. split; auto.
    constructor; [now left|constructor].
  - assert (F : Forall (safe r) (firstn n p)).
    { rewrite Forall_forall in *. intros y Y. apply P. apply (parts p n). auto. }
    split; [now apply rows_valid|]. split.
    + apply Forall_app. split; rewrite Forall_forall in *.
      * intros y Y. apply earlier_more. now apply B.
      * intros y Y. apply exposed; auto.
    + rewrite Forall_forall in *. intros y Y.
      assert (X : In y p) by (apply (parts p n); auto).
      destruct (P _ X) as [S|A]; [now left|right; now apply earlier_more].
  - rewrite (purge_split b p I). split; auto. split; [|exact P].
    cbn [fst rewrite_at]. rewrite Forall_forall in *.
    intros y Y. apply in_app_iff in Y. destruct Y as [A|Y].
    + apply B. apply (parts b i); auto.
    + apply in_app_iff in Y. destruct Y as [M|T].
      * apply in_map_iff in M. destruct M as [z [<- J]].
        apply (B z). apply (parts b i). right. apply (parts (skipn i b) 1). auto.
      * apply B. apply (parts b (S i)); auto.
  - split; auto. rewrite !Forall_forall in *. split.
    + intros x I. apply B. now apply K.
    + intros x I. apply L in I. apply in_app_iff in I. destruct I; [right; apply B|apply P]; auto.
Qed.

(** Interpret the exact slices of a closed interval as occurrences
    with payload provenance. Retain the open tail in [pending]. *)
Theorem published_slices {T P : Type} (size : T -> nat) (make : T -> nat -> nat -> P)
    (contents : T -> list atom) (decode : P -> list atom)
    (len : forall x, length (contents x) = size x)
    (bytes : forall x lo n, 0 < n -> lo + n <= size x ->
       decode (make x lo n) = firstn n (skipn lo (contents x)))
    rows before owed live xs reset baseline :
  history rows before (owed ++ live) ->
  flat_map contents xs = before ++ owed ->
  let lo := length before in
  let hi := length (before ++ owed) in
  let mid := split_at reset lo baseline hi in
  let row := flat_map decode (slices size make xs lo mid ++ slices size make xs mid hi) in
  history (row :: rows) (before ++ owed) live /\
  forall key, In (key,true) row -> earlier rows key.
Proof.
  intros H F. cbn zeta. rewrite (@split_same_run T size P make _ contents decode len bytes).
  2: { apply split_bounds. rewrite length_app. lia. }
  rewrite (@exact_slices T size P make _ contents decode len bytes), F,
    <- skipn_firstn_comm, firstn_all, skipn_app, skipn_all, Nat.sub_diag.
  cbn. pose proof (Expose (length owed) H) as E.
  rewrite firstn_app,skipn_app,firstn_all,skipn_all,Nat.sub_diag in E.
  cbn in E. rewrite app_nil_r in E. split; [exact E|].
  exact ((proj1 (origins E)) [] owed rows eq_refl).
Qed.

Theorem first_named_as_written rows before pending newer row older x :
  history rows before pending ->
  rows = newer ++ row :: older ->
  In (x,true) row ->
  exists prior, In prior older /\ In (x,false) prior.
Proof.
  intros H E I. exact ((proj1 (origins H)) _ _ _ E _ I).
Qed.

Theorem purge_requires_original rows before pending i a :
  history rows before pending ->
  i < rewrite_below (length (before ++ pending)) 0 (Some (length before)) ->
  nth_error (before ++ pending) i = Some a ->
  earlier rows (fst a).
Proof.
  intros H L E. apply prefix_only in L.
  rewrite nth_error_app1 in E by tauto.
  destruct (origins H) as [_ [B _]]. rewrite Forall_forall in B.
  apply B. now apply nth_error_In in E.
Qed.

Theorem retained_replay_can_be_rewritten :
  history [[(1,true)];[(1,false)]] [(1,true)] [].
Proof.
  assert (A : history [] [] [(1,false)]) by (apply (Message 1 Empty)).
  pose proof (Expose 1 A) as B. cbn in B.
  assert (C : history [[(1,false)]] [(1,true)] []).
  { exact (Purge B (Nat.lt_0_succ 0)). }
  assert (D : history [[(1,false)]] [] [(1,true)]).
  { eapply Replay; [exact C|apply incl_nil_l|apply incl_appl; apply incl_refl]. }
  exact (Expose 1 D).
Qed.

Theorem no_first_rewrite x :
  ~ valid [[(x,true)]].
Proof.
  intro V. destruct (V [] _ [] eq_refl x (or_introl eq_refl)) as [r [I _]].
  exact I.
Qed.

(** The two old purge limits used respectively the closed count
    and the full head count, instead of the boundary in the log. *)
Theorem purge_above_mark :
  let boundary := 1 in let closed_count := 2 in
  boundary < closed_count /\ rewrite_below 2 0 (Some boundary) <= boundary /\
  let pending := snd (purge [(1,false)] [(2,false)] boundary) in
  pending = [(2,true)] /\
  ~ valid [firstn 1 pending; [(1,false)]].
Proof.
  cbn. repeat split; try lia.
  intro V. destruct (V [] [(2,true)] [[(1,false)]] eq_refl 2 (or_introl eq_refl))
    as [r [[<-|[]] I]]. cbn in I. intuition congruence.
Qed.

Theorem purge_open :
  let boundary := 0 in let total_count := 1 in
  boundary < total_count /\ rewrite_below 1 0 (Some boundary) = 0 /\
  let pending := snd (purge [] [(3,false)] boundary) in
  pending = [(3,true)] /\
  ~ valid [firstn 1 pending].
Proof. cbn. repeat split; auto using no_first_rewrite. Qed.
End Origin.

(** Concrete positive and negative controls for earlier turn-log
    behaviors. The good outcomes use the same operations as the
    universal theorems above. *)
Module Cases.
Import Ledger.
Definition no (_ : nat) := false.
Definition open_one := add blank 7.
Definition one := save open_one.
Definition failed_clear := apply_reset no one (Not_applied 0).
Definition lost_reset := apply_reset no one (Cleared false 0).

Lemma can_open : reachable no no open_one.
Proof.
  eapply Step; [apply Init|apply Introduce; cbn; auto].
Qed.

Lemma can_save : reachable no no one.
Proof. eapply Step; [apply can_open|apply Save]. Qed.

Lemma can_fail_clear : reachable no no failed_clear.
Proof. eapply Step; [apply can_save|apply Reset_installed]. Qed.

Theorem held_owned :
  let exited := name open_one in
  let saved := save exited in
  let baseline := length (closed exited) in
  let own := skipn (split_at false (length (prefix exited)) baseline (length (closed saved)))
                   (closed saved) in
  reachable no no (name saved) /\
  live exited = [7] /\ lines exited = [] /\
  In 7 own /\ lines (name saved) = [7] /\
  advance (In_turn 4 false) (End_turn 4 true) = inl Between.
Proof.
  cbn zeta. split; [|cbn; intuition].
  eapply Step; [|apply Named]. eapply Step; [|apply Save].
  eapply Step; [apply can_open|apply Named].
Qed.

Theorem reset_closes_open :
  live open_one = [7] /\
  valid [Recorded 2; Prepared 1 (Shrink 2); Closed_open; Prepared 0 (Shrink 1)] (Install 1) /\
  lines (apply_reset no (save open_one) (Cleared false 0)) = [7].
Proof.
  split; [reflexivity|]. split; [|reflexivity].
  apply Appended_change.
  exact (@New_plan nat nat [Closed_open; Prepared 0 (Shrink 1)] 1 (Shrink 2)
        (@Saved nat nat [Prepared 0 (Shrink 1)] 0 1 (@Planned nat nat 0 (Shrink 1)))).
Qed.

Theorem process_start_closed_open :
  live open_one = [7] /\ live (save open_one) = [] /\
  lines (name (save open_one)) = [7] /\
  @schedule nat nat nat nat (fun n => n) 9 10 (Written (Some 2)) false Process_start =
    [Close 2 10].
Proof. repeat split. Qed.

(** The running turn keeps its admission receipt across log loss.
    A store start creates a file with no Opened and leaves that turn
    and its unsaved checkpoint alone. *)
Record run := Running { log : file nat; ticket : option (nat * nat); checkpoint : state }.

Definition admit_run id offset s :=
  match @schedule nat nat nat nat (fun n => n) 9 10 (log s) false (Admit 0) with
  | [Open _] => Running (Written (Some offset)) (Some (id,offset)) (checkpoint s)
  | _ => s
  end.
Definition lose s := Running Empty (ticket s) (checkpoint s).
Definition store_start s :=
  if empty_file (log s)
  then ([Start],Running (Written None) (ticket s) (begin_file (checkpoint s)))
  else ([],s).
Definition exit_run id s :=
  let k := match ticket s with
           | None => None
           | Some (f,n) => admitted_offset Nat.eqb id f n
           end in
  @schedule nat nat nat nat (fun n => n) 9 10 (log s) false (Finish k 1).

Theorem store_start_during_turn :
  let initial := Running (Written None) None blank in
  let issued := admit_run 1 2 initial in
  let in_flight := Running (log issued) (ticket issued) (add (checkpoint issued) 7) in
  let '(written,started) := store_start (lose in_flight) in
  exit_run 1 in_flight = [Close 2 1] /\
  written = [Start] /\ ticket started = Some (1,2) /\
  live (checkpoint started) = [7] /\ exit_run 2 started = [].
Proof. repeat split. Qed.

Theorem second_name :
  reachable no no (name failed_clear) /\
  lines failed_clear = [7] /\ due failed_clear = [7] /\
  lines (name failed_clear) = [7;7] /\ replays failed_clear = [7].
Proof.
  split; [eapply Step; [apply can_fail_clear|apply Named]|repeat split].
Qed.

Theorem covered_rests :
  let in_turn := save (add failed_clear 8) in
  reachable no no in_turn /\
  length (prefix in_turn) = 0 /\ length (closed one) = 1 /\
  lines in_turn = [7] /\ length (closed in_turn) = 2 /\
  lines (name in_turn) = [7;7;8] /\ length (prefix (name in_turn)) = 2.
Proof.
  split; [|repeat split].
  assert (R : reachable no no (add failed_clear 8)).
  { eapply Step; [apply can_fail_clear|apply Introduce; cbn; intuition congruence]. }
  eapply Step; [exact R|apply Save].
Qed.

(** Negative controls name the lost occurrence in the earlier rule,
    followed by the result under the checked transition. *)
Theorem no_close_before_reset :
  let without_seal := lines open_one ++ due open_one in
  let after := apply_reset no (save open_one) (Cleared false 0) in
  In 7 (live open_one) /\ ~ In 7 without_seal /\
  In 7 (lines after) /\ head after = [] /\
  prepare_change false 0 (Shrink 1) = Seal 0 1.
Proof. cbn. intuition. Qed.

Theorem remove_session_no_line :
  In 7 (live open_one) /\ ~ In 7 (record open_one) /\
  head (remove open_one) = [] /\ In 7 (record (remove open_one)) /\
  prepare_change false 0 (Remove 1) = Write_line 0 1.
Proof. cbn. intuition. Qed.

Theorem stop_line_deduped :
  let stopped := remove open_one in
  let later := save (add stopped 8) in
  length (prefix stopped) = length (prefix (remove later)) /\
  ~ In 8 (record later) /\ In 8 (due later) /\
  In 8 (record (remove later)) /\ gaps (remove later) = [7;8].
Proof. cbn. intuition congruence. Qed.

Theorem withdrawn_by_count :
  let regrown := save (add lost_reset 8) in
  length (closed regrown) = length (closed one) /\
  ~ In 8 (skipn (length (closed one)) (closed regrown)) /\
  lines (name regrown) = [7;8] /\ replays regrown = [].
Proof. cbn. intuition. Qed.

Theorem own_after_reset :
  let before := length (closed one) in
  let start := length (prefix failed_clear) in
  let last := length (closed failed_clear) in
  start < before /\ start < last /\
  nth_error (closed failed_clear) start = Some 7 /\
  start < split_at true start before last.
Proof. cbn. intuition. Qed.
End Cases.

(** Labels written by the turn itself. A missing end recovered on
    another admission or at process start belongs to [schedule]. *)
Module Settlement.
Inductive closing_save := Saved | Saved_leaving_last_round_open | Stale | Failed.
Inductive exit := Returned_ok | Returned_error | Raised | Cancelled.
Module Label.
Inductive outcome := Completed | Errored | Cancelled | Save_failed | Stale_save | Rolled_over.
End Label.

(** Consume the same interrupt classification as the run manifest.
    The exception decoder, including mixed errors, is the adapter's. *)
Definition of_exception {A : Type} (cause : option A) :=
  match cause with Some _ => Cancelled | None => Raised end.

Definition after_save (ok : bool) (closing : option closing_save) :=
  match closing with
  | Some Failed => Label.Save_failed
  | Some Stale => Label.Stale_save
  | Some Saved_leaving_last_round_open => if ok then Label.Rolled_over else Label.Errored
  | Some Saved | None => if ok then Label.Completed else Label.Errored
  end.

Definition ending body closing :=
  match body with
  | Cancelled => Label.Cancelled
  | Returned_ok => after_save true closing
  | Returned_error | Raised => after_save false closing
  end.

Theorem cancelled_iff body closing :
  ending body closing = Label.Cancelled <-> body = Cancelled.
Proof. destruct body, closing as [[| | |]|]; simpl; intuition discriminate. Qed.

Theorem completed_iff body closing :
  ending body closing = Label.Completed <->
  body = Returned_ok /\ (closing = None \/ closing = Some Saved).
Proof. destruct body, closing as [[| | |]|]; simpl; intuition discriminate. Qed.

Theorem rollover_iff body closing :
  ending body closing = Label.Rolled_over <->
  body = Returned_ok /\ closing = Some Saved_leaving_last_round_open.
Proof. destruct body, closing as [[| | |]|]; simpl; intuition discriminate. Qed.

Theorem save_faults body closing :
  (ending body closing = Label.Save_failed <-> body <> Cancelled /\ closing = Some Failed) /\
  (ending body closing = Label.Stale_save <-> body <> Cancelled /\ closing = Some Stale).
Proof. destruct body, closing as [[| | |]|]; simpl; intuition discriminate. Qed.

Theorem interrupted_iff {A : Type} (cause : option A) closing :
  ending (of_exception cause) closing = Label.Cancelled <-> exists c, cause = Some c.
Proof.
  rewrite cancelled_iff. destruct cause as [c|]; simpl.
  - split; [intro; exists c|]; auto.
  - split; [discriminate|intros [c H]; discriminate].
Qed.

(** A final checkpoint attempt has two projections. Its classification
    is recorded in the log. The result itself gates the remainder of
    response processing. Missing or foreign checkpoints do not take
    this path. *)
Inductive write (T E : Type) := Stored (history : T) | Refused (failure : E).
Arguments Stored {T E} _.
Arguments Refused {T E} _.

Definition checkpoint {History Failure : Type} (rollover : bool)
    (saved : write (option History) Failure) :=
  let label :=
    match saved with
    | Refused _ => Failed
    | Stored None => Stale
    | Stored (Some _) => if rollover then Saved_leaving_last_round_open else Saved
    end in
  (label, saved).

Theorem checkpoint_failed {H E : Type} rollover (saved : write (option H) E) :
  fst (checkpoint rollover saved) = Failed <-> exists e, saved = Refused e.
Proof.
  destruct saved as [[h|]|e], rollover; simpl; split; try discriminate;
    try (intros [f Equal]; discriminate); intros; eauto.
Qed.

Theorem checkpoint_stale {H E : Type} rollover (saved : write (option H) E) :
  fst (checkpoint rollover saved) = Stale <-> saved = Stored None.
Proof. destruct saved as [[h|]|e], rollover; simpl; intuition discriminate. Qed.

Theorem checkpoint_preserved {H E : Type} rollover (saved : write (option H) E) :
  snd (checkpoint rollover saved) = saved.
Proof. reflexivity. Qed.
End Settlement.
