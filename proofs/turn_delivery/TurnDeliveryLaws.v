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

(** A journal record is the commit point. The snapshot and Memory
    effects are handled separately. No update can silently wrap the
    machine sequence number. *)
Definition number_after limit previous :=
  if previous <? limit then Some (S previous) else None.

Theorem next_number limit previous number :
  number_after limit previous = Some number <->
  number = S previous /\ number <= limit.
Proof.
  unfold number_after. destruct (previous <? limit) eqn:H.
  - apply Nat.ltb_lt in H. split; [intro E; injection E; lia|intros [-> _]; reflexivity].
  - apply Nat.ltb_ge in H. split; [discriminate|lia].
Qed.

Theorem exhaustion_closed limit previous :
  number_after limit previous = None <-> limit <= previous.
Proof.
  unfold number_after. destruct (previous <? limit) eqn:E.
  - apply Nat.ltb_lt in E. split; [discriminate|lia].
  - apply Nat.ltb_ge in E. split; auto.
Qed.

(** A whole row moves to a later byte. A partial pass remains
    at its own row and must not land on the previous item. The order
    between different items comes from the segment reader. *)
Inductive boundary := Complete | Partial (different : bool).

Definition progression saved line after ending :=
  (saved <=? line) &&
  match ending with
  | Complete => line <? after
  | Partial different => (line =? after) && different
  end.

Theorem whole_progress saved line after :
  progression saved line after Complete = true <-> saved <= line < after.
Proof.
  unfold progression. rewrite andb_true_iff, Nat.leb_le, Nat.ltb_lt. tauto.
Qed.

Theorem inside_progress saved line after fresh :
  progression saved line after (Partial fresh) = true <->
  saved <= line /\ line = after /\ fresh = true.
Proof.
  unfold progression. rewrite !andb_true_iff, Nat.leb_le, Nat.eqb_eq. tauto.
Qed.

Theorem no_backwards saved line after ending :
  progression saved line after ending = true -> saved <= after.
Proof.
  destruct ending; [rewrite whole_progress|rewrite inside_progress]; intuition lia.
Qed.

Theorem whole_only_once saved line after next :
  progression saved line after Complete = true ->
  forall ending, progression after line next ending = false.
Proof.
  rewrite whole_progress. intros H ending. unfold progression.
  rewrite (proj2 (Nat.leb_gt after line) (proj2 H)). reflexivity.
Qed.

Theorem item_only_once saved line after :
  progression saved line after (Partial false) = false.
Proof. unfold progression. now rewrite !andb_false_r. Qed.

Section Journal.
Context {File Mark Within Text : Type}.

Record position := Cursor {
  identity : File;
  offset : nat;
  through : option (nat * Within);
  covered : Mark;
  working : option Text
}.

Inductive movement :=
| Keep (work : option Text)
| Move (line : nat) (within : Within) (next : nat) (mark : Mark)
       (ending : boundary) (work : option Text)
| Restart (file : File) (first : Mark).

Definition update (previous replacement : option Text) :=
  match replacement with None => previous | Some _ => replacement end.

Definition move (c : position) action :=
  match action with
  | Keep work =>
    Some (Cursor (identity c) (offset c) (through c) (covered c) (update (working c) work))
  | Move line w next mark ending work =>
    if progression (offset c) line next ending then
      Some (Cursor (identity c) next (Some (line,w)) mark (update (working c) work))
    else None
  | Restart file first =>
    Some (Cursor file 0 None first (working c))
  end.

Theorem ordinary_commit c work next :
  move c (Keep work) = Some next ->
  identity next = identity c /\ offset next = offset c /\ through next = through c /\
  covered next = covered c /\ working next = update (working c) work.
Proof. intro E. inversion E. repeat split. Qed.

Theorem untouched c : move c (Keep None) = Some c.
Proof. now destruct c. Qed.

Theorem on_restart c file first :
  move c (Restart file first) = Some (Cursor file 0 None first (working c)).
Proof. reflexivity. Qed.

Theorem read_exact c row w n mark ending work after :
  move c (Move row w n mark ending work) = Some after <->
  progression (offset c) row n ending = true /\
  after = Cursor (identity c) n (Some (row,w)) mark (update (working c) work).
Proof.
  cbn. destruct (progression (offset c) row n ending); intuition congruence.
Qed.

Theorem skip_preserves_work c row w n mark ending after :
  move c (Move row w n mark ending None) = Some after ->
  identity after = identity c /\ through after = Some (row,w) /\
  covered after = mark /\ working after = working c /\ offset c <= offset after.
Proof.
  rewrite read_exact. intros [P ->]. cbn. repeat split. now pose proof (no_backwards _ _ _ _ P).
Qed.

Theorem restart_required c action after :
  move c action = Some after ->
  identity after <> identity c \/ offset after < offset c ->
  exists file first, action = Restart file first.
Proof.
  destruct action as [work|row w n m e work|file first]; intros H E.
  - apply ordinary_commit in H. destruct H as [A [B _]]. intuition lia.
  - apply read_exact in H. destruct H as [P ->]. cbn in E.
    apply no_backwards in P. intuition lia.
  - eauto.
Qed.
End Journal.

(** Only restarts may use file-loss causes. Gaps and rejected rows
    always move past one entire row. *)
Inductive cause (F M : Type) :=
| Content
| Unknown_span (after : M)
| Refused_line (where_ : nat)
| Replaced (previous next : F)
| Cut (where_ : nat).
Arguments Content {F M}.
Arguments Unknown_span {F M}.
Arguments Refused_line {F M}.
Arguments Replaced {F M}.
Arguments Cut {F M}.

Definition allows_pass {F M} (equal : M -> M -> bool) (hole : cause F M) line mark ending :=
  match hole, ending with
  | Content, _ => true
  | Unknown_span after, Complete => equal after mark
  | Refused_line n, Complete => n =? line
  | _, _ => false
  end.

Definition allows_restart {F M} (equal : F -> F -> bool)
    (hole : cause F M) file offset start :=
  match hole with
  | Replaced previous next =>
    equal file previous && equal start next && negb (equal file start)
  | Cut n => equal file start && (n =? offset)
  | _ => false
  end.

Theorem pass_reason {F M} (equal : M -> M -> bool)
    (spec : forall x y, equal x y = true <-> x = y) (hole : cause F M) line mark ending :
  allows_pass equal hole line mark ending = true <->
  hole = Content \/
  ending = Complete /\ (hole = Unknown_span mark \/ hole = Refused_line line).
Proof.
  destruct hole; destruct ending; cbn; try rewrite spec; try rewrite Nat.eqb_eq; intuition congruence.
Qed.

Theorem restart_reason {F M} (equal : F -> F -> bool)
    (spec : forall x y, equal x y = true <-> x = y) (hole : cause F M) file offset start :
  allows_restart equal hole file offset start = true <->
  (file <> start /\ hole = Replaced file start) \/
  (file = start /\ hole = Cut offset).
Proof.
  assert (N : negb (equal file start) = true <-> file <> start).
  { rewrite Bool.negb_true_iff. now rewrite <- not_true_iff_false, spec. }
  destruct hole; cbn; try rewrite !andb_true_iff; try rewrite N;
    try rewrite !spec; try rewrite Nat.eqb_eq; intuition congruence.
Qed.

Theorem disjoint_skips {F M} (equal : F -> F -> bool) (same : M -> M -> bool)
    (hole : cause F M) file offset start line mark ending :
  allows_pass same hole line mark ending = true ->
  allows_restart equal hole file offset start = false.
Proof. destruct hole; destruct ending; cbn; congruence. Qed.

(** A segment change can return to an earlier store, so the name
    ordering across stores belongs to the content reader. Within a
    store its own coordinate must advance on the same row. *)
Definition item_advanced same_line_ same_store previous current :=
  negb (same_line_ && same_store) || (previous <? current).

Theorem same_store_progress previous current :
  item_advanced true true previous current = true <-> previous < current.
Proof. unfold item_advanced. cbn. apply Nat.ltb_lt. Qed.

Theorem distinct_row_or_store a b previous current :
  a = false \/ b = false -> item_advanced a b previous current = true.
Proof. unfold item_advanced. destruct a, b; cbn; intuition congruence. Qed.

(** The file system can report an error after a durable append. Its
    recovery read must witness this exact slot. An equal decoded line
    elsewhere in the journal is not an acknowledgement. *)
Inductive resolution := Recorded | Did_not_land | Diverged.

Definition resolve slot last_at rows_end (same_candidate same_old : bool) :=
  if (slot =? last_at) && (slot <? rows_end) && same_candidate then Recorded
  else if (slot =? rows_end) && same_old then Did_not_land
       else Diverged.

Theorem recorded_at_slot slot last_at rows_end candidate previous :
  resolve slot last_at rows_end candidate previous = Recorded <->
  slot = last_at /\ slot < rows_end /\ candidate = true.
Proof.
  unfold resolve. destruct ((slot =? last_at) && (slot <? rows_end) && candidate) eqn:E.
  - rewrite !andb_true_iff, Nat.eqb_eq, Nat.ltb_lt in E. tauto.
  - split.
    + destruct ((slot =? rows_end) && previous); discriminate.
    + intros [-> [H ->]]. rewrite Nat.eqb_refl, (proj2 (Nat.ltb_lt _ _) H) in E. discriminate.
Qed.

Theorem unchanged_slot slot last_at rows_end candidate previous :
  resolve slot last_at rows_end candidate previous = Did_not_land <->
  slot = rows_end /\ previous = true.
Proof.
  unfold resolve. destruct ((slot =? last_at) && (slot <? rows_end) && candidate) eqn:E.
  - rewrite !andb_true_iff, Nat.eqb_eq, Nat.ltb_lt in E. split; [discriminate|intuition lia].
  - rewrite <- Nat.eqb_eq, <- andb_true_iff.
    destruct ((slot =? rows_end) && previous); intuition congruence.
Qed.

Theorem extra_line_diverges slot last_at rows_end previous :
  slot < last_at -> last_at < rows_end ->
  resolve slot last_at rows_end true previous = Diverged.
Proof.
  intros H K. unfold resolve.
  rewrite (proj2 (Nat.eqb_neq slot last_at) ltac:(lia)),
    (proj2 (Nat.eqb_neq slot rows_end) ltac:(lia)). reflexivity.
Qed.

Definition publish {A} (before after : A) outcome :=
  match outcome with
  | Recorded => after
  | Did_not_land | Diverged => before
  end.

Theorem interrupted {A} (before after : A) outcome :
  outcome <> Recorded -> publish before after outcome = before.
Proof. destruct outcome; intuition. Qed.

(** Seeing bytes when the write reported an error is not a receipt.
    Synced_row witnesses both fsyncs and the checked path binding. *)
Section Durability.
Context {Row : Type}.
Variable same : Row -> Row -> bool.

Inductive observation :=
| Unconfirmed
| Unreadable
| Empty
| Synced_row (at_line past : nat) (row : Row).

Inductive acknowledgement :=
| Committed (past : nat)
| Need_boot
| Broken
| Conflict (observed : option Row).

Definition same_previous row previous :=
  match previous with Some known => same row known | None => false end.

Definition reconcile slot previous candidate evidence :=
  match evidence with
  | Unconfirmed => Need_boot
  | Unreadable => Broken
  | Empty => Conflict None
  | Synced_row at_line past row =>
    match resolve slot at_line past (same row candidate) (same_previous row previous) with
    | Recorded => Committed past
    | Did_not_land => Need_boot
    | Diverged => Conflict (Some row)
    end
  end.

Theorem requires_sync slot previous candidate evidence past :
  reconcile slot previous candidate evidence = Committed past <->
  exists row, evidence = Synced_row slot past row /\ slot < past /\ same row candidate = true.
Proof.
  split.
  - destruct evidence as [| | |i j r]; cbn; try discriminate.
    destruct (resolve slot i j (same r candidate) (same_previous r previous)) eqn:E; try discriminate.
    apply recorded_at_slot in E. intro H. inversion H. destruct E as [A [B C]]. exists r.
    intuition congruence.
  - intros [row [-> [L C]]]. cbn.
    rewrite (proj2 (recorded_at_slot slot slot past (same row candidate) (same_previous row previous)))
      by auto. reflexivity.
Qed.

Theorem no_unsynced_approval slot previous candidate :
  reconcile slot previous candidate Unconfirmed = Need_boot.
Proof. reflexivity. Qed.

Theorem resync_replays_once slot old line next :
  slot < next -> same line line = true ->
  reconcile slot old line (Synced_row slot next line) = Committed next.
Proof. intros H E. apply requires_sync. exists line. auto. Qed.
End Durability.
