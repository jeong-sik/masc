(** Identity of the single outstanding ask in one Writer mailbox.
    A small display counter may wrap. A fiber and its completion share
    a freshly allocated ticket, independent of that counter. *)
From Coq Require Import List Arith Lia Bool.
Import ListNotations.
Set Implicit Arguments.

Definition number limit last := if last <? limit then S last else 1.

Theorem displayed_positive limit last :
  0 < limit -> 1 <= number limit last <= limit.
Proof.
  intro H. unfold number. destruct (last <? limit) eqn:E; [apply Nat.ltb_lt in E|]; lia.
Qed.

Theorem rollover limit : number limit limit = 1.
Proof. unfold number. now rewrite Nat.ltb_irrefl. Qed.

Definition current {A} (same : A -> A -> bool) held returned := same held returned.

Inductive change (A : Type) :=
  | Keep | Start (now : A) | Cancel | Replace (now : A).
Arguments Keep {A}.
Arguments Start {A} _.
Arguments Cancel {A}.
Arguments Replace {A} _.

Definition follow {A} (same : A -> A -> bool) before after :=
  match before, after with
  | None, None => Keep
  | Some was, Some now => if current same was now then Keep else Replace now
  | None, Some now => Start now
  | Some _, None => Cancel
  end.

Section Fiber.
Context {A T : Type} (ticket : A -> T)
    (same : T -> T -> bool) (equal : forall a b, same a b = true <-> a = b).
Definition by_ticket x y := same (ticket x) (ticket y).
Definition run held (action : change A) :=
  match action with
  | Keep => held
  | Cancel => None
  | Start a | Replace a => Some (ticket a)
  end.

Theorem follows_owner before after :
  run (option_map ticket before) (follow by_ticket before after) = option_map ticket after.
Proof.
  destruct before as [x|],after as [y|]; cbn; auto.
  unfold current,by_ticket. destruct (same (ticket x) (ticket y)) eqn:E; cbn; auto.
  now rewrite (proj1 (equal _ _) E).
Qed.

Theorem unchanged_fiber before after :
  follow by_ticket before after = Keep <->
  option_map ticket before = option_map ticket after.
Proof.
  destruct before as [x|],after as [y|]; cbn; try (intuition discriminate).
  unfold current,by_ticket. destruct (same (ticket x) (ticket y)) eqn:E.
  - apply equal in E. intuition congruence.
  - split; [discriminate|]. intro H. injection H as H. apply equal in H. congruence.
Qed.

Theorem replacement_only x y :
  follow by_ticket (Some x) (Some y) = Replace y <-> ticket x <> ticket y.
Proof.
  cbn. unfold current,by_ticket. rewrite <- equal.
  destruct (same (ticket x) (ticket y)); intuition discriminate.
Qed.
End Fiber.

(** [issued] is a ghost ordinal for ticket creation. There is no
    machine-integer allocation counter. The concrete writer uses a
    fresh OCaml reference whose identity is unique while held. *)
Module Session.
Record state := State {
  issued : nat;
  display : nat;
  active : option nat;
  committed : list nat }.

Definition initial := State 0 0 None [].
Inductive event :=
  | Begin
  | Withdraw
  | Finish (id : nat) (writes : bool)
  | Other.

Definition accepts s id :=
  match active s with Some now => current Nat.eqb now id | None => false end.

Definition advance limit s e :=
  match e with
  | Begin => State (S (issued s)) (number limit (display s))
                 (Some (S (issued s))) (committed s)
  | Withdraw => State (issued s) (display s) None (committed s)
  | Finish id writes =>
    if accepts s id then
      State (issued s) (display s) None
        (if writes then id :: committed s else committed s)
    else s
  | Other => s
  end.

Theorem current_only s id : accepts s id = true <-> active s = Some id.
Proof.
  unfold accepts,current. destruct (active s); [rewrite Nat.eqb_eq|]; intuition congruence.
Qed.

Theorem late_dropped limit s id writes :
  active s <> Some id -> advance limit s (Finish id writes) = s.
Proof.
  intro H. cbn. destruct (accepts s id) eqn:E; auto. apply current_only in E. congruence.
Qed.

Theorem consumes limit s id writes :
  active s = Some id ->
  active (advance limit s (Finish id writes)) = None /\
  committed (advance limit s (Finish id writes)) =
    if writes then id :: committed s else committed s.
Proof. intros H. cbn. rewrite (proj2 (current_only s id) H). auto. Qed.

Definition valid s :=
  NoDup (committed s) /\
  Forall (fun id => 0 < id <= issued s) (committed s) /\
  (forall id, active s = Some id ->
      id = issued s /\ 0 < id /\ ~In id (committed s)).

Lemma initial_valid : valid initial.
Proof. unfold valid. cbn. repeat split; try constructor; discriminate. Qed.

Lemma preserves limit s e : valid s -> valid (advance limit s e).
Proof.
  intros V. pose proof V as [Unique [Bound Open]].
  destruct e as [| |id writes|]; [| | |exact V].
  - unfold valid. cbn. rewrite Forall_forall in Bound |- *. split; [exact Unique|].
    split.
    + intros i I. specialize (Bound i I). lia.
    + intros i E. injection E as E. split; [lia|]. split; [lia|].
      intro I. specialize (Bound i I). lia.
  - unfold valid. cbn. intuition congruence.
  - cbn. destruct (accepts s id) eqn:E; [|exact V].
    apply current_only in E. destruct (Open id E) as [N [P Fresh]].
    unfold valid. cbn. destruct writes; repeat split; try assumption;
      try (constructor; auto; lia); congruence.
Qed.

Definition execute limit events := fold_left (advance limit) events initial.

Theorem invariant limit events : valid (execute limit events).
Proof.
  induction events using rev_ind.
  - apply initial_valid.
  - unfold execute in *. rewrite fold_left_app. apply preserves. auto.
Qed.

Theorem answer_at_most_once limit events :
  NoDup (committed (execute limit events)).
Proof. exact (proj1 (invariant limit events)). Qed.

Theorem answer_only_when_current limit s e row :
  committed (advance limit s e) = row :: committed s ->
  e = Finish row true /\ active s = Some row.
Proof.
  assert (N : committed s <> row :: committed s).
  { intro H. apply (f_equal (@length nat)) in H. cbn in H. lia. }
  destruct e as [| |id writes|]; cbn; try contradiction.
  destruct (accepts s id) eqn:E; [|contradiction].
  apply current_only in E. destruct writes; cbn; intuition congruence.
Qed.

Theorem repeated_callback limit events id writes :
  In id (committed (execute limit events)) ->
  advance limit (execute limit events) (Finish id writes) = execute limit events.
Proof.
  intro H. apply late_dropped. intro A.
  destruct (invariant limit events) as [_ [_ Live]]. now apply (proj2 (proj2 (Live id A))).
Qed.

Theorem display_is_not_identity :
  let s := execute 1 [Begin; Withdraw; Begin] in
  display s = 1 /\ active s = Some 2 /\
  advance 1 s (Finish 1 true) = s /\
  committed (advance 1 s (Finish 2 true)) = [2].
Proof. repeat split. Qed.
End Session.

(** The worker decodes the model's reply against its question.
    Before committing, the Writer checks the returned envelope against
    the outstanding request. The current declaration can already name
    different slots. A direct write can have changed the snapshot. *)
Module Envelope.
Inductive response (Q S : Type) :=
  | Invalid
  | No_answer
  | Answer (asked echoed : Q) (source : S).
Arguments Invalid {Q S}.
Arguments No_answer {Q S}.
Arguments Answer {Q S} _ _ _.

Definition verified {Q S} (question : Q -> Q -> bool) (slot : S -> S -> bool)
    (issued : list S) (result : response Q S) :=
  match result with
  | Invalid => false
  | No_answer => true
  | Answer asked echoed source => question asked echoed && existsb (slot source) issued
  end.

Inductive verdict := Late | Reject | Deliver.

Definition route {T} (same : T -> T -> bool) held returned (check : unit -> bool) :=
  if current same held returned then if check tt then Deliver else Reject else Late.

Section Verify.
Context {T Q S : Type} (same : T -> T -> bool)
  (ticket_eq : forall a b, same a b = true <-> a = b)
  (question : Q -> Q -> bool)
  (question_eq : forall a b, question a b = true <-> a = b)
  (slot : S -> S -> bool)
  (slot_eq : forall a b, slot a b = true <-> a = b).

Theorem ignore_old held returned check :
  route same held returned check = Late <-> held <> returned.
Proof. unfold route,current. rewrite <- ticket_eq.
  destruct (same _ _), (check tt); intuition discriminate.
Qed.

Theorem delivered held returned check :
  route same held returned check = Deliver <-> held = returned /\ check tt = true.
Proof. unfold route,current. rewrite <- ticket_eq.
  destruct (same _ _), (check tt); intuition discriminate.
Qed.

Theorem rejected held returned check :
  route same held returned check = Reject <-> held = returned /\ check tt = false.
Proof. unfold route,current. rewrite <- ticket_eq.
  destruct (same _ _), (check tt); intuition discriminate.
Qed.

Theorem exact_answer issued asked echoed source :
  verified question slot issued (Answer asked echoed source) = true <->
  asked = echoed /\ In source issued.
Proof.
  cbn. rewrite andb_true_iff, question_eq,existsb_exists.
  split.
  - intros [E [s [I A]]]. apply slot_eq in A. now subst s.
  - intros [E I]. split; auto. exists source. split; auto. now apply slot_eq.
Qed.

Definition decision issued held returned response :=
  route same held returned (fun _ => verified question slot issued response).

Theorem allowed_answer issued held returned asked echoed source :
  decision issued held returned (Answer asked echoed source) = Deliver <->
  held = returned /\ asked = echoed /\ In source issued.
Proof. unfold decision. now rewrite delivered,exact_answer. Qed.

Theorem wrong_shape issued held returned :
  decision issued held returned Invalid <> Deliver.
Proof. unfold decision. rewrite delivered. cbn. intuition discriminate. Qed.

Theorem new_slot_not_authorized issued held asked source :
  ~In source issued -> decision issued held held (Answer asked asked source) = Reject.
Proof.
  intros N. unfold decision. rewrite rejected. split; auto.
  destruct (verified _ _ _ _) eqn:E; auto. apply exact_answer in E. tauto.
Qed.

Theorem original_slot_still_authorized issued held asked source :
  In source issued -> decision issued held held (Answer asked asked source) = Deliver.
Proof. rewrite allowed_answer. auto. Qed.

Theorem stale_answer_after_commit limit events id issued response :
  In id (Session.committed (Session.execute limit events)) ->
  forall now, Session.active (Session.execute limit events) = Some now ->
  route Nat.eqb now id (fun _ => verified question slot issued response) = Late.
Proof.
  intros I now Live.
  destruct (Session.invariant limit events) as [_ [_ A]].
  apply A in Live. assert (now <> id) by (intro E; subst; tauto).
  unfold route,current. now rewrite (proj2 (Nat.eqb_neq _ _) H).
Qed.
End Verify.
End Envelope.

Module Refusal.
(** Only a complete unit with no visible item in the head can end a
    range as Nothing_readable. A single legitimate hole may span several
    units. The missing-parts list itself need not be nonempty. *)
Definition missing same within units items whole :=
  same && within && (0 <? units) && (items =? 0) && whole.

Theorem missing_exact same within units items whole :
  missing same within units items whole = true <->
  same = true /\ within = true /\ 0 < units /\ items = 0 /\ whole = true.
Proof. unfold missing. rewrite !andb_true_iff, Nat.ltb_lt, Nat.eqb_eq. tauto. Qed.

Theorem no_partial_skip same within units items :
  missing same within units items false = false.
Proof. apply andb_false_r. Qed.

(** There are two different decisions. The information left for E5
    describes the issued walk. Retrying one category at a time concerns
    the lane available now and the current snapshot. *)
Section Room.
Context {Lane : Type} (all_inputs : Lane -> bool).
Definition room (issued : Lane) (now : option Lane) whole current :=
  (all_inputs issued,
    match now with
    | None => None
    | Some lane => if whole && current && all_inputs lane then Some lane else None
    end).

Theorem issued_only issued now whole current :
  fst (room issued now whole current) = all_inputs issued.
Proof. reflexivity. Qed.

Theorem chunks_now issued now whole current lane :
  snd (room issued now whole current) = Some lane <->
  now = Some lane /\ whole = true /\ current = true /\ all_inputs lane = true.
Proof.
  destruct now as [v|]; cbn; [|intuition discriminate].
  destruct (_ && _) eqn:E.
  - rewrite !andb_true_iff in E. intuition congruence.
  - split; [discriminate|]. intros [N [-> [-> B]]]. injection N as ->. now rewrite B in E.
Qed.

Theorem no_second_split issued now current :
  snd (room issued now false current) = None.
Proof. destruct now; reflexivity. Qed.

Theorem changed_snapshot issued now whole :
  snd (room issued now whole false) = None.
Proof. destruct now, whole; reflexivity. Qed.
End Room.

Theorem lane_narrowed :
  room (fun x => x) false (Some true) true true = (false, Some true) /\
  room (fun x => x) true (Some false) true true = (true, None).
Proof. split; reflexivity. Qed.
End Refusal.
