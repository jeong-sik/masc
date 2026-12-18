(** Identity of the single outstanding ask in one Writer mailbox.
    A small display counter may wrap. A fiber and its completion share
    a freshly allocated ticket, independent of that counter. *)
From Stdlib Require Import List Arith Lia Bool.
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
(** The producer chooses the callback shape over all decoded units.
    The first unit's readable count alone cannot decide this. *)
Definition empty_read {A} (has_item : A -> bool) (units : list A) :=
  negb (existsb has_item units).

Theorem empty_read_iff {A} (has_item : A -> bool) units :
  empty_read has_item units = true <->
  Forall (fun x => has_item x = false) units.
Proof.
  unfold empty_read. rewrite negb_true_iff.
  induction units as [|x xs IH].
  - split; [constructor|reflexivity].
  - cbn. rewrite orb_false_iff, Forall_cons_iff, IH. reflexivity.
Qed.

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

(** A question remembers *every* removal from issue to consumption of
    its callback. A later direct remember can put the id back into the
    current snapshot but cannot clear this record. *)
Module Withdrawal.
Section Index.
Context {Id : Type}.
Definition entry := (Id * nat)%type.

Definition record (pending batch : list entry) := rev_append batch pending.
Definition chronological (pending : list entry) := rev pending.
Definition fresh (pending : list entry) :=
  match pending with [] => true | _ :: _ => false end.
Definition after_alone pending same_lane := fresh pending && same_lane.

Theorem direct_batch pending batch :
  chronological (record pending batch) = chronological pending ++ batch.
Proof. unfold chronological, record. now rewrite rev_append_rev, rev_app_distr, rev_involutive. Qed.

Theorem between_issue_and_reply batches :
  chronological (fold_left record batches []) = concat batches.
Proof.
  enough (forall pending, chronological (fold_left record batches pending) =
    chronological pending ++ concat batches) by apply (H []).
  induction batches as [|batch rest IH]; intro pending; cbn.
  - now rewrite app_nil_r.
  - now rewrite IH, direct_batch, app_assoc.
Qed.

Theorem room_or_molt batches :
  fresh (fold_left record batches []) = true <-> forall b, In b batches -> b = [].
Proof.
  rewrite <- (rev_involutive (fold_left record batches [])) at 1.
  change (fresh (rev (chronological (fold_left record batches []))) = true <-> forall b, In b batches -> b = []).
  rewrite between_issue_and_reply.
  assert (E : forall rows : list entry, fresh (rev rows) = true <-> rows = []).
  { intro rows. split; [|intros ->; reflexivity].
    destruct (rev rows) eqn:R; [|discriminate].
    intro. rewrite <- (rev_involutive rows), R. reflexivity. }
  rewrite E. induction batches as [|b rest IH]; cbn.
  - intuition.
  - split.
    + intros H x [<-|Hin]; apply app_eq_nil in H; [tauto|now apply IH].
    + intros H. rewrite (H b (or_introl eq_refl)). apply IH. firstorder.
Qed.

Theorem room_only_after_alone batches same :
  after_alone (fold_left record batches []) same = true <->
  (forall b, In b batches -> b = []) /\ same = true.
Proof. unfold after_alone. now rewrite andb_true_iff, room_or_molt. Qed.

Context {Map : Type} (empty : Map) (put : Id -> nat -> Map -> Map)
  (get : Id -> Map -> option nat).
Hypothesis blank : forall k, get k empty = None.
Hypothesis hit : forall k n m, get k (put k n m) = Some n.
Hypothesis miss : forall k j n m, k <> j -> get k (put j n m) = get k m.

Definition insert m (row : entry) := put (fst row) (snd row) m.
Definition index rows := fold_left insert rows empty.
Definition absent k (rows : list entry) := forall n, ~ In (k,n) rows.

Lemma unchanged k rows m : absent k rows ->
  get k (fold_left insert rows m) = get k m.
Proof.
  revert m. induction rows as [|[j n] rest IH]; cbn; intros m H; auto.
  rewrite IH.
  - apply miss. intro E. apply (H n). now left; subst.
  - intros q I. apply (H q). now right.
Qed.

Theorem latest_removal k n earlier later :
  absent k later -> get k (index (earlier ++ (k,n)::later)) = Some n.
Proof.
  intro H. unfold index. rewrite fold_left_app. cbn.
  rewrite unchanged by exact H. apply hit.
Qed.

Lemma still_marked k n rows m :
  In (k,n) rows \/ get k m <> None -> get k (fold_left insert rows m) <> None.
Proof.
  revert m. induction rows as [|[j q] rest IH]; cbn; intros m H.
  - tauto.
  - apply IH. unfold insert. cbn. destruct H as [[E|I]|P].
    + injection E as -> ->. rewrite hit. right. discriminate.
    + now left.
    + right. intro N. apply P. rewrite <- (@miss k j q m) by (intro E; subst; rewrite hit in N; discriminate).
      exact N.
Qed.

Theorem lookup_exact k rows :
  get k (index rows) = None <-> absent k rows.
Proof.
  split.
  - intros H n I. apply (@still_marked k n rows empty (or_introl I)). exact H.
  - intro H. unfold index. now rewrite unchanged, blank.
Qed.

(** References are resolved before this gate. A footprint contains the
    named facts, the proposed output id and any explicit premise ids.
    Preserve the first conflicting reference and its latest removal. *)
Fixpoint first_conflict (m : Map) (footprint : list Id) :=
  match footprint with
  | [] => None
  | id :: tail =>
    match get id m with
    | None => first_conflict m tail
    | Some n => Some n
    end
  end.

Theorem gate_exact m ids :
  first_conflict m ids = None <-> forall k, In k ids -> get k m = None.
Proof.
  induction ids as [|k tail IH]; cbn; [intuition|].
  destruct (get k m) eqn:E.
  - split; [discriminate|]. intro H. specialize (H k (or_introl eq_refl)). congruence.
  - rewrite IH. firstorder congruence.
Qed.

Theorem first_reason rows earlier k later n :
  (forall x, In x earlier -> absent x rows) ->
  get k (index rows) = Some n ->
  first_conflict (index rows) (earlier ++ k :: later) = Some n.
Proof.
  induction earlier as [|j r IH]; cbn; intros H E.
  - now rewrite E.
  - rewrite (proj2 (lookup_exact j rows) (H j (or_introl eq_refl))).
    apply IH; auto.
Qed.

Theorem screen_exact batches ids :
  first_conflict (index (chronological (fold_left record batches []))) ids = None <->
  forall k n, In k ids -> In (k,n) (concat batches) -> False.
Proof.
  rewrite between_issue_and_reply, gate_exact. split.
  - intros H k n I. apply (proj1 (lookup_exact k _) (H k I) n).
  - intros H k I. apply lookup_exact. intros n J. exact (H k n I J).
Qed.

(** [settle] can withdraw further operations. This implication applies
    to any number of such rounds, even if the same id is now present in
    the live facts after a direct re-add. *)
Context {Op : Type} (footprint : Op -> list Id).
Definition screened batches op :=
  first_conflict (index (chronological (fold_left record batches []))) (footprint op) = None.

Inductive rounds (batches : list (list entry)) : list Op -> Prop :=
| Checked live : Forall (screened batches) live -> rounds batches live
| Withdraw live keep : rounds batches live -> rounds batches (filter keep live).

Theorem no_undo_retract batches live added :
  rounds batches live ->
  (forall id, In id added -> exists op, In op live /\ In id (footprint op)) ->
  forall id n, In (id,n) (concat batches) -> ~ In id added.
Proof.
  intros R. assert (H : Forall (screened batches) live).
  { induction R as [ops H|ops keep _ IH]; auto.
    rewrite Forall_forall in *. intros op I. apply IH. now apply filter_In in I. }
  intros A id n I J. destruct (A id J) as [op [O F]].
  rewrite Forall_forall in H. apply (proj1 (screen_exact batches (footprint op)) (H op O) id n F I).
Qed.

Theorem unrelated_preserved before after op :
  (forall k, In k (footprint op) -> absent k (concat after)) ->
  screened (before ++ after) op <-> screened before op.
Proof.
  unfold screened. rewrite !screen_exact, concat_app.
  intro U. split; intros H k n I J.
  - apply (H k n I). now apply in_or_app; left.
  - apply in_app_or in J as [B|A]; [exact (H k n I B)|exact (U k I n A)].
Qed.

Theorem delayed_dispatch before after op k n :
  In k (footprint op) -> In (k,n) (concat after) ->
  ~ screened (before ++ after) op.
Proof.
  intros I J H. unfold screened in H. apply (proj1 (screen_exact _ _) H k n I).
  rewrite concat_app. now apply in_or_app; right.
Qed.
End Index.

Theorem forgotten_retraction :
  let current := [3] in
  let before := [[(3,2)]; []; [(3,4)]] in
  In 3 current /\ ~ In (3,4) (concat (skipn 3 before)) /\
  In (3,4) (chronological (fold_left record before [])) /\
  fresh (fold_left record before []) = false.
Proof. cbn. intuition. Qed.
End Withdrawal.

(** Consent attaches to the attested observation. Its source stays
    reserved even if a direct write vetoes the scoped proposal. *)
Module Personal.
Inductive key (Id : Type) := Unit (at_unit : nat) | Claim (unscoped : Id).
Arguments Unit {Id} _.
Arguments Claim {Id} _.
Inductive proposal (Id : Type) :=
  | Scoped (id : Id) (offset : nat) (original stored : Id)
  | Ordinary (id : Id) (cited : list nat)
  | Confirmation (cited : list nat)
  | Unattributed.
Arguments Scoped {Id} _ _ _ _.
Arguments Ordinary {Id} _ _.
Arguments Confirmation {Id} _.
Arguments Unattributed {Id}.

Inductive verdict := Accept | Reserved | Withdrawn (seq : nat).
Section Sources.
Context {Id Bag : Type} (empty : Bag) (put : key Id -> Bag -> Bag)
        (mem : key Id -> Bag -> bool).
Hypothesis blank : forall k, mem k empty = false.
Hypothesis include_key : forall k j s, mem k (put j s) = true <-> k = j \/ mem k s = true.

Definition keys (p : proposal Id) :=
  match p with
  | Scoped _ offset original stored => [Unit offset; Claim original; Claim stored]
  | _ => []
  end.

Definition reserve (s : option Bag) (p : proposal Id) :=
  match p with
  | Scoped _ offset original stored =>
    let b := match s with Some b => b | None => empty end in
    Some (put (Unit offset) (put (Claim original) (put (Claim stored) b)))
  | _ => s
  end.

Definition collect ps := fold_left reserve ps None.
Definition reserved s k :=
  match s with None => false | Some bag => mem k bag end.
Definition guarded (s : option Bag) :=
  match s with None => false | Some _ => true end.

Lemma add_keys k p s :
  reserved (reserve s p) k = true <-> In k (keys p) \/ reserved s k = true.
Proof.
  destruct p; cbn; try tauto.
  destruct s; cbn; rewrite !include_key; [|rewrite blank]; intuition congruence.
Qed.

Theorem key_exact k ps :
  reserved (collect ps) k = true <-> exists p, In p ps /\ In k (keys p).
Proof.
  assert (H : forall s, reserved (fold_left reserve ps s) k = true <->
      (exists p, In p ps /\ In k (keys p)) \/ reserved s k = true).
  { induction ps as [|p tail IH]; cbn; intro s.
    - firstorder.
    - rewrite IH, add_keys. firstorder congruence. }
  unfold collect. rewrite H. cbn. intuition discriminate.
Qed.

Theorem sources_held ps id offset raw stored :
  In (Scoped id offset raw stored) ps ->
  guarded (collect ps) = true /\
  reserved (collect ps) (Unit offset) = true /\
  reserved (collect ps) (Claim raw) = true /\
  reserved (collect ps) (Claim stored) = true.
Proof.
  intro I.
  assert (U : reserved (collect ps) (Unit offset) = true).
  { apply key_exact. eexists; split; [exact I|now left]. }
  split; [destruct (collect ps); [reflexivity|discriminate]|].
  split; [exact U|]. split; apply key_exact; eexists; split; try exact I; cbn; auto.
Qed.

Context (removed : Id -> option nat).

Definition judge s p :=
  let reads := fun offsets => existsb (fun n => reserved s (Unit n)) offsets in
  match p with
  | Scoped id _ _ _ =>
    match removed id with Some n => Withdrawn n | None => Accept end
  | Ordinary id cited =>
    if reserved s (Claim id) || reads cited then Reserved else Accept
  | Confirmation cited => if reads cited then Reserved else Accept
  | Unattributed => if guarded s then Reserved else Accept
  end.

Theorem scoped_exact s id offset raw stored :
  judge s (Scoped id offset raw stored) = Accept <-> removed id = None.
Proof. cbn. destruct (removed id); intuition discriminate. Qed.

Theorem no_ordinary_copy ps id offset raw stored n cites :
  In (Scoped id offset raw stored) ps -> removed id = Some n ->
  let s := collect ps in
  judge s (Scoped id offset raw stored) = Withdrawn n /\
  judge s (Ordinary raw cites) = Reserved /\
  judge s (Ordinary stored cites) = Reserved /\
  judge s Unattributed = Reserved /\ guarded s = true.
Proof.
  intros I R. destruct (sources_held _ _ _ _ _ I) as [G [_ [A B]]].
  cbn. rewrite R, A, B, G. auto.
Qed.

Theorem no_citation ps id offset raw stored cites other :
  In (Scoped id offset raw stored) ps -> In offset cites ->
  judge (collect ps) (Confirmation cites) = Reserved /\
  judge (collect ps) (Ordinary other cites) = Reserved.
Proof.
  intros I C. destruct (sources_held _ _ _ _ _ I) as [_ [U _]].
  assert (E : existsb (fun n => reserved (collect ps) (Unit n)) cites = true)
    by (apply existsb_exists; eauto).
  cbn. now rewrite E, orb_true_r.
Qed.

Theorem independent_claim ps id cites :
  judge (collect ps) (Ordinary id cites) = Accept <->
  (~ exists p, In p ps /\ In (Claim id) (keys p)) /\
  (forall i, In i cites -> ~ exists p, In p ps /\ In (Unit i) (keys p)).
Proof.
  cbn. set (s := collect ps).
  destruct (reserved s (Claim id) || existsb (fun n => reserved s (Unit n)) cites) eqn:E.
  - split; [discriminate|]. intros [A U]. exfalso. apply orb_true_iff in E as [C|C].
    + apply A. now apply key_exact.
    + apply existsb_exists in C as [i [I P]]. apply (U i I). now apply key_exact.
  - split; [intro|reflexivity]. apply orb_false_iff in E as [C U]. split.
    + rewrite <- key_exact. unfold s in C. congruence.
    + intros i I V. apply key_exact in V.
      assert (E : existsb (fun n => reserved s (Unit n)) cites = true)
        by (apply existsb_exists; exists i; auto).
      congruence.
Qed.

Definition publish {A} s (body : option A) := if guarded s then None else body.

Theorem withheld_even_if_removed ps id at_unit raw stored n (A : Type) (body : option A) :
  In (Scoped id at_unit raw stored) ps -> removed id = Some n ->
  judge (collect ps) (Scoped id at_unit raw stored) = Withdrawn n /\
  publish (collect ps) body = None.
Proof.
  intros I R. destruct (sources_held _ _ _ _ _ I) as [G _].
  unfold publish. cbn. now rewrite G, R.
Qed.

Theorem no_attribution ps :
  (forall p, In p ps -> keys p = []) -> collect ps = None.
Proof.
  induction ps as [|p ps IH]; cbn; auto.
  intro H. specialize (IH (fun q I => H q (or_intror I))).
  specialize (H p (or_introl eq_refl)). destruct p; try discriminate; exact IH.
Qed.
End Sources.
End Personal.

(** Check the actual materialized facts. This final step needs no
    correspondence premise between a proposed and a materialized id.
    On conflict retry without the entire operation: keeping the removal
    half of a revision would lose the original. *)
Module Settlement.
Inductive result (Op Credit Fact : Type) :=
  | Ready (credit : Credit) (added : list Fact)
  | Retry (op : Op) (seq : nat).
Arguments Ready {Op Credit Fact} _ _.
Arguments Retry {Op Credit Fact} _ _.

Section Addition.
Context {Op Credit Fact : Type}
        (emit : Credit -> Op -> Credit * option Fact)
        (removed : Fact -> option nat).

Fixpoint scan (live : list Op) credit rev_added : result Op Credit Fact :=
  match live with
  | [] => Ready credit (rev rev_added)
  | op :: tail =>
    let '(next, candidate) := emit credit op in
    match candidate with
    | None => scan tail next rev_added
    | Some fact =>
      match removed fact with
      | Some n => Retry op n
      | None => scan tail next (fact :: rev_added)
      end
    end
  end.

Definition build live credit := scan live credit [].

Lemma safe_rows live credit pending final added :
  Forall (fun f => removed f = None) pending ->
  scan live credit pending = Ready final added ->
  Forall (fun f => removed f = None) added.
Proof.
  revert credit pending. induction live as [|op tail IH]; cbn; intros credit pending H.
  - intro E. injection E as _ <-. now apply Forall_rev.
  - destruct (emit credit op) as [next [f|]]; [|now apply IH].
    destruct (removed f) eqn:D; [discriminate|].
    apply IH. now constructor.
Qed.

Theorem retry_is_live live credit op n :
  build live credit = Retry op n -> In op live /\ exists f, removed f = Some n.
Proof.
  enough (forall pending, scan live credit pending = Retry op n ->
      In op live /\ exists f, removed f = Some n) by apply (H []).
  revert credit. induction live as [|x tail IH]; cbn; [discriminate|].
  intros credit pending.
  destruct (emit credit x) as [next [f|]]; [|firstorder].
  destruct (removed f) eqn:E.
  - intro H. injection H as -> ->. firstorder.
  - specialize (IH next (f :: pending)). tauto.
Qed.

Theorem ready_is_safe live credit final added :
  build live credit = Ready final added -> forall f, In f added -> removed f = None.
Proof.
  intros E. apply Forall_forall.
  eapply safe_rows; [constructor|exact E].
Qed.

(** What the old left fold would produce if it never had to retry. *)
Definition step (state : Credit * list Fact) x :=
  let '(credit, acc) := state in
  let '(next, out) := emit credit x in
  (next, match out with None => acc | Some f => f :: acc end).

Theorem exact_additions live credit final added :
  build live credit = Ready final added ->
  fold_left step live (credit, []) = (final, rev added).
Proof.
  enough (forall pending, scan live credit pending = Ready final added ->
    fold_left step live (credit,pending) = (final,rev added)) by apply (H []).
  revert credit. induction live as [|op tail IH]; intros credit pending; cbn.
  - intro E. injection E as -> <-. now rewrite rev_involutive.
  - unfold step. destruct (emit credit op) as [next [f|]]; [|apply IH].
    destruct (removed f); [discriminate|apply IH].
Qed.
End Addition.

Section Written.
Context {Id Map Op Credit Fact : Type}
        (empty : Map) (put : Id -> nat -> Map -> Map)
        (get : Id -> Map -> option nat)
        (key : Fact -> Id) (emit : Credit -> Op -> Credit * option Fact).
Hypothesis blank : forall k, get k empty = None.
Hypothesis hit : forall k n m, get k (put k n m) = Some n.
Hypothesis miss : forall k j n m, k <> j -> get k (put j n m) = get k m.

Definition check (rows : list (Withdrawal.entry (Id:=Id))) (m : Map) :=
  match rows with
  | [] => fun _ : Fact => None
  | _ :: _ => fun f => get (key f) m
  end.

Definition prepare rows :=
  let m := Withdrawal.index empty put rows in (m, check rows m).

Theorem written_ids_are_clear batches live credit final added :
  let rows := Withdrawal.chronological (fold_left Withdrawal.record batches []) in
  build emit (snd (prepare rows)) live credit = Ready final added ->
  forall f n, In f added -> ~ In (key f,n) (concat batches).
Proof.
  rewrite Withdrawal.between_issue_and_reply.
  destruct (concat batches) as [|row rest]; [intros; cbn; tauto|].
  cbn zeta. intros E f n I.
  pose proof (@ready_is_safe Op Credit Fact emit
    (check (row :: rest) (Withdrawal.index empty put (row :: rest))) live credit final added E f I) as V.
  exact (proj1 (@Withdrawal.lookup_exact Id Map empty put get blank hit miss
     (key f) (row :: rest)) V n).
Qed.

Theorem clear_input live credit :
  exists c facts, build emit (snd (prepare [])) live credit = Ready c facts.
Proof.
  destruct (build emit (snd (prepare [])) live credit) as [c facts|op n] eqn:E.
  - eauto.
  - apply retry_is_live in E. destruct E as [_ [f H]]. discriminate.
Qed.
End Written.

(** Both failed materialization and a lost successor remove a live op
    and recompute the entire plan. At least one operation disappears
    on every nonterminal round. *)
Section Progress.
Context {Op : Type}.

Lemma filter_le (keep : Op -> bool) live :
  length (filter keep live) <= length live.
Proof.
  induction live; cbn; [lia|]. destruct (keep a); cbn; lia.
Qed.

Theorem retry_progress (keep : Op -> bool) live op :
  In op live -> keep op = false -> length (filter keep live) < length live.
Proof.
  induction live as [|x live IH]; cbn; [tauto|].
  intros [<-|I] E.
  - rewrite E. pose proof (filter_le keep live). lia.
  - specialize (IH I E). destruct (keep x); cbn; lia.
Qed.

Inductive retries : list Op -> list Op -> nat -> Prop :=
| Done live : retries live live 0
| Remove live op keep final steps :
    In op live -> keep op = false -> retries (filter keep live) final steps ->
    retries live final (S steps).

Theorem finite_settlement live final steps :
  retries live final steps -> steps + length final <= length live.
Proof.
  induction 1; [lia|].
  pose proof (retry_progress keep live op H H0). lia.
Qed.
End Progress.

Theorem changed_materialization :
  let emit := fun (count op : nat) => (S count, Some (S op)) in
  let removed := fun f => if f =? 4 then Some 27 else None in
  build emit removed [1;3;5] 0 = Retry 3 27 /\
  build emit removed [1;5] 0 = Ready 2 [2;6].
Proof. split; reflexivity. Qed.
End Settlement.
