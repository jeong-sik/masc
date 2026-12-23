(** A queue id is shared by all external operations on one Keeper.
    Automatic turn completions and schedule withdrawals have canonical
    addresses. Only an operator can claim or replay an external request.
    A retired id alone cannot prove a replay. *)
From Stdlib Require Import List Bool PeanoNat.
Import ListNotations.

Inductive issuer := Operator | Scheduled | Turn.
Inductive action := Cancel | Transfer | Acknowledge | Complete.

(** The adapter compares the automatic address with the current source
    digest and admission. A withdrawal also requires a row that a schedule can
    leave: the scheduler's own, or a cable's.
    A typed completion and a human acknowledgement share a wire prefix. *)
Definition accepts (who : issuer) (what : action) (address : bool) :=
  match who, what with
  | Operator, Cancel | Operator, Transfer | Operator, Acknowledge => true
  | Scheduled, Cancel | Turn, Complete => address
  | _, _ => false
  end.

Definition keep (who : issuer) :=
  match who with Operator => true | Scheduled | Turn => false end.

Definition available (owner : issuer) (evicted : bool) : bool :=
  match owner with Operator => negb evicted | Scheduled | Turn => false end.

Theorem accepts_iff who what address :
  accepts who what address = true <->
    (who = Operator /\ what <> Complete) \/
    (who = Scheduled /\ what = Cancel /\ address = true) \/
    (who = Turn /\ what = Complete /\ address = true).
Proof. destruct who, what, address; simpl; intuition congruence. Qed.

Theorem turn_iff who address :
  accepts who Complete address = true <-> who = Turn /\ address = true.
Proof. destruct who, address; simpl; intuition congruence. Qed.

Theorem withdrawal_iff what address :
  accepts Scheduled what address = true <-> what = Cancel /\ address = true.
Proof. destruct what, address; simpl; intuition congruence. Qed.

Theorem keep_iff who : keep who = true <-> who = Operator.
Proof. destruct who; simpl; intuition congruence. Qed.

Theorem available_iff who evicted :
  available who evicted = true <-> who = Operator /\ evicted = false.
Proof. destruct who, evicted; simpl; intuition congruence. Qed.

Theorem retired_busy who : available who true = false.
Proof. destruct who; reflexivity. Qed.

Theorem transfer_kept who address :
  accepts who Transfer address = true -> keep who = true.
Proof. destruct who; simpl; congruence. Qed.

Theorem intrinsic_ack_kept who address :
  accepts who Acknowledge address = true -> keep who = true.
Proof. destruct who; simpl; congruence. Qed.

Theorem dropped_iff who what address :
  accepts who what address = true ->
  (keep who = false <->
    (who = Scheduled /\ what = Cancel /\ address = true) \/
    (who = Turn /\ what = Complete /\ address = true)).
Proof. destruct who, what, address; simpl; intuition congruence. Qed.

Theorem external_kept who evicted :
  available who evicted = true -> keep who = true.
Proof. rewrite available_iff. intros [-> _]. reflexivity. Qed.

Theorem internal_never_external who what address evicted :
  accepts who what address = true ->
  (who = Scheduled \/ what = Complete) ->
  available who evicted = false.
Proof. destruct who, what; simpl; intuition congruence. Qed.

(** Using an old action's transition prefix as part of the comparison
    could hide the same operation on a different action. *)
Definition retired {id : Type} (eqb : id -> id -> bool)
    (key : id) (entries : list id) := existsb (eqb key) entries.

Theorem retired_iff {id : Type} (eqb : id -> id -> bool)
    (exact : forall x y, eqb x y = true <-> x = y) key entries :
  retired eqb key entries = true <-> In key entries.
Proof.
  unfold retired. rewrite existsb_exists. split.
  - intros [other [Seen Same]]. apply exact in Same. now subst.
  - intros Seen. exists key. split; [assumption | apply exact; reflexivity].
Qed.

Section History.
Context {id : Type}.
Record entry := {
  operation : id;
  owner : issuer;
  kind : action
}.

(** The newest projected receipt is full. Every subsequent retirement
    decides only the previous full slot, never an older compact entry. *)
Record history := { last : entry; compact : list id }.

Definition advance (h : history) (next : entry) :=
  let previous := last h in
  {| last := next;
     compact := if keep (owner previous)
                then operation previous :: compact h
                else compact h |}.

Definition present (key : id) (h : history) :=
  operation (last h) = key \/ In key (compact h).

Theorem compact_monotone key h suffix :
  In key (compact h) -> In key (compact (fold_left advance suffix h)).
Proof.
  revert h. induction suffix as [|next tail IH]; simpl; intros h Found.
  - exact Found.
  - apply IH. unfold advance. simpl.
    destruct (keep (owner (last h))); simpl; auto.
Qed.

Theorem new_claim_visible e old evicted suffix :
  available (owner e) evicted = true ->
  present (operation e) (fold_left advance suffix {| last := e; compact := old |}).
Proof.
  intros Fresh. destruct suffix as [|next tail]; simpl.
  - left. reflexivity.
  - right. apply compact_monotone. unfold advance. simpl.
    rewrite (external_kept _ _ Fresh). left. reflexivity.
Qed.

Theorem transfer_visible e old suffix address :
  accepts (owner e) (kind e) address = true ->
  kind e = Transfer ->
  present (operation e) (fold_left advance suffix {| last := e; compact := old |}).
Proof.
  intros Valid Move. destruct suffix as [|next tail]; simpl.
  - left. reflexivity.
  - right. apply compact_monotone. unfold advance. simpl.
    rewrite Move in Valid. rewrite (transfer_kept _ _ Valid). left. reflexivity.
Qed.

Theorem automation_does_not_accumulate h next :
  keep (owner (last h)) = false ->
  compact (advance h next) = compact h.
Proof. intro Drop. unfold advance. simpl. now rewrite Drop. Qed.

End History.

(** A paused request is stored before its source acknowledgement. The
    adapter resolves the exact transition by operator id, payload and
    generation, or stops on conflict. A matching transition still in
    the outbox must finish publication before the caller sees success. *)
Module PausedAck.

Inductive delivery (R E : Type) :=
| Fresh (row : R) | Replayed (row : R) | Incomplete (error : E).
Arguments Fresh {R E} _.
Arguments Replayed {R E} _.
Arguments Incomplete {R E} _.

Section Protocol.
Context {R E : Type}.
Variable same_time : R -> bool.
Variable waiting : R -> bool.
Variable mismatch : E.
Variable start : unit -> delivery R E.
Variable publish : R -> option E.

Definition reconcile (prior : option R) : delivery R E :=
  match prior with
  | None => start tt
  | Some r =>
    if same_time r then
      if waiting r then
        match publish r with
        | None => Replayed r
        | Some e => Incomplete e
        end
      else Replayed r
    else Incomplete mismatch
  end.

Theorem fresh_iff prior r :
  reconcile prior = Fresh r <-> prior = None /\ start tt = Fresh r.
Proof.
  destruct prior as [old|]; simpl.
  - destruct (same_time old), (waiting old), (publish old); intuition congruence.
  - intuition.
Qed.

Theorem replayed_iff r other :
  reconcile (Some r) = Replayed other <->
  r = other /\ same_time r = true /\ (waiting r = false \/ publish r = None).
Proof.
  unfold reconcile. destruct (same_time r), (waiting r), (publish r);
    simpl; intuition congruence.
Qed.

Theorem incomplete_iff r e :
  reconcile (Some r) = Incomplete e <->
    (same_time r = false /\ e = mismatch) \/
    (same_time r = true /\ waiting r = true /\ publish r = Some e).
Proof.
  unfold reconcile. destruct (same_time r), (waiting r), (publish r);
    simpl; intuition congruence.
Qed.

Theorem failed_first_stays_incomplete e :
  start tt = Incomplete e -> reconcile None = Incomplete e.
Proof. exact (fun H => H). Qed.

Theorem settled_skips_publication r :
  same_time r = true -> waiting r = false -> reconcile (Some r) = Replayed r.
Proof. intros T W. unfold reconcile. now rewrite T, W. Qed.

End Protocol.

Theorem clock_mismatch_ignores_callbacks {R E} r same_time
    (waiting : R -> bool) (mismatch : E) start publish :
  same_time r = false ->
  reconcile same_time waiting mismatch start publish (Some r) = Incomplete mismatch.
Proof. intro Wrong. unfold reconcile. now rewrite Wrong. Qed.

(** Consider attempts on a matching pending row until the first
    confirmed publication. Earlier failures cannot remove the obligation.
    Once confirmed, later callbacks need not be available. *)
Section Recovery.
Context {R E : Type}.
Variable row : R.
Variable failure : E.
Variable start : unit -> delivery R E.

Definition attempt (pending : bool) (answer : option E) :=
  match reconcile (fun _ => true) (fun _ => pending) failure start
          (fun _ => answer) (Some row) with
  | Incomplete _ => true
  | Fresh _ | Replayed _ => false
  end.

Theorem still_pending_iff attempts :
  fold_left attempt attempts true = true <-> ~ In None attempts.
Proof.
  assert (Stable : forall xs, fold_left attempt xs false = false).
  { induction xs as [|a xs IH]; [reflexivity|exact IH]. }
  induction attempts as [|[e|] xs IH]; simpl.
  - tauto.
  - rewrite IH. intuition congruence.
  - rewrite Stable. intuition congruence.
Qed.

Theorem failure_then_repair e :
  reconcile (fun _ => true) (fun _ => true) failure start
    (fun _ => Some e) (Some row) = Incomplete e /\
  reconcile (fun _ => true) (fun _ => true) failure start
    (fun _ => None) (Some row) = Replayed row.
Proof. split; reflexivity. Qed.
End Recovery.
End PausedAck.

(** The event adapter supplies structural equality and the ordered
    representation of each event clock. Its numeric equality alone can
    identify two different encodings of zero. Preservation may compare
    damaged siblings, but those cannot authorize a new action. *)
Module Snapshot.

Section Compare.
Context {event stamp : Type}.
Variable equal_fields : event -> event -> bool.
Variable clocks : event -> list stamp.
Variable same : stamp -> stamp -> bool.
Variable finite : event -> bool.

Fixpoint same_clocks (left right : list stamp) : bool :=
  match left, right with
  | [], [] => true
  | x :: xs, y :: ys => same x y && same_clocks xs ys
  | [], _ :: _ | _ :: _, [] => false
  end.

Definition retained (left right : event) :=
  equal_fields left right && same_clocks (clocks left) (clocks right).

Definition exact (left right : event) :=
  finite left && finite right && retained left right.

Hypothesis stamp_eq : forall x y, same x y = true <-> x = y.

Theorem same_clocks_iff xs ys : same_clocks xs ys = true <-> xs = ys.
Proof.
  revert ys. induction xs as [|x xs IH]; intros [|y ys]; simpl;
    try (split; congruence).
  rewrite andb_true_iff, stamp_eq, IH. intuition congruence.
Qed.

Theorem retained_iff left right :
  retained left right = true <->
  equal_fields left right = true /\ clocks left = clocks right.
Proof. unfold retained. now rewrite andb_true_iff, same_clocks_iff. Qed.

Theorem exact_iff left right :
  exact left right = true <->
  finite left = true /\ finite right = true /\
  equal_fields left right = true /\ clocks left = clocks right.
Proof. unfold exact. rewrite !andb_true_iff, retained_iff. tauto. Qed.

Theorem changed_clock_refused left right :
  clocks left <> clocks right -> retained left right = false /\ exact left right = false.
Proof.
  intro Diff. split; apply Bool.not_true_is_false.
  - rewrite retained_iff. tauto.
  - rewrite exact_iff. tauto.
Qed.

Theorem invalid_never_authorizes left right :
  finite left = false \/ finite right = false -> exact left right = false.
Proof. unfold exact. destruct (finite left), (finite right); simpl; intuition congruence. Qed.

Theorem damaged_sibling_preserved row :
  equal_fields row row = true -> finite row = false ->
  retained row row = true /\ exact row row = false.
Proof.
  intros Eq Bad. split.
  - apply retained_iff. auto.
  - apply invalid_never_authorizes. auto.
Qed.

(** The caller is responsible for the serializer and the digest.
    Agreement of the fields and clock representations must suffice for
    equal addresses. The converse needs injectivity on this pair. *)
Theorem exact_address {address : Type} (encode : event -> address) left right :
  finite left = true -> finite right = true ->
  (encode left = encode right <->
   equal_fields left right = true /\ clocks left = clocks right) ->
  (exact left right = true <-> encode left = encode right).
Proof. intros L R Key. rewrite exact_iff, Key. tauto. Qed.
End Compare.

Theorem signed_zero_control :
  let numeric := fun _ _ : bool => true in
  let marks := fun negative : bool => [negative] in
  numeric false true = true /\
  exact numeric marks Bool.eqb (fun _ => true) false true = false /\
  exact numeric marks Bool.eqb (fun _ => true) true true = true.
Proof. simpl. auto. Qed.

End Snapshot.

(** A persistent FIFO for one Keeper. Reading its first pending stimulus
    is a pure projection. Ownership, urgency and readiness are separate
    decisions taken by the existing admission and acknowledgement rules. *)
Module Fifo.
Section Queue.
Context {A : Type}.

Record t := make { front : list A; back_rev : list A; size : nat }.

Definition of_list (items : list A) := make items [] (length items).

Definition view (q : t) :=
  match back_rev q with
  | [] => front q
  | _ :: _ => front q ++ rev_append (back_rev q) []
  end.

Definition normalize (xs back : list A) n :=
  match xs with
  | [] => make (rev_append back []) [] n
  | _ :: _ => make xs back n
  end.

Definition enqueue (q : t) item :=
  match front q with
  | [] => make [item] [] 1
  | _ :: _ => make (front q) (item :: back_rev q) (S (size q))
  end.

Definition peek (q : t) := hd_error (front q).

(** The most recent match while traversing the reversed back is the
    earliest arrival there. A miss never needs to materialize [view]. *)
Fixpoint find_back (accept : A -> bool) (xs : list A) (found : option A) :=
  match xs with
  | [] => found
  | x :: rest => find_back accept rest (if accept x then Some x else found)
  end.

Definition find_first (accept : A -> bool) (q : t) :=
  match find accept (front q) with
  | Some x => Some x
  | None => find_back accept (back_rev q) None
  end.

Definition dequeue (q : t) :=
  match front q with
  | [] => None
  | x :: xs => Some (x, normalize xs (back_rev q) (pred (size q)))
  end.

(** Empty fronts never hide a nonempty back. The count is the length
    of the complete FIFO, independent of the split between lists. *)
Definition valid (q : t) :=
  (front q = [] -> back_rev q = []) /\ size q = length (view q).

Lemma view_parts (q : t) : view q = front q ++ rev (back_rev q).
Proof.
  unfold view. destruct (back_rev q) as [|y ys].
  - simpl. now rewrite app_nil_r.
  - now rewrite rev_append_rev, app_nil_r.
Qed.

Lemma find_parts (accept : A -> bool) (xs ys : list A) :
  find accept (xs ++ ys) =
  match find accept xs with
  | Some x => Some x
  | None => find accept ys
  end.
Proof.
  induction xs as [|x xs IH]; simpl; [reflexivity|].
  destruct (accept x); auto.
Qed.

Lemma find_back_spec accept xs found :
  find_back accept xs found =
  match find accept (rev xs) with
  | Some x => Some x
  | None => found
  end.
Proof.
  revert found. induction xs as [|x xs IH]; intro found; simpl; [reflexivity|].
  rewrite IH, find_parts. destruct (find accept (rev xs)); [reflexivity|].
  simpl. now destruct (accept x).
Qed.

Theorem find_first_spec accept q :
  find_first accept q = find accept (view q).
Proof.
  unfold find_first. rewrite view_parts, find_parts, find_back_spec.
  now destruct (find accept (rev (back_rev q))).
Qed.

Lemma normalize_view xs back n :
  view (normalize xs back n) = xs ++ rev back.
Proof.
  rewrite view_parts. destruct xs as [|x xs].
  - simpl. now rewrite rev_append_rev, !app_nil_r.
  - reflexivity.
Qed.

Lemma normalize_valid xs back n :
  n = length (xs ++ rev back) -> valid (normalize xs back n).
Proof.
  intro H. split.
  - destruct xs; simpl; congruence.
  - rewrite normalize_view. destruct xs; exact H.
Qed.

Theorem of_list_spec xs :
  valid (of_list xs) /\ view (of_list xs) = xs.
Proof. unfold valid. simpl. auto. Qed.

Lemma push_view q item :
  valid q -> view (enqueue q item) = view q ++ [item].
Proof.
  intros [Shape _]. rewrite !view_parts. unfold enqueue.
  destruct (front q) as [|x xs].
  - now rewrite (Shape eq_refl).
  - simpl. now rewrite app_assoc.
Qed.

Theorem enqueue_spec q item :
  valid q -> valid (enqueue q item) /\ view (enqueue q item) = view q ++ [item].
Proof.
  intro Valid. pose proof (push_view q item Valid) as View.
  split; [|exact View]. split.
  - unfold enqueue. destruct (front q); simpl; congruence.
  - rewrite View, length_app. simpl. rewrite PeanoNat.Nat.add_1_r.
    destruct Valid as [Shape Size]. rewrite <- Size. unfold enqueue.
    rewrite view_parts in Size.
    destruct (front q) as [|x xs].
    + rewrite (Shape eq_refl) in Size. simpl in Size. now rewrite Size.
    + reflexivity.
Qed.

Theorem peek_spec q : valid q -> peek q = hd_error (view q).
Proof.
  intros [Shape _]. unfold peek. rewrite view_parts.
  destruct (front q) as [|x xs]; [now rewrite (Shape eq_refl)|reflexivity].
Qed.

Theorem dequeue_spec q :
  valid q ->
  match dequeue q with
  | None => view q = []
  | Some (item, remaining) =>
    valid remaining /\ view q = item :: view remaining /\ size q = S (size remaining)
  end.
Proof.
  intros [Shape Size]. unfold dequeue. rewrite view_parts in Size |- *.
  destruct (front q) as [|x xs].
  - now rewrite (Shape eq_refl).
  - simpl in Size. rewrite Size. simpl pred.
    split; [now apply normalize_valid|].
    split; [now rewrite normalize_view|].
    destruct xs; reflexivity.
Qed.

Theorem peek_dequeue q :
  peek q = option_map fst (dequeue q).
Proof. unfold peek, dequeue. now destruct (front q). Qed.

Theorem append_preserves_head q item first :
  peek q = Some first -> peek (enqueue q item) = Some first.
Proof. unfold peek, enqueue. now destruct (front q). Qed.
End Queue.
End Fifo.
