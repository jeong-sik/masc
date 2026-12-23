(** End-to-end statements over the producer, reader and commit journal.
    These are the same modules from which the OCaml decisions are
    extracted. All row coordinates below are abstract increasing
    positions. The examples use consecutive numbers for clarity. *)
From Stdlib Require Import List Bool Arith Lia.
From MascTurnLog Require TurnLogLaws.
From MascTurnReader Require TurnReaderLaws.
From MascLibrarianWidth Require LibrarianWidthLaws.
From MascTurnDelivery Require TurnDeliveryLaws.
Import ListNotations.
Set Implicit Arguments.
Module W := TurnLogLaws.
Module L := W.Ledger.
Module R := TurnReaderLaws.
Module D := TurnDeliveryLaws.
Module C := D.Coverage.

(** A projected input retains the identity of each named checkpoint
    occurrence, including missing ones. Metadata carries no item. An
    unknown span or an undecodable row carries its own hole instead.
    Here we compare files whose named lines decode. Corruption, lost
    files and operator restarts are accounted for separately. *)
Fixpoint names (ds : list C.duty) :=
  match ds with
  | [] => []
  | C.Item k :: rest => k :: names rest
  | _ :: rest => names rest
  end.

Lemma names_app xs ys : names (xs ++ ys) = names xs ++ names ys.
Proof. induction xs as [|[] xs IH]; cbn; now try rewrite IH. Qed.

Lemma names_items xs : names (map C.Item xs) = xs.
Proof. induction xs; cbn; congruence. Qed.

Lemma occurrences_names xs k : C.occurrences k xs = L.copies k (names xs).
Proof.
  unfold L.copies. induction xs as [|[x| |] xs IH]; cbn; auto.
  rewrite IH. destruct (Nat.eq_dec x k) as [->|N];
    [now rewrite Nat.eqb_refl|now rewrite (proj2 (Nat.eqb_neq _ _) N)].
Qed.

Section Pipeline.
Variables system assistant : nat -> bool.

(** A stop in an existing file publishes a fresh unknown span even
    for identical marks or an interrupted removal. [External] here
    denotes the moment a detected change is recorded. A silent edit
    itself publishes nothing. Only the count in the mark is shown. *)
Definition gap_after old i :=
  0 < i /\ forall j b a, In (C.Gap j b a) old -> j < i.

Definition emits k w t old rows :=
  match k with
  | L.Stop_or_unreadable | L.External =>
    L.lines t = L.lines w /\
    exists i, gap_after old i /\ rows = [C.Gap i (length (L.prefix w)) 0]
  | _ =>
    L.gaps t = L.gaps w /\
    exists delta, L.lines t = L.lines w ++ delta /\ rows = map C.Item delta
  end.

Lemma emitted_names k w t old rows :
  emits k w t old rows -> L.lines t = L.lines w ++ names rows.
Proof.
  destruct k; cbn;
    try (intros [_ [delta [E ->]]]; now rewrite names_items);
    intros [E [i [_ ->]]]; cbn; now rewrite app_nil_r.
Qed.

Fixpoint recent_gaps (backwards : list C.note) :=
  match backwards with
  | [] | C.Left_behind _ _ :: _ => []
  | C.Recorded_gap i b a :: xs => C.Gap i b a :: recent_gaps xs
  | _ :: xs => recent_gaps xs
  end.

Definition previous s := recent_gaps (rev (C.history s)) ++ C.unread s.

(** [prior] retains earlier file publications. A replacement starts
    with Log_started, then the next producer can append before the next
    read. The old debt is captured at the replacement boundary. Same
    file operator replay is treated separately below. *)
Inductive together : L.state -> C.state -> list nat -> Prop :=
| Start n maximum : n <= maximum -> together L.blank (C.start n maximum) []
| Publish w c prior k w' rows :
    together w c prior ->
    L.transition system assistant k w w' ->
    C.file c = C.Current ->
    emits k w w' (previous c) rows ->
    together w' (C.arrive c rows) prior
| Consume w c prior label t :
    together w c prior -> C.step label c t ->
    (forall e, label <> C.Recorded_commit (C.Rescan e)) ->
    C.source t = C.source c ->
    together w t prior
| New_epoch w c prior old current e :
    together w c prior -> C.room c -> C.file c = C.Invalid (C.File_changed old current) ->
    C.restart_cause e = Some (C.File_changed old current) -> C.restored e = [] ->
    together (L.begin_file w)
      (C.restart c (C.File_changed old current) (C.restored e)) (prior ++ L.lines w).

(** The count of previously published occurrences survives file loss
    even though a new turn log starts with no slices. *)
Definition remember prior w := L.Build_state
  (L.prefix w) (L.due w) (L.live w) (prior ++ L.lines w)
  (L.gaps w) (L.replays w) (L.seen w) (L.withdrawn w).

Lemma remembered_step prior w t k old rows :
  L.transition system assistant k w t -> emits k w t old rows ->
  L.transition system assistant k (remember prior w) (remember prior t).
Proof.
  intro H. destruct H; intros E.
  - apply L.Idle.
  - exact (@L.Introduce system assistant (remember prior s) x H).
  - exact (@L.Save system assistant (remember prior s)).
  - exact (@L.Rollover system assistant (remember prior s) n).
  - exact (@L.Max_tokens system assistant (remember prior s) earlier x H H0).
  - replace (remember prior (L.name s)) with (L.name (remember prior s)).
    + apply L.Named.
    + unfold remember,L.name. cbn. now rewrite !app_assoc.
  - cbn in E. destruct E as [F _].
    rewrite <- (app_nil_r (L.gaps s)) in F at 2.
    apply app_inv_head in F. apply app_eq_nil in F as [P D].
    replace (L.begin_file s) with s; [apply L.Idle|].
    destruct s. cbn in P,D. unfold L.begin_file,L.closed. cbn. subst. now rewrite !app_nil_r.
  - replace (remember prior (L.apply_reset system s how)) with
      (L.apply_reset system (remember prior s) how).
    + apply L.Reset_installed.
    + destruct how; unfold remember,L.apply_reset; cbn; now rewrite !app_assoc.
  - replace (remember prior (L.retained_clear system s source keep n)) with
      (L.retained_clear system (remember prior s) source keep n).
    + now apply L.From_retained.
    + unfold remember,L.retained_clear. cbn. now rewrite !app_assoc.
  - exact (@L.Discarded system assistant (remember prior s)).
  - exact (@L.Drop_interrupted system assistant (remember prior s)).
  - exact (@L.Detected_edit system assistant (remember prior s) k).
Qed.

Lemma keep_archive prior w k :
  L.accounted (remember prior w) k ->
  L.accounted (remember (prior ++ L.lines w) (L.begin_file w)) k.
Proof.
  unfold L.accounted, remember, L.head, L.record, L.copies, L.closed, L.begin_file.
  cbn. unfold L.closed. repeat rewrite count_occ_app. cbn. lia.
Qed.

Theorem joint_invariant w c prior :
  together w c prior ->
  L.reachable system assistant w /\ C.reachable c /\
  names (C.source c) = prior ++ L.lines w /\
  (forall k, L.accounted (remember prior w) k).
Proof.
  induction 1 as [n m N|w c p k u rows T [A [B [I M]]] H F E
                   |w c p l t T [A [B [I M]]] H _ E
                   |w c p old new e T [A [B [I M]]] K F J U].
  - split; [constructor|]. split; [now constructor|]. split; [reflexivity|].
    exact (L.ledger_holds (L.Init system assistant)).
  - split; [eapply L.Step; eauto|]. split.
    + eapply C.More; [exact B|now apply C.Append].
    + split.
      * cbn. now rewrite names_app, I, (emitted_names _ _ _ _ _ E), app_assoc.
      * intro x. eapply L.transition_preserves; [eapply remembered_step; eauto|auto].
  - split; auto. split; [eauto using C.More|]. rewrite E. auto.
  - split; [eapply L.Step; [exact A|apply L.New_file]|]. split.
    + eapply C.More; [exact B|now apply C.Recover].
    + split; [cbn; now rewrite U,!app_nil_r,I|auto using keep_archive].
Qed.


Theorem deliveries_bounded w c prior k :
  together w c prior ->
  C.deliveries k (C.history c) + C.occurrences k (C.unread c) +
    L.copies k (L.due w) + L.copies k (L.live w) <=
    1 + L.copies k (L.replays w).
Proof.
  intro T. destruct (joint_invariant T) as [_ [C0 [E M]]].
  pose proof (C.no_double_read k C0) as N.
  rewrite (occurrences_names (C.source c)), E in N.
  specialize (M k). unfold L.accounted in M.
  cbn [remember L.lines L.due L.live L.replays] in M. lia.
Qed.

Theorem no_unexplained_repetition w c prior k :
  together w c prior -> 2 <= C.deliveries k (C.history c) ->
  In k (L.replays w).
Proof.
  intros T D. pose proof (deliveries_bounded k T).
  rewrite (count_occ_In Nat.eq_dec). unfold L.copies in *. lia.
Qed.

(** A restart records a hole and preserves all earlier deliveries. *)
Theorem restart_retains_receipts c why e k :
  C.reachable c -> C.room c -> C.file c = C.Invalid why ->
  C.restart_cause e = Some why ->
  let t := C.restart c why (C.restored e) in
  C.deliveries k (C.history t) = C.deliveries k (C.history c) /\
  C.unread t = C.restored e /\
  In (C.Left_behind why (C.unread c)) (C.history t).
Proof.
  intros R B F J. cbn. split.
  - induction (C.history c) as [|[x []| | |] xs IH]; cbn; now try rewrite IH.
  - split; auto. apply in_or_app. cbn. auto.
Qed.

Theorem passed_or_still_owed w c prior k :
  together w c prior -> In k (prior ++ L.lines w) ->
  In (C.Item k) (C.unread c) \/ C.left c (C.Item k) \/
  exists how, In (C.Passed k how) (C.history c).
Proof.
  intros T I. destruct (joint_invariant T) as [_ [H [E _]]].
  apply C.items_recorded; [exact H|].
  assert (N : In k (names (C.source c))) by now rewrite E.
  clear - N. induction (C.source c) as [|[x| |] xs IH]; cbn in *; intuition congruence.
Qed.

Theorem quiet_covers_closed w c prior k :
  together w c prior -> C.pending c = false ->
  In k (L.closed w) ->
  In k (L.gaps w) \/ In k (L.due w) \/ C.left c (C.Item k) \/
  exists how, In (C.Passed k how) (C.history c).
Proof.
  intros T Q I. destruct (joint_invariant T) as [H [B _]].
  destruct (L.no_skip_of_head_message k H I) as [A|A]; [|tauto].
  assert (J : In k (prior ++ L.lines w)) by (apply in_or_app; auto).
  pose proof (passed_or_still_owed k T J) as P.
  destruct (C.quiet_means_read B Q) as [_ [U _]]. rewrite U in P. cbn in P. tauto.
Qed.

Theorem commit_reads_prefix w c prior p t :
  together w c prior ->
  C.step (C.Recorded_commit p) c t ->
  (forall e, p <> C.Rescan e) ->
  together w t prior.
Proof.
  intros T H N. eapply Consume; [exact T|exact H|..].
  - intros e E. inversion E. apply (N e); auto.
  - inversion H; subst; try reflexivity. exfalso. apply (N e). reflexivity.
Qed.


Lemma deliveries_app xs ys k :
  C.deliveries k (xs ++ ys) = C.deliveries k xs + C.deliveries k ys.
Proof.
  induction xs as [|[x []| | |] xs IH]; cbn; auto.
  destruct (x =? k); cbn; now rewrite IH.
Qed.

Lemma history_prefix enabled s t :
  C.run enabled s t -> exists later, C.history t = C.history s ++ later.
Proof.
  induction 1.
  - exists []. now rewrite app_nil_r.
  - destruct IHrun as [more E]. destruct H0 as [p [_ [_ S0]]].
    inversion S0; subst; cbn; rewrite E, <- app_assoc; eauto.
Qed.

Theorem replay_needs_earlier_delivery c e k n size enabled final :
  C.reachable c -> C.room c -> C.file c = C.Invalid (C.Position_gone n size) ->
  C.restart_cause e = Some (C.Position_gone n size) ->
  let t := C.restart c (C.Position_gone n size) (C.restored e) in
  C.run enabled t final -> C.source t = C.source final ->
  C.occurrences k (C.restored e) < C.deliveries k (C.history final) ->
  0 < C.deliveries k (C.history c).
Proof.
  intros R B F J t H I M.
  pose proof (C.recovered_file e R B F J) as K. cbn zeta in K.
  destruct K as [T [U _]]. fold t in T,U.
  pose proof (C.passed_accounted (C.run_preserves H T)) as A.
  pose proof (C.passed_accounted T) as Z.
  destruct (history_prefix H) as [later P]. unfold C.accounted in *.
  rewrite P, C.covers_app, <- app_assoc, <- I,Z in A.
  apply app_inv_head in A. rewrite U in A.
  pose proof (C.delivered_once_per_occurrence k later) as D0.
  rewrite P,deliveries_app in M.
  pose proof (restart_retains_receipts e k R B F J) as [D1 _]. fold t in D1.
  rewrite D1, A, C.occurrences_app in M. lia.
Qed.

Theorem replacement_accounts_for_debt w c prior old new e :
  together w c prior -> C.room c -> C.file c = C.Invalid (C.File_changed old new) ->
  C.restart_cause e = Some (C.File_changed old new) -> C.restored e = [] ->
  let t := C.restart c (C.File_changed old new) (C.restored e) in
  together (L.begin_file w) t (prior ++ L.lines w) /\
  (forall x, In x (C.unread c) -> C.left t x) /\
  (forall k, In k (L.due w) ->
    In k (L.gaps (L.begin_file w)) /\ In k (L.prefix (L.begin_file w)) /\
    In (C.Left_behind (C.File_changed old new) (C.unread c)) (C.history t)).
Proof.
  intros T B F J U t. split; [eapply New_epoch; eauto|]. split.
  - intros. now apply C.skip_recorded.
  - intros k I. unfold t. cbn. unfold L.closed. rewrite !in_app_iff. cbn. tauto.
Qed.


Theorem stop_must_report w t old rows :
  emits L.Stop_or_unreadable w t old rows ->
  exists i, gap_after old i /\ rows = [C.Gap i (length (L.prefix w)) 0].
Proof. now intros [_ H]. Qed.

Theorem no_fabricated_gap w t old rows i b a :
  emits L.Normal w t old rows -> ~In (C.Gap i b a) rows.
Proof. intros [_ [xs [_ ->]]] H. apply in_map_iff in H. destruct H as [? [E _]]. discriminate. Qed.

Theorem stop_accounted w c prior t rows s :
  together w c prior -> L.transition system assistant L.Stop_or_unreadable w t ->
  C.file c = C.Current -> emits L.Stop_or_unreadable w t (previous c) rows ->
  C.reachable s -> (exists more, C.source s = C.source (C.arrive c rows) ++ more) ->
  let b := length (L.prefix w) in
  exists i, gap_after (previous c) i /\
    together t (C.arrive c rows) prior /\
    (In (C.Gap i b 0) (C.unread s) \/ C.left s (C.Gap i b 0) \/
     In (C.Recorded_gap i b 0) (C.history s)).
Proof.
  intros T H F E R [more U] b.
  destruct (stop_must_report E) as [i [K A]].
  exists i. split; auto. split; [eauto using Publish|].
  apply C.unknown_recorded; auto. rewrite U,A. cbn.
  rewrite !in_app_iff. cbn. unfold b. tauto.
Qed.

Lemma ordinary w t old :
  L.gaps t = L.gaps w -> L.lines t = L.lines w -> emits L.Normal w t old [].
Proof. intros E I. split; auto. exists []. now rewrite app_nil_r. Qed.

End Pipeline.

(** Project both the byte offset and the mark at a whole-unit
    boundary. A reset advances to its AFTER mark, even if the
    following head change fails. *)
Definition position := @D.position nat nat unit unit.
Definition pass range (c : position) line past before after :=
  let '(next,mark) := R.advance line past before after true in
  D.move c (D.Move line tt next mark D.Complete range None).

Theorem whole_unit range c line past before after :
  0 < line < past -> D.offset c <= line ->
  exists t, pass range c line past before after = Some t /\
    D.offset t = past /\ D.covered t = after /\ D.identity t = D.identity c /\
    R.usable (@R.Entire unit line) (D.offset t) false = true.
Proof.
  intros L O. unfold pass. cbn [R.advance].
  exists (D.Cursor (D.identity c) past (Some (line,tt)) after
    (D.left_work range (D.working c) None)).
  split.
  - rewrite D.read_exact, D.whole_progress. intuition.
  - cbn. rewrite R.exact_cursor. tauto.
Qed.

Module Example.
Module E := W.Cases.
Definition both := together E.no E.no.
Definition boot : position := D.Cursor 1 0 None 0 None.
Definition after_reset : position := D.Cursor 1 3 (Some (2,tt)) 0 None.
Definition after_close : position := D.Cursor 1 5 (Some (4,tt)) 2 None.

(** The first admission could not log its opening. The save succeeds
    and the silent exit writes nothing. The reset names that save,
    but the corresponding head write fails. *)
Definition announced := C.arrive C.initial [C.Item 7].
Definition read_reset := C.write announced [C.Passed 7 C.Delivered] [].
Definition next_save := L.save (L.add E.failed_clear 8).
Definition answered := C.arrive read_reset [C.Item 7;C.Item 8].
Definition complete := C.write answered [C.Passed 7 C.Delivered;C.Passed 8 C.Delivered] [].

Lemma saved_without_line : both E.one C.initial [].
Proof.
  assert (H : both L.blank C.initial []) by (apply Start; lia).
  pose proof (@Publish E.no E.no L.blank C.initial [] L.Normal E.open_one []
    H (@L.Introduce E.no E.no L.blank 7 (fun x => x)) eq_refl (ltac:(apply ordinary; reflexivity))) as A.
  exact (@Publish E.no E.no E.open_one C.initial [] L.Normal E.one []
    A (@L.Save E.no E.no E.open_one) eq_refl (ltac:(apply ordinary; reflexivity))).
Qed.

Lemma failed_change : both E.failed_clear announced [].
Proof.
  unfold announced. eapply Publish; [apply saved_without_line|apply L.Reset_installed|reflexivity|].
  split; [reflexivity|exists [7]; split; reflexivity].
Qed.

Lemma reset_committed : both E.failed_clear read_reset [].
Proof.
  unfold read_reset. eapply commit_reads_prefix; [apply failed_change| |].
  - apply C.Read with (how:=C.Delivered) (more:=[]); reflexivity.
  - discriminate.
Qed.
Lemma next_saved : both next_save read_reset [].
Proof.
  assert (M : L.transition E.no E.no L.Normal E.failed_clear (L.add E.failed_clear 8)).
  { apply L.Introduce. cbn. intuition congruence. }
  pose proof (@Publish E.no E.no E.failed_clear read_reset [] L.Normal _ []
    reset_committed M eq_refl (ltac:(apply ordinary; reflexivity))) as A.
  exact (@Publish E.no E.no (L.add E.failed_clear 8) read_reset [] L.Normal next_save []
    A (@L.Save E.no E.no _) eq_refl (ltac:(apply ordinary; reflexivity))).
Qed.

(** While the second turn runs, its Opened is visible. It contributes
    no item and cannot move the covered mark. Its save is newer than
    the first reset's before mark. *)
Theorem covered_rests_at_after :
  @W.schedule nat nat nat nat (fun n => n) 9 10 (W.Written None) false (W.Finish None 1) = [] /\
  both E.failed_clear announced [] /\
  pass D.Ended boot 2 3 (length (L.closed E.one)) (length (L.prefix E.failed_clear)) = Some after_reset /\
  both E.failed_clear read_reset [] /\ both next_save read_reset [] /\
  W.advance W.Between (W.Admission 3) = inl (W.In_turn 3 false) /\
  D.pending (C.holds (fun x : list nat => x)) false [[]] = false /\
  D.move after_reset (D.Keep None) = Some after_reset /\
  D.identity after_reset = 1 /\ D.offset after_reset = 3 /\
  D.covered after_reset = length (L.prefix E.failed_clear) /\
  D.covered after_reset < length (L.closed E.one) /\
  length (L.closed E.one) < length (L.closed next_save) /\
  C.file read_reset = C.Current /\ C.pending read_reset = false /\
  C.history read_reset = [C.Passed 7 C.Delivered].
Proof. repeat split; auto using failed_change,reset_committed,next_saved. Qed.

Lemma second_commit : both (L.name next_save) complete [].
Proof.
  assert (A : both (L.name next_save) answered []).
  { unfold answered. eapply Publish; [apply next_saved|apply L.Named|reflexivity|].
    split; [reflexivity|exists [7;8]; split; reflexivity]. }
  unfold complete. eapply commit_reads_prefix; [exact A| |].
  - apply C.Read with (how:=C.Delivered) (more:=[C.Delivered]); reflexivity.
  - discriminate.
Qed.

Theorem second_reading :
  let writer := L.name next_save in
  both next_save read_reset [] /\ both writer complete [] /\
  W.advance (W.In_turn 3 false) (W.End_turn 3 true) = inl W.Between /\
  W.split_at false (D.covered after_reset) (length (L.closed E.one))
    (length (L.closed next_save)) = 1 /\
  pass D.Goes_on after_reset 4 5 (D.covered after_reset) (length (L.closed next_save)) = Some after_close /\
  D.identity after_close = D.identity after_reset /\ D.offset after_close = 5 /\
  D.covered after_close = 2 /\ C.pending complete = false /\
  C.file complete = C.Current /\ L.lines writer = [7;7;8] /\
  C.history complete = [C.Passed 7 C.Delivered; C.Passed 7 C.Delivered; C.Passed 8 C.Delivered] /\
  C.deliveries 7 (C.history complete) = 2 /\ In 7 (L.replays writer).
Proof. repeat split; auto using next_saved,second_commit; cbn; auto. Qed.

(** A silent turn left a saved message owed when the session was
    removed. Its stop supplies an unknown span, not a content unit. *)
Theorem stop_line_skip :
  let stop := L.remove E.one in
  let seen := C.arrive C.initial [C.Gap 2 0 0] in
  let passed := C.write seen [C.Recorded_gap 2 0 0] [] in
  L.gaps stop = [7] /\ both stop passed [] /\
  D.dispatch (fun _ : unit => false) [] (@D.Unknown nat nat 2 3 0 0) = D.Record_gap 2 3 0 0 /\
  pass D.Goes_on boot 2 3 0 0 = Some after_reset /\
  C.pending passed = false /\ C.history passed = [C.Recorded_gap 2 0 0].
Proof.
  cbn zeta. split; [reflexivity|]. split; [|repeat split].
  assert (H : both (L.remove E.one) (C.arrive C.initial [C.Gap 2 0 0]) []).
  { eapply Publish; [apply saved_without_line|apply L.Discarded|reflexivity|].
    split; [reflexivity|]. exists 2. split; [split; [lia|cbn; tauto]|reflexivity]. }
  eapply commit_reads_prefix; [exact H|apply C.Note_gap; reflexivity|discriminate].
Qed.


Theorem no_unreported_stop :
  In 7 (L.due E.one) /\ ~ In 7 (L.record E.one) /\
  ~ emits L.Stop_or_unreadable E.one (L.remove E.one) [] [] /\
  C.pending (C.arrive C.initial [C.Gap 2 0 0]) = true.
Proof.
  repeat split; cbn; auto.
  intros [_ [i [_ H]]]. discriminate.
Qed.

Theorem rolling_files :
  let why := C.File_changed 1 2 in
  let lost := C.with_file C.initial (C.Invalid why) in
  let e := C.Sample 1 0 2 2 10 (D.Different 2) D.No_fault false 0 [] in
  let fresh := C.restart lost why (C.restored e) in
  let w := L.begin_file E.one in
  both w fresh [] /\
  L.due E.one = [7] /\ L.gaps w = [7] /\ L.lines w = [] /\
  C.history fresh = [C.Left_behind why []] /\
  L.live w = [] /\ L.due w = [] /\ L.prefix w = [7].
Proof.
  intros why lost e fresh w. split; [|repeat split].
  assert (T : both E.one lost []).
  { eapply Consume; [apply saved_without_line|apply C.Lose|discriminate|reflexivity]. }
  change (both w fresh ([] ++ L.lines E.one)).
  eapply New_epoch; [apply T|..]; reflexivity.
Qed.

Theorem repeated_stops :
  let stopped := L.remove E.one in
  let later := L.save (L.add stopped 8) in
  let first := C.arrive C.initial [C.Gap 2 0 0] in
  let second := C.arrive first [C.Gap 3 0 0] in
  both (L.remove later) second [] /\ L.gaps (L.remove later) = [7;8] /\
  ~emits L.Stop_or_unreadable later (L.remove later) (previous first) [] /\
  ~emits L.Stop_or_unreadable later (L.remove later) (previous first) [C.Gap 2 0 0].
Proof.
  intros stopped later first second.
  assert (T : both stopped first []).
  { eapply Publish; [apply saved_without_line|apply L.Discarded|reflexivity|].
    split; [reflexivity|]. exists 2. split; [split; [lia|cbn; tauto]|reflexivity]. }
  assert (M : L.transition E.no E.no L.Normal stopped (L.add stopped 8)).
  { apply L.Introduce. cbn. intuition congruence. }
  pose proof (@Publish E.no E.no _ first [] L.Normal _ []
    T M eq_refl (ltac:(apply ordinary; reflexivity))) as A.
  assert (B : both later first [])
    by exact (@Publish E.no E.no _ first [] L.Normal later [] A
      (@L.Save E.no E.no _) eq_refl (ltac:(apply ordinary; reflexivity))).
  split.
  - eapply Publish; [exact B|apply L.Discarded|reflexivity|].
    split; [reflexivity|]. exists 3. split; [|reflexivity].
    split; [lia|]. cbn. intros j b a [H|[]]. inversion H. lia.
  - split; [reflexivity|]. split; intros [_ [i [[_ G] H]]]; [discriminate|].
    inversion H; subst. specialize (G 2 0 0 (or_introl eq_refl)). lia.
Qed.
End Example.

(** A completed read authorizes the collector to start at the byte
    after this line. A partial read must replay the same unit. *)
Theorem collector_after_commit range c line past before after t :
  0 < line < past -> pass range c line past before after = Some t ->
  R.Collector.start Nat.eqb (D.identity c)
    (Some (D.identity t,D.offset t,@R.Entire unit line)) false = (past,false).
Proof.
  intros L H. unfold pass in H. cbn [R.advance] in H.
  apply D.read_exact in H. destruct H as [_ ->].
  apply R.Collector.all_valid; [apply Nat.eqb_eq|lia|].
  rewrite R.exact_cursor. exact L.
Qed.

Theorem collector_inside range (c : position) line past before after tag t :
  0 < line < past ->
  let '(next,mark) := R.advance line past (before : nat) after false in
  D.move c (D.Move line tt next mark (D.Partial true) range None) = Some t ->
  D.covered t = before /\ D.offset t = line /\
  forall intact,
    R.Collector.start Nat.eqb (D.identity c)
      (Some (D.identity t,D.offset t,R.Inside line (tag : nat))) intact =
    if intact then (line,true) else (0,false).
Proof.
  intros L H. apply D.read_exact in H. destruct H as [_ ->].
  split; [reflexivity|]. split; [reflexivity|]. intros [].
  - apply R.Collector.all_valid; [apply Nat.eqb_eq|lia|].
    rewrite R.exact_cursor. cbn. lia || intuition.
  - apply R.Collector.partial_cannot_release.
Qed.

(** Distinguish a possible route from a successful commit. A reader
    window projects up to its first barrier. An exhausted window
    with no item and no barrier represents true EOF. *)
Section Routing.
Context {Span : Type}.
Variable items : Span -> list nat.
Definition window s spans stop :=
  exists suffix,
    C.unread s = C.project items spans ++ C.barrier stop ++ suffix /\
    (stop = D.Exhausted -> C.project items spans = [] -> suffix = []).

Theorem can_go_on s spans stop :
  C.file s <> C.No_file -> C.pending s = true ->
  (C.file s = C.Current -> window s spans stop) ->
  match C.file s with
  | C.No_file => False
  | C.Invalid why =>
    (exists old new, why = C.File_changed old new) \/
    (exists offset size, why = C.Position_gone offset size)
  | C.Current =>
    match D.dispatch (C.holds items) spans stop with
    | D.Question _ head _ =>
      exists k rest after, items head = k :: rest /\ C.unread s = C.Item k :: after
    | D.Record_gap i _ before after =>
      exists rest, C.unread s = C.Gap i before after :: rest
    | D.Require_operator i _ _ sha => exists rest, C.unread s = C.Rejected i sha :: rest
    | D.Finished => False
    end
  end.
Proof.
  unfold C.pending. destruct (C.file s) as [| |[o n|k z]]; intros F H V;
    try contradiction; try (left; eauto; fail); try (right; eauto; fail).
  destruct (V eq_refl) as [tail [E Final]]. rewrite app_assoc in E.
  destruct (D.dispatch (C.holds items) spans stop) as [|xs x ys|i j b a|i j m sha] eqn:K.
  - pose proof (C.nothing_left items spans stop K) as Q.
    apply app_eq_nil in Q as [A B].
    assert (Z : stop = D.Exhausted) by (destruct stop; congruence || discriminate).
    rewrite E,A,B,(Final Z A) in H. discriminate.
  - destruct (C.question_at_front items spans stop K) as [k [rest [I J]]].
    rewrite J in E. cbn in E. eauto 7.
  - rewrite (C.gap_at_front items spans stop K) in E. cbn in E. eauto.
  - apply D.line_only_after_empty in K. destruct K as [A ->].
    rewrite (C.empty_project items A) in E. cbn in E. eauto.
Qed.
End Routing.

(** Legacy items have no partition digest. A scan of a decoded Closed
    or announced Reset line can reject the cursor without opening any
    bundle. The same position must still fail on an independent scan
    before the operator may record a position hole. *)
Module Legacy.
Module B := LibrarianWidthLaws.
Section Replay.
Context {A : Type}.
Variable project : A -> option (nat * nat).
Variables bound first at_line at_item : nat.

(** File flags describe the nonempty stores, in order, before and
    after the checkpoint. A flag is true precisely when the saved
    item names a coordinate in that store. The caller computes them
    before hiding any official history behind an owned checkpoint. *)
Record layout := Layout
  { prior : list A; own : list A
  ; before : list bool; after : list bool
  ; reset : bool; checkpoint : bool }.

Definition sources l past :=
  before l ++
  (if first =? past then [] else
     [checkpoint l && (first <=? at_item) && (at_item <? past)]) ++ after l.

Definition intact l :=
  let past :=
    match B.checked_past project bound first (prior l) with
    | None => None
    | Some next => B.checked_past project bound next (own l)
    end in
  match past with
  | None => false
  | Some last => R.legacy_turn (reset l) (sources l last)
  end.

Definition resumes l :=
  (at_item <? bound) && R.same_partition Nat.eqb None 0 (intact l).

Definition eligible l :=
  let xs := prior l ++ own l in
  let past := first + B.messages project xs in
  at_item < bound /\ Forall (B.fits_bundle project bound) xs /\
  past <= bound /\
  (if reset l then In true (sources l past) else sources l past = [true]).

Theorem resumes_iff l : resumes l = true <-> eligible l.
Proof.
  unfold resumes, eligible, R.same_partition, intact.
  rewrite andb_true_iff, Nat.ltb_lt.
  rewrite <- B.checked_past_split.
  destruct (B.checked_past project bound first (prior l ++ own l)) as [past|] eqn:E.
  - apply B.checked_past_exact in E as [F [-> K]].
    destruct (reset l); [rewrite R.legacy_reset|rewrite R.legacy_single]; tauto.
  - split; [intros [_ H]; discriminate|].
    intros [_ [F [K _]]].
    pose proof (proj2 (B.checked_past_exact project bound first (prior l ++ own l) _)
      (conj F (conj eq_refl K))). congruence.
Qed.

(** [has_items] also inspects file ranges. Their contribution is
    immaterial when a checkpoint is declared. In particular, the
    collector cannot infer delivery from missing bundle contents. *)
Definition takes x :=
  match project x with Some (_, n) => 0 <? n | None => false end.

Definition holds (s : list A * list A * bool) :=
  let '((lefts, rights), files) := s in
  existsb takes lefts || existsb takes rights || files.

Lemma none_taken xs :
  existsb takes xs = false -> B.messages project xs = 0.
Proof.
  induction xs as [|x xs IH]; [reflexivity|].
  cbn [existsb B.messages]. rewrite orb_false_iff.
  intros [H T]. rewrite (IH T). unfold takes in H.
  destruct (project x) as [[skip n]|]; [apply Nat.ltb_ge in H; lia|reflexivity].
Qed.

Theorem checkpoint_pending l trust files blocked prefix suffix :
  resumes l = true ->
  ~ In true (before l ++ after l) ->
  D.pending holds blocked
    (prefix ++ (R.attribute trust (prior l) (own l), files) :: suffix) = true.
Proof.
  rewrite resumes_iff. unfold eligible.
  intros [_ [_ [_ H]]] N.
  assert (hit : In true (sources l (first + B.messages project (prior l ++ own l)))).
  { destruct (reset l); [exact H|rewrite H; now left]. }
  assert (K : existsb takes (prior l ++ own l) = true).
  { destruct (existsb takes (prior l ++ own l)) eqn:E; [reflexivity|].
    apply none_taken in E. unfold sources in hit.
    rewrite E, Nat.add_0_r, Nat.eqb_refl in hit. contradiction. }
  pose proof (R.every_slice_in_order trust (prior l) (own l)) as order.
  unfold D.pending. rewrite existsb_app. cbn [existsb].
  destruct (R.attribute trust (prior l) (own l)) as [lefts rights].
  rewrite <- order, existsb_app in K.
  cbn [holds]. rewrite K. now destruct blocked, (existsb holds prefix).
Qed.

Theorem keep_roots l file :
  ~ eligible l ->
  R.Collector.start Nat.eqb file (Some (file,at_line,R.Inside at_line at_item))
    (resumes l) = (0,false).
Proof.
  rewrite <- resumes_iff. destruct (resumes l); [tauto|].
  intros _. apply R.Collector.partial_cannot_release.
Qed.

(** [No_fault] stands for a successful read, which stops the restart
    before seal_position. Other faults and file replacement are separate
    branches of diagnose. The two reads here reach the same legacy item. *)
Definition diagnose l size : @D.diagnosis nat :=
  if resumes l then D.No_fault else D.Lost_position at_line size.

Definition records old request observed l size current next extent same_prefix final :=
  match D.recover Nat.eqb old at_line request observed current (diagnose l size) with
  | D.Begin_again offset length =>
    D.seal_position offset length (diagnose next extent) same_prefix final
  | _ => false
  end.

Theorem records_iff old request observed l size current next extent same_prefix final :
  records old request observed l size current next extent same_prefix final = true <->
  old = observed /\ request = observed /\ ~ eligible l /\ ~ eligible next /\
  size = current /\ current = extent /\ same_prefix = true /\ extent = final.
Proof.
  unfold records. rewrite <- !resumes_iff.
  destruct (D.recover Nat.eqb old at_line request observed current (diagnose l size))
    as [f g|offset length| |] eqn:E.
  all: try (split; [discriminate|]; intros [-> [-> [H [_ [-> _]]]]];
    unfold diagnose in E; destruct (resumes l); [tauto|];
    unfold D.recover in E; rewrite !Nat.eqb_refl in E; discriminate).
  apply (D.lost_at_cursor Nat.eqb Nat.eqb_eq) in E.
  destruct E as [-> [-> [F [-> ->]]]].
  rewrite D.position_sealed. unfold diagnose in *.
  destruct (resumes l), (resumes next); intuition congruence.
Qed.
End Replay.

Definition broken := Layout [] [(7,1)] [] [] false true.
Definition repaired := Layout [] [(6,1)] [] [] false true.

Theorem same_length_repair :
  let restart := records (@Some (nat * nat)) 7 0 4 0 1 1 1 broken 9 9 in
  restart broken 9 true 9 = true /\
  restart repaired 9 true 9 = false /\
  D.seal_position 4 9 (@D.Lost_position nat 4 9) true 9 = true.
Proof. repeat split. Qed.
End Legacy.
