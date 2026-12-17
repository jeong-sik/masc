(** A kept fact is an optional projection of a file history. This model
    follows one cell. Different projections of the same files may settle
    at different instants. No serialization of writers is required.

    An epoch is the identity of an allocation, never the diagnostic integer
    returned by [Fact_cell.generation]. The running process compares blocks
    by physical identity. A live reference prevents reuse of that block. *)
From Stdlib Require Import List Arith Lia Bool.
Import ListNotations.
Set Implicit Arguments.

Inductive slot (A : Type) := Unfilled | Filled (value : A).
Arguments Unfilled {A}.
Arguments Filled {A} _.

Definition settle_slot {A} (old : slot A) (follow : A -> option A) :=
  match old with
  | Unfilled => Unfilled
  | Filled v =>
      match follow v with None => Unfilled | Some next => Filled next end
  end.

Definition display_next (limit shown : nat) :=
  if limit <=? shown then limit else S shown.

Theorem display_refines_epoch limit epoch :
  display_next limit (Nat.min epoch limit) = Nat.min (S epoch) limit.
Proof. unfold display_next. destruct (_ <=? _) eqn:E;
  [apply Nat.leb_le in E|apply Nat.leb_gt in E]; lia. Qed.

Theorem successor_in_range limit shown :
  shown <= limit ->
  shown <= display_next limit shown <= limit /\
  (shown < limit -> display_next limit shown = S shown).
Proof. unfold display_next. destruct (_ <=? _) eqn:E;
  [apply Nat.leb_le in E|apply Nat.leb_gt in E]; lia. Qed.

Definition cache_allowed (lease single_writer : bool) := lease && single_writer.

Theorem cache_authority lease single_writer :
  cache_allowed lease single_writer = true <->
    lease = true /\ single_writer = true.
Proof. apply Bool.andb_true_iff. Qed.

Theorem writer_never_fills (A : Type) (follow : A -> option A) :
  settle_slot Unfilled follow = Unfilled.
Proof. reflexivity. Qed.

Theorem uncertain_write_forgets (A : Type) (follow : A -> option A) x :
  follow x = None -> settle_slot (Filled x) follow = Unfilled.
Proof. intros E. cbn. now rewrite E. Qed.

Section Journal.
Context {Row A : Type}.
Variable view : list Row -> A.
Variable follow : Row -> A -> option A.
Hypothesis incremental : forall r rows v,
  follow r (view rows) = Some v -> v = view (rows ++ [r]).

(** A known append is observed before changing the file. An earlier
    observation is allowed. Its only usable information when stale is that
    the eventual CAS will lose. An opaque change includes deletion of any
    prefix, failed or interrupted writes, and discovery of a new cell after
    the writer took its snapshot. *)
Inductive update :=
  | Append (seen : nat) (r : Row)
  | Invalidate.

Definition not_future n change :=
  match change with Append seen _ => seen <= n | Invalidate => True end.

Definition publish (epoch : nat) current change :=
  match change with
  | Append seen r =>
      if seen =? epoch then settle_slot current (follow r) else Unfilled
  | Invalidate => Unfilled
  end.

Theorem lost_settle_forgets seen epoch current r :
  seen < epoch -> publish epoch current (Append seen r) = Unfilled.
Proof. intros H. cbn. assert ((seen =? epoch) = false) as E by (apply Nat.eqb_neq; lia). now rewrite E. Qed.

Definition agrees (rows : list Row) cell :=
  forall v, cell = Filled v -> v = view rows.

Lemma empty_agrees rows : agrees rows Unfilled.
Proof. intros v E. discriminate. Qed.

Lemma append_agrees rows cell n seen r :
  agrees rows cell -> agrees (rows ++ [r]) (publish n cell (Append seen r)).
Proof.
  intros H. cbn. destruct (seen =? n); [|apply empty_agrees].
  destruct cell as [|value]; [apply empty_agrees|].
  specialize (H value eq_refl). subst value. cbn.
  destruct (follow r (view rows)) eqn:E; [|apply empty_agrees].
  intros v K. inversion K; subst. eapply incremental; eauto.
Qed.

(** [pending] lists changes between the first possible file effect and
    settlement. While a change is pending a reader can assemble *any* value,
    e.g. opening a new current file using a pre-rotation directory listing.
    A concurrent operation may finish at any position in either list. *)
Record state := State
  { rows : list Row
  ; epoch : nat
  ; cell : slot A
  ; pending : list update
  ; readers : list (nat * A)
  }.

Definition initial disk := State disk 0 Unfilled [] [].

Definition obligation s :=
  match pending s with
  | [] => agrees (rows s) (cell s)
  | [w] => agrees (rows s) (publish (epoch s) (cell s) w)
  | _ :: _ :: _ => True
  end.

Definition reliable s ticket :=
  fst ticket <= epoch s /\
  (pending s = [] -> fst ticket = epoch s -> snd ticket = view (rows s)).

Record valid s : Prop := Valid
  { ages : Forall (not_future (epoch s)) (pending s)
  ; samples : Forall (reliable s) (readers s)
  ; accurate : obligation s
  }.

Theorem initial_valid disk : valid (initial disk).
Proof. constructor; [constructor|constructor|apply empty_agrees]. Qed.

Definition landed s disk w :=
  State disk (epoch s) (cell s) (w :: pending s) (readers s).

Lemma landing s disk w :
  valid s -> not_future (epoch s) w ->
  (pending s = [] -> agrees disk (publish (epoch s) (cell s) w)) ->
  valid (landed s disk w).
Proof.
  intros [H J K] Hw Hw'. constructor.
  - constructor; assumption.
  - eapply Forall_impl; [|exact J].
    intros t [Ht _]. split; [exact Ht|discriminate].
  - unfold obligation. cbn. destruct (pending s) eqn:E; auto.
Qed.

Theorem write_lands s seen r :
  valid s -> seen <= epoch s ->
  valid (landed s (rows s ++ [r]) (Append seen r)).
Proof.
  intros H L. apply landing; auto.
  intros E. apply append_agrees. pose proof (accurate H) as K.
  unfold obligation in K. now rewrite E in K.
Qed.

Theorem unknown_lands s disk :
  valid s -> valid (landed s disk Invalidate).
Proof.
  intros H. apply landing; [assumption|exact I|]. intros _. apply empty_agrees.
Qed.

(** [pick] lets the last writer finish first, and a read outlive any
    number of writes. It removes exactly the chosen occurrence. *)
Inductive pick {X : Type} (x : X) : list X -> list X -> Prop :=
  | First xs : pick x (x :: xs) xs
  | Later y xs ys : pick x xs ys -> pick x (y :: xs) (y :: ys).

Lemma pick_forall {X} {x : X} {xs ys} (P : X -> Prop) :
  pick x xs ys -> Forall P xs -> P x /\ Forall P ys.
Proof.
  intros H. induction H; intros J; inversion J; subst; auto.
  destruct (IHpick H3). split; auto.
Qed.

Lemma last_pick {X} (x : X) xs : pick x xs [] -> xs = [x].
Proof. intros H. inversion H. reflexivity. Qed.

Definition moved s next changes waiting :=
  State (rows s) (S (epoch s)) next changes waiting.

(** A new block makes *all* older tickets stale, even if its value
    compares equal to its predecessor. Only finishing the last change
    needs a positive argument for the value being published. *)
Lemma fresh s next ws rs :
  Forall (not_future (epoch s)) ws ->
  Forall (reliable s) rs ->
  (ws = [] -> agrees (rows s) next) ->
  valid (moved s next ws rs).
Proof.
  intros H J K. constructor.
  - cbn. eapply Forall_impl; [|exact H].
    intros [n r|]; cbn; auto with arith.
  - cbn. eapply Forall_impl; [|exact J].
    intros t [L _]. unfold reliable. cbn. split; [lia|intros _ E; lia].
  - unfold obligation. cbn. destruct ws as [|[n r|] ws]; [apply K; reflexivity| |];
      destruct ws; try exact I; try apply empty_agrees.
    inversion H; subst. rewrite lost_settle_forgets; [apply empty_agrees|]. cbn in *. lia.
Qed.

Theorem finish_change s w rest :
  valid s -> pick w (pending s) rest ->
  valid (moved s (publish (epoch s) (cell s) w) rest (readers s)).
Proof.
  intros [H J K] P. destruct (pick_forall P H) as [_ R].
  apply fresh; auto. intros E. subst rest.
  unfold obligation in K. now rewrite (last_pick P) in K.
Qed.

Theorem forget_valid s :
  valid s -> valid (moved s Unfilled (pending s) (readers s)).
Proof. intros [H J _]. apply fresh; auto. intros _. apply empty_agrees. Qed.

Definition with_reads s rs :=
  State (rows s) (epoch s) (cell s) (pending s) rs.

Lemma read_frame s rs :
  valid s -> Forall (reliable s) rs -> valid (with_reads s rs).
Proof. intros [H J K] R. constructor; assumption. Qed.

Definition observed s torn :=
  match pending s with [] => view (rows s) | _ :: _ => torn end.

Definition start_read s torn :=
  with_reads s ((epoch s, observed s torn) :: readers s).

Theorem read_begins s torn :
  valid s -> valid (start_read s torn).
Proof.
  intros H. apply read_frame; auto. constructor; [|exact (samples H)].
  split; cbn; auto. intros E _. unfold observed. now rewrite E.
Qed.

(** While reading a sequence of files by name, the reader may get a
    different result if a writer rotates or removes a file after listing.
    Even a value that never appeared on disk can race into the cell. *)
Theorem torn_read s ticket rs value :
  valid s -> pick ticket (readers s) rs -> pending s <> [] ->
  valid (with_reads s ((fst ticket, value) :: rs)).
Proof.
  intros H P Busy. destruct (pick_forall P (samples H)) as [[L _] R].
  apply read_frame; auto. constructor; auto. split; cbn; [exact L|contradiction].
Qed.

Theorem read_failed s ticket rs :
  valid s -> pick ticket (readers s) rs -> valid (with_reads s rs).
Proof.
  intros H P. apply read_frame; auto. exact (proj2 (pick_forall P (samples H))).
Qed.

Definition finish_read s ticket rs :=
  if fst ticket =? epoch s
  then moved s (Filled (snd ticket)) (pending s) rs
  else with_reads s rs.

Theorem read_settles s ticket rs :
  valid s -> pick ticket (readers s) rs -> valid (finish_read s ticket rs).
Proof.
  intros H P. destruct (pick_forall P (samples H)) as [[_ E] R].
  unfold finish_read. destruct (fst ticket =? epoch s) eqn:Test.
  - apply Nat.eqb_eq in Test. apply fresh; [exact (ages H)|exact R|].
    intros D v V. inversion V; subst. apply E; auto.
  - apply read_frame; auto.
Qed.

Theorem stale_fill_cannot_overwrite s ticket rs :
  fst ticket < epoch s -> finish_read s ticket rs = with_reads s rs.
Proof.
  intros H. unfold finish_read. destruct (fst ticket =? epoch s) eqn:E;
    [apply Nat.eqb_eq in E; lia|reflexivity].
Qed.

Inductive step : state -> state -> Prop :=
  | Write s seen r : seen <= epoch s ->
      step s (landed s (rows s ++ [r]) (Append seen r))
  | Change s disk : step s (landed s disk Invalidate)
  | Settle s w rest : pick w (pending s) rest ->
      step s (moved s (publish (epoch s) (cell s) w) rest (readers s))
  | Abandon s w rest : pick w (pending s) rest ->
      step s (moved s Unfilled rest (readers s))
  | Forget s : step s (moved s Unfilled (pending s) (readers s))
  | Observe s torn : cell s = Unfilled -> step s (start_read s torn)
  | Disturb s ticket rs value : pick ticket (readers s) rs -> pending s <> [] ->
      step s (with_reads s ((fst ticket, value) :: rs))
  | Fail s ticket rs : pick ticket (readers s) rs -> step s (with_reads s rs)
  | Keep s ticket rs : pick ticket (readers s) rs -> step s (finish_read s ticket rs)
  | Idle s : step s s.

Theorem step_valid s t : valid s -> step s t -> valid t.
Proof.
  intros H E. destruct E.
  - apply write_lands; assumption.
  - apply unknown_lands; assumption.
  - apply finish_change; assumption.
  - apply fresh; [exact (proj2 (pick_forall H0 (ages H)))|exact (samples H)|].
    intros _. apply empty_agrees.
  - now apply forget_valid.
  - now apply read_begins.
  - eapply torn_read; eauto.
  - eapply read_failed; eauto.
  - apply read_settles; assumption.
  - exact H.
Qed.

Theorem generations_only_grow s t :
  step s t ->
  (epoch t = epoch s /\ cell t = cell s) \/ epoch t = S (epoch s).
Proof.
  intros E. destruct E; cbn; auto.
  unfold finish_read. destruct (_ =? _); cbn; auto.
Qed.

Inductive reached disk : state -> Prop :=
  | Boot : reached disk (initial disk)
  | Next s t : reached disk s -> step s t -> reached disk t.

Theorem trace_valid disk s : reached disk s -> valid s.
Proof. intro H. induction H; [apply initial_valid|eapply step_valid; eauto]. Qed.

Theorem quiescent_agreement disk s :
  reached disk s -> pending s = [] -> agrees (rows s) (cell s).
Proof.
  intros H E. pose proof (accurate (trace_valid H)) as A'.
  unfold obligation in A'. now rewrite E in A'.
Qed.

Theorem changing_trace_never_reuses_epoch (execution : nat -> state) :
  (forall i, step (execution i) (execution (S i))) ->
  forall i j, i <= j ->
    epoch (execution i) <= epoch (execution j) /\
    (epoch (execution i) = epoch (execution j) ->
       cell (execution i) = cell (execution j)).
Proof.
  intros Steps i j L. induction L.
  - auto.
  - destruct IHL as [H K]. destruct (generations_only_grow (Steps m)) as [[E C]|E].
    + rewrite E, C. auto.
    + split; [lia|intros F; lia].
Qed.
End Journal.

(** The physical window is oldest first. A malformed physical line is
    represented by a value (for JSON, [None]), never silently filtered. *)
Definition window {X : Type} (k : nat) (xs : list X) :=
  skipn (length xs - k) xs.

Definition window_step {X : Type} k (held : list X) x :=
  window k (held ++ [x]).

Theorem window_bound (X : Type) k (xs : list X) :
  length (window k xs) = Nat.min k (length xs).
Proof. unfold window. rewrite length_skipn. lia. Qed.

Theorem window_advances (X : Type) k (xs : list X) x :
  window_step k (window k xs) x = window k (xs ++ [x]).
Proof.
  assert (E : window k xs ++ [x] = skipn (length xs - k) (xs ++ [x])).
  { unfold window. rewrite skipn_app.
    replace (length xs - k - length xs) with 0 by lia. reflexivity. }
  unfold window_step. rewrite E. unfold window.
  rewrite length_skipn, skipn_skipn, length_app. cbn. f_equal. lia.
Qed.

Definition window_follow {X : Type} k (x : X) held :=
  Some (window_step k held x).

Theorem all_window_reads (X : Type) k (disk : list X) s :
  reached (window k) (window_follow k) disk s ->
  pending s = [] -> agrees (window k) (rows s) (cell s).
Proof.
  intros H E. eapply quiescent_agreement; [|exact H|exact E].
  intros r xs v C. unfold window_follow in C. inversion C; subst. apply window_advances.
Qed.

(** A decoded row selects a value or is passed over. The outer [None]
    means decoding failed. Strict search skips both kinds of nonmatch.
    A writer invalidates on a decoding failure instead of trusting a
    partial projection of the row. *)
Definition selected_step {X : Type} (held : option X) (decoded : option (option X)) :=
  match decoded with
  | None => None
  | Some None => Some held
  | Some (Some value) => Some (Some value)
  end.

Definition newer {X : Type} (held : option X) (row : option (option X)) :=
  match row with Some (Some value) => Some value | _ => held end.

Definition latest {X : Type} (xs : list (option (option X))) :=
  fold_left newer xs None.

Theorem latest_selected (X : Type) xs (r : option (option X)) v :
  selected_step (latest xs) r = Some v -> v = latest (xs ++ [r]).
Proof.
  unfold latest. rewrite fold_left_app.
  destruct r as [[x|]|]; cbn; intros E; inversion E; reflexivity.
Qed.

Theorem selected_is_last (X : Type) xs (v : X) tail :
  Forall (fun r => forall x, r <> Some (Some x)) tail ->
  latest (xs ++ Some (Some v) :: tail) = Some v.
Proof.
  intros H. unfold latest. rewrite fold_left_app. cbn.
  induction H as [|[[x|]|] tl K _ IH]; cbn; auto.
  exfalso. apply (K x). reflexivity.
Qed.

Theorem all_selected_reads (X : Type) (disk : list (option (option X))) s :
  reached latest (fun r held => selected_step held r) disk s ->
  pending s = [] -> agrees latest (rows s) (cell s).
Proof.
  intros H E. eapply quiescent_agreement; [|exact H|exact E].
  intros. eapply latest_selected; eauto.
Qed.

(** The decision record reader drops the first partial line when it
    starts after byte zero. Include both the row's terminating newline
    and, for *all* possible prefixes, the delimiter immediately before it.
    Using subtraction after the lower-bound test avoids overflowing a
    machine successor at extraction. *)
Definition decision_visible bytes lines payload :=
  (1 <=? lines) && (2 <=? bytes) && (payload <=? bytes - 2).

Definition tail_sees bytes lines payload prefix :=
  0 < lines /\
  let start := (prefix + payload + 1) - bytes in
  start = 0 \/ start < prefix.

Theorem decision_visible_exact bytes lines payload :
  decision_visible bytes lines payload = true <->
    forall prefix, tail_sees bytes lines payload prefix.
Proof.
  unfold decision_visible, tail_sees.
  rewrite !andb_true_iff, !Nat.leb_le. split.
  - intros H prefix. cbn. lia.
  - intro H. specialize (H 1). cbv zeta in H. lia.
Qed.

Theorem exact_fit_can_be_skipped payload lines :
  ~ tail_sees (payload + 1) lines payload 1.
Proof. unfold tail_sees. cbv zeta. lia. Qed.

(** File names can move, but the strict order of physical rows does not
    change on a size rotation. A trailing fragment counts as its own line
    before *and* after a writer inserts the missing separator. *)
Record files (X : Type) := Files
  { closed_files : list (list X)
  ; current_lines : list X
  ; fragment : option X
  }.

Definition physical {X} (fs : files X) :=
  concat (closed_files fs) ++
    (current_lines fs ++ match fragment fs with None => [] | Some r => [r] end).

Definition rotate {X} (fs : files X) :=
  Files (closed_files fs ++
        [current_lines fs ++ match fragment fs with None => [] | Some r => [r] end])
        [] None.

Definition terminate {X} (fs : files X) :=
  Files (closed_files fs)
        (current_lines fs ++ match fragment fs with None => [] | Some r => [r] end)
        None.

Definition write_line {X} (fs : files X) x :=
  Files (closed_files fs) (current_lines (terminate fs) ++ [x]) None.

Theorem rotation_keeps_lines X (fs : files X) :
  physical (rotate fs) = physical fs.
Proof.
  unfold physical, rotate. cbn. rewrite concat_app. cbn.
  now rewrite !app_nil_r.
Qed.

Theorem terminate_preserves_fragment X (fs : files X) :
  physical (terminate fs) = physical fs.
Proof. unfold physical, terminate. cbn. now rewrite app_nil_r. Qed.

Theorem append_after_fragment X (fs : files X) x :
  physical (write_line fs x) = physical fs ++ [x].
Proof. unfold physical, write_line, terminate. cbn.
  now rewrite app_nil_r, app_assoc. Qed.

Theorem rotated_window X k (fs : files X) x :
  window k (physical (write_line (rotate fs) x)) =
  window_step k (window k (physical fs)) x.
Proof. now rewrite append_after_fragment, rotation_keeps_lines, window_advances. Qed.

(** Admission to a physical change. The byte scanner supplies [has_data]
    and [has_break]. The directory scan must have succeeded before asking
    for a successor. The OS then enforces exclusive publication. *)
Definition one_line (has_data has_break : bool) := has_data && negb has_break.

Theorem physical_row_exact has_data has_break :
  one_line has_data has_break = true <-> has_data = true /\ has_break = false.
Proof. unfold one_line. now rewrite andb_true_iff, negb_true_iff. Qed.

Definition segment_after (limit highest : nat) :=
  if limit <=? highest then None else Some (S highest).

Theorem fresh_segment limit highest next :
  segment_after limit highest = Some next ->
  next <= limit /\ (forall existing, existing <= highest -> existing < next).
Proof.
  unfold segment_after. destruct (limit <=? highest) eqn:E; [discriminate|].
  apply Nat.leb_gt in E. intros H. inversion H. split; [lia|intros; lia].
Qed.

Theorem no_segment_wrap limit : segment_after limit limit = None.
Proof. unfold segment_after. now rewrite Nat.leb_refl. Qed.

(** Rotating a file changes the path handed to a selection function on a
    malformed row. Even a previously rejected candidate may be selected
    under the new path. Physical windows discard paths entirely. *)
Definition may_follow (older rotated examined_malformed : bool) :=
  negb older && negb (rotated && examined_malformed).

Theorem projection_stable older rotated examined :
  may_follow older rotated examined = true <->
  older = false /\ (rotated = true -> examined = false).
Proof. destruct older, rotated, examined; cbn; intuition discriminate. Qed.

(** Fault witnesses (a through n of the row-facts RFC). Each premise
    constructs a reachable pre-state with the production transitions.
    The final expression changes just the indicated rule. These witnesses
    are erased, and cannot select a faulty path in the product. *)
Module Faults.

Definition broken {R A} (f : list R -> A) (s : @state R A) :=
  pending s = [] /\ ~ agrees f (rows s) (cell s).

Definition omit_settle {R A} (s : @state R A) :=
  State (rows s) (epoch s) (cell s) [] (readers s).

Definition bypass {R A} (s : @state R A) new_disk :=
  State new_disk (epoch s) (cell s) (pending s) (readers s).

Definition filled {R A} (f : list R -> A) disk :=
  State disk 1 (Filled (f disk)) [] [].

Lemma filled_reachable {R A} (f : list R -> A) advance disk :
  reached f advance disk (filled f disk).
Proof.
  eapply Next with (s := start_read f (initial disk) (f disk)).
  - eapply Next; [apply Boot|apply Observe; reflexivity].
  - eapply Keep with (s := start_read f (initial disk) (f disk)) (ticket := (0, f disk)) (rs := []); constructor.
Qed.

Ltac wrong :=
  split; [reflexivity|];
  let H := fresh "Contra" in intro H; specialize (H _ eq_refl); discriminate.

Inductive line := Turn (n : nat) | Other | Fragment.
Definition recent := @window line 2.
Definition advance := @window_follow line 2.
Definition run := reached recent advance.
Definition hot := filled recent.
Definition bad := broken recent.
Definition a := Turn 1.
Definition b := Turn 2.

Ltac settle_one w rest :=
  match goal with |- step ?v ?f ?s _ => refine (@Settle _ _ v f s w rest _) end.
Ltac put n x :=
  match goal with |- step ?v ?f ?s _ => refine (@Write _ _ v f s n x _) end.
Ltac keep_one t :=
  match goal with |- step ?v ?f ?s _ => refine (@Keep _ _ v f s t [] _) end.

(** (a) The reader opened the files before the writer arrived. *)
Theorem overwriting_fill :
  let s := State [a;b] 1 Unfilled [] [(0,[a])] in
  run [a] s /\ bad (moved s (Filled [a]) [] []).
Proof.
  cbv zeta. split; [|wrong].
  eapply Next with (s := State [a;b] 0 Unfilled [Append 0 b] [(0,[a])]).
  - eapply Next with (s := start_read recent (initial [a]) []).
    + eapply Next; [apply Boot|apply Observe; reflexivity].
    + put 0 b. reflexivity.
  - settle_one (Append 0 b) (@nil (@update line)). constructor.
Qed.

(** (b) Publishing the new row alone loses an older row. *)
Theorem writer_invents_window :
  let s := landed (initial [a]) [a;b] (Append 0 b) in
  run [a] s /\ bad (moved s (Filled [b]) [] []).
Proof.
  cbv zeta. split; [|wrong].
  eapply Next; [apply Boot|put 0 b; reflexivity].
Qed.

(** (c) Seeing the cell only *after* the write counts the same row twice. *)
Theorem late_observation :
  let s := State [a;b] 1 (Filled [a;b]) [Append 0 b] [] in
  run [a] s /\
  bad (moved s (publish advance (epoch s) (cell s) (Append (epoch s) b)) [] []).
Proof.
  cbv zeta. split; [|wrong].
  set (w := landed (initial [a]) [a;b] (Append 0 b) : @state line (list line)).
  eapply Next with (s := start_read recent w [a;b]).
  - eapply Next with (s := w).
    + eapply Next; [apply Boot|put 0 b; reflexivity].
    + apply Observe. reflexivity.
  - keep_one (0,[a;b]); constructor.
Qed.

(** (d,e) Complete and partial removal both have to invalidate. *)
Theorem successful_prune_keeps_value :
  let s := landed (hot [a]) [] Invalidate in
  run [a] s /\ bad (omit_settle s).
Proof. cbv zeta. split; [|wrong].
  eapply Next; [apply filled_reachable|apply Change]. Qed.

Theorem interrupted_prune_keeps_value :
  let s := landed (hot [a;b]) [b] Invalidate in
  run [a;b] s /\ bad (omit_settle s).
Proof. cbv zeta. split; [|wrong].
  eapply Next; [apply filled_reachable|apply Change]. Qed.

(** (f) A failed write may leave an unterminated line. *)
Theorem failed_append_keeps_value :
  let s := landed (hot [a]) [a;Fragment] Invalidate in
  run [a] s /\ bad (omit_settle s).
Proof. cbv zeta. split; [|wrong].
  eapply Next; [apply filled_reachable|apply Change]. Qed.

(** (g) A listing made before rotation opens only the *new* current
    file, missing the old turn. The non-turn writer saw an empty cell
    and incorrectly skipped its obligation to advance the epoch. *)
Definition selected := @latest nat.
Definition select_more (r : option (option nat)) held := selected_step held r.
Definition old := Some (Some 1).
Definition beat : option (option nat) := Some None.

Theorem unchanged_selection_needs_settlement :
  let disk := [old; beat] in
  let s := State disk 1 (Filled None) [Append 0 beat] [] in
  reached selected select_more [old] s /\ broken selected (omit_settle s).
Proof.
  cbv zeta. split; [|wrong].
  set (w := landed (initial [old]) [old;beat] (Append 0 beat)
       : @state (option (option nat)) (option nat)).
  eapply Next with (s := start_read selected w None).
  - eapply Next with (s := w).
    + eapply Next; [apply Boot|put 0 beat; reflexivity].
    + apply Observe. reflexivity.
  - keep_one (0, @None nat); constructor.
Qed.

(** (h) Appending bytes directly to a fragment leaves one broken line,
    but the writer advances the fact by a whole line. *)
Theorem missing_separator :
  let s := hot [Fragment] in
  run [Fragment] s /\
  bad (moved s (publish advance (epoch s) (cell s) (Append (epoch s) b)) [] []).
Proof. cbv zeta. split; [apply filled_reachable|wrong]. Qed.

(** (i) An extra fragment arriving after the failed write settled. *)
Theorem late_bytes :
  let s := State [Fragment] 2 (Filled [Fragment]) [] [] in
  run [] s /\ bad (bypass s [Fragment;Fragment]).
Proof.
  cbv zeta. split; [|wrong].
  set (w := landed (@initial line (list line) []) [Fragment] Invalidate).
  set (q := moved w Unfilled [] []).
  eapply Next with (s := start_read recent q []).
  - eapply Next with (s := q).
    + eapply Next with (s := w).
      * eapply Next; [apply Boot|apply Change].
      * settle_one (@Invalidate line) (@nil (@update line)). constructor.
    + apply Observe. reflexivity.
  - keep_one (1, [Fragment]); constructor.
Qed.

(** (j) Dropping a malformed line changes which rows fit. *)
Definition intact r := match r with Fragment => false | Turn _ | Other => true end.
Theorem filtered_window :
  let xs := [a;Fragment;b] in
  let s := start_read recent (initial xs) [] in
  run xs s /\ bad (moved s (Filled (recent (filter intact xs))) [] []).
Proof. cbv zeta. split; [|wrong].
  eapply Next; [apply Boot|apply Observe; reflexivity]. Qed.

(** (k) Two ways for a writer with a previously filled cell to lose
    its CAS. Republishing the value computed from [hot [a]] is wrong
    both after a removal and after a competing writer settled first. *)
Definition prior_proposal :=
  publish advance 1 (cell (hot [a])) (Append 1 b).

Theorem losing_to_removal :
  let s := State [] 2 Unfilled [Append 1 b] [] in
  run [a] s /\ bad (moved s prior_proposal [] []).
Proof.
  cbv zeta. split; [|wrong].
  set (w := landed (hot [a]) [a;b] (Append 1 b)).
  eapply Next with (s := landed w [] Invalidate).
  - eapply Next with (s := w).
    + eapply Next with (s := hot [a]); [apply filled_reachable|put 1 b; reflexivity].
    + apply Change.
  - settle_one (@Invalidate line) [Append 1 b]. constructor.
Qed.

Theorem losing_to_another_writer :
  let s := State [a;b;Other] 2 (Filled [a;Other]) [Append 1 b] [] in
  run [a] s /\ bad (moved s prior_proposal [] []).
Proof.
  cbv zeta. split; [|wrong].
  set (w := landed (hot [a]) [a;b] (Append 1 b)).
  eapply Next with (s := landed w [a;b;Other] (Append 1 Other)).
  - eapply Next with (s := w).
    + eapply Next with (s := hot [a]); [apply filled_reachable|put 1 b; reflexivity].
    + put 1 Other. reflexivity.
  - settle_one (Append 1 Other) [Append 1 b]. constructor.
Qed.

(** (l) Publishing the empty result of a failed read. *)
Theorem failed_read_as_empty :
  let s := start_read recent (initial [a]) [] in
  run [a] s /\ bad (moved s (Filled []) [] []).
Proof. cbv zeta. split; [|wrong].
  eapply Next; [apply Boot|apply Observe; reflexivity]. Qed.

(** (m) The writer did not see this cell. A reader that allocated
    and filled it during the write can have missed the new row. *)
Theorem new_cell_missed :
  let s := State [a;b] 1 (Filled [a]) [Invalidate] [] in
  run [a] s /\ bad (omit_settle s).
Proof.
  cbv zeta. split; [|wrong].
  set (w := landed (initial [a]) [a;b] Invalidate : @state line (list line)).
  eapply Next with (s := start_read recent w [a]).
  - eapply Next with (s := w).
    + eapply Next; [apply Boot|apply Change].
    + apply Observe. reflexivity.
  - keep_one (0,[a]); constructor.
Qed.

(** (n) A process outside the writer lease bypasses the registry. *)
Theorem unobserved_writer :
  run [a] (hot [a]) /\ bad (bypass (hot [a]) [a;b]).
Proof. split; [apply filled_reachable|wrong]. Qed.

End Faults.
