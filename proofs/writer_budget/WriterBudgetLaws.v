(** A source-bound proposal is checked before publication. The ordinary
    writer has installed the row already, so only asks for consolidation.
    Every number in the decision is a nonnegative byte count. *)
From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Definition twice limit n :=
  if limit - n <? n then limit else n + n.

Definition hard_limit limit soft := twice limit (twice limit soft).

Theorem no_overflow limit n :
  (limit - n <? n) = false -> n + n <= limit.
Proof. rewrite Nat.ltb_ge. lia. Qed.

Theorem doubled limit n : twice limit n = Nat.min limit (n + n).
Proof.
  unfold twice. destruct (limit - n <? n) eqn:C.
  - apply Nat.ltb_lt in C. lia.
  - apply no_overflow in C. lia.
Qed.

Theorem quadrupled limit soft : hard_limit limit soft = Nat.min limit (4 * soft).
Proof. unfold hard_limit. rewrite !doubled. lia. Qed.

Theorem never_spurious limit soft total :
  total <= limit -> (hard_limit limit soft < total <-> 4 * soft < total).
Proof. rewrite quadrupled. lia. Qed.

Inductive verdict (Reason : Type) :=
  | Quiet
  | Wake
  | Refuse (bound : nat) (reason : Reason).
Arguments Quiet {Reason}.
Arguments Wake {Reason}.
Arguments Refuse {Reason} _ _.

Definition growing soft before total := (soft <? total) && (before <? total).

Section Decide.
Context {Reason : Type} (limit soft before total : nat)
  (unavailable : unit -> option Reason).

Definition classify :=
  if growing soft before total then
    match unavailable tt with
    | None => Wake
    | Some reason =>
      let bound := hard_limit limit soft in
      if bound <? total then Refuse bound reason else Wake
    end
  else Quiet.

Theorem quiet_exactly :
  classify = Quiet <-> total <= soft \/ total <= before.
Proof.
  unfold classify, growing.
  destruct (soft <? total) eqn:S, (before <? total) eqn:B;
    try apply Nat.ltb_ge in S; try apply Nat.ltb_lt in S;
    try apply Nat.ltb_ge in B; try apply Nat.ltb_lt in B; cbn [andb];
    try (split; [lia|reflexivity]).
  destruct (unavailable tt); [destruct (hard_limit limit soft <? total)|];
    (split; [discriminate|lia]).
Qed.

Theorem refuse_exactly bound reason :
  total <= limit ->
  (classify = Refuse bound reason <->
   before < total /\ 4 * soft < total /\ unavailable tt = Some reason /\
   bound = hard_limit limit soft).
Proof.
  intro R. pose proof (never_spurious soft R) as N.
  unfold classify, growing.
  destruct (soft <? total) eqn:S, (before <? total) eqn:B;
    try apply Nat.ltb_ge in S; try apply Nat.ltb_lt in S;
    try apply Nat.ltb_ge in B; try apply Nat.ltb_lt in B; cbn [andb];
    try (split; [discriminate|intuition lia]).
  destruct (unavailable tt) eqn:U; [|intuition discriminate].
  destruct (hard_limit limit soft <? total) eqn:C.
  - apply Nat.ltb_lt in C. split.
    + intro H. inversion H; subst. intuition lia.
    + intros [_ [_ [E F]]]. congruence.
  - apply Nat.ltb_ge in C. split; [discriminate|intuition lia].
Qed.

Theorem active :
  unavailable tt = None -> soft < total -> before < total -> classify = Wake.
Proof.
  intros U S B. unfold classify, growing.
  apply Nat.ltb_lt in S, B. now rewrite U, S, B.
Qed.

Theorem within_cushion :
  total <= limit -> soft < total -> before < total -> total <= 4 * soft ->
  classify = Wake.
Proof.
  intros R S B H. unfold classify, growing.
  apply Nat.ltb_lt in S, B. rewrite S, B. cbn [andb].
  destruct (unavailable tt); [|reflexivity]. rewrite quadrupled.
  destruct (Nat.min limit (4 * soft) <? total) eqn:E; [apply Nat.ltb_lt in E; lia|reflexivity].
Qed.

Theorem no_wake_on_shrink : total <= before -> classify = Quiet.
Proof. intro H. apply quiet_exactly. now right. Qed.
End Decide.

Theorem end_of_counter n : hard_limit n n = n.
Proof. rewrite quadrupled. lia. Qed.

(** A workspace may have no table despite another workspace serving the
    same name. Publication re-reads the table at the original key. *)
Module Routing.
Section Targets.
Context {Workspace Dir Keeper Table : Type}.
Variable same : Dir -> Dir -> bool.
Hypothesis equivalent : forall x y, same x y = true <-> x = y.

Definition registry := Workspace -> option (Dir * Table).
Definition select (lookup : registry) (member : Table -> Keeper -> bool)
    workspace directory name :=
  match lookup workspace with
  | Some (found, t) =>
    if same found directory then
      if member t name then Some t else None
    else None
  | None => None
  end.

Theorem exact_target lookup member workspace directory name t :
  select lookup member workspace directory name = Some t <->
  lookup workspace = Some (directory, t) /\ member t name = true.
Proof.
  unfold select. destruct (lookup workspace) as [[found entry]|]; [|intuition discriminate].
  destruct (same found directory) eqn:E.
  - apply equivalent in E. subst found. destruct (member entry name) eqn:M;
      split; (intros [A B] || intro A); try discriminate; inversion A; subst; auto; congruence.
  - split; [discriminate|]. intros [A _]. inversion A; subst.
    now rewrite (proj2 (equivalent directory directory) eq_refl) in E.
Qed.

Theorem isolated lookup other member workspace directory name :
  lookup workspace = other workspace ->
  select lookup member workspace directory name = select other member workspace directory name.
Proof. unfold select. intros H. now rewrite H. Qed.

Theorem no_table lookup member workspace directory name :
  lookup workspace = None -> select lookup member workspace directory name = None.
Proof. unfold select. intros H. now rewrite H. Qed.

Theorem moved_store lookup member workspace directory name old t :
  lookup workspace = Some (old, t) -> old <> directory ->
  select lookup member workspace directory name = None.
Proof.
  intros L N. unfold select. rewrite L.
  destruct (same old directory) eqn:E; [apply equivalent in E; contradiction|reflexivity].
Qed.

Theorem unavailable lookup member workspace directory name t :
  lookup workspace = Some (directory, t) -> member t name = false ->
  select lookup member workspace directory name = None.
Proof.
  intros L N. unfold select. rewrite L, (proj2 (equivalent _ _) eq_refl). now rewrite N.
Qed.

Theorem replacement before after member workspace directory name old current :
  select before member workspace directory name = Some old ->
  after workspace = Some (directory, current) -> member current name = true ->
  select after member workspace directory name = Some current.
Proof. intros. apply exact_target. auto. Qed.

End Targets.

Theorem two_roots :
  let entries := fun w => if w : bool then Some (3, 1) else Some (4, 2) in
  let has := fun (_ : nat) (name : nat) => Nat.eqb name 5 in
  select Nat.eqb entries has true 3 5 = Some 1 /\
  select Nat.eqb entries has false 4 5 = Some 2 /\
  select Nat.eqb entries has false 3 5 = None /\
  select Nat.eqb entries has true 3 4 = None.
Proof. repeat split. Qed.
End Routing.

(** A saved row owns its announcement independently of the outcome of
    the lock cleanup. The first callback may unwind. Its sibling still
    runs, with both failures returned to the host when needed. *)
Module Publication.
Inductive completion (A E : Type) := Returned (value : A) | Threw (cause : E).
Arguments Returned {A E} _.
Arguments Threw {A E} _.
Section Exit.
Context {A E : Type} (combine : E -> E -> E).

Definition finish (primary : completion A E) (cleanup : completion unit E) :=
  match primary, cleanup with
  | Returned a, Returned _ => Returned a
  | Threw e, Returned _ => Threw e
  | Returned _, Threw e => Threw e
  | Threw a, Threw b => Threw (combine a b)
  end.

Theorem primary_result r : finish r (Returned tt) = r.
Proof. destruct r; reflexivity. Qed.

Theorem no_false_success r c a :
  finish r c = Returned a <-> r = Returned a /\ c = Returned tt.
Proof. destruct r, c as [[]|]; cbn; intuition congruence. Qed.

Theorem two_failures first second :
  finish (Threw first) (Threw second) = Threw (combine first second).
Proof. reflexivity. Qed.
End Exit.

Section Transaction.
Context {Receipt A E : Type}.
Inductive boundary :=
  | Not_written
  | Saved (row : Receipt)
  | Dispatched.
Definition publish state :=
  match state with
  | Saved row => (Dispatched, Some row)
  | Not_written | Dispatched => (Dispatched, None)
  end.

Theorem only_after_save s row :
  snd (publish s) = Some row <-> s = Saved row.
Proof. destruct s; cbn; intuition congruence. Qed.

Theorem at_most_once s :
  snd (publish (fst (publish s))) = None.
Proof. destruct s; reflexivity. Qed.

Variable combine : E -> E -> E.
Variables announce signal : Receipt -> completion unit E.

Definition notify s :=
  match snd (publish s) with
  | Some row => finish combine (announce row) (signal row)
  | None => Returned tt
  end.
Definition unwind (result : completion A E) state :=
  finish combine result (notify state).

Theorem no_publication_before_rename r : unwind r Not_written = r.
Proof. apply primary_result. Qed.

Theorem cleanup_failed row exn :
  announce row = Returned tt -> signal row = Returned tt ->
  unwind (Threw exn) (Saved row) = Threw exn.
Proof. intros X Y. unfold unwind, notify. cbn. now rewrite X, Y. Qed.

Theorem notified_when_saved row r a :
  unwind r (Saved row) = Returned a <->
  r = Returned a /\ announce row = Returned tt /\ signal row = Returned tt.
Proof. unfold unwind, notify. cbn [publish snd]. rewrite !no_false_success. tauto. Qed.

Theorem signal_after_cancellation a e row :
  announce row = Threw e -> signal row = Returned tt ->
  unwind (Returned a) (Saved row) = Threw e.
Proof. intros X Y. unfold unwind, notify. cbn. now rewrite X,Y. Qed.

Theorem reentry s r : unwind r (fst (publish s)) = r.
Proof. unfold unwind, notify. rewrite at_most_once. apply primary_result. Qed.
End Transaction.
End Publication.

(** Accumulate reserved subscriber failures without stopping delivery to
    the remaining subscribers. Ordinary subscriber failures are logged. *)
Module Notices.
Section Errors.
Context {Failure : Type}.
Variable reserved : Failure -> bool.
Inductive decision :=
  | Log
  | Defer (pending : list Failure).
Definition remember pending failure :=
  if reserved failure then Defer (failure :: pending) else Log.
Definition collect pending failure :=
  match remember pending failure with Log => pending | Defer newer => newer end.

Theorem exactly failures pending :
  rev (fold_left collect failures pending) = rev pending ++ filter reserved failures.
Proof.
  revert pending. induction failures as [|f rest IH]; intros pending; cbn.
  - now rewrite app_nil_r.
  - rewrite IH. unfold collect, remember. destruct (reserved f); cbn;
      [now rewrite <- app_assoc|reflexivity].
Qed.

Inductive delivery :=
  | Complete
  | Single (failure : Failure)
  | Multiple (all : list Failure).
Definition deliver pending :=
  match rev pending with
  | [] => Complete
  | [f] => Single f
  | x :: y :: more => Multiple (x :: y :: more)
  end.

Definition raised d :=
  match d with Complete => [] | Single f => [f] | Multiple many => many end.

Theorem every_reserved failures :
  raised (deliver (fold_left collect failures [])) = filter reserved failures.
Proof.
  unfold deliver. rewrite exactly. cbn.
  destruct (filter reserved failures) as [|x [|y more]]; reflexivity.
Qed.

Theorem single_stays_bare e : deliver [e] = Single e.
Proof. reflexivity. Qed.

Theorem both_survive x y : deliver [y;x] = Multiple [x;y].
Proof. reflexivity. Qed.

Theorem combined {A : Type} x y :
  @Publication.finish A (list Failure) (@app Failure)
    (Publication.Threw [x]) (Publication.Threw [y]) = Publication.Threw [x;y].
Proof. reflexivity. Qed.
End Errors.
End Notices.

(** The config directory is a fallback for offline tools only. A request
    obtains its directory and optional writer together, even when the
    configured alias moves after the table started. *)
Module Binding.
Section Tables.
Context {Directory Table : Type}.
Definition pick (entry : option (Directory * Table)) (offline : unit -> Directory) :=
  match entry with
  | Some (directory, owner) => (directory, Some owner)
  | None => (offline tt, None)
  end.

Theorem paired entry fallback dir owner :
  pick entry fallback = (dir, Some owner) <-> entry = Some (dir, owner).
Proof. destruct entry as [[d t]|]; cbn; intuition congruence. Qed.

Theorem offline_only entry fallback dir :
  pick entry fallback = (dir, None) <-> entry = None /\ dir = fallback tt.
Proof. destruct entry as [[d t]|]; cbn; intuition congruence. Qed.

Theorem pinned dir owner old fresh :
  pick (Some (dir, owner)) old = pick (Some (dir, owner)) fresh.
Proof. reflexivity. Qed.

Variable same_dir : Directory -> Directory -> bool.
Variable same_owner : Table -> Table -> bool.
Hypothesis equal_dir : forall a b, same_dir a b = true <-> a = b.
Hypothesis equal_owner : forall a b, same_owner a b = true <-> a = b.

Definition stable (first last : Directory * option Table) :=
  same_dir (fst first) (fst last) &&
  match snd first, snd last with
  | None, None => true
  | Some a, Some b => same_owner a b
  | _, _ => false
  end.

Theorem stable_exact first last : stable first last = true <-> first = last.
Proof.
  destruct first as [p [x|]], last as [q [y|]];
    unfold stable; cbn; rewrite andb_true_iff, equal_dir; try rewrite equal_owner;
    intuition congruence.
Qed.

Theorem checked_path first last :
  stable first last = true -> fst first = fst last.
Proof. rewrite stable_exact. now intros ->. Qed.

Theorem mandate_persists first last t :
  stable first last = true -> snd first = Some t -> snd last = Some t.
Proof. rewrite stable_exact. now intros ->. Qed.

Theorem installed_after_read offline dir t :
  stable (pick None offline) (dir, Some t) = false.
Proof. unfold stable. now rewrite andb_false_r. Qed.

Theorem changed_directory first last :
  fst first <> fst last -> stable first last = false.
Proof. intros N. destruct (stable first last) eqn:H; [|reflexivity].
  apply checked_path in H. contradiction.
Qed.
End Tables.

Theorem replacement_unchanged_path :
  stable Nat.eqb Nat.eqb (8, Some 1) (8, Some 2) = false /\
  stable Nat.eqb Nat.eqb (8, Some 1) (8, Some 1) = true.
Proof. split; reflexivity. Qed.
End Binding.

(** Source snapshots have their own sequence. There is no write on a
    verification hit or an unmatched retirement. Zero is the predecessor
    of a new file, never a persisted revision. Only evaluate the builder
    inside the guarded branch, including after extraction to strict OCaml. *)
Module Revision.
Inductive edit (A : Type) :=
| Preserve (row : A)
| Replace (make : nat -> A).
Arguments Preserve {A}.
Arguments Replace {A}.

Inductive action (A : Type) :=
| Unchanged (row : A)
| Save (row : A)
| Exhausted.
Arguments Unchanged {A}.
Arguments Save {A}.
Arguments Exhausted {A}.

Definition plan {A} (limit prior : nat) (change : edit A) : action A :=
  match change with
  | Preserve row => Unchanged row
  | Replace make =>
      if prior <? limit then Save (make (S prior)) else Exhausted
  end.

Theorem unchanged {A} limit prior (row : A) :
  plan limit prior (Preserve row) = Unchanged row.
Proof. reflexivity. Qed.

Theorem save_exact {A} limit prior (make : nat -> A) row :
  plan limit prior (Replace make) = Save row <->
  S prior <= limit /\ make (S prior) = row.
Proof.
  unfold plan. destruct (prior <? limit) eqn:C.
  - apply Nat.ltb_lt in C. split.
    + intro E. split; [lia | congruence].
    + intros [_ E]. now rewrite E.
  - apply Nat.ltb_ge in C. split; [discriminate|lia].
Qed.

Theorem last_preserved {A} limit prior (make : nat -> A) :
  plan limit prior (Replace make) = Exhausted <-> limit <= prior.
Proof. unfold plan. destruct (prior <? limit) eqn:C.
  - apply Nat.ltb_lt in C. split; [discriminate|lia].
  - apply Nat.ltb_ge in C. split; [intro; lia | intro; reflexivity].
Qed.

Theorem first {A} limit (make : nat -> A) :
  0 < limit -> plan limit 0 (Replace make) = Save (make 1).
Proof. intros. apply save_exact. split; [lia|reflexivity]. Qed.

Section Serial.
Variable limit : nat.
Inductive trace : nat -> list (action nat) -> nat -> Prop :=
| Start n : n <= limit -> trace n [] n
| Keep n events r :
    trace n events r -> plan limit r (Preserve r) = Unchanged r ->
    trace n (Unchanged r :: events) r
| Refuse n events r :
    trace n events r -> plan limit r (Replace (fun j => j)) = Exhausted ->
    trace n (Exhausted :: events) r
| Commit n events r next :
    trace n events r -> plan limit r (Replace (fun j => j)) = Save next ->
    trace n (Save next :: events) next.

Fixpoint receipts (events : list (action nat)) :=
  match events with
  | [] => []
  | Save j :: more => j :: receipts more
  | _ :: more => receipts more
  end.

Theorem history n events r :
  trace n events r -> r = n + length (receipts events) /\ r <= limit.
Proof.
  intros H. induction H as [n bound|n es r tr ih ok|n es r tr ih stop|n es r j tr ih saved];
    simpl; try lia.
  apply save_exact in saved. lia.
Qed.

Theorem no_wrap n events r :
  trace n events r -> forall j, In j (receipts events) -> n < j <= r.
Proof.
  intros H. induction H as [n bound|n es r tr ih ok|n es r tr ih stop|n es r j tr ih saved];
    cbn; intros i Hin; try contradiction; try solve [auto].
  apply save_exact in saved. pose proof (history tr).
  destruct Hin as [E|Hin]; [lia|specialize (ih _ Hin); lia].
Qed.

Theorem no_duplicate n events r :
  trace n events r -> NoDup (receipts events).
Proof.
  intros H. induction H as [n bound|n es r tr ih ok|n es r tr ih stop|n es r j tr ih saved];
    cbn; try assumption; constructor; try assumption.
  intros Hin. apply save_exact in saved. pose proof (no_wrap tr j Hin). lia.
Qed.
End Serial.
End Revision.

(** A path, reason and clock reading can recur after a rebind. A
    delivered notice is evidence only for the source-store snapshot
    that provided it. No new on-disk identifier is needed. *)
Module Retirement.
Section Receipts.
Context {Store Item : Type}.
Record receipt := Issued { location : Store; revision : nat; notice : Item }.

Definition capture store version (pending : list Item) :=
  map (Issued store version) pending.

Variable same : Store -> Store -> bool.
Variable matches : Item -> Item -> bool.

Definition acknowledged store current delivered item :=
  existsb (fun r =>
    same store (location r) && Nat.eqb current (revision r) &&
    matches item (notice r)) delivered.

Definition remaining store current delivered pending :=
  filter (fun item => negb (acknowledged store current delivered item)) pending.

Definition edit {Snapshot} store current delivered pending (previous : Snapshot)
    (rebuild : nat -> list Item -> Snapshot) :=
  let rest := remaining store current delivered pending in
  let count := length pending - length rest in
  match count with
  | 0 => (Revision.Preserve previous, 0)
  | S _ => (Revision.Replace (fun next => rebuild next rest), count)
  end.

Theorem acknowledged_iff store current delivered item :
  acknowledged store current delivered item = true <->
  exists r, In r delivered /\ same store (location r) = true /\
            current = revision r /\ matches item (notice r) = true.
Proof.
  unfold acknowledged. rewrite existsb_exists.
  split; intros [r [I E]]; exists r; split; auto;
    rewrite !andb_true_iff, Nat.eqb_eq in *; tauto.
Qed.

Theorem captured_iff store current origin version shown item :
  acknowledged store current (capture origin version shown) item = true <->
  same store origin = true /\ current = version /\
  exists old, In old shown /\ matches item old = true.
Proof.
  rewrite acknowledged_iff. unfold capture. split.
  - intros [r [I H]]. apply in_map_iff in I. destruct I as [old [<- Seen]].
    simpl in H. intuition eauto.
  - intros [StoreOk [Version [old [I Match]]]].
    exists (Issued origin version old). split; [apply in_map; auto|]. auto.
Qed.

Theorem kept_iff store current delivered pending item :
  In item (remaining store current delivered pending) <->
  In item pending /\ acknowledged store current delivered item = false.
Proof. unfold remaining. rewrite filter_In, negb_true_iff. tauto. Qed.

Theorem stale {Snapshot} store current origin version shown pending
    (previous : Snapshot) rebuild :
  same store origin = false \/ current <> version ->
  edit store current (capture origin version shown) pending previous rebuild =
    (Revision.Preserve previous, 0).
Proof.
  intro Different.
  assert (Keep : remaining store current (capture origin version shown) pending = pending).
  { unfold remaining. induction pending as [|item rest IH]; [reflexivity|].
    cbn [filter]. destruct (acknowledged _ _ _ _) eqn:Ack.
    - apply captured_iff in Ack. intuition congruence.
    - simpl. now rewrite IH. }
  unfold edit. rewrite Keep, Nat.sub_diag. reflexivity.
Qed.

Theorem delivered {Snapshot} store current pending (previous : Snapshot) rebuild :
  same store store = true -> (forall item, matches item item = true) ->
  pending <> [] ->
  edit store current (capture store current pending) pending previous rebuild =
    (Revision.Replace (fun next => rebuild next []), length pending).
Proof.
  intros Refl Matches Nonempty.
  assert (Clear : remaining store current (capture store current pending) pending = []).
  { destruct (remaining _ _ _ _) as [|item rest] eqn:Result; [reflexivity|].
    assert (Seen : In item (remaining store current (capture store current pending) pending)).
    { rewrite Result. left. reflexivity. }
    apply kept_iff in Seen. destruct Seen as [I Absent].
    assert (Ack : acknowledged store current (capture store current pending) item = true).
    { apply captured_iff. split; auto. split; auto. eauto. }
    congruence. }
  unfold edit. rewrite Clear. destruct pending; [contradiction|reflexivity].
Qed.
End Receipts.
End Retirement.

(** A line of length zero is different from no line. A separator is
    charged exactly when both lists are nonempty. The extracted addition
    only runs on a branch where its sum fits a machine integer. *)
Module Payload.
Definition plus limit a b :=
  if limit - a <=? b then limit else a + b.

Theorem saturated limit a b : plus limit a b = Nat.min limit (a + b).
Proof.
  unfold plus. destruct (limit - a <=? b) eqn:C.
  - apply Nat.leb_le in C. lia.
  - apply Nat.leb_gt in C. lia.
Qed.

Theorem guarded limit a b : (limit - a <=? b) = false -> a + b < limit.
Proof. rewrite Nat.leb_gt. lia. Qed.

Definition join limit (left right : option nat) :=
  match left, right with
  | None, _ => right
  | _, None => left
  | Some n, Some m => Some (plus limit (plus limit n 1) m)
  end.

Definition bytes (size : option nat) :=
  match size with None => 0 | Some n => n end.

Theorem mixed limit a b :
  bytes (join limit (Some a) (Some b)) = Nat.min limit (a + 1 + b).
Proof. unfold join, bytes. rewrite !saturated. lia. Qed.

Theorem join_commutes limit a b : join limit a b = join limit b a.
Proof. destruct a,b; cbn [join]; try reflexivity. f_equal. rewrite !saturated. lia. Qed.

Theorem append_groups limit a b c :
  join limit (join limit a b) c = join limit a (join limit b c).
Proof. destruct a,b,c; cbn [join]; try reflexivity. f_equal. rewrite !saturated. lia. Qed.

Fixpoint lines (xs : list nat) : option nat :=
  match xs with
  | [] => None
  | x :: more =>
      Some (x + match lines more with None => 0 | Some n => S n end)
  end.

Definition cap limit := option_map (Nat.min limit).

Theorem exact_lines limit xs :
  Forall (fun n => n <= limit) xs ->
  fold_left (join limit) (map (@Some nat) xs) None = cap limit (lines xs).
Proof.
  assert (prefix : forall ys prefix,
    fold_left (join limit) ys prefix =
    join limit prefix (fold_left (join limit) ys None)).
  { induction ys as [|y ys ih]; intros p; cbn [fold_left].
    - now destruct p.
    - rewrite ih, (ih (join limit None y)), append_groups. reflexivity. }
  induction 1 as [|x xs bound all ih]; [reflexivity|].
  cbn [map fold_left lines]. rewrite prefix, ih. unfold cap.
  destruct (lines xs); cbn [join option_map]; f_equal; rewrite ?saturated; lia.
Qed.

Definition retained soft (measured : option nat) :=
  match measured with None => true | Some n => soft <? n end.

Theorem keep_on_error soft : retained soft None = true.
Proof. reflexivity. Qed.

Theorem release_exact soft observed :
  retained soft observed = false <-> exists n, observed = Some n /\ n <= soft.
Proof.
  destruct observed as [n|]; cbn [retained].
  - rewrite Nat.ltb_ge. split.
    + eauto.
    + intros [j [E H]]. now inversion E; subst.
  - split; [discriminate|intros [n [E _]]; discriminate].
Qed.

Theorem wake_survives limit soft before after unavailable :
  @classify unit limit soft before after unavailable = Wake ->
  retained soft (Some after) = true.
Proof.
  intros E. unfold retained. apply Nat.ltb_lt.
  destruct (le_dec after soft) as [H|H]; [|lia].
  assert (Q : classify limit soft before after unavailable = Quiet).
  { apply quiet_exactly. now left. }
  congruence.
Qed.

Theorem joined_crossing limit soft old fresh side :
  old <= limit -> old < fresh -> soft < limit ->
  old + 1 + side <= soft -> soft < fresh + 1 + side ->
  @classify unit limit soft (bytes (join limit (Some old) (Some side)))
    (bytes (join limit (Some fresh) (Some side))) (fun _ => None) = Wake.
Proof. intros. rewrite !mixed. apply active; [reflexivity|lia|lia]. Qed.

Theorem one_side_shrinks limit soft old fresh side unavailable :
  fresh <= old ->
  @classify unit limit soft (bytes (join limit (Some old) side))
    (bytes (join limit (Some fresh) side)) unavailable = Quiet.
Proof.
  intros. apply quiet_exactly. right.
  destruct side; [rewrite !mixed; lia | assumption].
Qed.
End Payload.

(** Ordinary and file-backed commits have different locks. Each publisher
    can see the other snapshot on either side of its own save. The source
    publisher first decides admission. Only a growing proposal still
    inside the soft limit needs another sample after it becomes visible. *)
Module Crossing.
Definition revisit soft before proposal :=
  (before <? proposal) && (proposal <=? soft).

Definition confirm {A} soft before proposal (read : unit -> option (nat * A)) :=
  if revisit soft before proposal then
    match read tt with
    | Some (total, result) => if soft <? total then Some result else None
    | None => None
    end
  else None.

Theorem exactly {A} soft before proposal read (answer : A) :
  confirm soft before proposal read = Some answer <->
  before < proposal <= soft /\
  exists total, read tt = Some (total,answer) /\ soft < total.
Proof.
  unfold confirm, revisit.
  destruct ((before <? proposal) && (proposal <=? soft)) eqn:R.
  2: { split; [discriminate|]. intros [[G L] _].
       apply Nat.ltb_lt in G. apply Nat.leb_le in L. rewrite G,L in R. discriminate. }
  rewrite andb_true_iff, Nat.ltb_lt, Nat.leb_le in R.
  destruct (read tt) as [[total got]|].
  - destruct (soft <? total) eqn:T.
    + apply Nat.ltb_lt in T. split.
      * intros E. inversion E; subst. split; [exact R|eauto].
      * intros [_ [t [E _]]]. congruence.
    + apply Nat.ltb_ge in T. split; [discriminate|].
      intros [_ [t [E H]]]. inversion E; subst. lia.
  - split; [discriminate|]. intros [_ [t [E _]]]. discriminate.
Qed.

Theorem already_requested {A} soft before proposal (read : unit -> option (nat * A)) :
  growing soft before proposal = true -> confirm soft before proposal read = None.
Proof.
  unfold growing, confirm, revisit. rewrite andb_true_iff.
  intros [L _]. apply Nat.ltb_lt in L.
  rewrite (proj2 (Nat.leb_gt _ _) L), andb_false_r. reflexivity.
Qed.

Theorem never_on_shrink {A} soft before proposal (read : unit -> option (nat * A)) :
  proposal <= before -> confirm soft before proposal read = None.
Proof.
  intros H. unfold confirm, revisit. rewrite (proj2 (Nat.ltb_ge _ _) H). reflexivity.
Qed.

Theorem read_failure {A} soft before proposal :
  @confirm A soft before proposal (fun _ => None) = None.
Proof. unfold confirm. now destruct (revisit soft before proposal). Qed.

(** A crossing caused by two increases. Neither initial snapshot pair
    exceeds the soft limit. The ordinary commit samples the file after
    its own publication. The other order is covered by [confirm]. A tie
    is resolved by the serialization order of the two visible renames. *)
Section TwoStores.
Variables empty ordinary_only file_only both soft : nat.
Variables ordinary_at file_at observed_before observed_after observed_file : nat.
Hypothesis ordinary_grows : file_only < both.
Hypothesis source_grows : empty < file_only /\ ordinary_only < both.
Hypothesis below : file_only <= soft /\ ordinary_only <= soft.
Hypothesis exceeds : soft < both.
Hypothesis before_publish : observed_before < file_at.
Hypothesis after_publish : file_at <= observed_after.
Hypothesis after_ordinary : ordinary_at <= observed_file.

Definition source_before := if ordinary_at <=? observed_before then ordinary_only else empty.
Definition proposal := if ordinary_at <=? observed_before then both else file_only.
Definition confirmed := if ordinary_at <=? observed_after then both else file_only.
Definition ordinary_notice :=
  if file_at <=? observed_file then growing soft file_only both
  else growing soft empty ordinary_only.

Theorem last_visible_pair :
  ordinary_notice = true \/
  growing soft source_before proposal = true \/
  confirm soft source_before proposal (fun _ => Some (confirmed,tt)) = Some tt.
Proof.
  unfold ordinary_notice. destruct (file_at <=? observed_file) eqn:F.
  - left. unfold growing. rewrite andb_true_iff, !Nat.ltb_lt. lia.
  - apply Nat.leb_gt in F. right.
    unfold source_before, proposal. destruct (ordinary_at <=? observed_before) eqn:O.
    + left. unfold growing. rewrite andb_true_iff, !Nat.ltb_lt. lia.
    + right. apply exactly. split; [lia|].
      unfold confirmed. assert (H : ordinary_at <= observed_after) by lia.
      rewrite (proj2 (Nat.leb_le _ _) H).
      exists both. auto.
Qed.

Theorem missed_without_revisit :
  observed_before < ordinary_at -> observed_file < file_at ->
  ordinary_notice = false /\ growing soft source_before proposal = false.
Proof.
  intros E F. unfold ordinary_notice, source_before, proposal, growing.
  rewrite (proj2 (Nat.leb_gt _ _) E), (proj2 (Nat.leb_gt _ _) F).
  destruct below as [A B]. rewrite (proj2 (Nat.ltb_ge _ _) A), (proj2 (Nat.ltb_ge _ _) B).
  auto.
Qed.
End TwoStores.
End Crossing.

(** Publication evidence belongs to one replacement. An unclassified
    exception after entry is uncertain. A staged refusal resolves it, and
    once rename is known no subsequent failure may undo its evidence. *)
Module Replacement.
Inductive stage := Preparing | Replacing | Refused | Installed (revision : nat).
Inductive observation := Enter | Before_rename | Renamed (revision : nat).
Definition step s event :=
  match s, event with
  | Preparing, Enter => Replacing
  | Replacing, Before_rename => Refused
  | Replacing, Renamed n => Installed n
  | _, _ => s
  end.

Inductive evidence := Pre | Unknown | Post (revision : nat).
Definition classify s :=
  match s with
  | Preparing | Refused => Pre
  | Replacing => Unknown
  | Installed n => Post n
  end.

Definition run := fold_left step.
Theorem no_attempt : classify (run [] Preparing) = Pre.
Proof. reflexivity. Qed.
Theorem uncertain_only_before_result s :
  classify s = Unknown <-> s = Replacing.
Proof. destruct s; cbn; intuition congruence. Qed.
Theorem refused_forever rest :
  classify (run (Enter :: Before_rename :: rest) Preparing) = Pre.
Proof. induction rest as [|x rest IH]; [reflexivity|exact IH]. Qed.
Theorem installed_forever n rest :
  classify (run (Enter :: Renamed n :: rest) Preparing) = Post n.
Proof. induction rest as [|x rest IH]; [reflexivity|exact IH]. Qed.
Theorem only_rename s event n :
  classify (step s event) = Post n <->
  s = Installed n \/ (s = Replacing /\ event = Renamed n).
Proof. destruct s, event; cbn; intuition congruence. Qed.

Definition publication s :=
  match classify s with
  | Post n => Publication.Saved n
  | Pre | Unknown => Publication.Not_written
  end.
Theorem exactly_confirmed s n :
  snd (Publication.publish (publication s)) = Some n <-> classify s = Post n.
Proof. destruct s; cbn; intuition congruence. Qed.
Theorem no_redelivery s :
  snd (Publication.publish (fst (Publication.publish (publication s)))) = None.
Proof. apply Publication.at_most_once. Qed.
End Replacement.
