(** Which unit the Memory writer must try next, which hole an operator
    can pass and what a durable position accounts for. *)
From Coq Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Section Head.
Context {A : Type}.
Variable holds : A -> bool.

(** [seen] is a reversed prefix. A row with no item still supplies
    boundaries needed by the next question. A fault beyond the head
    cannot pass that head. *)
Fixpoint seek seen (rows : list A) :=
  match rows with
  | [] => None
  | x :: rest =>
    if holds x then Some (rev seen,x,rest)
    else seek (x :: seen) rest
  end.

Definition select rows := seek [] rows.
Definition pending (blocked : bool) rows := blocked || existsb holds rows.

Theorem seek_none seen rows :
  seek seen rows = None <-> Forall (fun x => holds x = false) rows.
Proof.
  revert seen. induction rows as [|x rows IH]; intros seen.
  - cbn. split; auto.
  - cbn. destruct (holds x) eqn:H.
    + split; [discriminate|intro E; inversion E; congruence].
    + rewrite IH. split; [auto|intro E; now inversion E].
Qed.

Theorem seek_head seen rows before head after :
  seek seen rows = Some (before,head,after) ->
  exists empty, before = rev seen ++ empty /\ rows = empty ++ head :: after /\
    Forall (fun x => holds x = false) empty /\ holds head = true.
Proof.
  revert seen. induction rows as [|x rows IH]; intros seen E; cbn in E; [discriminate|].
  destruct (holds x) eqn:H.
  - inversion E; subst. exists []. rewrite app_nil_r. auto.
  - destruct (IH _ E) as [xs [B [R [F G]]]]. exists (x :: xs).
    cbn in B. rewrite B, <- app_assoc, R. cbn. auto.
Qed.

Theorem first_item before head after rows :
  select rows = Some (before,head,after) <->
  rows = before ++ head :: after /\
  Forall (fun x => holds x = false) before /\ holds head = true.
Proof.
  split.
  - intro H. destruct (seek_head _ _ H) as [xs [B Rest]]. cbn in B. now rewrite B.
  - intros [-> [F H]]. unfold select.
    enough (E : forall seen, seek seen (before ++ head :: after) =
        Some (rev seen ++ before,head,after)) by apply (E []).
    induction F as [|x xs X F IH]; intro seen; cbn.
    + rewrite H, app_nil_r. reflexivity.
    + rewrite X, IH. cbn. now rewrite <- app_assoc.
Qed.

Theorem selected_once rows a x b c y d :
  select rows = Some (a,x,b) ->
  rows = c ++ y :: d ->
  Forall (fun z => holds z = false) c -> holds y = true ->
  a = c /\ x = y /\ b = d.
Proof.
  intros H E C Y. assert (K : select rows = Some (c,y,d)) by (apply first_item; auto).
  rewrite H in K. inversion K. auto.
Qed.

Theorem no_head rows :
  select rows = None <-> existsb holds rows = false.
Proof.
  unfold select. rewrite seek_none, Forall_forall. split.
  - intros F. destruct (existsb holds rows) eqn:E; [|reflexivity].
    apply existsb_exists in E. destruct E as [x [I H]]. specialize (F x I). congruence.
  - intros E x I. destruct (holds x) eqn:H; [|reflexivity].
    assert (K : existsb holds rows = true) by (apply existsb_exists; eauto).
    congruence.
Qed.

Theorem quiet_iff blocked rows :
  pending blocked rows = false <-> blocked = false /\ select rows = None.
Proof. unfold pending. rewrite orb_false_iff, no_head. tauto. Qed.

Theorem before_stop blocked rows :
  pending blocked rows = true ->
  (exists empty x rest, select rows = Some (empty,x,rest)) \/
  (blocked = true /\ Forall (fun x => holds x = false) rows).
Proof.
  intro H. destruct (select rows) as [[[empty x] rest]|] eqn:E; [left; eauto|].
  right. split.
  - unfold pending in H. apply no_head in E. now rewrite E, orb_false_r in H.
  - now apply (proj1 (seek_none [] rows)).
Qed.

Theorem every_unread_seen blocked rows x :
  In x rows -> holds x = true -> pending blocked rows = true.
Proof.
  intros I H. unfold pending. apply orb_true_iff. right. apply existsb_exists. eauto.
Qed.

Theorem interrupted_read rows :
  pending true rows = true.
Proof. reflexivity. Qed.
End Head.

(** A content fault at the head stops the question. Once the head
    succeeded, a later fault stops the range at the last whole span.
    Each call observes one result; the cursor does not cross the fault. *)
Section Prefix.
Context {S C : Type}.
Variable load : S -> option C.

Fixpoint read_through (seen : list (S*C)) (spans : list S) :=
  match spans with
  | [] => rev seen
  | span :: rest =>
    match load span with
    | Some content => read_through ((span,content) :: seen) rest
    | None => rev seen
    end
  end.

Definition successful_after spans := read_through [] spans.

Theorem read_through_prefix seen spans :
  exists prefix rest,
    read_through seen spans = rev seen ++ prefix /\
    spans = map fst prefix ++ rest /\
    Forall (fun pair => load (fst pair) = Some (snd pair)) prefix /\
    match rest with [] => True | s :: _ => load s = None end.
Proof.
  revert seen. induction spans as [|s spans IH]; intro seen; cbn.
  - exists [],[]. rewrite app_nil_r. auto.
  - destruct (load s) as [v|] eqn:E.
    + destruct (IH ((s,v)::seen)) as [prefix [rest [H [A [B K]]]]].
      exists ((s,v)::prefix),rest. cbn in H. rewrite H, <- app_assoc. cbn.
      split; [reflexivity|]. split; [now rewrite A|]. split; auto.
    + exists [],(s::spans). rewrite app_nil_r. cbn. auto.
Qed.

Theorem completed_only spans :
  Forall (fun pair => load (fst pair) = Some (snd pair)) (successful_after spans).
Proof.
  destruct (read_through_prefix [] spans) as [xs [ys [H [_ [P _]]]]].
  unfold successful_after. rewrite H. exact P.
Qed.

Theorem prefix_exact head value spans :
  exists rest,
    head :: spans = map fst ((head,value)::successful_after spans) ++ rest /\
    match rest with [] => True | s :: _ => load s = None end.
Proof.
  destruct (read_through_prefix [] spans) as [xs [ys [H [A [_ F]]]]].
  exists ys. unfold successful_after. rewrite H. cbn. now rewrite A.
Qed.

Theorem no_fault_crossed seen before failure later :
  load failure = None ->
  read_through seen (before ++ failure :: later) = read_through seen before.
Proof.
  intro E. revert seen. induction before as [|s xs IH]; intro seen; cbn.
  - now rewrite E.
  - destruct (load s); auto.
Qed.

Theorem all_successes prefix rest :
  Forall (fun pair => load (fst pair) = Some (snd pair)) prefix ->
  (match rest with [] => True | s :: _ => load s = None end) ->
  successful_after (map fst prefix ++ rest) = prefix.
Proof.
  intros H K. unfold successful_after.
  enough (Q : forall seen, read_through seen (map fst prefix ++ rest) =
                           rev seen ++ prefix) by apply (Q []).
  induction H as [|[s v] xs L H IH]; intro seen; cbn.
  - rewrite app_nil_r. destruct rest; cbn; [reflexivity|now rewrite K].
  - cbn in L. rewrite L, IH. cbn. now rewrite <- app_assoc.
Qed.
End Prefix.

(** A line pass requires two independent observations. The forward
    reader must have reached the very line the operator named before
    any nonempty unit. The writer's tail must allow the line to be
    passed. It can still be blocked at a different line. *)
Inductive tail_read :=
| Ends_at (complete_bytes : nat)
| Rejected_at (position : nat)
| Cannot_read
| No_log.

Inductive verdict := Revalidate | Wrong_line | Repair | Retry.
Definition same_line requested found past :=
  (requested =? found) && (found <? past).

Definition tail_check found past tail :=
  match tail with
  | Ends_at last => if past <=? last then Revalidate else Wrong_line
  | Rejected_at pos => if pos =? found then Repair else Revalidate
  | Cannot_read => Retry
  | No_log => Wrong_line
  end.

Theorem exact_target requested found past :
  same_line requested found past = true <-> requested = found /\ found < past.
Proof. unfold same_line. rewrite andb_true_iff, Nat.eqb_eq, Nat.ltb_lt. tauto. Qed.

Theorem accepted_tail found past t :
  tail_check found past t = Revalidate <->
  match t with
  | Ends_at n => past <= n
  | Rejected_at pos => pos <> found
  | _ => False
  end.
Proof.
  destruct t as [n|pos| |]; cbn; try (intuition congruence).
  - destruct (past <=? n) eqn:E.
    + apply Nat.leb_le in E. intuition.
    + apply Nat.leb_gt in E. intuition (discriminate || lia).
  - destruct (pos =? found) eqn:E.
    + apply Nat.eqb_eq in E. intuition congruence.
    + apply Nat.eqb_neq in E. intuition.
Qed.

Theorem writer_blocked found past t :
  tail_check found past t = Repair <-> t = Rejected_at found.
Proof.
  destruct t as [n|pos| |]; cbn; try (intuition congruence).
  - destruct (past <=? n); intuition congruence.
  - destruct (pos =? found) eqn:E.
    + apply Nat.eqb_eq in E. intuition congruence.
    + apply Nat.eqb_neq in E. intuition congruence.
Qed.

Section Passage.
Context {S M D : Type}.
Variable holds : S -> bool.

Inductive stop :=
| Exhausted
| Unknown (line past : nat) (before after : M)
| Bad (line past : nat) (mark : M) (digest : D).

Inductive passage :=
| Finished
| Question (before : list S) (head : S) (after : list S)
| Record_gap (line past : nat) (before after : M)
| Require_operator (line past : nat) (mark : M) (digest : D).

Definition at_stop barrier :=
  match barrier with
  | Exhausted => Finished
  | Unknown line past b a => Record_gap line past b a
  | Bad line past m sha => Require_operator line past m sha
  end.

Definition dispatch spans barrier :=
  match select holds spans with
  | Some (before,x,after) => Question before x after
  | None => at_stop barrier
  end.

Theorem gap_only_after_empty spans barrier i j b a :
  dispatch spans barrier = Record_gap i j b a <->
  Forall (fun x => holds x = false) spans /\ barrier = Unknown i j b a.
Proof.
  unfold dispatch, select. rewrite <- (seek_none holds [] spans).
  destruct (seek holds [] spans) as [[[before x] after]|]; destruct barrier;
    cbn; intuition congruence.
Qed.

Theorem line_only_after_empty spans barrier i j m sha :
  dispatch spans barrier = Require_operator i j m sha <->
  Forall (fun x => holds x = false) spans /\ barrier = Bad i j m sha.
Proof.
  unfold dispatch, select. rewrite <- (seek_none holds [] spans).
  destruct (seek holds [] spans) as [[[before x] after]|]; destruct barrier;
    cbn; intuition congruence.
Qed.

Definition line_skip spans barrier requested tail confirmed :=
  match dispatch spans barrier with
  | Require_operator i j m sha =>
    if same_line requested i j then
      match tail_check i j tail with
      | Revalidate => if confirmed : bool then Some (i,j,m,sha) else None
      | _ => None
      end
    else None
  | _ => None
  end.

Theorem skip_only_rejected_line spans barrier requested tail confirmed i j m sha :
  line_skip spans barrier requested tail confirmed = Some (i,j,m,sha) <->
  Forall (fun x => holds x = false) spans /\ barrier = Bad i j m sha /\
  requested = i /\ i < j /\ tail_check i j tail = Revalidate /\ confirmed = true.
Proof.
  unfold line_skip. split.
  - destruct (dispatch spans barrier) as [| | |n p a d] eqn:H; try discriminate.
    destruct (same_line requested n p) eqn:E; [|discriminate].
    destruct (tail_check n p tail) eqn:T; try discriminate.
    destruct confirmed; [|discriminate]. intro K. inversion K; subst.
    apply line_only_after_empty in H. apply exact_target in E. intuition.
  - intros [F [B [-> [L [T ->]]]]].
    rewrite (proj2 (line_only_after_empty spans barrier i j m sha) (conj F B)).
    rewrite (proj2 (exact_target i i j) (conj eq_refl L)), T. reflexivity.
Qed.

Theorem no_quiet_bad spans i j m sha :
  dispatch spans (Bad i j m sha) <> Finished.
Proof.
  unfold dispatch. destruct (select holds spans) as [[[a b] c]|]; discriminate.
Qed.

Theorem no_quiet_unknown spans i j b a :
  dispatch spans (Unknown i j b a) <> Finished.
Proof.
  unfold dispatch. destruct (select holds spans) as [[[p x] rest]|]; discriminate.
Qed.
End Passage.

(** Between the tail read and the final check the file may have
    gained complete rows. If rows needed for the old decision disappeared
    we may no longer assume the writer can get past the target. *)
Definition retained tail rows_end :=
  match tail with
  | Ends_at last => last <=? rows_end
  | Rejected_at pos => pos <? rows_end
  | Cannot_read | No_log => false
  end.

Definition confirm tail rows_end (same_id same_row : bool) :=
  same_id && retained tail rows_end && same_row.

Theorem confirmed_unchanged tail rows_end sid row :
  confirm tail rows_end sid row = true <->
  sid = true /\ row = true /\
  match tail with
  | Ends_at last => last <= rows_end
  | Rejected_at pos => pos < rows_end
  | Cannot_read | No_log => False
  end.
Proof.
  unfold confirm. rewrite !andb_true_iff. destruct tail; unfold retained;
    try rewrite Nat.leb_le; try rewrite Nat.ltb_lt; intuition congruence.
Qed.

Theorem append_still_valid tail rows_end extra :
  confirm tail rows_end true true = true ->
  confirm tail (rows_end + extra) true true = true.
Proof.
  rewrite !confirmed_unchanged. destruct tail; intuition lia.
Qed.

Theorem passed_line_confirmed {S M D} (holds : S -> bool) spans barrier requested
  tail rows_end sid row i j (m : M) (sha : D) :
  line_skip holds spans barrier requested tail (confirm tail rows_end sid row) =
    Some (i,j,m,sha) ->
  requested = i /\ i < j /\ sid = true /\ row = true /\
  barrier = Bad i j m sha /\ tail <> Rejected_at i /\
  Forall (fun x => holds x = false) spans.
Proof.
  rewrite skip_only_rejected_line, confirmed_unchanged.
  intros [E [B [R [L [T [I [H P]]]]]]]. repeat split; auto.
  intro U. subst. rewrite (proj2 (writer_blocked i j _) eq_refl) in T. discriminate.
Qed.

Theorem trailing_fragment_is_not_a_row pos :
  confirm (Rejected_at pos) pos true true = false.
Proof. unfold confirm, retained. now rewrite Nat.ltb_irrefl. Qed.

Theorem unchanged_last_line last :
  confirm (Ends_at last) last true true = true.
Proof. unfold confirm, retained. now rewrite Nat.leb_refl. Qed.

Definition confirm_window tail same_id observed :=
  match observed with
  | Some rows_end => confirm tail rows_end same_id true
  | None => false
  end.

Theorem confirmed_window tail same_id observed :
  confirm_window tail same_id observed = true <->
  exists rows_end, observed = Some rows_end /\ same_id = true /\ retained tail rows_end = true.
Proof.
  destruct observed as [n|]; unfold confirm_window, confirm.
  - rewrite !andb_true_iff. split.
    + intuition eauto.
    + intros [x [K [A B]]]. inversion K; subst. auto.
  - split; [discriminate|intros [? [K _]]; discriminate].
Qed.
(** A restart consumes a second observation of the file's first row.
    An append may turn a previously lost position into a usable
    one. Require a fresh attempt when the extent has changed. *)
Section Restart.
Context {File : Type}.
Variable equal : File -> File -> bool.
Hypothesis spec : forall x y, equal x y = true <-> x = y.

Inductive diagnosis :=
| Different (seen : File)
| Lost_position (offset length : nat)
| No_fault.

Inductive restart :=
| Begin_file (old current : File)
| Begin_again (offset length : nat)
| Check_again
| Refuse.

Definition recover expected saved requested current size fault :=
  if equal requested current then
    match fault with
    | Different seen =>
      if equal seen current && negb (equal expected current)
      then Begin_file expected current
      else Refuse
    | Lost_position offset length =>
      if equal expected current then
        if (offset =? saved) && (length =? size)
        then Begin_again offset length
        else Check_again
      else Refuse
    | No_fault => Refuse
    end
  else Refuse.

Theorem distinct_files expected saved requested current size fault before after :
  recover expected saved requested current size fault = Begin_file before after <->
  requested = current /\ fault = Different current /\ expected <> current /\
  before = expected /\ after = current.
Proof.
  unfold recover. destruct (equal requested current) eqn:R.
  - apply spec in R. destruct fault as [seen| |].
    + destruct (equal seen current && negb (equal expected current)) eqn:E.
      * rewrite andb_true_iff, Bool.negb_true_iff, spec in E.
        destruct E as [A B]. assert (N : expected <> current).
        { intro H. rewrite (proj2 (spec _ _) H) in B. discriminate. }
        intuition congruence.
      * split; [discriminate|]. intros [_ [K [N _]]]. inversion K. subst.
        rewrite (proj2 (spec _ _) eq_refl) in E.
        destruct (equal expected current) eqn:Q; [apply spec in Q; contradiction|discriminate].
    + destruct (equal expected current); destruct ((offset =? saved) && (length =? size)); intuition congruence.
    + intuition congruence.
  - assert (N : requested <> current) by (intro H; rewrite (proj2 (spec _ _) H) in R; discriminate).
    intuition congruence.
Qed.

Theorem lost_at_cursor expected saved requested current size fault offset length :
  recover expected saved requested current size fault = Begin_again offset length <->
  requested = current /\ expected = current /\ fault = Lost_position saved size /\
  offset = saved /\ length = size.
Proof.
  unfold recover. destruct (equal requested current) eqn:R.
  - apply spec in R. destruct fault as [seen|at_line extent|].
    + destruct (equal seen current && negb (equal expected current)); intuition congruence.
    + destruct (equal expected current) eqn:E.
      * apply spec in E. destruct ((at_line =? saved) && (extent =? size)) eqn:H.
        -- rewrite andb_true_iff, !Nat.eqb_eq in H. intuition congruence.
        -- split; [discriminate|]. intros [_ [_ [K _]]]. inversion K. subst.
           rewrite !Nat.eqb_refl in H. discriminate.
      * assert (N : expected <> current) by (intro H; rewrite (proj2 (spec _ _) H) in E; discriminate).
        intuition congruence.
    + intuition congruence.
  - assert (N : requested <> current) by (intro H; rewrite (proj2 (spec _ _) H) in R; discriminate).
    intuition congruence.
Qed.

Theorem restored_before_restart id saved short size :
  short <> size ->
  recover id saved id id size (Lost_position saved short) = Check_again.
Proof.
  intro N. unfold recover. rewrite (proj2 (spec id id) eq_refl), Nat.eqb_refl.
  rewrite (proj2 (Nat.eqb_neq _ _) N). reflexivity.
Qed.

Theorem restart_never_healthy expected saved requested current size :
  recover expected saved requested current size No_fault = Refuse.
Proof. unfold recover. now destruct (equal requested current). Qed.
End Restart.

(** A file of the same length can already have been repaired. *)
Definition still_lost {F} saved size (again : @diagnosis F) :=
  match again with
  | Lost_position offset length => (offset =? saved) && (length =? size)
  | No_fault | Different _ => false
  end.

Theorem fresh_fault {F} saved size (again : @diagnosis F) :
  still_lost saved size again = true <-> again = Lost_position saved size.
Proof.
  destruct again; cbn; try (intuition congruence).
  rewrite andb_true_iff, !Nat.eqb_eq. intuition congruence.
Qed.

Theorem position_hole_exact {F} eq
  (spec : forall x y : F, eq x y = true <-> x = y)
  old cursor request observed extent fault again saved size :
  recover eq old cursor request observed extent fault = Begin_again saved size ->
  still_lost (F:=F) saved size again = true ->
  old = request /\ request = observed /\ cursor = saved /\ extent = size /\
  fault = Lost_position cursor extent /\ again = fault.
Proof.
  rewrite (lost_at_cursor eq spec), fresh_fault. intuition congruence.
Qed.

(** Even the second diagnosis can span an append. The last sample
    must still name the same file and extent. *)
Definition seal_position {F} saved size (again : @diagnosis F)
    (same_prefix : bool) final_size :=
  still_lost saved size again && same_prefix && (size =? final_size).

Theorem position_sealed {F} saved size (again : @diagnosis F) same_prefix final_size :
  seal_position saved size again same_prefix final_size = true <->
  again = Lost_position saved size /\ same_prefix = true /\ size = final_size.
Proof.
  unfold seal_position. rewrite !andb_true_iff, fresh_fault, Nat.eqb_eq. tauto.
Qed.

Theorem append_during_diagnosis {F} saved size (again : @diagnosis F) same_prefix final_size :
  size < final_size -> seal_position saved size again same_prefix final_size = false.
Proof.
  intros L. destruct (seal_position saved size again same_prefix final_size) eqn:E; [|reflexivity].
  rewrite position_sealed in E. lia.
Qed.
