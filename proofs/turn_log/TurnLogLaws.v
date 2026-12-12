(** Keeper turn log and the Librarian's reader. A point is a unit
    boundary. A later Opened witnesses the head without consuming it.
    That witness is valid until the next Reset. *)
From Coq Require Import List Bool Arith Lia.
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
