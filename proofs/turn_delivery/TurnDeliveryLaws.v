(** Which unit the Memory writer must try next, which hole an operator
    can pass and what a durable position accounts for. *)
From Stdlib Require Import List Bool Arith Lia.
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

(** The working state is one text. Each answer writes it from what its
    question showed, and it goes to the next question and into the Keeper's
    requests. A history clear ends the conversation that text is about. The
    turn log holds the clear as a line of its own, so the reader meets it in
    order. *)
Inductive conversation :=
| Goes_on
    (* The range passes no clear. *)
| Starts_over
    (* A clear came before anything the range shows. *)
| Ended.
    (* The range ends with a clear. *)

Definition update {Text} (previous replacement : option Text) :=
  match replacement with None => previous | Some _ => replacement end.

Definition shown_work {Text} (range : conversation) (previous : option Text) :=
  match range with
  | Starts_over => None
  | Goes_on | Ended => previous
  end.

Definition left_work {Text} (range : conversation) (previous own : option Text) :=
  match range with
  | Goes_on => update previous own
  | Starts_over => own
  | Ended => None
  end.

Section Conversations.
Context {A : Type}.

(** [holds]: the unit has something to read. [clears]: a history clear closed
    the unit, and what it holds is of the conversation the clear ended. A
    unit read partway has not reached its clear. *)
Variables holds clears : A -> bool.

Definition ends_range (read_some cleared : bool) := read_some && cleared.

(** What one question reads of the unread units: it stops right after a
    clear once there was something to read on the way to it. *)
Fixpoint in_one_question (read_some : bool) (rows : list A) : list A :=
  match rows with
  | [] => []
  | x :: rest =>
    let read_some := read_some || holds x in
    if ends_range read_some (clears x) then [x]
    else x :: in_one_question read_some rest
  end.

Fixpoint follow (read_some : bool) (so_far : conversation) (rows : list A) :=
  match rows with
  | [] => so_far
  | x :: rest =>
    let read_some := read_some || holds x in
    if clears x
    then if read_some then Ended else follow read_some Starts_over rest
    else follow read_some so_far rest
  end.

Definition conversation_of (rows : list A) := follow false Goes_on rows.

(** A conversation is named by how many clears came before it. [after_rows]
    is the one the next unit is in, [texts] the ones the units hold text
    of. *)
Fixpoint after_rows (n : nat) (rows : list A) :=
  match rows with
  | [] => n
  | x :: rest => after_rows (if clears x then S n else n) rest
  end.

Fixpoint texts (n : nat) (rows : list A) : list nat :=
  match rows with
  | [] => []
  | x :: rest =>
    (if holds x then [n] else []) ++ texts (if clears x then S n else n) rest
  end.

(** An operator's restart begins another reading: the file as it is by then,
    from its first line. That can be another log, or a restored copy without
    the lines that came later. Nobody can say whether the last reading still
    had a clear ahead of it, so a conversation is named by its reading too. *)
Definition named (reading n : nat) (rows : list A) : list (nat * nat) :=
  map (pair reading) (texts n rows).

Definition goes_on_in (reading n : nat) (t : nat * nat) :=
  fst t = reading /\ n <= snd t.

Definition held {T} (work : option (list T)) :=
  match work with None => [] | Some text => text end.

Lemma follow_no_clear rows n read_some so_far :
  follow read_some so_far rows = Goes_on ->
  so_far = Goes_on /\ after_rows n rows = n /\ Forall (fun t => n <= t) (texts n rows).
Proof.
  revert n read_some so_far.
  induction rows as [|x rows IH]; intros n read_some so_far F; cbn in *; [auto|].
  destruct (clears x).
  - destruct (read_some || holds x); [discriminate|].
    apply (IH (S n)) in F. destruct F as [F _]. discriminate.
  - destruct (IH n _ _ F) as [E [N T]]. split; [exact E|]. split; [exact N|].
    destruct (holds x); cbn; auto.
Qed.

Lemma follow_something_read rows n so_far :
  follow true so_far rows <> Ended ->
  after_rows n rows = n /\ Forall (fun t => n <= t) (texts n rows).
Proof.
  revert n. induction rows as [|x rows IH]; intros n F; cbn in *; [auto|].
  destruct (clears x); [congruence|].
  destruct (IH n F) as [N T]. split; [exact N|]. destruct (holds x); cbn; auto.
Qed.

Lemma follow_starts_over rows n read_some so_far :
  follow read_some so_far rows = Starts_over ->
  Forall (fun t => after_rows n rows <= t) (texts n rows).
Proof.
  revert n read_some so_far.
  induction rows as [|x rows IH]; intros n read_some so_far F; cbn in *; [constructor|].
  destruct (holds x) eqn:H.
  - rewrite orb_true_r in F. destruct (clears x); [discriminate|].
    destruct (follow_something_read rows n so_far) as [N T]; [congruence|].
    rewrite N. cbn. auto.
  - rewrite orb_false_r in F. cbn.
    destruct (clears x); [destruct read_some; [discriminate|]|]; eapply IH; exact F.
Qed.

Lemma named_from reading n m rows :
  Forall (fun t => m <= t) (texts n rows) ->
  Forall (goes_on_in reading m) (named reading n rows).
Proof.
  unfold named. rewrite Forall_map. apply Forall_impl. unfold goes_on_in. auto.
Qed.

(** The work an answer leaves holds no text of a conversation cleared before
    the place reading reached, when it was written from what the question
    showed and the work before it held none either. *)
Theorem the_work_is_of_what_follows_the_clear rows reading n work own :
  Forall (goes_on_in reading n) (held work) ->
  incl (held own)
    (held (shown_work (conversation_of rows) work) ++ named reading n rows) ->
  Forall (goes_on_in reading (after_rows n rows))
    (held (left_work (conversation_of rows) work own)).
Proof.
  unfold conversation_of. intros Old Own.
  destruct (follow false Goes_on rows) eqn:F; cbn [left_work shown_work held app] in *.
  - destruct (follow_no_clear rows n _ _ F) as [_ [N T]]. rewrite N.
    destruct own as [text|]; cbn [update held] in *; [|exact Old].
    apply (named_from reading) in T. rewrite Forall_forall in *.
    intros t I. apply Own, in_app_iff in I. destruct I; auto.
  - pose proof (named_from reading _ _ (follow_starts_over rows n _ _ F)) as T.
    rewrite Forall_forall in *. intros t I. apply T, Own, I.
  - constructor.
Qed.

Inductive writing :=
| Reads (rows : list A) (own : option (list (nat * nat)))
| Makes_room (own : option (list (nat * nat)))
| Reads_again. (* An operator's restart. *)

(** Where reading stands, and the work on the last line. *)
Record progress := Progress {
  reading : nat;
  clears_passed : nat;
  work_left : option (list (nat * nat))
}.

Definition at_first := Progress 0 0 None.

Definition wrote (s : progress) (w : writing) :=
  match w with
  | Reads rows own =>
    Progress (reading s) (after_rows (clears_passed s) rows)
      (left_work (conversation_of rows) (work_left s) own)
  | Makes_room own =>
    Progress (reading s) (clears_passed s) (update (work_left s) own)
  | Reads_again => Progress (S (reading s)) 0 None
  end.

Definition from_its_question (s : progress) (w : writing) :=
  match w with
  | Reads rows own =>
    incl (held own)
      (held (shown_work (conversation_of rows) (work_left s))
       ++ named (reading s) (clears_passed s) rows)
  | Makes_room own => incl (held own) (held (work_left s))
  | Reads_again => True
  end.

Fixpoint all_from_their_questions s ws :=
  match ws with
  | [] => True
  | w :: rest => from_its_question s w /\ all_from_their_questions (wrote s w) rest
  end.

Definition holds_what_goes_on (s : progress) :=
  Forall (goes_on_in (reading s) (clears_passed s)) (held (work_left s)).

(** Whatever answers, skips and restarts come, on whatever logs. *)
Theorem no_cleared_work_is_handed_on ws s :
  holds_what_goes_on s ->
  all_from_their_questions s ws ->
  holds_what_goes_on (fold_left wrote ws s).
Proof.
  unfold holds_what_goes_on.
  revert s. induction ws as [|w ws IH]; intros [r n work] Old Q; cbn in *; [exact Old|].
  destruct Q as [Q Rest]. apply IH; [|exact Rest].
  destruct w as [rows own|own|]; cbn in *.
  - now apply the_work_is_of_what_follows_the_clear.
  - destruct own as [text|]; cbn in *; [|exact Old].
    rewrite Forall_forall in *. auto.
  - constructor.
Qed.

(** What a question leaves for the next one starts right after the clear. *)
Theorem a_question_stops_at_the_clear rows read_some :
  exists rest, rows = in_one_question read_some rows ++ rest /\
    (rest = [] \/ exists before x,
      in_one_question read_some rows = before ++ [x] /\ clears x = true).
Proof.
  revert read_some. induction rows as [|x rows IH]; intro read_some; cbn.
  - exists []. auto.
  - unfold ends_range. destruct ((read_some || holds x) && clears x) eqn:E.
    + exists rows. split; [reflexivity|]. right. exists [], x.
      apply andb_true_iff in E. tauto.
    + destruct (IH (read_some || holds x)) as [rest [R K]]. exists rest.
      split; [cbn; now rewrite <- R|]. destruct K as [->|[before [y [W C]]]]; [auto|].
      right. exists (x :: before), y. rewrite W. auto.
Qed.

Lemma an_ended_question_ends_with_its_clear rows read_some so_far :
  so_far <> Ended ->
  follow read_some so_far (in_one_question read_some rows) = Ended ->
  exists before x, in_one_question read_some rows = before ++ [x] /\ clears x = true.
Proof.
  revert read_some so_far.
  induction rows as [|x rows IH]; intros read_some so_far S F; cbn in *; [congruence|].
  unfold ends_range in *. destruct ((read_some || holds x) && clears x) eqn:E.
  - exists [], x. apply andb_true_iff in E. tauto.
  - cbn in F. assert (N : exists sf, sf <> Ended /\
      follow (read_some || holds x) sf (in_one_question (read_some || holds x) rows) = Ended).
    { destruct (clears x).
      - rewrite andb_true_r in E. rewrite E in F |- *. exists Starts_over. split; [discriminate|exact F].
      - exists so_far. auto. }
    destruct N as [sf [Sf N]]. destruct (IH _ _ Sf N) as [before [y [W C]]].
    exists (x :: before), y. rewrite W. auto.
Qed.

Lemma texts_before rows n :
  Forall (fun t => t <= after_rows n rows) (texts n rows).
Proof.
  revert n. induction rows as [|x rows IH]; intro n; cbn; [constructor|].
  assert (G : forall m rs, m <= after_rows m rs).
  { intros m rs. revert m. induction rs as [|y rs IHr]; intro m; cbn; [lia|].
    specialize (IHr (if clears y then S m else m)). destruct (clears y); lia. }
  apply Forall_app. split; [|apply IH].
  destruct (holds x); constructor; [|constructor].
  specialize (G (if clears x then S n else n) rows). destruct (clears x); lia.
Qed.

Lemma after_app before n x :
  after_rows n (before ++ [x]) = if clears x then S (after_rows n before) else after_rows n before.
Proof.
  revert n. induction before as [|y before IH]; intro n; cbn; [now destruct (clears x)|apply IH].
Qed.

Lemma texts_app before n x :
  texts n (before ++ [x]) = texts n before ++ (if holds x then [after_rows n before] else []).
Proof.
  revert n. induction before as [|y before IH]; intro n; cbn.
  - now rewrite app_nil_r.
  - now rewrite IH, app_assoc.
Qed.

(** Dropping the work loses nothing of the conversation that goes on: a
    question that ends with a clear showed only what came before it. *)
Theorem only_cleared_text_is_dropped rows n :
  conversation_of (in_one_question false rows) = Ended ->
  Forall (fun t => t < after_rows n (in_one_question false rows))
    (texts n (in_one_question false rows)).
Proof.
  unfold conversation_of. intro F. assert (S : Goes_on <> Ended) by discriminate.
  destruct (an_ended_question_ends_with_its_clear rows _ S F) as [before [x [W C]]].
  rewrite W, after_app, texts_app, C. apply Forall_app. split.
  - eapply Forall_impl; [|apply texts_before]. cbn. lia.
  - destruct (holds x); auto.
Qed.

Theorem without_a_clear_nothing_changes rows (previous own : option (list nat)) :
  Forall (fun x => clears x = false) rows ->
  in_one_question false rows = rows /\ conversation_of rows = Goes_on /\
  shown_work (conversation_of rows) previous = previous /\
  left_work (conversation_of rows) previous own = update previous own.
Proof.
  intro N. assert (Q : forall r sf, in_one_question r rows = rows /\ follow r sf rows = sf).
  { induction N as [|x rows C N IH]; intros r sf; cbn; [auto|].
    unfold ends_range. rewrite C, andb_false_r.
    destruct (IH (r || holds x) sf) as [E F]. now rewrite E, F. }
  destruct (Q false Goes_on) as [E F]. unfold conversation_of. rewrite F. auto.
Qed.
End Conversations.

(** Keeping the work across a clear, as a skip or an answer of [null] did,
    hands the next request text of the conversation the operator cleared. *)
Theorem kept_work_outlives_its_clear :
  let holds := fun b : bool => negb b in let clears := fun b : bool => b in
  let work := Some [0] in
  conversation_of holds clears [true] = Starts_over /\
  after_rows clears 0 [true] = 1 /\
  ~ Forall (fun t => after_rows clears 0 [true] <= t) (held (update work None)) /\
  left_work (conversation_of holds clears [true]) work None = None.
Proof.
  repeat split. cbn. intro F. inversion F. lia.
Qed.

(** Keeping it across a restart, as the earlier rule did, hands on what the
    last reading made, though the log may have lost the clear that ended it. *)
Theorem work_kept_over_a_restart_is_of_the_last_reading :
  let before := Progress 0 0 (Some [(0, 0)]) in
  holds_what_goes_on before /\
  ~ holds_what_goes_on (Progress 1 0 (work_left before)).
Proof.
  split.
  - repeat constructor.
  - intro F. inversion F as [|t rest [R _] _]. discriminate R.
Qed.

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
       (ending : boundary) (range : conversation) (work : option Text)
| Restart (file : File) (first : Mark).

Definition move (c : position) action :=
  match action with
  | Keep work =>
    Some (Cursor (identity c) (offset c) (through c) (covered c) (update (working c) work))
  | Move line w next mark ending range work =>
    if progression (offset c) line next ending then
      Some (Cursor (identity c) next (Some (line,w)) mark
              (left_work range (working c) work))
    else None
  | Restart file first => Some (Cursor file 0 None first None)
  end.

Theorem ordinary_commit c work next :
  move c (Keep work) = Some next ->
  identity next = identity c /\ offset next = offset c /\ through next = through c /\
  covered next = covered c /\ working next = update (working c) work.
Proof. intro E. inversion E. repeat split. Qed.

Theorem untouched c : move c (Keep None) = Some c.
Proof. now destruct c. Qed.

Theorem on_restart c file first :
  move c (Restart file first) = Some (Cursor file 0 None first None).
Proof. reflexivity. Qed.

Theorem read_exact c row w n mark ending range work after :
  move c (Move row w n mark ending range work) = Some after <->
  progression (offset c) row n ending = true /\
  after = Cursor (identity c) n (Some (row,w)) mark (left_work range (working c) work).
Proof.
  cbn. destruct (progression (offset c) row n ending); intuition congruence.
Qed.

Theorem skip_preserves_work c row w n mark ending after :
  move c (Move row w n mark ending Goes_on None) = Some after ->
  identity after = identity c /\ through after = Some (row,w) /\
  covered after = mark /\ working after = working c /\ offset c <= offset after.
Proof.
  rewrite read_exact. intros [P ->]. cbn. repeat split. now pose proof (no_backwards _ _ _ _ P).
Qed.

(** A skip shows no question, so it can only keep the work or, past a clear,
    drop it. *)
Theorem skip_past_a_clear_drops_the_work c row w n mark ending range after :
  range <> Goes_on ->
  move c (Move row w n mark ending range None) = Some after ->
  working after = None.
Proof.
  intros R M. apply read_exact in M. destruct M as [_ ->]. cbn.
  destruct range; [contradiction|reflexivity|reflexivity].
Qed.

Theorem restart_required c action after :
  move c action = Some after ->
  identity after <> identity c \/ offset after < offset c ->
  exists file first, action = Restart file first.
Proof.
  destruct action as [work|row w n m e range work|file first]; intros H E.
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

(** An occurrence is a message at a particular place on input, even
    when two occurrences name the same message. Natural numbers stand
    for message identities, cursor coordinates, marks and digests. The
    history here is logical, including records rolled into checkpoints.
    The product need not keep a second list of the lost occurrences. *)
Module Coverage.
Inductive duty :=
| Item (name : nat)
| Gap (row before after : nat)
| Rejected (row digest : nat).

Inductive disposition := Delivered | Missing | Operator | Too_large.

Inductive loss :=
| File_changed (old current : nat)
| Position_gone (saved length : nat).

Inductive note :=
| Passed (name : nat) (how : disposition)
| Recorded_gap (row before after : nat)
| Skipped_line (row digest : nat)
| Left_behind (why : loss) (unavailable : list duty).

Definition explains n :=
  match n with
  | Passed name _ => [Item name]
  | Recorded_gap i b a => [Gap i b a]
  | Skipped_line i d => [Rejected i d]
  | Left_behind _ pending => pending
  end.

Definition covered_by ns := flat_map explains ns.

(** A single commit can account for a mixed range of items and
    missing parts. It ends before a structural stop. *)
Fixpoint batch todo choices {struct choices} :=
  match choices with
  | [] => Some ([],todo)
  | how :: more =>
    match todo with
    | Item name :: rest =>
      match batch rest more with
      | Some (notes,after) => Some (Passed name how :: notes,after)
      | None => None
      end
    | _ => None
    end
  end.

Theorem batch_exact todo choices notes rest :
  batch todo choices = Some (notes,rest) ->
  todo = covered_by notes ++ rest /\
  length notes = length choices /\
  Forall (fun n => exists x how, n = Passed x how) notes.
Proof.
  revert todo notes rest.
  induction choices as [|how more IH]; intros todo notes rest H; cbn in H.
  - inversion H; subst. repeat constructor.
  - destruct todo as [|[name| |] todo]; try discriminate.
    destruct (batch todo more) as [[ns tail]|] eqn:E; [|discriminate].
    inversion H; subst. destruct (IH _ _ _ E) as [A [B F]].
    cbn. split; [now rewrite A|]. split; [now rewrite B|]. constructor; eauto.
Qed.

Inductive status := Current | No_file | Invalid (why : loss).

Record state := State {
  source : list duty;
  history : list note;
  unread : list duty;
  file : status;
  sequence : nat;
  limit : nat
}.

Definition start n maximum := State [] [] [] Current n maximum.
Definition initial := start 0 8.
Definition arrive s more :=
  State (source s ++ more) (history s) (unread s ++ more) (file s) (sequence s) (limit s).
Definition write s ns todo :=
  State (source s) (history s ++ ns) todo (file s) (S (sequence s)) (limit s).
Definition with_file s f := State (source s) (history s) (unread s) f (sequence s) (limit s).
Definition restart s why rows :=
  State (source s ++ rows)
    (history s ++ [Left_behind why (unread s)]) rows Current (S (sequence s)) (limit s).
Definition room s := number_after (limit s) (sequence s) = Some (S (sequence s)).

Record probe := Probe {
  target : nat;
  past : nat;
  mark : nat;
  tail : tail_read;
  same_file : bool;
  verified_end : option nat
}.

(** The rejected head is already the first outstanding duty. A
    verified end is available only after checking the row bytes. *)
Definition authorized i (digest : nat) p :=
  line_skip (fun _ : unit => false) [] (Bad i (past p) (mark p) digest)
    (target p) (tail p) (confirm_window (tail p) (same_file p) (verified_end p))
  = Some (i,past p,mark p,digest).

Record sample := Sample {
  old_id : nat;
  saved : nat;
  operator_id : nat;
  current_id : nat;
  extent : nat;
  reason : @diagnosis nat;
  again : @diagnosis nat;
  same_prefix : bool;
  final_size : nat;
  restored : list duty
}.

Definition restart_cause e :=
  match recover Nat.eqb (old_id e) (saved e) (operator_id e) (current_id e)
                       (extent e) (reason e) with
  | Begin_file old current => Some (File_changed old current)
  | Begin_again n size =>
    if seal_position n size (again e) (same_prefix e) (final_size e)
    then Some (Position_gone n size) else None
  | Refuse | Check_again => None
  end.

Inductive packet :=
| Range (choices : list disposition)
| Unknown_row
| Bad_row (p : probe)
| Rescan (e : sample)
| Unrelated.

Inductive label := Observe | Recorded_commit (what : packet).

(** A label fixes the evidence. An accepted range is one whole batch
    from the content reader, including its missing parts. One journal
    number is consumed even when a later snapshot publication fails.
    [Restored] is a new successful observation at the original cursor.
    It changes neither the position nor the accounting. *)
Inductive step : label -> state -> state -> Prop :=
| Append s more : file s = Current -> step Observe s (arrive s more)
| Read s how more notes rest :
    room s -> file s = Current ->
    batch (unread s) (how :: more) = Some (notes,rest) ->
    step (Recorded_commit (Range (how :: more))) s (write s notes rest)
| Note_gap s i b a rest :
    room s -> file s = Current -> unread s = Gap i b a :: rest ->
    step (Recorded_commit Unknown_row) s (write s [Recorded_gap i b a] rest)
| Skip_line s i digest rest p :
    room s -> file s = Current -> unread s = Rejected i digest :: rest ->
    authorized i digest p ->
    step (Recorded_commit (Bad_row p)) s (write s [Skipped_line i digest] rest)
| Lose s why : step Observe s (with_file s (Invalid why))
| No_start s : step Observe s (with_file s No_file)
| Restored s : step Observe s (with_file s Current)
| Recover s why e :
    room s -> file s = Invalid why -> restart_cause e = Some why ->
    step (Recorded_commit (Rescan e)) s (restart s why (restored e))
| Ordinary s : room s -> step (Recorded_commit Unrelated) s (write s [] (unread s))
| No_commit s : step Observe s s.

Inductive reachable : state -> Prop :=
| Init n maximum : n <= maximum -> reachable (start n maximum)
| More s t l : reachable s -> step l s t -> reachable t.

Lemma initial_ok : reachable initial.
Proof. apply Init. lia. Qed.

Theorem room_exact s : room s <-> sequence s < limit s.
Proof. unfold room. rewrite next_number. lia. Qed.

Theorem committed_once s t p :
  step (Recorded_commit p) s t ->
  sequence t = S (sequence s) /\ sequence t <= limit s /\ limit t = limit s.
Proof.
  intro H. inversion H; subst; cbn;
    match goal with R : room s |- _ => apply room_exact in R end; intuition lia.
Qed.

Theorem exhausted s p t :
  limit s <= sequence s -> ~step (Recorded_commit p) s t.
Proof. intros L H. pose proof (committed_once H). lia. Qed.

Theorem counter_bounded s : reachable s -> sequence s <= limit s.
Proof.
  induction 1 as [n m H|s t l R B H]; [exact H|].
  destruct l; [inversion H; subst; auto|]. pose proof (committed_once H). lia.
Qed.

Theorem confirmed_skip s t p :
  step (Recorded_commit (Bad_row p)) s t ->
  exists i sha rest last,
    unread s = Rejected i sha :: rest /\ i = target p /\ i < past p /\
    tail p <> Rejected_at i /\ same_file p = true /\
    verified_end p = Some last /\ retained (tail p) last = true /\
    history t = history s ++ [Skipped_line i sha].
Proof.
  intro H. inversion H; subst.
  match goal with A : authorized _ _ _ |- _ =>
    unfold authorized in A; rewrite skip_only_rejected_line,confirmed_window in A;
    destruct A as [_ [_ [T [L [W [last [V [F K]]]]]]]] end.
  exists i,digest,rest,last. repeat split; auto.
  intro E. rewrite E, (proj2 (writer_blocked i (past p) _) eq_refl) in W. discriminate.
Qed.

Theorem no_bad_skip s p t :
  tail p = Rejected_at (target p) -> ~step (Recorded_commit (Bad_row p)) s t.
Proof.
  intros E H. destruct (confirmed_skip H) as [i [d [xs [last [_ [I [_ [N _]]]]]]]].
  congruence.
Qed.

Theorem no_truncated_skip s p t last observed :
  tail p = Ends_at last -> verified_end p = Some observed -> observed < last ->
  ~step (Recorded_commit (Bad_row p)) s t.
Proof.
  intros E V L H. destruct (confirmed_skip H) as [i [d [xs [n [_ [_ [_ [_ [_ [A [K _]]]]]]]]]]].
  rewrite E in K. cbn in K. apply Nat.leb_le in K. rewrite V in A. injection A as J. lia.
Qed.

Theorem no_stale_restart s e t :
  reason e = Lost_position (saved e) (extent e) -> again e = No_fault ->
  ~step (Recorded_commit (Rescan e)) s t.
Proof.
  intros R E H. inversion H; subst.
  match goal with K : restart_cause _ = _ |- _ =>
    unfold restart_cause, recover in K; rewrite R,E,!Nat.eqb_refl in K;
    destruct (operator_id e =? current_id e), (old_id e =? current_id e); discriminate end.
Qed.

Theorem back_at_cursor s :
  let t := with_file s Current in
  step Observe s t /\ source t = source s /\ history t = history s /\
  unread t = unread s /\ sequence t = sequence s /\ file t = Current.
Proof. repeat split. apply Restored. Qed.

Definition accounted s := source s = covered_by (history s) ++ unread s.

Lemma covers_app xs ys :
  covered_by (xs ++ ys) = covered_by xs ++ covered_by ys.
Proof. apply flat_map_app. Qed.

Theorem one_step l s t : step l s t -> accounted s -> accounted t.
Proof.
  intros H A. unfold accounted in *. destruct H; cbn; auto.
  - now rewrite A, app_assoc.
  - match goal with B : batch _ _ = _ |- _ => apply batch_exact in B; destruct B as [E _] end.
    rewrite A, E, covers_app, app_assoc. reflexivity.
  - rewrite A, covers_app, <- app_assoc. cbn. now f_equal.
  - rewrite A, covers_app, <- app_assoc. cbn. now f_equal.
  - rewrite A, covers_app. cbn. now rewrite app_nil_r.
  - now rewrite app_nil_r.
Qed.

Theorem passed_accounted s : reachable s -> accounted s.
Proof. induction 1; [reflexivity|eauto using one_step]. Qed.

Definition pending s :=
  match file s, unread s with Current, [] => false | _, _ => true end.

Theorem cut_or_replaced_found s : file s <> Current -> pending s = true.
Proof. unfold pending. destruct (file s); intuition. Qed.

Theorem quiet_means_read s :
  reachable s -> pending s = false ->
  file s = Current /\ unread s = [] /\ source s = covered_by (history s).
Proof.
  intro R. apply passed_accounted in R. unfold accounted in R.
  unfold pending. destruct (file s), (unread s); try discriminate.
  now rewrite app_nil_r in R; auto.
Qed.

Definition left s x :=
  exists why xs, In (Left_behind why xs) (history s) /\ In x xs.

Theorem every_input s x :
  reachable s -> In x (source s) ->
  In x (unread s) \/ left s x \/
  exists n, In n (history s) /\ explains n = [x] /\
    match n with Left_behind _ _ => False | _ => True end.
Proof.
  intro R. apply passed_accounted in R. unfold accounted in R. rewrite R.
  rewrite in_app_iff. intros [A|B]; [right|now left].
  apply in_flat_map in A. destruct A as [entry [H I]]. destruct entry.
  - cbn in I. destruct I as [<-|[]]. right. eexists. split; [exact H|]. cbn. auto.
  - cbn in I. destruct I as [<-|[]]. right. eexists. split; [exact H|]. cbn. auto.
  - cbn in I. destruct I as [<-|[]]. right. eexists. split; [exact H|]. cbn. auto.
  - left. unfold left. eauto.
Qed.

Theorem items_recorded s x :
  reachable s -> In (Item x) (source s) ->
  In (Item x) (unread s) \/ left s (Item x) \/
  exists how, In (Passed x how) (history s).
Proof.
  intros R I. destruct (every_input _ R I) as [H|[H|[n [H [E U]]]]]; auto.
  destruct n; cbn in E; try contradiction; try discriminate.
  inversion E. subst. eauto.
Qed.

Theorem unknown_recorded s i b a :
  reachable s -> In (Gap i b a) (source s) ->
  In (Gap i b a) (unread s) \/ left s (Gap i b a) \/
  In (Recorded_gap i b a) (history s).
Proof.
  intros R I. destruct (every_input _ R I) as [H|[H|[n [H [E U]]]]]; auto.
  destruct n; cbn in E; try contradiction; try discriminate.
  inversion E. subst. auto.
Qed.

Theorem damage_recorded s i d :
  reachable s -> In (Rejected i d) (source s) ->
  In (Rejected i d) (unread s) \/ left s (Rejected i d) \/
  In (Skipped_line i d) (history s).
Proof.
  intros R I. destruct (every_input _ R I) as [H|[H|[n [H [E U]]]]]; auto.
  destruct n; cbn in E; try contradiction; try discriminate.
  inversion E. subst. auto.
Qed.

Theorem skip_recorded s why next x :
  In x (unread s) -> left (restart s why next) x.
Proof.
  intro I. unfold left. exists why,(unread s). cbn. split; auto.
  apply in_or_app. right. now left.
Qed.

Theorem records_persist l s t entry :
  step l s t -> In entry (history s) -> In entry (history t).
Proof. destruct 1; cbn; auto using in_or_app. Qed.

Theorem retry_unchanged s (candidate : state) outcome :
  outcome <> Recorded -> publish s candidate outcome = s.
Proof. apply interrupted. Qed.

(** Count message identities, keeping repeated occurrences distinct.
    Replaying a retained prefix may supply an identity more than once,
    but cannot create a second delivery from one occurrence. *)
Fixpoint occurrences k xs :=
  match xs with
  | [] => 0
  | d :: rest =>
    match d with
    | Item x => if x =? k then S (occurrences k rest) else occurrences k rest
    | Gap _ _ _ | Rejected _ _ => occurrences k rest
    end
  end.

Fixpoint deliveries k ns :=
  match ns with
  | [] => 0
  | n :: rest =>
    match n with
    | Passed x Delivered => if x =? k then S (deliveries k rest) else deliveries k rest
    | _ => deliveries k rest
    end
  end.

Lemma occurrences_app k xs ys :
  occurrences k (xs ++ ys) = occurrences k xs + occurrences k ys.
Proof.
  induction xs as [|[x| |] xs IH]; cbn; auto.
  destruct (x =? k); cbn; now rewrite IH.
Qed.

Theorem delivered_once_per_occurrence k ns :
  deliveries k ns <= occurrences k (covered_by ns).
Proof.
  induction ns as [|n ns IH]; [reflexivity|].
  change (deliveries k (n :: ns) <= occurrences k (explains n ++ covered_by ns)).
  rewrite occurrences_app. destruct n as [x how| | |]; cbn; try lia.
  destruct how; destruct (x =? k); lia.
Qed.

Theorem no_double_read s k :
  reachable s ->
  deliveries k (history s) + occurrences k (unread s) <= occurrences k (source s).
Proof.
  intro R. apply passed_accounted in R. unfold accounted in R.
  rewrite R, occurrences_app. pose proof (delivered_once_per_occurrence k (history s)). lia.
Qed.

Theorem repeated_requires_input s k :
  reachable s ->
  2 <= deliveries k (history s) -> 2 <= occurrences k (source s).
Proof. intros R D. pose proof (no_double_read k R). lia. Qed.

Theorem quiet_occurrences s k :
  reachable s -> pending s = false ->
  occurrences k (source s) = occurrences k (covered_by (history s)).
Proof.
  intros R Q. destruct (quiet_means_read R Q) as [_ [_ H]]. now rewrite H.
Qed.

Theorem no_quiet_after_failure s t :
  pending s = true -> forall result, result <> Recorded -> pending (publish s t result) = true.
Proof. intros H r E. now rewrite (retry_unchanged s t E). Qed.

(** The host supplies one offer for the current suffix. For a range
    this is the whole admissible batch, including missing slices and
    readable items together. It includes the host's move, snapshot,
    revision, effects and durable append preconditions. A stored
    rejection fixes all evidence, including the last locked read. *)
Definition matches todo p :=
  match p, todo with
  | Range (how :: more), _ => exists ns rest, batch todo (how :: more) = Some (ns,rest)
  | Unknown_row, Gap _ _ _ :: _ => True
  | Bad_row proof, Rejected i sha :: _ => authorized i sha proof
  | _, _ => False
  end.

Definition applicable s p :=
  match file s, p with
  | Current, _ => matches (unread s) p
  | Invalid why, Rescan e => restart_cause e = Some why
  | _, _ => False
  end.

Theorem exact_availability s p :
  room s /\ applicable s p <->
  p <> Unrelated /\ exists t, step (Recorded_commit p) s t.
Proof.
  split.
  - intros [R A]. split.
    + intros E. subst. unfold applicable in A. destruct (file s); exact A.
    + unfold applicable in A.
      destruct (file s) as [| |why] eqn:K.
      * destruct p as [[|x xs]| |p|e|]; try contradiction.
        -- destruct A as [ns [rest E]]. eauto using Read.
        -- destruct (unread s) as [|[|i b a|] rest] eqn:H; try contradiction.
           eauto using Note_gap.
        -- destruct (unread s) as [|[| |i sha] rest] eqn:H; try contradiction.
           eauto using Skip_line.
      * contradiction.
      * destruct p; try contradiction. eauto using Recover.
  - intros [N [t E]]. inversion E; subst; try congruence; split; auto;
      unfold applicable;
      match goal with F : file s = _ |- _ => rewrite F end;
      try match goal with U : unread s = _ :: _ |- _ => rewrite U end;
      cbn; eauto.
Qed.

Definition offer := state -> packet -> Prop.
Definition advance (enabled : offer) s t :=
  exists p, enabled s p /\ p <> Unrelated /\ step (Recorded_commit p) s t.

Theorem offered_step enabled s :
  (room s /\ exists p, enabled s p /\ applicable s p) <->
  exists t, advance enabled s t.
Proof.
  split.
  - intros [R [p [P A]]]. destruct (proj1 (exact_availability s p) (conj R A)) as [N [t H]].
    exists t,p. auto.
  - intros [t [p [P [N H]]]]. destruct (proj2 (exact_availability s p) (conj N (ex_intro _ t H))).
    split; eauto.
Qed.

Lemma batch_decreases todo how more ns rest :
  batch todo (how :: more) = Some (ns,rest) -> length rest < length todo.
Proof.
  intro H. apply batch_exact in H. destruct H as [E [N F]].
  destruct ns as [|n ns]; [discriminate|].
  apply Forall_inv in F. destruct F as [x [d ->]].
  rewrite E,length_app. cbn [covered_by flat_map explains app length]. lia.
Qed.

Theorem advance_effect enabled s t :
  advance enabled s t ->
  file t = Current /\ limit t = limit s /\ sequence t = S (sequence s) /\
  ((file s = Current /\ length (unread t) < length (unread s) /\ source t = source s) \/
   exists why e, file s = Invalid why /\ restart_cause e = Some why /\
     t = restart s why (restored e)).
Proof.
  intros [p [_ [N H]]]. inversion H; subst; try congruence; cbn; repeat split; auto.
  - left. repeat split; auto. eapply batch_decreases; eauto.
  - left. repeat split; auto. rewrite H3. cbn. lia.
  - left. repeat split; auto. rewrite H3. cbn. lia.
  - right. eauto.
Qed.

Theorem never_stuck_with_file enabled s :
  file s <> No_file -> pending s = true ->
  room s -> (exists p, enabled s p /\ applicable s p) ->
  exists t, advance enabled s t /\ file t = Current /\
    (length (unread t) < length (unread s) \/
     exists why, file s = Invalid why /\
       history t = history s ++ [Left_behind why (unread s)]).
Proof.
  intros F P R A. destruct (proj1 (offered_step enabled s) (conj R A)) as [t H].
  destruct (advance_effect H) as [C [_ [_ [U|[why [e [G [_ E]]]]]]]].
  - exists t. tauto.
  - exists t. split; auto. split; auto. right. exists why. subst. auto.
Qed.

(** A failed confirmation, an unavailable batch or an exhausted
    journal are distinct from a self-loop that silently consumes work. *)
Theorem blocked enabled s :
  (~ room s \/ forall p, enabled s p -> ~ applicable s p) ->
  forall t, ~advance enabled s t.
Proof.
  intros B t A. assert (E : exists u, advance enabled s u) by eauto.
  apply offered_step in E. destruct E as [R [p [P H]]]. firstorder.
Qed.

Inductive run (enabled : offer) (s : state) : state -> Prop :=
| Here : run enabled s s
| Next t u : run enabled s t -> advance enabled t u -> run enabled s u.

Theorem run_preserves enabled s t :
  run enabled s t -> reachable s -> reachable t.
Proof.
  induction 1; auto. intros R. destruct H0 as [p [_ [_ H0]]]. eauto using More.
Qed.

(** There are no intervening appends, unrelated writes or file losses
    in this interval. The length bound suffices even when each batch
    has a single duty. Multi-item batches may finish with fewer slots.
    An offer must be feasible for every reachable nonempty suffix. *)
Theorem finite_suffix enabled s :
  file s = Current -> sequence s + length (unread s) <= limit s ->
  (forall t, run enabled s t -> pending t = true ->
    exists p, enabled t p /\ applicable t p) ->
  exists t, run enabled s t /\ pending t = false /\ source s = source t.
Proof.
  intros C B A.
  assert (H : forall fuel u, length (unread u) <= fuel ->
    run enabled s u -> file u = Current -> sequence u + length (unread u) <= limit u ->
    source s = source u ->
    exists t, run enabled s t /\ pending t = false /\ source s = source t).
  { induction fuel as [|fuel IH]; intros u L R F U S0.
    - exists u. repeat split; auto. unfold pending. rewrite F.
      destruct (unread u); cbn in *; auto; lia.
    - destruct (pending u) eqn:P; [|eauto].
      assert (K : room u).
      { rewrite room_exact. unfold pending in P. rewrite F in P.
        destruct (unread u); cbn in *; try discriminate; lia. }
      destruct (proj1 (offered_step enabled u) (conj K (A _ R P))) as [v V].
      destruct (advance_effect V) as [G [M [N [[_ [D Y]]|[why [e [J _]]]]]]]; [|congruence].
      apply IH with (u:=v); auto; [lia|eauto using Next|lia|congruence]. }
  apply (H (length (unread s)) s); auto using Here.
Qed.

Theorem drained_all enabled s t :
  reachable s -> run enabled s t -> pending t = false -> source s = source t ->
  source s = covered_by (history t) /\ unread t = [].
Proof.
  intros R H P E. rewrite E. apply (run_preserves H) in R.
  pose proof (quiet_means_read R P). tauto.
Qed.

Theorem recovered_file s why e :
  reachable s -> room s -> file s = Invalid why -> restart_cause e = Some why ->
  let t := restart s why (restored e) in
  reachable t /\ unread t = restored e /\ (forall x, In x (unread s) -> left t x).
Proof.
  intros H R E K. cbn zeta. split; [eapply More; [exact H|eapply Recover; eauto]|].
  split; [reflexivity|intros; now apply skip_recorded].
Qed.

Theorem no_slot_for_gap s i b a rest :
  file s = Current -> unread s = Gap i b a :: rest -> sequence s = limit s ->
  pending s = true /\ forall t, ~step (Recorded_commit Unknown_row) s t.
Proof.
  intros F U L. split; [unfold pending; now rewrite F,U|].
  intro t. apply exhausted. lia.
Qed.

(** Relate the actual dispatch function to the obligations. [items]
    enumerates the currently outstanding occurrences of a span. An
    unavailable range contributes a missing occurrence. A partial
    head starts after the item already passed. *)
Section Projection.
Context {Span : Type}.
Variable items : Span -> list nat.
Definition holds x := match items x with [] => false | _ => true end.
Definition project spans := map Item (flat_map items spans).
Definition barrier (stop : @stop nat nat) :=
  match stop with
  | Exhausted => []
  | Unknown i _ b a => [Gap i b a]
  | Bad i _ _ sha => [Rejected i sha]
  end.

Lemma empty_project spans :
  Forall (fun x => holds x = false) spans -> project spans = [].
Proof.
  induction 1; [reflexivity|].
  unfold project in *. unfold holds in H. cbn.
  destruct (items x); [exact IHForall|discriminate].
Qed.

Theorem question_at_front spans stop before head after :
  dispatch holds spans stop = Question before head after ->
  exists x rest, items head = x :: rest /\
    project spans ++ barrier stop =
      Item x :: (map Item rest ++ project after ++ barrier stop).
Proof.
  unfold dispatch. destruct (select holds spans) as [[[xs s] ys]|] eqn:H;
    [|destruct stop; discriminate].
  intro Q. inversion Q; subst. apply first_item in H. destruct H as [-> [E B]].
  unfold holds in B. destruct (items head) as [|x rest] eqn:I; [discriminate|].
  exists x,rest. split; [reflexivity|]. apply empty_project in E. unfold project in *.
  rewrite flat_map_app, map_app, E.
  cbn. rewrite I, map_app. cbn. now rewrite app_assoc.
Qed.

Theorem gap_at_front spans stop i past b a :
  dispatch holds spans stop = Record_gap i past b a ->
  project spans ++ barrier stop = [Gap i b a].
Proof.
  rewrite gap_only_after_empty. intros [E ->]. now rewrite (empty_project E).
Qed.

Theorem refused_at_front spans stop target tail checked i past m sha :
  line_skip holds spans stop target tail checked = Some (i,past,m,sha) ->
  project spans ++ barrier stop = [Rejected i sha] /\
  target = i /\ checked = true /\ tail_check i past tail = Revalidate.
Proof.
  rewrite skip_only_rejected_line. intros [E [-> [R [L [T C]]]]].
  rewrite (empty_project E). auto.
Qed.

Theorem nothing_left spans stop :
  dispatch holds spans stop = Finished -> project spans ++ barrier stop = [].
Proof.
  unfold dispatch, select. destruct (seek holds [] spans) as [[[xs s] ys]|] eqn:H;
    [discriminate|]. apply seek_none in H.
  rewrite (empty_project H). destruct stop; cbn; congruence.
Qed.
End Projection.

(** Concrete replays of the former delivery witnesses. *)
Definition gap_seen := arrive initial [Gap 11 8 0].
Definition gap_passed := write gap_seen [Recorded_gap 11 8 0] [].

Theorem stop_line_skip :
  reachable gap_passed /\ history gap_passed = [Recorded_gap 11 8 0] /\
  pending gap_passed = false.
Proof.
  repeat split. unfold gap_passed. eapply More.
  - unfold gap_seen. eapply More; [apply initial_ok|apply Append; reflexivity].
  - apply Note_gap; reflexivity.
Qed.

Definition repeated := arrive initial [Item 7; Item 7; Item 8].
Definition first := write repeated [Passed 7 Delivered] [Item 7; Item 8].
Definition second := write first [Passed 7 Delivered; Passed 8 Missing] [].

Theorem second_reading :
  reachable second /\ pending second = false /\
  deliveries 7 (history second) = 2 /\ occurrences 7 (source second) = 2 /\
  In (Passed 8 Missing) (history second).
Proof.
  split.
  - unfold second. eapply More with (s:=first).
    + unfold first. eapply More with (s:=repeated).
      * unfold repeated. eapply More; [apply initial_ok|apply Append; reflexivity].
      * apply Read with (how:=Delivered) (more:=[]); reflexivity.
    + apply Read with (how:=Delivered) (more:=[Missing]); reflexivity.
  - repeat split; cbn; auto.
Qed.

Theorem failed_range_does_not_jump i b a :
  batch [Item 7; Gap i b a; Item 8] [Delivered;Delivered] = None /\
  batch [Item 7; Gap i b a; Item 8] [Delivered] =
    Some ([Passed 7 Delivered],[Gap i b a;Item 8]).
Proof. split; reflexivity. Qed.

Definition replacement_sample :=
  Sample 1 45 2 2 90 (Different 2) No_fault false 0 [Item 5].

Theorem replaced_file :
  let old := arrive initial [Item 3; Item 4] in
  let interrupted := with_file old (Invalid (File_changed 1 2)) in
  let fresh := restart interrupted (File_changed 1 2) [Item 5] in
  reachable fresh /\ left fresh (Item 3) /\ left fresh (Item 4) /\
  unread fresh = [Item 5] /\ pending fresh = true.
Proof.
  cbv zeta. assert (R : reachable (arrive initial [Item 3;Item 4])).
  { eapply More; [apply initial_ok|apply Append; reflexivity]. }
  split.
  - eapply More with (s:=with_file _ (Invalid (File_changed 1 2)));
      [eapply More; [exact R|apply Lose]|apply Recover with (e:=replacement_sample); reflexivity].
  - split; [apply skip_recorded; cbn; auto|].
    split; [apply skip_recorded; cbn; auto|]. auto.
Qed.
Theorem missing_and_readable :
  let s := arrive (start 5 6) [Item 7; Item 8] in
  let accept (_ : state) p := p = Range [Missing; Delivered] in
  let t := write s [Passed 7 Missing; Passed 8 Delivered] [] in
  reachable s /\ advance accept s t /\ sequence t = 6 /\
  (forall next, advance accept s next -> next = t) /\
  (forall x u, ~step (Recorded_commit x) t u).
Proof.
  cbn zeta. split.
  - eapply More with (s:=start 5 6); [apply Init; lia|apply Append; reflexivity].
  - split.
    + exists (Range [Missing;Delivered]). split; [reflexivity|].
      split; [discriminate|apply Read; reflexivity].
    + split; [reflexivity|]. split.
      * intros next [p [-> [N H]]]. inversion H; subst.
        match goal with K : batch _ _ = _ |- _ => cbn in K; inversion K; reflexivity end.
      * intros x u. apply exhausted. reflexivity.
Qed.

Theorem restored_position :
  let s := with_file (arrive initial [Item 9]) (Invalid (Position_gone 12 12)) in
  let e := Sample 1 12 1 1 12 (Lost_position 12 12) No_fault true 12 [Item 9] in
  (forall t, ~step (Recorded_commit (Rescan e)) s t) /\
  step Observe s (with_file s Current) /\
  unread (with_file s Current) = [Item 9].
Proof. split; [intro; now apply no_stale_restart|split; [apply Restored|reflexivity]]. Qed.

Theorem probe_cut :
  let p := Probe 10 20 0 (Ends_at 30) true (Some 20) in
  tail_check 10 20 (tail p) = Revalidate /\
  forall s t, ~step (Recorded_commit (Bad_row p)) s t.
Proof.
  split; [reflexivity|]. intros.
  eapply no_truncated_skip with (last:=30) (observed:=20); cbn; lia || reflexivity.
Qed.
End Coverage.
