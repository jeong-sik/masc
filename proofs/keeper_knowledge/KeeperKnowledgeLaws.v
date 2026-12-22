(** What a Keeper keeps, when a piece of it stops being in effect, and what
    a turn receives.

    A Keeper keeps knowledge it will use again: constraints, preferences,
    decisions, lessons and commitments. It does not keep the course of a
    single event; the turn, Task and Goal records already hold that.

    Stored status has three values. [Active] is current. [Superseded] and
    [Retracted] are final: no operation moves an item out of them. Whether
    an active item is in effect is not stored. It is read from the state of
    the source the item is bound to, at the time of the read. A Task that is
    done or a Goal that is completed takes its bound knowledge out of effect,
    and a Goal that reopens brings it back, with no write to the store.

    A model proposes operations. The writer applies one only when its checks
    pass, so the theorems below hold for any list of proposals. Each check
    that can be switched off is a field of [guards]; the examples at the end
    show that switching any one of them off breaks a theorem.

    Outside this file: wire codecs, the store that answers [src], the
    question builder that marks which units are private and how far it read,
    the search engine that orders [ranked], rendering an item to bytes, and
    the durable commit. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** * Values *)

Inductive kind :=
| Constraint
| Preference
| Decision
| Lesson
| Commitment.

(** Who may receive an item. [Actor a] is knowledge only [a] may receive:
    whatever comes from a conversation [a] alone saw lands here. *)
Inductive scope :=
| Keeper_wide
| Actor (who : nat).

(** How long an item can stay in effect. [Until_ends o] names a source the
    host can read: a Task or a Goal. *)
Inductive binding :=
| Standing
| Until_ends (source : nat).

(** [Superseded y a]: item [y] replaced this one in answer [a]. *)
Inductive status :=
| Active
| Superseded (successor : nat) (in_answer : nat)
| Retracted (in_answer : nat).

(** The state of a bound source as its authoritative store reports it now.
    A deleted Task reads [Ended]; a failed read reads [Unreadable]. *)
Inductive source_state :=
| Open
| Ended
| Unreadable.

(** A unit of evidence: a row of the turn log, and the actor it is private
    to when it came from a conversation with that actor alone. The question
    builder records [private_to]; the writer copies it onto the item, so the
    store never asks again. *)
Record evidence := mk_evidence
  { row : nat
  ; private_to : option nat }.

Record item := mk_item
  { kid : nat
  ; kkind : kind
  ; kscope : scope
  ; kbind : binding
  ; kbytes : nat
  ; kevidence : list evidence
  ; kstatus : status }.

(** [answers] counts the answers the store has taken. [read_to] is the
    turn-log position the questions so far have read up to. *)
Record store := mk_store
  { next_id : nat
  ; answers : nat
  ; read_to : nat
  ; items : list item }.

(** * Decisions *)

Definition scope_eqb (a b : scope) : bool :=
  match a, b with
  | Keeper_wide, Keeper_wide => true
  | Keeper_wide, Actor _ => false
  | Actor _, Keeper_wide => false
  | Actor x, Actor y => Nat.eqb x y
  end.

Definition is_active (x : item) : bool :=
  match kstatus x with
  | Active => true
  | Superseded _ _ => false
  | Retracted _ => false
  end.

(** Kinds that every turn of their scope receives whole. *)
Definition core_kind (k : kind) : bool :=
  match k with
  | Constraint => true
  | Preference => true
  | Decision => false
  | Lesson => false
  | Commitment => false
  end.

Definition standing (b : binding) : bool :=
  match b with
  | Standing => true
  | Until_ends _ => false
  end.

(** A source that cannot be read is not evidence that it ended, so the item
    stays in effect for reading. *)
Definition source_live (src : nat -> source_state) (b : binding) : bool :=
  match b with
  | Standing => true
  | Until_ends o =>
    match src o with
    | Open => true
    | Ended => false
    | Unreadable => true
    end
  end.

(** A write that keeps or adds knowledge needs a source that is open now. *)
Definition source_open (src : nat -> source_state) (b : binding) : bool :=
  match b with
  | Standing => true
  | Until_ends o =>
    match src o with
    | Open => true
    | Ended => false
    | Unreadable => false
    end
  end.

Definition in_effect (src : nat -> source_state) (x : item) : bool :=
  is_active x && source_live src (kbind x).

Definition in_core (s : scope) (x : item) : bool :=
  is_active x && core_kind (kkind x) && standing (kbind x) && scope_eqb (kscope x) s.

Fixpoint bytes (l : list item) : nat :=
  match l with
  | [] => 0
  | x :: r => kbytes x + bytes r
  end.

(** Bytes of the items every turn of scope [s] receives whole. *)
Definition bucket (s : scope) (l : list item) : nat := bytes (filter (in_core s) l).

(** A step may not make a scope's core larger than both its capacity and
    what it was before. Lowering a capacity therefore never locks a store:
    the core above the new capacity stays, and only shrinks. *)
Definition grows_past (cap : scope -> nat) (before after : list item) : bool :=
  negb
    (forallb
       (fun x =>
          Nat.leb (bucket (kscope x) after) (Nat.max (cap (kscope x)) (bucket (kscope x) before)))
       after).

(** Evidence private to one actor can support only an item scoped to that
    actor. *)
Definition evidence_fits (s : scope) (ev : list evidence) : bool :=
  forallb
    (fun e =>
       match private_to e with
       | None => true
       | Some a => scope_eqb s (Actor a)
       end)
    ev.

Fixpoint distinct (xs : list nat) : bool :=
  match xs with
  | [] => true
  | x :: r => negb (existsb (Nat.eqb x) r) && distinct r
  end.

Definition find_item (x : nat) (l : list item) : option item :=
  find (fun i => Nat.eqb (kid i) x) l.

(** * The writer *)

(** What a question gave the model: the ids of the items it showed, the
    evidence units it held, and the turn-log position it read up to. *)
Record question := mk_question
  { shown : list nat
  ; units : list evidence
  ; upto : nat }.

Record guards := mk_guards
  { g_shown : bool
  ; g_evidence : bool
  ; g_active : bool
  ; g_source : bool
  ; g_privacy : bool
  ; g_capacity : bool }.

Definition strict : guards := mk_guards true true true true true true.

Inductive refusal :=
| Not_shown (x : nat)
| Unknown (x : nat)
| Not_active (x : nat)
| Source_ended (x : nat)
| Source_unreadable (x : nat)
| No_evidence
| Evidence_outside_question
| Wider_than_question
| Binding_ended
| Binding_unreadable
| Core_full.

(** The model names evidence by turn-log row. [Revise] keeps an item's scope
    and binding and replaces its text. [Merge xs] replaces the items [xs]
    with one new item that may carry a different scope and binding; with
    one target it moves a single item. [Retract] withdraws an item. *)
Inductive op :=
| Create (k : kind) (s : scope) (b : binding) (n : nat) (ev : list nat)
| Confirm (x : nat) (ev : list nat)
| Revise (x : nat) (n : nat) (ev : list nat)
| Merge (xs : list nat) (k : kind) (s : scope) (b : binding) (n : nat) (ev : list nat)
| Retract (x : nat).

Inductive outcome :=
| Committed (s : store)
| Rejected (r : refusal).

Inductive usable :=
| Found (i : item)
| Unusable (r : refusal).

Inductive gathered :=
| Gathered (found : list item)
| Stopped (r : refusal).

Inductive cited :=
| Cited (es : list evidence)
| Uncited (r : refusal).

(** What an operation would write, before the capacity check. *)
Inductive plan :=
| Write (fresh : bool) (l : list item)
| Refuse (r : refusal).

Definition known (q : question) (r : nat) : bool :=
  existsb (fun e => Nat.eqb (row e) r) (units q).

(** The unit a row names. With the evidence check on, the row is always
    found. With it off, a row the question never held is taken as public:
    the failure the check exists to stop. *)
Definition resolve (q : question) (r : nat) : evidence :=
  match find (fun e => Nat.eqb (row e) r) (units q) with
  | Some e => e
  | None => mk_evidence r None
  end.

Definition cite (g : guards) (q : question) (ev : list nat) : cited :=
  match ev with
  | [] => Uncited No_evidence
  | _ :: _ =>
    if g_evidence g && negb (forallb (known q) ev) then Uncited Evidence_outside_question
    else Cited (map (resolve q) ev)
  end.

(** The actors whose private material the question holds: the actor of each
    private unit, and the actor of each shown item scoped to one actor. *)
Definition domain (q : question) (l : list item) : list nat :=
  flat_map (fun e => match private_to e with Some a => [a] | None => [] end) (units q)
  ++ flat_map
       (fun x =>
          match find_item x l with
          | Some i => match kscope i with Actor a => [a] | Keeper_wide => [] end
          | None => []
          end)
       (shown q).

(** A write in a question that holds private material of actor [a] may
    touch or produce only items scoped to [a]. A question that holds two
    actors' private material allows no write; the builder keeps them apart. *)
Definition within (dom : list nat) (s : scope) : bool :=
  forallb (fun a => scope_eqb s (Actor a)) dom.

(** Confirm, Revise and every target of Merge require an open source.
    Only Retract skips that check. Its target must still be shown, active
    and within the scope of the question. *)
Definition target
    (g : guards) (needs_open : bool) (src : nat -> source_state) (q : question)
    (l : list item) (x : nat)
  : usable :=
  if g_shown g && negb (existsb (Nat.eqb x) (shown q)) then Unusable (Not_shown x) else
  match find_item x l with
  | None => Unusable (Unknown x)
  | Some i =>
    if g_active g && negb (is_active i) then Unusable (Not_active x) else
    if g_privacy g && negb (within (domain q l) (kscope i)) then Unusable Wider_than_question else
    if negb needs_open then Found i else
    match kbind i with
    | Standing => Found i
    | Until_ends o =>
      match src o with
      | Open => Found i
      | Ended => if g_source g then Unusable (Source_ended x) else Found i
      | Unreadable => if g_source g then Unusable (Source_unreadable x) else Found i
      end
    end
  end.

Fixpoint gather
    (g : guards) (src : nat -> source_state) (q : question) (l : list item) (xs : list nat)
  : gathered :=
  match xs with
  | [] => Gathered []
  | x :: r =>
    match target g true src q l x with
    | Unusable why => Stopped why
    | Found i =>
      match gather g src q l r with
      | Stopped why => Stopped why
      | Gathered found => Gathered (i :: found)
      end
    end
  end.

Definition update_ids (xs : list nat) (f : item -> item) (l : list item) : list item :=
  map (fun i => if existsb (Nat.eqb (kid i)) xs then f i else i) l.

Definition with_status (t : status) (i : item) : item :=
  mk_item (kid i) (kkind i) (kscope i) (kbind i) (kbytes i) (kevidence i) t.

Definition with_evidence (es : list evidence) (i : item) : item :=
  mk_item (kid i) (kkind i) (kscope i) (kbind i) (kbytes i) (kevidence i ++ es) (kstatus i).

Definition with_text (n : nat) (es : list evidence) (i : item) : item :=
  mk_item (kid i) (kkind i) (kscope i) (kbind i) n (kevidence i ++ es) (kstatus i).

(** Why a new item cannot bind to [b] now: the source ended, or it cannot
    be read. A source that cannot be read may answer later, so the host
    asks again instead of letting the model drop the write. *)
Definition binding_closed (src : nat -> source_state) (b : binding) : option refusal :=
  match b with
  | Standing => None
  | Until_ends o =>
    match src o with
    | Open => None
    | Ended => Some Binding_ended
    | Unreadable => Some Binding_unreadable
    end
  end.

Definition plan_op
    (g : guards) (src : nat -> source_state) (q : question) (s : store) (o : op) : plan :=
  match o with
  | Create k sc b n ev =>
    match cite g q ev with
    | Uncited r => Refuse r
    | Cited es =>
      if g_privacy g && negb (within (domain q (items s)) sc) then Refuse Wider_than_question else
      match (if g_source g then binding_closed src b else None) with
      | Some r => Refuse r
      | None => Write true (items s ++ [mk_item (next_id s) k sc b n es Active])
      end
    end
  | Confirm x ev =>
    match target g true src q (items s) x with
    | Unusable r => Refuse r
    | Found i =>
      match cite g q ev with
      | Uncited r => Refuse r
      | Cited es => Write false (update_ids [x] (with_evidence es) (items s))
      end
    end
  | Revise x n ev =>
    match target g true src q (items s) x with
    | Unusable r => Refuse r
    | Found i =>
      match cite g q ev with
      | Uncited r => Refuse r
      | Cited es => Write false (update_ids [x] (with_text n es) (items s))
      end
    end
  | Merge xs k sc b n ev =>
    match gather g src q (items s) xs with
    | Stopped r => Refuse r
    | Gathered found =>
      match cite g q ev with
      | Uncited r => Refuse r
      | Cited es =>
        if g_privacy g && negb (within (domain q (items s)) sc) then Refuse Wider_than_question else
        match (if g_source g then binding_closed src b else None) with
        | Some r => Refuse r
        | None =>
          Write true
            (update_ids xs (with_status (Superseded (next_id s) (answers s))) (items s)
             ++ [mk_item (next_id s) k sc b n (concat (map kevidence found) ++ es) Active])
        end
      end
    end
  | Retract x =>
    match target g false src q (items s) x with
    | Unusable r => Refuse r
    | Found _ => Write false (update_ids [x] (with_status (Retracted (answers s))) (items s))
    end
  end.

(** Applies a plan, or refuses when it would grow a scope's core past both
    its capacity and its present size. *)
Definition settle (g : guards) (cap : scope -> nat) (s : store) (fresh : bool) (l : list item)
  : outcome :=
  if g_capacity g && grows_past cap (items s) l then Rejected Core_full
  else Committed (mk_store (if fresh then S (next_id s) else next_id s) (answers s) (read_to s) l).

Definition apply_op
    (g : guards) (cap : scope -> nat) (src : nat -> source_state) (q : question)
    (s : store) (o : op)
  : outcome :=
  match plan_op g src q s o with
  | Refuse r => Rejected r
  | Write fresh l => settle g cap s fresh l
  end.

(** Applies an answer's operations in order. A refused operation leaves the
    store as it was and is reported with its position; the others apply. *)
Fixpoint run
    (g : guards) (cap : scope -> nat) (src : nat -> source_state) (q : question)
    (n : nat) (s : store) (ops : list op)
  : store * list (nat * refusal) :=
  match ops with
  | [] => (s, [])
  | o :: rest =>
    match apply_op g cap src q s o with
    | Committed s1 => run g cap src q (S n) s1 rest
    | Rejected why =>
      let (s2, whys) := run g cap src q (S n) s rest in
      (s2, (n, why) :: whys)
    end
  end.

(** One answer is one commit, or none. When every operation applies, one
    more answer is counted and the read position moves to where the
    question stopped reading. When any is refused, the store and the read
    position stay as they were and the refusals are returned, so the next
    question holds the same units. *)
Definition commit_answer
    (cap : scope -> nat) (src : nat -> source_state) (q : question) (s : store) (ops : list op)
  : store * list (nat * refusal) :=
  let (s', whys) := run strict cap src q 0 s ops in
  match whys with
  | [] => (mk_store (next_id s') (S (answers s)) (Nat.max (read_to s) (upto q)) (items s'), [])
  | _ :: _ => (s, whys)
  end.

(** The ids an operation changes. *)
Definition named (o : op) : list nat :=
  match o with
  | Create _ _ _ _ _ => []
  | Confirm x _ => [x]
  | Revise x _ _ => [x]
  | Merge xs _ _ _ _ _ => xs
  | Retract x => [x]
  end.

(** * What a turn receives *)

(** Who hears the turn. An item scoped to one actor goes only to a turn
    that actor alone hears; a turn in a shared channel gets none. *)
Inductive audience :=
| Shared
| Alone_with (a : nat).

Record context := mk_context
  { heard_by : audience
  ; works : list nat }.

Definition admits (c : context) (s : scope) : bool :=
  match s with
  | Keeper_wide => true
  | Actor a =>
    match heard_by c with
    | Alone_with b => Nat.eqb a b
    | Shared => false
    end
  end.

Definition core_item (src : nat -> source_state) (c : context) (x : item) : bool :=
  in_effect src x && core_kind (kkind x) && standing (kbind x) && admits c (kscope x).

Definition other_item (src : nat -> source_state) (c : context) (x : item) : bool :=
  in_effect src x && admits c (kscope x) && negb (core_kind (kkind x) && standing (kbind x)).

Definition bound_here (c : context) (x : item) : bool :=
  match kbind x with
  | Standing => false
  | Until_ends o => existsb (Nat.eqb o) (works c)
  end.

(** Keeps the first occurrence of each id. *)
Fixpoint first_seen (seen : list nat) (xs : list nat) : list nat :=
  match xs with
  | [] => []
  | x :: r =>
    if existsb (Nat.eqb x) seen then first_seen seen r
    else x :: first_seen (x :: seen) r
  end.

Definition lookup (ranked : list nat) (l : list item) : list item :=
  flat_map
    (fun x =>
       match find_item x l with
       | Some i => [i]
       | None => []
       end)
    (first_seen [] ranked).

(** Takes items in order while they fit [room] bytes, skipping one that
    does not fit. *)
Fixpoint take_bytes (room : nat) (l : list item) : list item :=
  match l with
  | [] => []
  | x :: r =>
    if Nat.leb (kbytes x) room then x :: take_bytes (room - kbytes x) r
    else take_bytes room r
  end.

(** The core the turn may receive, whole; then within [room] bytes the items
    bound to the turn's works, then the search engine's results. The search
    engine decides which other items are offered and in what order; it never
    decides the core. *)
Definition recall
    (src : nat -> source_state) (c : context) (s : store) (ranked : list nat) (room : nat)
  : list item :=
  filter (core_item src c) (items s)
  ++ take_bytes room
       (filter (fun x => other_item src c x && bound_here c x) (items s)
        ++ filter (fun x => other_item src c x && negb (bound_here c x))
             (lookup ranked (items s))).

(** The core capacity of the actor who alone hears the turn. *)
Definition hearer_cap (cap : scope -> nat) (c : context) : nat :=
  match heard_by c with
  | Alone_with a => cap (Actor a)
  | Shared => 0
  end.

(** A stored list the reader accepts. Capacity is not part of it: a store
    whose core is above a lowered capacity still opens. *)
Definition valid (s : store) : bool :=
  forallb (fun i => Nat.ltb (kid i) (next_id s)) (items s)
  && distinct (map kid (items s))
  && forallb
       (fun i =>
          match kstatus i with
          | Active => true
          | Superseded y _ => Nat.ltb (kid i) y && existsb (fun j => Nat.eqb (kid j) y) (items s)
          | Retracted _ => true
          end)
       (items s)
  && forallb
       (fun i =>
          negb (is_active i)
          || (negb (Nat.eqb (length (kevidence i)) 0)
              && evidence_fits (kscope i) (kevidence i)))
       (items s).

Arguments target : simpl never.
Arguments cite : simpl never.
Arguments resolve : simpl never.
Arguments known : simpl never.
Arguments settle : simpl never.
Arguments update_ids : simpl never.
Arguments is_active : simpl never.
Arguments source_open : simpl never.
Arguments binding_closed : simpl never.
Arguments evidence_fits : simpl never.
Arguments grows_past : simpl never.
Arguments plan_op : simpl never.
Arguments within : simpl never.
Arguments domain : simpl never.
Arguments in_core : simpl never.
Arguments bucket : simpl never.
Arguments core_item : simpl never.
Arguments other_item : simpl never.
Arguments bound_here : simpl never.

(** * Invariant *)

Definition ids_below (n : nat) (l : list item) : Prop :=
  forall i, In i l -> kid i < n.

(** A successor is a later item that exists. *)
Definition successors_exist (l : list item) : Prop :=
  forall i, In i l -> forall y a, kstatus i = Superseded y a ->
    kid i < y /\ exists j, In j l /\ kid j = y.

Definition evidence_ok (i : item) : Prop :=
  kevidence i <> [] /\ evidence_fits (kscope i) (kevidence i) = true.

Definition active_evidence (l : list item) : Prop :=
  forall i, In i l -> is_active i = true -> evidence_ok i.

Definition inv_list (n : nat) (l : list item) : Prop :=
  ids_below n l /\ NoDup (map kid l) /\ successors_exist l /\ active_evidence l.

Definition inv (s : store) : Prop := inv_list (next_id s) (items s).

Definition core_fits (cap : scope -> nat) (l : list item) : Prop :=
  forall sc, bucket sc l <= cap sc.

Definition empty_store : store := mk_store 0 0 0 [].

(** [follows l i j]: a chain of successor links leads from [i] to [j]. *)
Inductive follows (l : list item) : item -> item -> Prop :=
| follows_one : forall i j y a,
    In i l -> In j l -> kstatus i = Superseded y a -> kid j = y -> follows l i j
| follows_more : forall i j k, follows l i j -> follows l j k -> follows l i k.

Arguments find_item : simpl never.

(** * Lemmas *)

Lemma scope_eqb_spec : forall a b, scope_eqb a b = true <-> a = b.
Proof.
  intros [|x] [|y]; simpl; split; intro H; try discriminate; try reflexivity.
  - apply Nat.eqb_eq in H. subst. reflexivity.
  - injection H as H. subst. apply Nat.eqb_refl.
Qed.

Lemma in_core_scope : forall s x, in_core s x = true -> kscope x = s.
Proof.
  unfold in_core. intros s x H.
  apply andb_true_iff in H. destruct H as [_ H].
  apply scope_eqb_spec. exact H.
Qed.

Lemma bucket_absent :
  forall s l, (forall x, In x l -> kscope x <> s) -> bucket s l = 0.
Proof.
  unfold bucket. intros s l. induction l as [|x r IH]; intros H; simpl.
  - reflexivity.
  - destruct (in_core s x) eqn:E.
    + exfalso. apply (H x).
      * left. reflexivity.
      * apply in_core_scope. exact E.
    + apply IH. intros y Hy. apply H. right. exact Hy.
Qed.

Lemma grows_spec :
  forall cap before after, grows_past cap before after = false ->
    forall sc, bucket sc after <= Nat.max (cap sc) (bucket sc before).
Proof.
  intros cap before after H sc. unfold grows_past in H. apply negb_false_iff in H.
  destruct (existsb (fun x => scope_eqb (kscope x) sc) after) eqn:E.
  - apply existsb_exists in E. destruct E as [x [Hx Hs]].
    apply scope_eqb_spec in Hs. subst sc.
    rewrite forallb_forall in H. specialize (H x Hx). apply Nat.leb_le in H. exact H.
  - rewrite bucket_absent; [lia|].
    intros x Hx Hs.
    assert (C : existsb (fun x => scope_eqb (kscope x) sc) after = true).
    { apply existsb_exists. exists x. split; [exact Hx|]. apply scope_eqb_spec. exact Hs. }
    rewrite C in E. discriminate.
Qed.

Lemma grows_none :
  forall cap before after, (forall sc, bucket sc after <= bucket sc before) ->
    grows_past cap before after = false.
Proof.
  intros cap before after H. unfold grows_past. apply negb_false_iff.
  apply forallb_forall. intros x _. apply Nat.leb_le.
  specialize (H (kscope x)). lia.
Qed.

Lemma find_item_some : forall x l i, find_item x l = Some i -> In i l /\ kid i = x.
Proof.
  intros x l i H. unfold find_item in H.
  apply find_some in H. destruct H as [Hi Hx].
  split; [exact Hi|]. apply Nat.eqb_eq. exact Hx.
Qed.

Lemma find_item_none : forall x l, (forall y, In y l -> kid y <> x) -> find_item x l = None.
Proof.
  intros x l H. unfold find_item. induction l as [|y r IH]; simpl; [reflexivity|].
  destruct (Nat.eqb (kid y) x) eqn:E.
  - apply Nat.eqb_eq in E. exfalso. exact (H y (or_introl eq_refl) E).
  - apply IH. intros z Hz. apply H. right. exact Hz.
Qed.

Lemma find_item_app :
  forall x a b,
    find_item x (a ++ b) = match find_item x a with Some i => Some i | None => find_item x b end.
Proof.
  intros x a b. unfold find_item. induction a as [|y r IH]; simpl; [reflexivity|].
  destruct (Nat.eqb (kid y) x); [reflexivity | exact IH].
Qed.

Lemma nodup_kid_unique :
  forall l i j, NoDup (map kid l) -> In i l -> In j l -> kid i = kid j -> i = j.
Proof.
  induction l as [|x r IH]; simpl; intros i j Hnd Hi Hj Hk.
  - contradiction.
  - apply NoDup_cons_iff in Hnd. destruct Hnd as [Hnot Hnd].
    destruct Hi as [Hi|Hi]; destruct Hj as [Hj|Hj].
    + subst i j. reflexivity.
    + subst i. exfalso. apply Hnot. rewrite Hk. apply in_map. exact Hj.
    + subst j. exfalso. apply Hnot. rewrite <- Hk. apply in_map. exact Hi.
    + apply IH; assumption.
Qed.

Lemma same_id :
  forall l i j x, NoDup (map kid l) -> In i l -> In j l -> kid i = x -> kid j = x -> i = j.
Proof.
  intros l i j x Hnd Hi Hj Hki Hkj. apply (nodup_kid_unique l); try assumption. congruence.
Qed.

Lemma nodup_snoc : forall (l : list nat) a, NoDup l -> ~ In a l -> NoDup (l ++ [a]).
Proof.
  induction l as [|x r IH]; simpl; intros a Hnd Hn.
  - constructor; [intro H; exact H | constructor].
  - apply NoDup_cons_iff in Hnd. destruct Hnd as [Hx Hr].
    constructor.
    + intro H. apply in_app_or in H. destruct H as [H|[H|[]]].
      * exact (Hx H).
      * apply Hn. left. symmetry. exact H.
    + apply IH; [exact Hr|]. intro H. apply Hn. right. exact H.
Qed.

Lemma distinct_nodup : forall xs, distinct xs = true -> NoDup xs.
Proof.
  induction xs as [|x r IH]; simpl; intro H.
  - constructor.
  - apply andb_true_iff in H. destruct H as [Hx Hr].
    constructor; [|apply IH; exact Hr].
    intro Hin. apply negb_true_iff in Hx.
    assert (E : existsb (Nat.eqb x) r = true).
    { apply existsb_exists. exists x. split; [exact Hin | apply Nat.eqb_refl]. }
    rewrite E in Hx. discriminate.
Qed.

Lemma in_update :
  forall xs f l j',
    In j' (update_ids xs f l) ->
    exists j, In j l /\ j' = (if existsb (Nat.eqb (kid j)) xs then f j else j).
Proof.
  intros xs f l j' H. unfold update_ids in H. apply in_map_iff in H.
  destruct H as [j [Hj Hin]]. exists j. split; [exact Hin | symmetry; exact Hj].
Qed.

Lemma update_image :
  forall xs f l j,
    In j l -> In (if existsb (Nat.eqb (kid j)) xs then f j else j) (update_ids xs f l).
Proof.
  intros xs f l j Hj. unfold update_ids.
  exact (in_map (fun i => if existsb (Nat.eqb (kid i)) xs then f i else i) l j Hj).
Qed.

Lemma update_keeps :
  forall xs f l j, In j l -> existsb (Nat.eqb (kid j)) xs = false -> In j (update_ids xs f l).
Proof.
  intros xs f l j Hj Hx. pose proof (update_image xs f l j Hj) as H.
  rewrite Hx in H. exact H.
Qed.

Lemma map_kid_update :
  forall xs f l, (forall i, kid (f i) = kid i) -> map kid (update_ids xs f l) = map kid l.
Proof.
  intros xs f l Hf. unfold update_ids. rewrite map_map.
  apply map_ext. intro i. destruct (existsb (Nat.eqb (kid i)) xs); [apply Hf | reflexivity].
Qed.

Lemma survives :
  forall xs f l j, (forall i, kid (f i) = kid i) -> In j l ->
    exists j', In j' (update_ids xs f l) /\ kid j' = kid j.
Proof.
  intros xs f l j Hf Hj.
  exists (if existsb (Nat.eqb (kid j)) xs then f j else j).
  split; [apply update_image; exact Hj|].
  destruct (existsb (Nat.eqb (kid j)) xs); [apply Hf | reflexivity].
Qed.

(** An item in the updated list that was not in the old one is the image
    of a named item. *)
Lemma changed_item :
  forall xs f l i, In i (update_ids xs f l) -> ~ In i l ->
    exists j, In j l /\ existsb (Nat.eqb (kid j)) xs = true /\ i = f j.
Proof.
  intros xs f l i Hi Hn. apply in_update in Hi. destruct Hi as [j [Hj Hj']].
  exists j. revert Hj'. destruct (existsb (Nat.eqb (kid j)) xs) eqn:E; intro Hj'.
  - exact (conj Hj (conj eq_refl Hj')).
  - subst i. contradiction.
Qed.

Lemma single_named : forall i x, existsb (Nat.eqb (kid i)) [x] = true -> kid i = x.
Proof.
  intros i x E. simpl in E. rewrite orb_false_r in E. apply Nat.eqb_eq. exact E.
Qed.

Lemma evidence_fits_app :
  forall s a b, evidence_fits s (a ++ b) = evidence_fits s a && evidence_fits s b.
Proof. intros. unfold evidence_fits. apply forallb_app. Qed.

Lemma app_nonempty : forall (a b : list evidence), b <> [] -> a ++ b <> [].
Proof.
  intros a b Hb H. apply app_eq_nil in H. destruct H as [_ H]. exact (Hb H).
Qed.

Lemma bytes_app : forall a b, bytes (a ++ b) = bytes a + bytes b.
Proof. induction a as [|x r IH]; intro b; simpl; [reflexivity | rewrite IH; lia]. Qed.

Lemma bytes_filter_none : forall l, bytes (filter (fun _ : item => false) l) = 0.
Proof. induction l as [|x r IH]; simpl; [reflexivity | exact IH]. Qed.

Lemma bytes_filter_split :
  forall p q r l,
    (forall x, In x l -> p x = true -> q x = true \/ r x = true) ->
    bytes (filter p l) <= bytes (filter q l) + bytes (filter r l).
Proof.
  intros p q r l. induction l as [|x t IH]; simpl; intro H; [lia|].
  assert (IH' : bytes (filter p t) <= bytes (filter q t) + bytes (filter r t))
    by (apply IH; intros y Hy; apply H; right; exact Hy).
  destruct (p x) eqn:Px; destruct (q x) eqn:Qx; destruct (r x) eqn:Rx; simpl; try lia.
  destruct (H x (or_introl eq_refl) Px) as [E|E]; congruence.
Qed.

Lemma filter_none :
  forall (p : item -> bool) l, (forall y, In y l -> p y = false) -> filter p l = [].
Proof.
  intros p l H. induction l as [|y r IH]; simpl; [reflexivity|].
  rewrite (H y (or_introl eq_refl)). apply IH. intros z Hz. apply H. right. exact Hz.
Qed.

Lemma take_bytes_sub : forall room l x, In x (take_bytes room l) -> In x l.
Proof.
  intros room l. revert room. induction l as [|y r IH]; intros room x H; simpl in H.
  - contradiction.
  - destruct (Nat.leb (kbytes y) room).
    + destruct H as [H|H]; [left; exact H | right; exact (IH _ x H)].
    + right. exact (IH _ x H).
Qed.

Lemma take_bytes_bound : forall room l, bytes (take_bytes room l) <= room.
Proof.
  intros room l. revert room. induction l as [|y r IH]; intro room; simpl.
  - lia.
  - destruct (Nat.leb (kbytes y) room) eqn:E; simpl.
    + apply Nat.leb_le in E. specialize (IH (room - kbytes y)). lia.
    + apply IH.
Qed.

(** When a prefix fits the room whole, the turn receives all of it. *)
Lemma take_bytes_prefix :
  forall a b room, bytes a <= room -> take_bytes room (a ++ b) = a ++ take_bytes (room - bytes a) b.
Proof.
  induction a as [|x r IH]; intros b room H; simpl in *.
  - f_equal; lia.
  - assert (E : Nat.leb (kbytes x) room = true) by (apply Nat.leb_le; lia).
    rewrite E. f_equal. rewrite IH by lia. f_equal; f_equal; lia.
Qed.

Lemma nodup_map_filter :
  forall p l, NoDup (map kid l) -> NoDup (map kid (filter p l)).
Proof.
  intros p l. induction l as [|x r IH]; simpl; intro H; [constructor|].
  apply NoDup_cons_iff in H. destruct H as [Hx Hr].
  destruct (p x); simpl; [|apply IH; exact Hr].
  constructor; [|apply IH; exact Hr].
  intro Hin. apply Hx. apply in_map_iff in Hin. destruct Hin as [y [Hy Hin]].
  apply filter_In in Hin. destruct Hin as [Hin _]. rewrite <- Hy. apply in_map. exact Hin.
Qed.

Lemma nodup_map_take :
  forall room l, NoDup (map kid l) -> NoDup (map kid (take_bytes room l)).
Proof.
  intros room l. revert room. induction l as [|x r IH]; intros room H; simpl; [constructor|].
  apply NoDup_cons_iff in H. destruct H as [Hx Hr].
  destruct (Nat.leb (kbytes x) room); simpl; [|apply IH; exact Hr].
  constructor; [|apply IH; exact Hr].
  intro Hin. apply Hx. apply in_map_iff in Hin. destruct Hin as [y [Hy Hin]].
  apply take_bytes_sub in Hin. rewrite <- Hy. apply in_map. exact Hin.
Qed.

Lemma nodup_map_app :
  forall a b, NoDup (map kid a) -> NoDup (map kid b) ->
    (forall x y, In x a -> In y b -> kid x <> kid y) -> NoDup (map kid (a ++ b)).
Proof.
  induction a as [|x r IH]; simpl; intros b Ha Hb H; [exact Hb|].
  apply NoDup_cons_iff in Ha. destruct Ha as [Hx Hr].
  constructor.
  - intro Hin. rewrite map_app in Hin. apply in_app_or in Hin. destruct Hin as [Hin|Hin].
    + exact (Hx Hin).
    + apply in_map_iff in Hin. destruct Hin as [y [Hy Hin]].
      exact (H x y (or_introl eq_refl) Hin (eq_sym Hy)).
  - apply IH; [exact Hr | exact Hb |]. intros u v Hu Hv. apply H; [right; exact Hu | exact Hv].
Qed.

Lemma first_seen_spec :
  forall xs seen, NoDup (first_seen seen xs) /\
    (forall y, In y (first_seen seen xs) -> ~ In y seen /\ In y xs).
Proof.
  induction xs as [|x r IH]; intro seen; simpl.
  - split; [constructor | intros y []].
  - destruct (existsb (Nat.eqb x) seen) eqn:E.
    + destruct (IH seen) as [Hnd Hin]. split; [exact Hnd|].
      intros y Hy. destruct (Hin y Hy) as [Hn Hr]. split; [exact Hn | right; exact Hr].
    + destruct (IH (x :: seen)) as [Hnd Hin]. split.
      * constructor; [|exact Hnd].
        intro Hx. destruct (Hin x Hx) as [Hn _]. apply Hn. left. reflexivity.
      * intros y [Hy|Hy].
        -- subst y. split; [|left; reflexivity].
           intro Hs. assert (C : existsb (Nat.eqb x) seen = true).
           { apply existsb_exists. exists x. split; [exact Hs | apply Nat.eqb_refl]. }
           rewrite C in E. discriminate.
        -- destruct (Hin y Hy) as [Hn Hr]. split; [|right; exact Hr].
           intro Hs. apply Hn. right. exact Hs.
Qed.

Lemma lookup_spec :
  forall l xs y,
    In y (flat_map (fun x => match find_item x l with Some i => [i] | None => [] end) xs) ->
    In y l /\ In (kid y) xs.
Proof.
  intros l xs y H. apply in_flat_map in H. destruct H as [x [Hx H]].
  destruct (find_item x l) as [i|] eqn:F; [|contradiction].
  destruct H as [H|[]]. subst y. apply find_item_some in F. destruct F as [Hi Hk].
  split; [exact Hi | rewrite Hk; exact Hx].
Qed.

Lemma lookup_sub : forall ranked l x, In x (lookup ranked l) -> In x l.
Proof. intros ranked l x H. exact (proj1 (lookup_spec l _ x H)). Qed.

Lemma nodup_flat_lookup :
  forall l xs, NoDup xs ->
    NoDup (map kid (flat_map (fun x => match find_item x l with Some i => [i] | None => [] end) xs)).
Proof.
  intros l xs. induction xs as [|x r IH]; simpl; intro H; [constructor|].
  apply NoDup_cons_iff in H. destruct H as [Hx Hr].
  destruct (find_item x l) as [i|] eqn:F; simpl; [|apply IH; exact Hr].
  constructor; [|apply IH; exact Hr].
  intro Hin. apply in_map_iff in Hin. destruct Hin as [y [Hy Hin]].
  apply lookup_spec in Hin. destruct Hin as [_ Hin].
  apply find_item_some in F. destruct F as [_ Hk].
  apply Hx. rewrite <- Hk, <- Hy. exact Hin.
Qed.

Lemma nodup_lookup : forall ranked l, NoDup (map kid (lookup ranked l)).
Proof.
  intros ranked l. unfold lookup. apply nodup_flat_lookup.
  exact (proj1 (first_seen_spec ranked [])).
Qed.

(** Items whose ids the search engine never returned do not change what a
    lookup finds. *)
Lemma lookup_app :
  forall ranked a extra, (forall y, In y extra -> ~ In (kid y) ranked) ->
    lookup ranked (a ++ extra) = lookup ranked a.
Proof.
  intros ranked a extra H. unfold lookup.
  assert (Hs : forall x, In x (first_seen [] ranked) -> In x ranked)
    by (intros x Hx; exact (proj2 (proj2 (first_seen_spec ranked []) x Hx))).
  revert Hs. generalize (first_seen [] ranked) as xs.
  induction xs as [|x r IH]; intro Hs; simpl; [reflexivity|].
  rewrite IH by (intros z Hz; apply Hs; right; exact Hz).
  rewrite find_item_app. rewrite (find_item_none x extra).
  - destruct (find_item x a); reflexivity.
  - intros y Hy Hk. apply (H y Hy). rewrite Hk. apply Hs. left. reflexivity.
Qed.

Lemma binding_closed_none :
  forall src b, binding_closed src b = None -> source_open src b = true.
Proof.
  intros src b H. unfold binding_closed in H. unfold source_open.
  destruct b as [|o]; [reflexivity|]. destruct (src o); [reflexivity|discriminate|discriminate].
Qed.

Lemma resolve_in : forall q r, known q r = true -> In (resolve q r) (units q).
Proof.
  intros q r H. unfold known in H. unfold resolve.
  destruct (find (fun e => Nat.eqb (row e) r) (units q)) as [e|] eqn:F.
  - apply find_some in F. destruct F as [He _]. exact He.
  - exfalso. apply existsb_exists in H. destruct H as [e [He Hr]].
    pose proof (find_none _ _ F e He) as N. cbv beta in N. rewrite Hr in N. discriminate.
Qed.

Lemma cite_cited :
  forall q ev es, cite strict q ev = Cited es ->
    es <> [] /\ forall e, In e es -> In e (units q).
Proof.
  intros q ev es H. unfold cite in H.
  destruct ev as [|r rs]; [discriminate|].
  destruct (forallb (known q) (r :: rs)) eqn:K; [|simpl in H; discriminate].
  assert (E : Cited (map (resolve q) (r :: rs)) = Cited es) by exact H.
  injection E as E. subst es. split.
  - simpl. discriminate.
  - intros e He. change (In e (map (resolve q) (r :: rs))) in He. apply in_map_iff in He. destruct He as [x [Hx Hin]]. subst e.
    apply resolve_in. rewrite forallb_forall in K. apply K. exact Hin.
Qed.

Lemma target_found :
  forall needs src q l x i,
    target strict needs src q l x = Found i ->
    In x (shown q) /\ In i l /\ kid i = x /\ is_active i = true /\
    (needs = true -> source_open src (kbind i) = true).
Proof.
  intros needs src q l x i H. unfold target in H. simpl in H.
  destruct (existsb (Nat.eqb x) (shown q)) eqn:S; simpl in H; [|discriminate].
  destruct (find_item x l) as [j|] eqn:F; [|discriminate].
  destruct (is_active j) eqn:A; simpl in H; [|discriminate].
  destruct (within (domain q l) (kscope j)); simpl in H; [|discriminate].
  apply find_item_some in F. destruct F as [Hj Hk].
  apply existsb_exists in S. destruct S as [y [Hy Hxy]].
  apply Nat.eqb_eq in Hxy. subst y.
  destruct needs; simpl in H.
  - unfold source_open.
    destruct (kbind j) as [|o] eqn:B.
    + injection H as H. subst j. rewrite B.
      exact (conj Hy (conj Hj (conj Hk (conj A (fun _ => eq_refl))))).
    + destruct (src o) eqn:O; try discriminate.
      injection H as H. subst j. rewrite B, O.
      exact (conj Hy (conj Hj (conj Hk (conj A (fun _ => eq_refl))))).
  - injection H as H. subst j.
    refine (conj Hy (conj Hj (conj Hk (conj A _)))). intro E. discriminate.
Qed.

Lemma target_not_full :
  forall g needs src q l x r, target g needs src q l x = Unusable r -> r <> Core_full.
Proof.
  intros g needs src q l x r H E. subst r. unfold target in H.
  destruct (g_shown g && negb (existsb (Nat.eqb x) (shown q))); [discriminate|].
  destruct (find_item x l) as [i|]; [|discriminate].
  destruct (g_active g && negb (is_active i)); [discriminate|].
  destruct (g_privacy g && negb (within (domain q l) (kscope i))); [discriminate|].
  destruct (negb needs); [discriminate|].
  destruct (kbind i) as [|o]; [discriminate|].
  destruct (src o); destruct (g_source g); discriminate.
Qed.

Lemma gather_found :
  forall src q l xs found,
    gather strict src q l xs = Gathered found ->
    forall i, In i found -> In i l /\ In (kid i) xs /\ is_active i = true.
Proof.
  intros src q l xs. induction xs as [|x r IH]; simpl; intros found H i Hi.
  - injection H as H. subst found. contradiction.
  - destruct (target strict true src q l x) as [j|why] eqn:T; [|discriminate].
    destruct (gather strict src q l r) as [rest|why] eqn:G; [|discriminate].
    injection H as H. subst found.
    destruct Hi as [Hi|Hi].
    + subst i. apply target_found in T. destruct T as [_ [Hj [Hk [Ha _]]]].
      exact (conj Hj (conj (or_introl (eq_sym Hk)) Ha)).
    + destruct (IH rest eq_refl i Hi) as [Hl [Hx Ha]].
      exact (conj Hl (conj (or_intror Hx) Ha)).
Qed.

Lemma gather_covers :
  forall src q l xs found,
    gather strict src q l xs = Gathered found ->
    forall x, In x xs -> In x (shown q) /\ exists i, In i found /\ kid i = x.
Proof.
  intros src q l xs. induction xs as [|x r IH]; simpl; intros found H y Hy.
  - contradiction.
  - destruct (target strict true src q l x) as [j|why] eqn:T; [|discriminate].
    destruct (gather strict src q l r) as [rest|why] eqn:G; [|discriminate].
    injection H as H. subst found.
    destruct Hy as [Hy|Hy].
    + subst y. apply target_found in T. destruct T as [Hs [_ [Hk _]]].
      split; [exact Hs|]. exists j. split; [left; reflexivity | exact Hk].
    + destruct (IH rest eq_refl y Hy) as [Hs [i [Hi Hk]]].
      split; [exact Hs|]. exists i. split; [right; exact Hi | exact Hk].
Qed.

(** A target the strict writer finds is the item its id names, and its
    scope fits the question's private material. *)
Lemma target_private :
  forall needs src q l x i,
    target strict needs src q l x = Found i ->
    find_item x l = Some i /\ within (domain q l) (kscope i) = true.
Proof.
  intros needs src q l x i H. unfold target in H. simpl in H.
  destruct (existsb (Nat.eqb x) (shown q)); simpl in H; [|discriminate].
  destruct (find_item x l) as [j|] eqn:F; [|discriminate].
  destruct (is_active j); simpl in H; [|discriminate].
  destruct (within (domain q l) (kscope j)) eqn:Dm; simpl in H; [|discriminate].
  assert (j = i).
  { destruct needs; simpl in H; [|injection H as H; exact H].
    destruct (kbind j) as [|o]; [injection H as H; exact H|].
    destruct (src o); try discriminate; injection H as H; exact H. }
  subst j. split; [reflexivity | exact Dm].
Qed.

Lemma within_spec : forall dom s a, within dom s = true -> In a dom -> s = Actor a.
Proof.
  intros dom s a H Ha. unfold within in H. rewrite forallb_forall in H.
  apply scope_eqb_spec. exact (H a Ha).
Qed.

Lemma private_unit_in_domain :
  forall q l e a, In e (units q) -> private_to e = Some a -> In a (domain q l).
Proof.
  intros q l e a He Hp. unfold domain. apply in_or_app. left.
  apply in_flat_map. exists e. split; [exact He|]. rewrite Hp. left. reflexivity.
Qed.

Lemma shown_in_domain :
  forall q l x j a, In x (shown q) -> find_item x l = Some j -> kscope j = Actor a ->
    In a (domain q l).
Proof.
  intros q l x j a Hx F Hs. unfold domain. apply in_or_app. right.
  apply in_flat_map. exists x. split; [exact Hx|]. rewrite F, Hs. left. reflexivity.
Qed.

(** Units of the question fit any scope the question's private material
    allows. *)
Lemma within_units :
  forall q l sc es, within (domain q l) sc = true -> (forall e, In e es -> In e (units q)) ->
    evidence_fits sc es = true.
Proof.
  intros q l sc es D H. unfold evidence_fits. apply forallb_forall. intros e He. cbv beta.
  destruct (private_to e) as [a|] eqn:P; [|reflexivity].
  change (scope_eqb sc (Actor a) = true). apply scope_eqb_spec.
  exact (within_spec (domain q l) sc a D (private_unit_in_domain q l e a (H e He) P)).
Qed.

Lemma evidence_fits_public :
  forall s ev, evidence_fits Keeper_wide ev = true -> evidence_fits s ev = true.
Proof.
  intros s ev H. unfold evidence_fits in *. rewrite forallb_forall in *. intros e He.
  specialize (H e He). cbv beta in *. destruct (private_to e); [discriminate H | reflexivity].
Qed.

Lemma gather_private :
  forall src q l xs found,
    gather strict src q l xs = Gathered found ->
    forall i, In i found ->
      In (kid i) (shown q) /\ find_item (kid i) l = Some i /\ within (domain q l) (kscope i) = true.
Proof.
  intros src q l xs. induction xs as [|x r IH]; simpl; intros found H i Hi.
  - injection H as H. subst found. contradiction.
  - destruct (target strict true src q l x) as [j|why] eqn:T; [|discriminate].
    destruct (gather strict src q l r) as [rest|why] eqn:G; [|discriminate].
    injection H as H. subst found.
    destruct Hi as [Hi|Hi].
    + subst i. destruct (target_private true src q l x j T) as [F D].
      apply target_found in T. destruct T as [Hs [_ [Hk _]]].
      rewrite Hk. exact (conj Hs (conj F D)).
    + exact (IH rest eq_refl i Hi).
Qed.

Lemma gather_open :
  forall src q l xs found,
    gather strict src q l xs = Gathered found ->
    forall i, In i found -> source_open src (kbind i) = true.
Proof.
  intros src q l xs. induction xs as [|x r IH]; simpl; intros found H i Hi.
  - injection H as H. subst found. contradiction.
  - destruct (target strict true src q l x) as [j|why] eqn:T; [|discriminate].
    destruct (gather strict src q l r) as [rest|why] eqn:G; [|discriminate].
    injection H as H. subst found.
    destruct Hi as [Hi|Hi].
    + subst i. apply target_found in T. destruct T as [_ [_ [_ [_ Ho]]]]. exact (Ho eq_refl).
    + exact (IH rest eq_refl i Hi).
Qed.

(** The evidence a merge inherits fits the new scope, when the new scope
    fits the question's private material. *)
Lemma merged_evidence_fits :
  forall q l sc found,
    active_evidence l -> within (domain q l) sc = true ->
    (forall j, In j found ->
       In j l /\ is_active j = true /\ In (kid j) (shown q) /\ find_item (kid j) l = Some j) ->
    evidence_fits sc (concat (map kevidence found)) = true.
Proof.
  intros q l sc found Hev D H. induction found as [|j r IH]; [reflexivity|].
  simpl. rewrite evidence_fits_app. apply andb_true_intro. split.
  - destruct (H j (or_introl eq_refl)) as [Hj [Ha [Hs F]]].
    destruct (Hev j Hj Ha) as [_ Fj].
    destruct (kscope j) as [|b] eqn:Sj.
    + apply evidence_fits_public. exact Fj.
    + rewrite (within_spec _ sc b D (shown_in_domain q l (kid j) j b Hs F Sj)). exact Fj.
  - apply IH. intros i Hi. apply H. right. exact Hi.
Qed.

(** A committed operation wrote its plan and kept the answer count and the
    read position. *)
Lemma committed_plan :
  forall g cap src q s o s',
    apply_op g cap src q s o = Committed s' ->
    exists fresh,
      plan_op g src q s o = Write fresh (items s')
      /\ next_id s' = (if fresh then S (next_id s) else next_id s)
      /\ answers s' = answers s /\ read_to s' = read_to s
      /\ (g_capacity g = true -> grows_past cap (items s) (items s') = false).
Proof.
  intros g cap src q s o s' H. unfold apply_op in H.
  destruct (plan_op g src q s o) as [fresh l|r] eqn:P; [|discriminate].
  unfold settle in H.
  destruct (g_capacity g) eqn:Gc; destruct (grows_past cap (items s) l) eqn:Gp;
    simpl in H; try discriminate; injection H as H; subst s'; simpl;
    exists fresh; refine (conj eq_refl (conj eq_refl (conj eq_refl (conj eq_refl _))));
    intro E; first [exact Gp | discriminate].
Qed.

Lemma update_ids_below :
  forall xs f l n,
    (forall i, kid (f i) = kid i) -> ids_below n l -> ids_below n (update_ids xs f l).
Proof.
  intros xs f l n Hf H j' Hin. apply in_update in Hin. destruct Hin as [j [Hj Hj']].
  subst j'. destruct (existsb (Nat.eqb (kid j)) xs); [rewrite Hf|]; apply H; exact Hj.
Qed.

(** Updates that make no new successor link keep the successor property. *)
Lemma update_successors :
  forall xs f l,
    (forall i, kid (f i) = kid i) ->
    (forall i y a, kstatus (f i) = Superseded y a -> kstatus i = Superseded y a) ->
    successors_exist l -> successors_exist (update_ids xs f l).
Proof.
  intros xs f l Hk Hs H j' Hin y a Hst. apply in_update in Hin. destruct Hin as [j [Hj Hj']].
  assert (E : kstatus j = Superseded y a /\ kid j' = kid j).
  { subst j'. revert Hst. destruct (existsb (Nat.eqb (kid j)) xs); intro Hst.
    - split; [apply Hs; exact Hst | apply Hk].
    - split; [exact Hst | reflexivity]. }
  destruct E as [E Hkj]. destruct (H j Hj y a E) as [Hlt [m [Hm Hmk]]].
  rewrite Hkj. split; [exact Hlt|].
  destruct (survives xs f l m Hk Hm) as [m' [Hm' Hmk']].
  exists m'. split; [exact Hm' | rewrite Hmk'; exact Hmk].
Qed.

Lemma update_evidence :
  forall xs f l,
    (forall i, In i l -> existsb (Nat.eqb (kid i)) xs = true ->
       is_active (f i) = true -> evidence_ok (f i)) ->
    active_evidence l -> active_evidence (update_ids xs f l).
Proof.
  intros xs f l Hf H j' Hin Ha. apply in_update in Hin. destruct Hin as [j [Hj Hj']].
  subst j'. revert Ha. destruct (existsb (Nat.eqb (kid j)) xs) eqn:E; intro Ha.
  - apply Hf; assumption.
  - apply H; assumption.
Qed.

Lemma snoc_ids_below :
  forall l x n, ids_below n l -> kid x = n -> ids_below (S n) (l ++ [x]).
Proof.
  intros l x n H Hx i Hin. apply in_app_or in Hin. destruct Hin as [Hin|[Hin|[]]].
  - specialize (H i Hin). lia.
  - subst i. lia.
Qed.

Lemma snoc_nodup :
  forall l x n, ids_below n l -> kid x = n -> NoDup (map kid l) -> NoDup (map kid (l ++ [x])).
Proof.
  intros l x n Hb Hx Hnd. rewrite map_app. simpl. apply nodup_snoc; [exact Hnd|].
  intro Hin. apply in_map_iff in Hin. destruct Hin as [j [Hj Hin]].
  specialize (Hb j Hin). lia.
Qed.

Lemma snoc_successors :
  forall l x, successors_exist l -> kstatus x = Active -> successors_exist (l ++ [x]).
Proof.
  intros l x H Hx i Hin y a Hs. apply in_app_or in Hin. destruct Hin as [Hin|[Hin|[]]].
  - destruct (H i Hin y a Hs) as [Hlt [j [Hj Hk]]].
    split; [exact Hlt|]. exists j. split; [apply in_or_app; left; exact Hj | exact Hk].
  - subst i. rewrite Hx in Hs. discriminate.
Qed.

Lemma snoc_evidence :
  forall l x, active_evidence l -> evidence_ok x -> active_evidence (l ++ [x]).
Proof.
  intros l x H Hx i Hin Ha. apply in_app_or in Hin. destruct Hin as [Hin|[Hin|[]]].
  - apply H; assumption.
  - subst i. exact Hx.
Qed.

(** Retiring items never makes a core larger. *)
Lemma bucket_retire :
  forall xs t l, (forall i, is_active (with_status t i) = false) ->
    forall sc, bucket sc (update_ids xs (with_status t) l) <= bucket sc l.
Proof.
  intros xs t l Ht sc. unfold bucket, update_ids.
  induction l as [|x r IH]; [simpl; lia|].
  cbn [map filter].
  destruct (existsb (Nat.eqb (kid x)) xs).
  - assert (E : in_core sc (with_status t x) = false).
    { unfold in_core. rewrite Ht. reflexivity. }
    rewrite E. destruct (in_core sc x); cbn [bytes]; lia.
  - destruct (in_core sc x); cbn [bytes]; lia.
Qed.

Lemma plan_inv :
  forall src q s o fresh l,
    inv s -> plan_op strict src q s o = Write fresh l ->
    inv_list (if fresh then S (next_id s) else next_id s) l.
Proof.
  intros src q s o fresh l [Hlt [Hnd [Hsucc Hev]]] P.
  destruct o as [k sc b n ev | x ev | x n ev | xs k sc b n ev | x]; unfold plan_op in P.
  - (* Create *)
    destruct (cite strict q ev) as [es|r] eqn:C; [|discriminate].
    destruct (within (domain q (items s)) sc) eqn:D; simpl in P; [|discriminate].
    destruct (binding_closed src b) as [r'|] eqn:Bc; simpl in P; [discriminate|].
    pose proof (binding_closed_none src b Bc) as So.
    injection P as Hf Hl. subst fresh l.
    destruct (cite_cited q ev es C) as [Hne Hu].
    pose proof (within_units q (items s) sc es D Hu) as F.
    refine (conj _ (conj _ (conj _ _))).
    + apply snoc_ids_below; [exact Hlt | reflexivity].
    + apply (snoc_nodup _ _ (next_id s)); [exact Hlt | reflexivity | exact Hnd].
    + apply snoc_successors; [exact Hsucc | reflexivity].
    + apply snoc_evidence; [exact Hev|]. exact (conj Hne F).
  - (* Confirm *)
    destruct (target strict true src q (items s) x) as [i|r] eqn:T; [|discriminate].
    destruct (cite strict q ev) as [es|r] eqn:C; [|discriminate].
    simpl in P. injection P as Hf Hl. subst fresh l.
    destruct (cite_cited q ev es C) as [Hne Hu].
    destruct (target_private true src q (items s) x i T) as [_ D].
    pose proof (within_units q (items s) (kscope i) es D Hu) as F.
    apply target_found in T. destruct T as [_ [Hi [Hk [Ha _]]]].
    refine (conj _ (conj _ (conj _ _))).
    + apply update_ids_below; [intro; reflexivity | exact Hlt].
    + rewrite map_kid_update; [exact Hnd | intro; reflexivity].
    + apply update_successors; [intro; reflexivity | intros j y a E; exact E | exact Hsucc].
    + apply update_evidence; [|exact Hev].
      intros j Hj E _. apply single_named in E.
      assert (j = i) by (apply (same_id (items s) j i x); assumption). subst j.
      destruct (Hev i Hi Ha) as [_ Hfit].
      split.
      * apply app_nonempty. exact Hne.
      * change (evidence_fits (kscope i) (kevidence i ++ es) = true).
        rewrite evidence_fits_app, Hfit, F. reflexivity.
  - (* Revise *)
    destruct (target strict true src q (items s) x) as [i|r] eqn:T; [|discriminate].
    destruct (cite strict q ev) as [es|r] eqn:C; [|discriminate].
    simpl in P. injection P as Hf Hl. subst fresh l.
    destruct (cite_cited q ev es C) as [Hne Hu].
    destruct (target_private true src q (items s) x i T) as [_ D].
    pose proof (within_units q (items s) (kscope i) es D Hu) as F.
    apply target_found in T. destruct T as [_ [Hi [Hk [Ha _]]]].
    refine (conj _ (conj _ (conj _ _))).
    + apply update_ids_below; [intro; reflexivity | exact Hlt].
    + rewrite map_kid_update; [exact Hnd | intro; reflexivity].
    + apply update_successors; [intro; reflexivity | intros j y a E; exact E | exact Hsucc].
    + apply update_evidence; [|exact Hev].
      intros j Hj E _. apply single_named in E.
      assert (j = i) by (apply (same_id (items s) j i x); assumption). subst j.
      destruct (Hev i Hi Ha) as [_ Hfit].
      split.
      * apply app_nonempty. exact Hne.
      * change (evidence_fits (kscope i) (kevidence i ++ es) = true).
        rewrite evidence_fits_app, Hfit, F. reflexivity.
  - (* Merge *)
    destruct (gather strict src q (items s) xs) as [found|r] eqn:G; [|discriminate].
    destruct (cite strict q ev) as [es|r] eqn:C; [|discriminate].
    destruct (within (domain q (items s)) sc) eqn:D; simpl in P; [|discriminate].
    destruct (binding_closed src b) as [r'|] eqn:Bc; simpl in P; [discriminate|].
    pose proof (binding_closed_none src b Bc) as So.
    injection P as Hf Hl. subst fresh l.
    destruct (cite_cited q ev es C) as [Hne Hu].
    assert (F : evidence_fits sc (concat (map kevidence found) ++ es) = true).
    { rewrite evidence_fits_app. apply andb_true_intro. split.
      - apply (merged_evidence_fits q (items s) sc found Hev D).
        intros j Hj.
        destruct (gather_found src q (items s) xs found G j Hj) as [Hjl [_ Hja]].
        destruct (gather_private src q (items s) xs found G j Hj) as [Hjs [Hjf _]].
        exact (conj Hjl (conj Hja (conj Hjs Hjf))).
      - exact (within_units q (items s) sc es D Hu). }
    refine (conj _ (conj _ (conj _ _))).
    + apply snoc_ids_below; [|reflexivity].
      apply update_ids_below; [intro; reflexivity | exact Hlt].
    + apply (snoc_nodup _ _ (next_id s)); [| reflexivity |].
      * apply update_ids_below; [intro; reflexivity | exact Hlt].
      * rewrite map_kid_update; [exact Hnd | intro; reflexivity].
    + intros i Hin y a' Hs. apply in_app_or in Hin. destruct Hin as [Hin|[Hin|[]]].
      * apply in_update in Hin. destruct Hin as [j [Hj Hj']]. subst i.
        revert Hs. destruct (existsb (Nat.eqb (kid j)) xs) eqn:E; intro Hs.
        -- simpl in Hs. injection Hs as Hy _. subst y. simpl.
           split; [apply Hlt; exact Hj|].
           exists (mk_item (next_id s) k sc b n (concat (map kevidence found) ++ es) Active).
           split; [apply in_or_app; right; left; reflexivity | reflexivity].
        -- destruct (Hsucc j Hj y a' Hs) as [Hy [m [Hm Hmk]]].
           split; [exact Hy|].
           destruct (survives xs (with_status (Superseded (next_id s) (answers s))) (items s) m
                       (fun _ => eq_refl) Hm) as [m' [Hm' Hmk']].
           exists m'. split; [apply in_or_app; left; exact Hm' | rewrite Hmk'; exact Hmk].
      * subst i. discriminate.
    + apply snoc_evidence.
      * apply update_evidence; [|exact Hev]. intros j _ _ Ha'. discriminate.
      * exact (conj (app_nonempty _ _ Hne) F).
  - (* Retract *)
    destruct (target strict false src q (items s) x) as [i|r] eqn:T; [|discriminate].
    simpl in P. injection P as Hf Hl. subst fresh l.
    refine (conj _ (conj _ (conj _ _))).
    + apply update_ids_below; [intro; reflexivity | exact Hlt].
    + rewrite map_kid_update; [exact Hnd | intro; reflexivity].
    + apply update_successors; [intro; reflexivity | intros j y a E; discriminate | exact Hsucc].
    + apply update_evidence; [|exact Hev]. intros j _ _ Ha'. discriminate.
Qed.

Lemma plan_untouched :
  forall g src q s o fresh l i,
    plan_op g src q s o = Write fresh l ->
    In i (items s) -> existsb (Nat.eqb (kid i)) (named o) = false -> In i l.
Proof.
  intros g src q s o fresh l i P Hi E.
  destruct o as [k sc b n ev | x ev | x n ev | xs k sc b n ev | x];
    unfold plan_op in P; unfold named in E.
  - destruct (cite g q ev) as [es|r]; [|discriminate].
    destruct (g_privacy g && negb (within (domain q (items s)) sc)); simpl in P; [discriminate|].
    destruct (if g_source g then binding_closed src b else None); simpl in P; [discriminate|].
    injection P as Hf Hl. subst l. apply in_or_app. left. exact Hi.
  - destruct (target g true src q (items s) x) as [j|r]; [|discriminate].
    destruct (cite g q ev) as [es|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. subst l. apply update_keeps; assumption.
  - destruct (target g true src q (items s) x) as [j|r]; [|discriminate].
    destruct (cite g q ev) as [es|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. subst l. apply update_keeps; assumption.
  - destruct (gather g src q (items s) xs) as [found|r]; [|discriminate].
    destruct (cite g q ev) as [es|r]; [|discriminate].
    destruct (g_privacy g && negb (within (domain q (items s)) sc)); simpl in P; [discriminate|].
    destruct (if g_source g then binding_closed src b else None); simpl in P; [discriminate|].
    injection P as Hf Hl. subst l. apply in_or_app. left. apply update_keeps; assumption.
  - destruct (target g false src q (items s) x) as [j|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. subst l. apply update_keeps; assumption.
Qed.

(** * Theorems: the writer *)

Definition keeps_inv (g : guards) : Prop :=
  forall cap src q s o s', inv s -> apply_op g cap src q s o = Committed s' -> inv s'.

(** Every operation that commits, for any proposal the model makes, keeps
    the invariant. *)
Theorem apply_preserves : keeps_inv strict.
Proof.
  intros cap src q s o s' H A.
  destruct (committed_plan strict cap src q s o s' A) as [fresh [P [Hn _]]].
  unfold inv. rewrite Hn. exact (plan_inv src q s o fresh (items s') H P).
Qed.

Theorem empty_inv : inv empty_store.
Proof.
  refine (conj _ (conj _ (conj _ _))).
  - intros i [].
  - constructor.
  - intros i [].
  - intros i [].
Qed.

(** A store the reader accepts satisfies the invariant. *)
Theorem valid_inv : forall s, valid s = true -> inv s.
Proof.
  intros s H. unfold valid in H.
  apply andb_true_iff in H. destruct H as [H Hev].
  apply andb_true_iff in H. destruct H as [H Hsucc].
  apply andb_true_iff in H. destruct H as [Hlt Hnd].
  rewrite forallb_forall in Hlt, Hsucc, Hev.
  refine (conj _ (conj _ (conj _ _))).
  - intros i Hi. apply Nat.ltb_lt. apply Hlt. exact Hi.
  - apply distinct_nodup. exact Hnd.
  - intros i Hi y a Hs. specialize (Hsucc i Hi). rewrite Hs in Hsucc. simpl in Hsucc.
    apply andb_true_iff in Hsucc. destruct Hsucc as [Hy Hj].
    split; [apply Nat.ltb_lt; exact Hy|].
    apply existsb_exists in Hj. destruct Hj as [j [Hj Hk]].
    exists j. split; [exact Hj | apply Nat.eqb_eq; exact Hk].
  - intros i Hi Ha. specialize (Hev i Hi). rewrite Ha in Hev. simpl in Hev.
    apply andb_true_iff in Hev. destruct Hev as [Hl Hf].
    split; [|exact Hf].
    intro E. rewrite E in Hl. simpl in Hl. discriminate.
Qed.

Theorem run_preserves :
  forall cap src q ops n s, inv s -> inv (fst (run strict cap src q n s ops)).
Proof.
  intros cap src q ops. induction ops as [|o rest IH]; intros n s H; simpl.
  - exact H.
  - destruct (apply_op strict cap src q s o) as [s1|why] eqn:A.
    + apply IH. exact (apply_preserves cap src q s o s1 H A).
    + destruct (run strict cap src q (S n) s rest) as [s2 whys] eqn:R.
      simpl. specialize (IH (S n) s H). rewrite R in IH. exact IH.
Qed.

Theorem answer_preserves :
  forall cap src q s ops, inv s -> inv (fst (commit_answer cap src q s ops)).
Proof.
  intros cap src q s ops H. unfold commit_answer.
  destruct (run strict cap src q 0 s ops) as [s' whys] eqn:E.
  pose proof (run_preserves cap src q ops 0 s H) as R. rewrite E in R.
  destruct whys; [exact R | exact H].
Qed.

(** [applies_all g cap src q s ops s']: every operation of [ops] commits in
    order, from [s] to [s']. *)
Inductive applies_all (g : guards) (cap : scope -> nat) (src : nat -> source_state) (q : question)
  : store -> list op -> store -> Prop :=
| applies_none : forall s, applies_all g cap src q s [] s
| applies_one : forall s o s1 rest s',
    apply_op g cap src q s o = Committed s1 ->
    applies_all g cap src q s1 rest s' -> applies_all g cap src q s (o :: rest) s'.

Lemma run_no_refusal :
  forall g cap src q ops n s,
    snd (run g cap src q n s ops) = [] -> applies_all g cap src q s ops (fst (run g cap src q n s ops)).
Proof.
  intros g cap src q ops. induction ops as [|o rest IH]; intros n s H; simpl in *.
  - constructor.
  - destruct (apply_op g cap src q s o) as [s1|why] eqn:A.
    + apply (applies_one g cap src q s o s1 rest _ A). apply IH. exact H.
    + destruct (run g cap src q (S n) s rest) as [s2 whys] eqn:R. simpl in H. discriminate.
Qed.

(** An answer applies whole or not at all. When it commits, every
    operation applied, one more answer is counted and the read position
    moves forward. When any operation is refused, the store, the answer
    count and the read position stay, so no unit is used up. *)
Theorem answer_all_or_nothing :
  forall cap src q s ops s' whys,
    commit_answer cap src q s ops = (s', whys) ->
    (whys = [] /\ answers s' = S (answers s) /\ read_to s <= read_to s' /\ upto q <= read_to s'
     /\ exists s1, applies_all strict cap src q s ops s1
                   /\ next_id s' = next_id s1 /\ items s' = items s1)
    \/ (whys <> [] /\ s' = s).
Proof.
  intros cap src q s ops s' whys H. unfold commit_answer in H.
  destruct (run strict cap src q 0 s ops) as [s1 w] eqn:E.
  destruct w as [|r rest].
  - injection H as Hs Hw. subst s' whys. left. simpl.
    split; [reflexivity|]. split; [reflexivity|]. split; [lia|]. split; [lia|].
    exists s1. split; [|split; reflexivity].
    pose proof (run_no_refusal strict cap src q ops 0 s) as R. rewrite E in R. exact (R eq_refl).
  - injection H as Hs Hw. subst s' whys. right. split; [discriminate | reflexivity].
Qed.

(** An operation changes only the ids it names; the rest of the store,
    however large, is copied unchanged. *)
Theorem untouched :
  forall g cap src q s o s' i,
    apply_op g cap src q s o = Committed s' ->
    In i (items s) -> existsb (Nat.eqb (kid i)) (named o) = false -> In i (items s').
Proof.
  intros g cap src q s o s' i A Hi E.
  destruct (committed_plan g cap src q s o s' A) as [fresh [P _]].
  exact (plan_untouched g src q s o fresh (items s') i P Hi E).
Qed.

(** Every id an operation changes was shown to the model and names an
    active item. *)
Theorem named_usable :
  forall cap src q s o s',
    apply_op strict cap src q s o = Committed s' ->
    forall x, In x (named o) ->
      In x (shown q) /\ exists i, In i (items s) /\ kid i = x /\ is_active i = true.
Proof.
  intros cap src q s o s' A y Hy.
  destruct (committed_plan strict cap src q s o s' A) as [fresh [P _]].
  destruct o as [k sc b n ev | x ev | x n ev | xs k sc b n ev | x];
    unfold plan_op in P; simpl in Hy.
  - contradiction.
  - destruct Hy as [Hy|[]]. subst y.
    destruct (target strict true src q (items s) x) as [i|r] eqn:T; [|discriminate].
    apply target_found in T. destruct T as [Hs [Hi [Hk [Ha _]]]].
    split; [exact Hs|]. exists i. exact (conj Hi (conj Hk Ha)).
  - destruct Hy as [Hy|[]]. subst y.
    destruct (target strict true src q (items s) x) as [i|r] eqn:T; [|discriminate].
    apply target_found in T. destruct T as [Hs [Hi [Hk [Ha _]]]].
    split; [exact Hs|]. exists i. exact (conj Hi (conj Hk Ha)).
  - destruct (gather strict src q (items s) xs) as [found|r] eqn:G; [|discriminate].
    destruct (gather_covers src q (items s) xs found G y Hy) as [Hs [i [Hi Hk]]].
    destruct (gather_found src q (items s) xs found G i Hi) as [Hil [_ Ha]].
    split; [exact Hs|]. exists i. exact (conj Hil (conj Hk Ha)).
  - destruct Hy as [Hy|[]]. subst y.
    destruct (target strict false src q (items s) x) as [i|r] eqn:T; [|discriminate].
    apply target_found in T. destruct T as [Hs [Hi [Hk [Ha _]]]].
    split; [exact Hs|]. exists i. exact (conj Hi (conj Hk Ha)).
Qed.

Definition only_shown_change (g : guards) : Prop :=
  forall cap src q s o s' i,
    inv s -> apply_op g cap src q s o = Committed s' ->
    In i (items s) -> ~ In (kid i) (shown q) -> In i (items s').

(** What the model was not shown stays as it was. *)
Theorem only_shown_changes : only_shown_change strict.
Proof.
  intros cap src q s o s' i _ A Hi Hn.
  destruct (existsb (Nat.eqb (kid i)) (named o)) eqn:E.
  - apply existsb_exists in E. destruct E as [x [Hx Hk]]. apply Nat.eqb_eq in Hk.
    destruct (named_usable cap src q s o s' A x Hx) as [Hs _].
    subst x. contradiction.
  - exact (untouched strict cap src q s o s' i A Hi E).
Qed.

Definition final_items_stay (g : guards) : Prop :=
  forall cap src q s o s' i,
    inv s -> apply_op g cap src q s o = Committed s' ->
    In i (items s) -> is_active i = false -> In i (items s').

(** A superseded or retracted item never changes again. *)
Theorem final_stays : final_items_stay strict.
Proof.
  intros cap src q s o s' i [_ [Hnd _]] A Hi Ha.
  destruct (existsb (Nat.eqb (kid i)) (named o)) eqn:E.
  - apply existsb_exists in E. destruct E as [x [Hx Hk]]. apply Nat.eqb_eq in Hk.
    destruct (named_usable cap src q s o s' A x Hx) as [_ [j [Hj [Hjk Hja]]]].
    assert (i = j) by (apply (same_id (items s) i j x); assumption). subst j.
    rewrite Ha in Hja. discriminate.
  - exact (untouched strict cap src q s o s' i A Hi E).
Qed.

Theorem run_final_stays :
  forall cap src q ops n s i,
    inv s -> In i (items s) -> is_active i = false ->
    In i (items (fst (run strict cap src q n s ops))).
Proof.
  intros cap src q ops. induction ops as [|o rest IH]; intros n s i H Hi Ha; simpl.
  - exact Hi.
  - destruct (apply_op strict cap src q s o) as [s1|why] eqn:A.
    + apply IH; [exact (apply_preserves cap src q s o s1 H A) | | exact Ha].
      exact (final_stays cap src q s o s1 i H A Hi Ha).
    + destruct (run strict cap src q (S n) s rest) as [s2 whys] eqn:R.
      simpl. specialize (IH (S n) s i H Hi Ha). rewrite R in IH. exact IH.
Qed.

Definition writes_need_open (g : guards) : Prop :=
  forall cap src q s o s' i,
    inv s -> apply_op g cap src q s o = Committed s' ->
    In i (items s') -> ~ In i (items s) -> is_active i = true ->
    source_open src (kbind i) = true.

(** Every new or changed active record has an open source. An unchanged
    active record can outlive its source and cease to be in effect. *)
Theorem writes_open : writes_need_open strict.
Proof.
  intros cap src q s o s' i [_ [Hnd _]] A Hi Hn Ha.
  destruct (committed_plan strict cap src q s o s' A) as [fresh [P _]].
  destruct o as [k sc b n ev | x ev | x n ev | xs k sc b n ev | x]; unfold plan_op in P.
  - destruct (cite strict q ev) as [es|r]; [|discriminate].
    destruct (within (domain q (items s)) sc); simpl in P; [|discriminate].
    destruct (binding_closed src b) as [r'|] eqn:Bc; simpl in P; [discriminate|].
    pose proof (binding_closed_none src b Bc) as So.
    injection P as Hf Hl. rewrite <- Hl in Hi.
    apply in_app_or in Hi. destruct Hi as [Hi|[Hi|[]]]; [contradiction|].
    subst i. exact So.
  - destruct (target strict true src q (items s) x) as [t|r] eqn:T; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    simpl in P.
    injection P as Hf Hl. rewrite <- Hl in Hi.
    apply target_found in T. destruct T as [_ [Ht [Hk [_ Ho]]]].
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [Hj [E Hij]]].
    apply single_named in E.
    assert (j = t) by (apply (same_id (items s) j t x); assumption). subst j. subst i.
    exact (Ho eq_refl).
  - destruct (target strict true src q (items s) x) as [t|r] eqn:T; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    simpl in P.
    injection P as Hf Hl. rewrite <- Hl in Hi.
    apply target_found in T. destruct T as [_ [Ht [Hk [_ Ho]]]].
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [Hj [E Hij]]].
    apply single_named in E.
    assert (j = t) by (apply (same_id (items s) j t x); assumption). subst j. subst i.
    exact (Ho eq_refl).
  - destruct (gather strict src q (items s) xs) as [found|r]; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    destruct (within (domain q (items s)) sc); simpl in P; [|discriminate].
    destruct (binding_closed src b) as [r'|] eqn:Bc; simpl in P; [discriminate|].
    pose proof (binding_closed_none src b Bc) as So.
    injection P as Hf Hl. rewrite <- Hl in Hi.
    apply in_app_or in Hi. destruct Hi as [Hi|[Hi|[]]].
    + destruct (changed_item xs _ (items s) i Hi Hn) as [j [_ [_ Hij]]].
      subst i. discriminate Ha.
    + subst i. exact So.
  - destruct (target strict false src q (items s) x) as [t|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. rewrite <- Hl in Hi.
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [_ [_ Hij]]].
    subst i. discriminate Ha.
Qed.

Definition writes_within (g : guards) : Prop :=
  forall cap src q s o s' i,
    inv s -> apply_op g cap src q s o = Committed s' ->
    In i (items s') -> ~ In i (items s) ->
    within (domain q (items s)) (kscope i) = true.

(** A question that holds private material of actor [a] writes and changes
    only items scoped to [a], whatever rows the model cites. What [a] saw
    alone cannot reach an item a shared turn receives. *)
Theorem writes_within_question : writes_within strict.
Proof.
  intros cap src q s o s' i [_ [Hnd _]] A Hi Hn.
  destruct (committed_plan strict cap src q s o s' A) as [fresh [P _]].
  destruct o as [k sc b n ev | x ev | x n ev | xs k sc b n ev | x]; unfold plan_op in P.
  - destruct (cite strict q ev) as [es|r]; [|discriminate].
    destruct (within (domain q (items s)) sc) eqn:D; simpl in P; [|discriminate].
    destruct (binding_closed src b); simpl in P; [discriminate|].
    injection P as Hf Hl. rewrite <- Hl in Hi.
    apply in_app_or in Hi. destruct Hi as [Hi|[Hi|[]]]; [contradiction|].
    subst i. exact D.
  - destruct (target strict true src q (items s) x) as [t|r] eqn:T; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. rewrite <- Hl in Hi.
    destruct (target_private true src q (items s) x t T) as [_ D].
    apply target_found in T. destruct T as [_ [Ht [Hk _]]].
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [Hj [E Hij]]].
    apply single_named in E.
    assert (j = t) by (apply (same_id (items s) j t x); assumption). subst j. subst i.
    exact D.
  - destruct (target strict true src q (items s) x) as [t|r] eqn:T; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. rewrite <- Hl in Hi.
    destruct (target_private true src q (items s) x t T) as [_ D].
    apply target_found in T. destruct T as [_ [Ht [Hk _]]].
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [Hj [E Hij]]].
    apply single_named in E.
    assert (j = t) by (apply (same_id (items s) j t x); assumption). subst j. subst i.
    exact D.
  - destruct (gather strict src q (items s) xs) as [found|r] eqn:G; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    destruct (within (domain q (items s)) sc) eqn:D; simpl in P; [|discriminate].
    destruct (binding_closed src b); simpl in P; [discriminate|].
    injection P as Hf Hl. rewrite <- Hl in Hi.
    apply in_app_or in Hi. destruct Hi as [Hi|[Hi|[]]].
    + destruct (changed_item xs _ (items s) i Hi Hn) as [j [Hj [E Hij]]].
      subst i.
      apply existsb_exists in E. destruct E as [y [Hy Hyj]]. apply Nat.eqb_eq in Hyj.
      destruct (gather_covers src q (items s) xs found G y Hy) as [_ [t [Ht Hkt]]].
      destruct (gather_private src q (items s) xs found G t Ht) as [_ [Ft Dt]].
      apply find_item_some in Ft. destruct Ft as [Htl _].
      assert (j = t) by exact (same_id (items s) j t y Hnd Hj Htl Hyj Hkt). subst t.
      exact Dt.
    + subst i. exact D.
  - destruct (target strict false src q (items s) x) as [t|r] eqn:T; [|discriminate].
    simpl in P. injection P as Hf Hl. rewrite <- Hl in Hi.
    destruct (target_private false src q (items s) x t T) as [_ D].
    apply target_found in T. destruct T as [_ [Ht [Hk _]]].
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [Hj [E Hij]]].
    apply single_named in E.
    assert (j = t) by (apply (same_id (items s) j t x); assumption). subst j. subst i.
    exact D.
Qed.

Definition evidence_traced (g : guards) : Prop :=
  forall cap src q s o s' i e,
    apply_op g cap src q s o = Committed s' ->
    In i (items s') -> ~ In i (items s) -> In e (kevidence i) ->
    In e (units q) \/ exists j, In j (items s) /\ In e (kevidence j).

(** Every unit of evidence on a written item came from the question's units
    or was already on an item of the store. The model cannot cite a row it
    was never given. *)
Theorem evidence_from_question : evidence_traced strict.
Proof.
  intros cap src q s o s' i e A Hi Hn He.
  destruct (committed_plan strict cap src q s o s' A) as [fresh [P _]].
  destruct o as [k sc b n ev | x ev | x n ev | xs k sc b n ev | x]; unfold plan_op in P.
  - destruct (cite strict q ev) as [es|r] eqn:C; [|discriminate].
    destruct (within (domain q (items s)) sc); simpl in P; [|discriminate].
    destruct (binding_closed src b); simpl in P; [discriminate|].
    injection P as Hf Hl. rewrite <- Hl in Hi.
    apply in_app_or in Hi. destruct Hi as [Hi|[Hi|[]]]; [contradiction|].
    subst i. left. exact (proj2 (cite_cited q ev es C) e He).
  - destruct (target strict true src q (items s) x) as [t|r]; [|discriminate].
    destruct (cite strict q ev) as [es|r] eqn:C; [|discriminate].
    simpl in P.
    injection P as Hf Hl. rewrite <- Hl in Hi.
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [Hj [_ Hij]]].
    subst i. change (In e (kevidence j ++ es)) in He.
    apply in_app_or in He. destruct He as [He|He].
    + right. exists j. exact (conj Hj He).
    + left. exact (proj2 (cite_cited q ev es C) e He).
  - destruct (target strict true src q (items s) x) as [t|r]; [|discriminate].
    destruct (cite strict q ev) as [es|r] eqn:C; [|discriminate].
    simpl in P.
    injection P as Hf Hl. rewrite <- Hl in Hi.
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [Hj [_ Hij]]].
    subst i. change (In e (kevidence j ++ es)) in He.
    apply in_app_or in He. destruct He as [He|He].
    + right. exists j. exact (conj Hj He).
    + left. exact (proj2 (cite_cited q ev es C) e He).
  - destruct (gather strict src q (items s) xs) as [found|r] eqn:G; [|discriminate].
    destruct (cite strict q ev) as [es|r] eqn:C; [|discriminate].
    destruct (within (domain q (items s)) sc); simpl in P; [|discriminate].
    destruct (binding_closed src b); simpl in P; [discriminate|].
    injection P as Hf Hl. rewrite <- Hl in Hi.
    apply in_app_or in Hi. destruct Hi as [Hi|[Hi|[]]].
    + destruct (changed_item xs _ (items s) i Hi Hn) as [j [Hj [_ Hij]]].
      subst i. right. exists j. exact (conj Hj He).
    + subst i. change (In e (concat (map kevidence found) ++ es)) in He.
      apply in_app_or in He. destruct He as [He|He].
      * apply in_concat in He. destruct He as [ev' [Hm He]].
        apply in_map_iff in Hm. destruct Hm as [j [Hj Hjf]]. subst ev'.
        right. exists j. split; [|exact He].
        exact (proj1 (gather_found src q (items s) xs found G j Hjf)).
      * left. exact (proj2 (cite_cited q ev es C) e He).
  - destruct (target strict false src q (items s) x) as [t|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. rewrite <- Hl in Hi.
    destruct (changed_item [x] _ (items s) i Hi Hn) as [j [Hj [_ Hij]]].
    subst i. right. exists j. exact (conj Hj He).
Qed.

Definition core_never_grows_past (g : guards) : Prop :=
  forall cap src q s o s' sc,
    apply_op g cap src q s o = Committed s' ->
    bucket sc (items s') <= Nat.max (cap sc) (bucket sc (items s)).

(** No step makes a scope's core larger than both its capacity and what it
    was before. *)
Theorem core_step : core_never_grows_past strict.
Proof.
  intros cap src q s o s' sc A.
  destruct (committed_plan strict cap src q s o s' A) as [_ [_ [_ [_ [_ G]]]]].
  apply grows_spec. exact (G eq_refl).
Qed.

Lemma core_kept :
  forall cap src q s o s', core_fits cap (items s) ->
    apply_op strict cap src q s o = Committed s' -> core_fits cap (items s').
Proof.
  intros cap src q s o s' H A sc.
  pose proof (core_step cap src q s o s' sc A). specialize (H sc). lia.
Qed.

Lemma run_core_kept :
  forall cap src q ops n s, core_fits cap (items s) ->
    core_fits cap (items (fst (run strict cap src q n s ops))).
Proof.
  intros cap src q ops. induction ops as [|o rest IH]; intros n s H; simpl.
  - exact H.
  - destruct (apply_op strict cap src q s o) as [s1|why] eqn:A.
    + apply IH. exact (core_kept cap src q s o s1 H A).
    + destruct (run strict cap src q (S n) s rest) as [s2 whys] eqn:R.
      simpl. specialize (IH (S n) s H). rewrite R in IH. exact IH.
Qed.

(** A core that fits its capacities still fits after an answer. *)
Theorem answer_core_kept :
  forall cap src q s ops, core_fits cap (items s) ->
    core_fits cap (items (fst (commit_answer cap src q s ops))).
Proof.
  intros cap src q s ops H. unfold commit_answer.
  destruct (run strict cap src q 0 s ops) as [s' whys] eqn:E.
  pose proof (run_core_kept cap src q ops 0 s H) as R. rewrite E in R.
  destruct whys; [exact R | exact H].
Qed.

(** A retraction is never refused for capacity, so a full core can always
    be made smaller. *)
Theorem retract_not_full :
  forall cap src q s x r,
    apply_op strict cap src q s (Retract x) = Rejected r -> r <> Core_full.
Proof.
  intros cap src q s x r H. unfold apply_op, plan_op in H.
  destruct (target strict false src q (items s) x) as [i|why] eqn:T.
  - simpl in H. unfold settle in H.
    assert (G : grows_past cap (items s)
                  (update_ids [x] (with_status (Retracted (answers s))) (items s)) = false).
    { apply grows_none. apply bucket_retire. intro j. reflexivity. }
    rewrite G in H. simpl in H. discriminate.
  - injection H as H. subst r. exact (target_not_full strict false src q (items s) x why T).
Qed.

Lemma follows_ids :
  forall l, successors_exist l -> forall i j, follows l i j -> kid i < kid j.
Proof.
  intros l H i j F. induction F as [i j y a Hi Hj Hs Hk | i j k _ IH1 _ IH2].
  - destruct (H i Hi y a Hs) as [Hlt _]. lia.
  - lia.
Qed.

(** Successor links never lead back to where they started. *)
Theorem no_cycle : forall s i, inv s -> ~ follows (items s) i i.
Proof.
  intros s i [_ [_ [Hsucc _]]] F.
  pose proof (follows_ids (items s) Hsucc i i F). lia.
Qed.
(** * Merges and two-person questions *)

(** Every item a [Merge] replaces had an open source. A merge cannot carry
    knowledge past the end of its source; only [Retract] ignores the
    source. *)
Theorem merge_targets_open :
  forall cap src q s xs k sc b n ev s',
    inv s -> apply_op strict cap src q s (Merge xs k sc b n ev) = Committed s' ->
    forall i, In i (items s) -> In (kid i) xs -> source_open src (kbind i) = true.
Proof.
  intros cap src q s xs k sc b n ev s' [_ [Hnd _]] A i Hi Hx.
  destruct (committed_plan strict cap src q s _ s' A) as [fresh [P _]].
  unfold plan_op in P.
  destruct (gather strict src q (items s) xs) as [found|r] eqn:G; [|discriminate].
  destruct (gather_covers src q (items s) xs found G (kid i) Hx) as [_ [t [Ht Hk]]].
  destruct (gather_found src q (items s) xs found G t Ht) as [Htl _].
  assert (t = i) by exact (same_id (items s) t i (kid i) Hnd Htl Hi Hk eq_refl). subst t.
  exact (gather_open src q (items s) xs found G i Ht).
Qed.

(** A question that holds two actors' private material writes nothing: no
    scope fits both. The builder keeps them in separate questions. *)
Theorem two_actors_write_nothing :
  forall cap src q s o a b,
    a <> b -> In a (domain q (items s)) -> In b (domain q (items s)) ->
    exists r, apply_op strict cap src q s o = Rejected r.
Proof.
  intros cap src q s o a b Hab Ha Hb.
  assert (W : forall sc, within (domain q (items s)) sc = false).
  { intro sc. destruct (within (domain q (items s)) sc) eqn:D; [|reflexivity].
    pose proof (within_spec _ sc a D Ha) as Ea. pose proof (within_spec _ sc b D Hb) as Eb.
    rewrite Ea in Eb. injection Eb as E. contradiction. }
  assert (T : forall needs x, exists r, target strict needs src q (items s) x = Unusable r).
  { intros needs x.
    destruct (target strict needs src q (items s) x) as [i|r] eqn:Tg; [|exists r; reflexivity].
    destruct (target_private needs src q (items s) x i Tg) as [_ D]. rewrite W in D. discriminate. }
  unfold apply_op.
  destruct o as [k sc bd n ev | x ev | x n ev | xs k sc bd n ev | x]; unfold plan_op.
  - destruct (cite strict q ev) as [es|r]; [|exists r; reflexivity].
    simpl. rewrite W. exists Wider_than_question. reflexivity.
  - destruct (T true x) as [r E]. rewrite E. exists r. reflexivity.
  - destruct (T true x) as [r E]. rewrite E. exists r. reflexivity.
  - destruct (gather strict src q (items s) xs) as [found|r]; [|exists r; reflexivity].
    destruct (cite strict q ev) as [es|r]; [|exists r; reflexivity].
    simpl. rewrite W. exists Wider_than_question. reflexivity.
  - destruct (T false x) as [r E]. rewrite E. exists r. reflexivity.
Qed.

(** * Theorems: what a turn receives *)

Lemma core_item_in_core :
  forall src c x, core_item src c x = true ->
    in_core Keeper_wide x = true
    \/ exists a, heard_by c = Alone_with a /\ in_core (Actor a) x = true.
Proof.
  intros src c x Hx. unfold core_item, in_effect in Hx.
  apply andb_true_iff in Hx. destruct Hx as [Hx Hadm].
  apply andb_true_iff in Hx. destruct Hx as [Hx Hst].
  apply andb_true_iff in Hx. destruct Hx as [Hx Hck].
  apply andb_true_iff in Hx. destruct Hx as [Hact _].
  unfold in_core. rewrite Hact, Hck, Hst. simpl.
  destruct (kscope x) as [|b].
  - left. reflexivity.
  - right. simpl in Hadm. destruct (heard_by c) as [|a]; [discriminate|].
    exists a. split; [reflexivity | exact Hadm].
Qed.

Lemma core_other_disjoint :
  forall src c x, core_item src c x = true -> other_item src c x = false.
Proof.
  intros src c x H. unfold core_item in H. unfold other_item.
  destruct (in_effect src x); destruct (core_kind (kkind x)); destruct (standing (kbind x));
    destruct (admits c (kscope x)); simpl in *; congruence.
Qed.

Lemma other_in :
  forall src c s ranked room y,
    In y (take_bytes room
            (filter (fun x => other_item src c x && bound_here c x) (items s)
             ++ filter (fun x => other_item src c x && negb (bound_here c x))
                  (lookup ranked (items s)))) ->
    In y (items s) /\ other_item src c y = true.
Proof.
  intros src c s ranked room y H. apply take_bytes_sub in H.
  apply in_app_or in H. destruct H as [H|H].
  - apply filter_In in H. destruct H as [Hy P].
    apply andb_true_iff in P. destruct P as [P _]. exact (conj Hy P).
  - apply filter_In in H. destruct H as [Hy P].
    apply andb_true_iff in P. destruct P as [P _]. exact (conj (lookup_sub _ _ _ Hy) P).
Qed.

Theorem recall_admits :
  forall src c s ranked room x,
    In x (recall src c s ranked room) ->
    In x (items s) /\ in_effect src x = true /\ admits c (kscope x) = true.
Proof.
  intros src c s ranked room x H. unfold recall in H.
  apply in_app_or in H. destruct H as [H|H].
  - apply filter_In in H. destruct H as [Hi Hc]. unfold core_item in Hc.
    apply andb_true_iff in Hc. destruct Hc as [Hc Ha].
    apply andb_true_iff in Hc. destruct Hc as [Hc _].
    apply andb_true_iff in Hc. destruct Hc as [He _].
    exact (conj Hi (conj He Ha)).
  - apply other_in in H. destruct H as [Hi Hc]. unfold other_item in Hc.
    apply andb_true_iff in Hc. destruct Hc as [Hc _].
    apply andb_true_iff in Hc. destruct Hc as [He Ha].
    exact (conj Hi (conj He Ha)).
Qed.

(** An item scoped to one actor reaches only a turn that actor alone hears. *)
Theorem actor_items_stay_private :
  forall src c s ranked room x a,
    In x (recall src c s ranked room) -> kscope x = Actor a -> heard_by c = Alone_with a.
Proof.
  intros src c s ranked room x a H Hs.
  destruct (recall_admits src c s ranked room x H) as [_ [_ Ha]].
  rewrite Hs in Ha. simpl in Ha. destruct (heard_by c) as [|b]; [discriminate|].
  apply Nat.eqb_eq in Ha. subst b. reflexivity.
Qed.

(** Every core item the turn may receive is received whole, whatever the
    search engine returned and however little room is left. *)
Theorem recall_core :
  forall src c s ranked room x,
    In x (items s) -> core_item src c x = true -> In x (recall src c s ranked room).
Proof.
  intros src c s ranked room x Hi Hc. unfold recall.
  apply in_or_app. left. apply filter_In. split; assumption.
Qed.

Theorem core_bound :
  forall cap src c s, core_fits cap (items s) ->
    bytes (filter (core_item src c) (items s)) <= cap Keeper_wide + hearer_cap cap c.
Proof.
  intros cap src c s Hcap.
  pose proof (Hcap Keeper_wide) as Hk. unfold bucket in Hk.
  unfold hearer_cap. destruct (heard_by c) as [|a] eqn:W.
  - assert (bytes (filter (core_item src c) (items s))
              <= bytes (filter (in_core Keeper_wide) (items s))
                 + bytes (filter (fun _ => false) (items s))).
    { apply bytes_filter_split. intros x _ Hx.
      destruct (core_item_in_core src c x Hx) as [E|[b [Wb E]]]; [left; exact E|].
      rewrite W in Wb. discriminate. }
    rewrite bytes_filter_none in H. lia.
  - pose proof (Hcap (Actor a)) as Ha. unfold bucket in Ha.
    assert (bytes (filter (core_item src c) (items s))
              <= bytes (filter (in_core Keeper_wide) (items s))
                 + bytes (filter (in_core (Actor a)) (items s))).
    { apply bytes_filter_split. intros x _ Hx.
      destruct (core_item_in_core src c x Hx) as [E|[b [Wb E]]]; [left; exact E|].
      rewrite W in Wb. injection Wb as Wb. subst b. right. exact E. }
    lia.
Qed.

(** What a turn receives is bounded by the core capacities and the room
    given to it, however many items the store holds. *)
Theorem recall_bounded :
  forall cap src c s ranked room, core_fits cap (items s) ->
    bytes (recall src c s ranked room) <= cap Keeper_wide + hearer_cap cap c + room.
Proof.
  intros cap src c s ranked room H. unfold recall. rewrite bytes_app.
  pose proof (core_bound cap src c s H).
  pose proof (take_bytes_bound room
                (filter (fun x => other_item src c x && bound_here c x) (items s)
                 ++ filter (fun x => other_item src c x && negb (bound_here c x))
                      (lookup ranked (items s)))).
  lia.
Qed.

(** A turn never receives the same item twice, whatever ids the search
    engine repeats. *)
Theorem recall_no_repeat :
  forall src c s ranked room, inv s -> NoDup (map kid (recall src c s ranked room)).
Proof.
  intros src c s ranked room [_ [Hnd _]]. unfold recall.
  apply nodup_map_app.
  - apply nodup_map_filter. exact Hnd.
  - apply nodup_map_take. apply nodup_map_app.
    + apply nodup_map_filter. exact Hnd.
    + apply nodup_map_filter. apply nodup_lookup.
    + intros x y Hx Hy Hk. apply filter_In in Hx. apply filter_In in Hy.
      destruct Hx as [Hx Bx]. destruct Hy as [Hy By].
      apply lookup_sub in Hy.
      assert (x = y) by (apply (nodup_kid_unique (items s)); assumption). subst y.
      apply andb_true_iff in Bx. apply andb_true_iff in By.
      destruct Bx as [_ Bx]. destruct By as [_ By]. rewrite Bx in By. discriminate.
  - intros x y Hx Hy Hk. apply filter_In in Hx. destruct Hx as [Hx Cx].
    apply other_in in Hy. destruct Hy as [Hy Oy].
    assert (x = y) by (apply (nodup_kid_unique (items s)); assumption). subst y.
    rewrite (core_other_disjoint src c x Cx) in Oy. discriminate.
Qed.

Theorem recall_skips_ended :
  forall src c s ranked room x o,
    kbind x = Until_ends o -> src o = Ended -> ~ In x (recall src c s ranked room).
Proof.
  intros src c s ranked room x o Hb Ho H.
  destruct (recall_admits src c s ranked room x H) as [_ [He _]].
  unfold in_effect, source_live in He. rewrite Hb in He. simpl in He.
  rewrite Ho in He. rewrite andb_false_r in He. discriminate.
Qed.

(** A Goal that reopens brings its knowledge back with no write: the same
    store, read while the source is ended and again once it is open. *)
Theorem reopen_restores :
  forall src1 src2 c s ranked room x o,
    In x (items s) -> is_active x = true -> kbind x = Until_ends o ->
    src1 o = Ended -> src2 o = Open -> In o (works c) -> admits c (kscope x) = true ->
    bytes (filter (fun y => other_item src2 c y && bound_here c y) (items s)) <= room ->
    ~ In x (recall src1 c s ranked room) /\ In x (recall src2 c s ranked room).
Proof.
  intros src1 src2 c s ranked room x o Hi Ha Hb H1 H2 Hw Hadm Hroom.
  split; [exact (recall_skips_ended src1 c s ranked room x o Hb H1)|].
  unfold recall. apply in_or_app. right.
  rewrite take_bytes_prefix by exact Hroom.
  apply in_or_app. left. apply filter_In. split; [exact Hi|].
  apply andb_true_iff. split.
  - unfold other_item, in_effect, source_live. rewrite Ha, Hb, H2, Hadm. simpl.
    destruct (core_kind (kkind x)); reflexivity.
  - unfold bound_here. rewrite Hb. apply existsb_exists.
    exists o. split; [exact Hw | apply Nat.eqb_refl].
Qed.

(** An item a turn does not concern: outside the core it may receive, not
    bound to its works, and not returned by the search engine. *)
Definition unrelated (src : nat -> source_state) (c : context) (ranked : list nat) (y : item)
  : Prop :=
  core_item src c y = false /\ bound_here c y = false /\ ~ In (kid y) ranked.

(** Adding items a turn does not concern changes nothing the turn receives,
    however many are added. *)
Theorem recall_ignores_unrelated :
  forall src c s s' extra ranked room,
    items s' = items s ++ extra -> (forall y, In y extra -> unrelated src c ranked y) ->
    recall src c s' ranked room = recall src c s ranked room.
Proof.
  intros src c s s' extra ranked room Hs H. unfold recall. rewrite Hs.
  rewrite !filter_app.
  rewrite (filter_none (core_item src c) extra)
    by (intros y Hy; exact (proj1 (H y Hy))).
  rewrite (filter_none (fun x => other_item src c x && bound_here c x) extra)
    by (intros y Hy; cbv beta; rewrite (proj1 (proj2 (H y Hy))); apply andb_false_r).
  rewrite lookup_app by (intros y Hy; exact (proj2 (proj2 (H y Hy)))).
  rewrite !app_nil_r. reflexivity.
Qed.
(** * What one person said alone stays out of other turns *)

(** [outside a x]: [x] is not scoped to [a]. *)
Definition outside (a : nat) (x : item) : bool := negb (scope_eqb (kscope x) (Actor a)).

Lemma outside_actor : forall a i, kscope i = Actor a -> outside a i = false.
Proof. intros a i H. unfold outside. rewrite H. simpl. rewrite Nat.eqb_refl. reflexivity. Qed.

Lemma filter_new : forall a i, kscope i = Actor a -> filter (outside a) [i] = [].
Proof. intros a i H. cbn [filter]. rewrite (outside_actor a i H). reflexivity. Qed.

Lemma filter_update : forall a xs f l,
  (forall i, kscope (f i) = kscope i) ->
  (forall i, In i l -> existsb (Nat.eqb (kid i)) xs = true -> kscope i = Actor a) ->
  filter (outside a) (update_ids xs f l) = filter (outside a) l.
Proof.
  intros a xs f l Hf H. unfold update_ids. induction l as [|x r IH]; [reflexivity|].
  assert (IH' : filter (outside a)
                  (map (fun i => if existsb (Nat.eqb (kid i)) xs then f i else i) r)
                = filter (outside a) r)
    by (apply IH; intros i Hi; apply H; right; exact Hi).
  cbn [map filter].
  destruct (existsb (Nat.eqb (kid x)) xs) eqn:E.
  - assert (S : kscope x = Actor a) by (apply H; [left; reflexivity | exact E]).
    assert (S' : kscope (f x) = Actor a) by (rewrite Hf; exact S).
    rewrite (outside_actor a x S), (outside_actor a (f x) S'). exact IH'.
  - destruct (outside a x); [f_equal|]; exact IH'.
Qed.

Lemma step_outside : forall cap src q s o s' e a,
  inv s -> In e (units q) -> private_to e = Some a ->
  apply_op strict cap src q s o = Committed s' ->
  filter (outside a) (items s') = filter (outside a) (items s).
Proof.
  intros cap src q s o s' e a [_ [Hnd _]] He Hp A.
  destruct (committed_plan strict cap src q s o s' A) as [fresh [P _]].
  assert (W : forall sc, within (domain q (items s)) sc = true -> sc = Actor a)
    by (intros sc D; exact (within_spec _ sc a D (private_unit_in_domain q (items s) e a He Hp))).
  assert (T : forall needs x t, target strict needs src q (items s) x = Found t ->
            forall i, In i (items s) -> existsb (Nat.eqb (kid i)) [x] = true -> kscope i = Actor a).
  { intros needs x t Tg i Hi E. apply single_named in E.
    destruct (target_private needs src q (items s) x t Tg) as [F D].
    apply find_item_some in F. destruct F as [Ht Hk].
    assert (i = t) by (apply (same_id (items s) i t x); assumption). subst t. apply W. exact D. }
  destruct o as [k sc b n ev | x ev | x n ev | xs k sc b n ev | x]; unfold plan_op in P.
  - destruct (cite strict q ev) as [es|r]; [|discriminate].
    destruct (within (domain q (items s)) sc) eqn:D; simpl in P; [|discriminate].
    destruct (binding_closed src b); simpl in P; [discriminate|].
    injection P as Hf Hl. rewrite <- Hl. rewrite filter_app.
    rewrite (filter_new a (mk_item (next_id s) k sc b n es Active) (W sc D)).
    apply app_nil_r.
  - destruct (target strict true src q (items s) x) as [t|r] eqn:Tg; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. rewrite <- Hl.
    apply filter_update; [intro i; reflexivity|]. exact (T true x t Tg).
  - destruct (target strict true src q (items s) x) as [t|r] eqn:Tg; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    simpl in P. injection P as Hf Hl. rewrite <- Hl.
    apply filter_update; [intro i; reflexivity|]. exact (T true x t Tg).
  - destruct (gather strict src q (items s) xs) as [found|r] eqn:G; [|discriminate].
    destruct (cite strict q ev) as [es|r]; [|discriminate].
    destruct (within (domain q (items s)) sc) eqn:D; simpl in P; [|discriminate].
    destruct (binding_closed src b); simpl in P; [discriminate|].
    injection P as Hf Hl. rewrite <- Hl. rewrite filter_app.
    rewrite (filter_new a (mk_item (next_id s) k sc b n (concat (map kevidence found) ++ es) Active) (W sc D)).
    rewrite app_nil_r. apply filter_update; [intro i; reflexivity|].
    intros i Hi E. apply existsb_exists in E. destruct E as [y [Hy Hyi]]. apply Nat.eqb_eq in Hyi.
    destruct (gather_covers src q (items s) xs found G y Hy) as [_ [t [Ht Hkt]]].
    destruct (gather_private src q (items s) xs found G t Ht) as [_ [Ft Dt]].
    apply find_item_some in Ft. destruct Ft as [Htl _].
    assert (i = t) by exact (same_id (items s) i t y Hnd Hi Htl Hyi Hkt). subst t.
    apply W. exact Dt.
  - destruct (target strict false src q (items s) x) as [t|r] eqn:Tg; [|discriminate].
    simpl in P. injection P as Hf Hl. rewrite <- Hl.
    apply filter_update; [intro i; reflexivity|]. exact (T false x t Tg).
Qed.

Lemma run_outside : forall cap src q ops n s e a,
  inv s -> In e (units q) -> private_to e = Some a ->
  filter (outside a) (items (fst (run strict cap src q n s ops))) = filter (outside a) (items s).
Proof.
  intros cap src q ops. induction ops as [|o rest IH]; intros n s e a H He Hp; simpl.
  - reflexivity.
  - destruct (apply_op strict cap src q s o) as [s1|why] eqn:A.
    + rewrite (IH (S n) s1 e a (apply_preserves cap src q s o s1 H A) He Hp).
      exact (step_outside cap src q s o s1 e a H He Hp A).
    + destruct (run strict cap src q (S n) s rest) as [s2 whys] eqn:R. simpl.
      specialize (IH (S n) s e a H He Hp). rewrite R in IH. exact IH.
Qed.

Lemma answer_outside : forall cap src q s ops s' whys e a,
  inv s -> In e (units q) -> private_to e = Some a ->
  commit_answer cap src q s ops = (s', whys) ->
  filter (outside a) (items s') = filter (outside a) (items s).
Proof.
  intros cap src q s ops s' whys e a H He Hp C. unfold commit_answer in C.
  pose proof (run_outside cap src q ops 0 s e a H He Hp) as R.
  destruct (run strict cap src q 0 s ops) as [s1 w] eqn:E. simpl in R.
  destruct w as [|r rest]; injection C as Hs Hw; subst s'; [exact R | reflexivity].
Qed.

Lemma filter_outside : forall a (p : item -> bool) l,
  (forall y, p y = true -> outside a y = true) -> filter p l = filter p (filter (outside a) l).
Proof.
  intros a p l H. induction l as [|x r IH]; [reflexivity|].
  cbn [filter]. destruct (outside a x) eqn:O.
  - cbn [filter]. destruct (p x); [f_equal|]; exact IH.
  - destruct (p x) eqn:P; [rewrite (H x P) in O; discriminate|]. exact IH.
Qed.

Lemma find_item_unique : forall l x i, NoDup (map kid l) -> In i l -> kid i = x -> find_item x l = Some i.
Proof.
  intros l x i Hnd Hi Hk. destruct (find_item x l) as [j|] eqn:F.
  - apply find_item_some in F. destruct F as [Hj Hjk]. f_equal. apply (same_id l j i x); assumption.
  - exfalso. unfold find_item in F. pose proof (find_none _ _ F i Hi) as N. cbv beta in N.
    rewrite Hk, Nat.eqb_refl in N. discriminate.
Qed.

Lemma find_item_none_all : forall l x, find_item x l = None -> forall y, In y l -> kid y <> x.
Proof.
  intros l x F y Hy E. unfold find_item in F. pose proof (find_none _ _ F y Hy) as N. cbv beta in N.
  rewrite E, Nat.eqb_refl in N. discriminate.
Qed.

Lemma pick_eq : forall a (p : item -> bool) l x, NoDup (map kid l) ->
  (forall y, p y = true -> outside a y = true) ->
  filter p (match find_item x l with Some i => [i] | None => [] end)
  = filter p (match find_item x (filter (outside a) l) with Some i => [i] | None => [] end).
Proof.
  intros a p l x Hnd H. destruct (find_item x l) as [i|] eqn:F.
  - apply find_item_some in F. destruct F as [Hi Hk].
    destruct (outside a i) eqn:O.
    + rewrite (find_item_unique (filter (outside a) l) x i); [reflexivity| |apply filter_In; split; assumption|exact Hk].
      apply nodup_map_filter. exact Hnd.
    + assert (Pi : p i = false) by (destruct (p i) eqn:E; [rewrite (H i E) in O; discriminate | reflexivity]).
      cbn [filter]. rewrite Pi.
      destruct (find_item x (filter (outside a) l)) as [j|] eqn:G; [|reflexivity].
      apply find_item_some in G. destruct G as [Hj Hjk]. apply filter_In in Hj. destruct Hj as [Hj Oj].
      assert (j = i) by (apply (same_id l j i x); assumption). subst j. rewrite O in Oj. discriminate.
  - destruct (find_item x (filter (outside a) l)) as [j|] eqn:G; [|reflexivity].
    apply find_item_some in G. destruct G as [Hj Hjk]. apply filter_In in Hj. destruct Hj as [Hj _].
    exfalso. exact (find_item_none_all l x F j Hj Hjk).
Qed.

Lemma lookup_outside : forall a (p : item -> bool) ranked l, NoDup (map kid l) ->
  (forall y, p y = true -> outside a y = true) ->
  filter p (lookup ranked l) = filter p (lookup ranked (filter (outside a) l)).
Proof.
  intros a p ranked l Hnd H. unfold lookup. generalize (first_seen [] ranked) as xs.
  induction xs as [|x r IH]; [reflexivity|]. cbn [flat_map]. rewrite !filter_app, IH.
  f_equal. apply pick_eq; assumption.
Qed.

(** An answer to a question that holds one unit private to [a] changes
    nothing that any turn not heard by [a] alone receives. *)
Theorem answer_noninterference :
  forall cap src q s ops s' whys e a c ranked room,
    inv s -> In e (units q) -> private_to e = Some a ->
    commit_answer cap src q s ops = (s', whys) ->
    (forall x, admits c (kscope x) = true -> outside a x = true) ->
    recall src c s' ranked room = recall src c s ranked room.
Proof.
  intros cap src q s ops s' whys e a c ranked room H He Hp C Hc.
  assert (I' : inv s') by (pose proof (answer_preserves cap src q s ops H) as P; rewrite C in P; exact P).
  pose proof (answer_outside cap src q s ops s' whys e a H He Hp C) as F.
  destruct H as [_ [Hnd _]]. destruct I' as [_ [Hnd' _]].
  assert (Pc : forall y, core_item src c y = true -> outside a y = true).
  { intros y Y. apply Hc. unfold core_item in Y. apply andb_true_iff in Y. exact (proj2 Y). }
  assert (Pb : forall y, (other_item src c y && bound_here c y) = true -> outside a y = true).
  { intros y Y. apply Hc. apply andb_true_iff in Y. destruct Y as [Y _]. unfold other_item in Y.
    apply andb_true_iff in Y. destruct Y as [Y _]. apply andb_true_iff in Y. exact (proj2 Y). }
  assert (Pn : forall y, (other_item src c y && negb (bound_here c y)) = true -> outside a y = true).
  { intros y Y. apply Hc. apply andb_true_iff in Y. destruct Y as [Y _]. unfold other_item in Y.
    apply andb_true_iff in Y. destruct Y as [Y _]. apply andb_true_iff in Y. exact (proj2 Y). }
  unfold recall.
  rewrite (filter_outside a (core_item src c) (items s') Pc).
  rewrite (filter_outside a (core_item src c) (items s) Pc).
  rewrite (filter_outside a (fun x => other_item src c x && bound_here c x) (items s') Pb).
  rewrite (filter_outside a (fun x => other_item src c x && bound_here c x) (items s) Pb).
  rewrite (lookup_outside a (fun x => other_item src c x && negb (bound_here c x)) ranked (items s') Hnd' Pn).
  rewrite (lookup_outside a (fun x => other_item src c x && negb (bound_here c x)) ranked (items s) Hnd Pn).
  rewrite F. reflexivity.
Qed.

(** A turn that is shared, or heard by someone other than [a] alone,
    receives the same items before and after such an answer. *)
Theorem shared_turn_unchanged :
  forall cap src q s ops s' whys e a c ranked room,
    inv s -> In e (units q) -> private_to e = Some a ->
    commit_answer cap src q s ops = (s', whys) ->
    (heard_by c = Shared \/ exists b, heard_by c = Alone_with b /\ b <> a) ->
    recall src c s' ranked room = recall src c s ranked room.
Proof.
  intros cap src q s ops s' whys e a c ranked room H He Hp C Hw.
  apply (answer_noninterference cap src q s ops s' whys e a c ranked room H He Hp C).
  intros x Ad. unfold outside. unfold admits in Ad.
  destruct (kscope x) as [|z]; [reflexivity|].
  destruct Hw as [Hw|[b [Hw Hb]]]; rewrite Hw in Ad; [discriminate|].
  apply Nat.eqb_eq in Ad. subst z. simpl. apply negb_true_iff. apply Nat.eqb_neq. exact Hb.
Qed.

(** * What one answer needs to read *)

(** The items of [l] whose ids [gone] does not hold. *)
Definition rest (gone : nat -> bool) (l : list item) : list item :=
  filter (fun i => negb (gone (kid i))) l.

Definition leave_out (gone : nat -> bool) (s : store) : store :=
  mk_store (next_id s) (answers s) (read_to s) (rest gone (items s)).

(** An id may be left out when the question does not show it, no new item
    can take it, and its item is in no core. *)
Definition may_leave_out (q : question) (s : store) (gone : nat -> bool) : Prop :=
  (forall x, In x (shown q) -> gone x = false) /\
  (forall x, next_id s <= x -> gone x = false) /\
  (forall i, In i (items s) -> gone (kid i) = true -> forall sc, in_core sc i = false).

Lemma find_rest : forall gone x l, gone x = false -> find_item x (rest gone l) = find_item x l.
Proof.
  intros gone x l H. unfold find_item, rest. induction l as [|y r IH]; [reflexivity|].
  cbn [filter find]. destruct (gone (kid y)) eqn:G; cbn [negb].
  - destruct (Nat.eqb (kid y) x) eqn:E; [|exact IH].
    apply Nat.eqb_eq in E. subst x. rewrite G in H. discriminate.
  - cbn [find]. destruct (Nat.eqb (kid y) x); [reflexivity | exact IH].
Qed.

Lemma domain_rest : forall gone q l,
  (forall x, In x (shown q) -> gone x = false) -> domain q (rest gone l) = domain q l.
Proof.
  intros gone q l. unfold domain. generalize (shown q) as xs. intros xs H. f_equal.
  induction xs as [|x r IH]; [reflexivity|]. cbn [flat_map].
  rewrite (find_rest gone x l) by (apply H; left; reflexivity).
  rewrite IH by (intros y Hy; apply H; right; exact Hy). reflexivity.
Qed.

Lemma target_rest : forall gone needs src q l x,
  (forall y, In y (shown q) -> gone y = false) ->
  target strict needs src q (rest gone l) x = target strict needs src q l x.
Proof.
  intros gone needs src q l x H. unfold target.
  destruct (g_shown strict && negb (existsb (Nat.eqb x) (shown q))) eqn:E; [reflexivity|].
  simpl in E. apply negb_false_iff in E. apply existsb_exists in E.
  destruct E as [y [Hy Hxy]]. apply Nat.eqb_eq in Hxy. subst y.
  rewrite (find_rest gone x l (H x Hy)), (domain_rest gone q l H). reflexivity.
Qed.

Lemma gather_rest : forall gone src q l xs,
  (forall y, In y (shown q) -> gone y = false) ->
  gather strict src q (rest gone l) xs = gather strict src q l xs.
Proof.
  intros gone src q l xs H. induction xs as [|x r IH]; [reflexivity|].
  cbn [gather]. rewrite (target_rest gone true src q l x H), IH. reflexivity.
Qed.

Lemma rest_update : forall gone xs f l, (forall i, kid (f i) = kid i) ->
  rest gone (update_ids xs f l) = update_ids xs f (rest gone l).
Proof.
  intros gone xs f l Hf. unfold rest, update_ids. induction l as [|x r IH]; [reflexivity|].
  cbn [map filter].
  replace (kid (if existsb (Nat.eqb (kid x)) xs then f x else x)) with (kid x)
    by (destruct (existsb (Nat.eqb (kid x)) xs); [rewrite Hf|]; reflexivity).
  destruct (gone (kid x)); cbn [negb]; [exact IH|]. cbn [map]. f_equal. exact IH.
Qed.

Lemma rest_new : forall gone l i, gone (kid i) = false -> rest gone (l ++ [i]) = rest gone l ++ [i].
Proof.
  intros gone l i H. unfold rest. rewrite filter_app. cbn [filter]. rewrite H. reflexivity.
Qed.

Lemma bucket_rest : forall gone sc l,
  (forall i, In i l -> gone (kid i) = true -> in_core sc i = false) ->
  bucket sc (rest gone l) = bucket sc l.
Proof.
  intros gone sc l. unfold bucket, rest. induction l as [|x r IH]; intro H; [reflexivity|].
  assert (IH' : bytes (filter (in_core sc) (filter (fun i => negb (gone (kid i))) r))
                = bytes (filter (in_core sc) r))
    by (apply IH; intros i Hi; apply H; right; exact Hi).
  cbn [filter]. destruct (gone (kid x)) eqn:G; cbn [negb].
  - rewrite (H x (or_introl eq_refl) G). exact IH'.
  - cbn [filter]. destruct (in_core sc x); [|exact IH']. cbn [bytes]. rewrite IH'. reflexivity.
Qed.

Lemma grows_rest : forall cap gone before after,
  (forall i, In i before -> gone (kid i) = true -> forall sc, in_core sc i = false) ->
  (forall i, In i after -> gone (kid i) = true -> forall sc, in_core sc i = false) ->
  grows_past cap (rest gone before) (rest gone after) = grows_past cap before after.
Proof.
  intros cap gone before after Hb Ha.
  assert (B : forall sc, bucket sc (rest gone before) = bucket sc before)
    by (intro sc; apply bucket_rest; intros i Hi G; exact (Hb i Hi G sc)).
  assert (A : forall sc, bucket sc (rest gone after) = bucket sc after)
    by (intro sc; apply bucket_rest; intros i Hi G; exact (Ha i Hi G sc)).
  assert (N : forall x y, (forall sc, bucket sc y <= Nat.max (cap sc) (bucket sc x)) ->
                grows_past cap x y = false).
  { intros x y H. unfold grows_past. apply negb_false_iff. apply forallb_forall.
    intros i _. apply Nat.leb_le. apply H. }
  destruct (grows_past cap before after) eqn:G.
  - destruct (grows_past cap (rest gone before) (rest gone after)) eqn:R; [reflexivity|].
    rewrite <- G. symmetry. apply N. intro sc. rewrite <- A, <- B.
    exact (grows_spec cap _ _ R sc).
  - apply N. intro sc. rewrite A, B. exact (grows_spec cap _ _ G sc).
Qed.

Lemma gone_update : forall gone xs f l,
  (forall i, kid (f i) = kid i) -> (forall x, In x xs -> gone x = false) ->
  filter (fun i => gone (kid i)) (update_ids xs f l) = filter (fun i => gone (kid i)) l.
Proof.
  intros gone xs f l Hf H. unfold update_ids. induction l as [|x r IH]; [reflexivity|].
  cbn [map filter]. destruct (existsb (Nat.eqb (kid x)) xs) eqn:E.
  - apply existsb_exists in E. destruct E as [y [Hy Hxy]]. apply Nat.eqb_eq in Hxy. subst y.
    rewrite Hf, (H (kid x) Hy). exact IH.
  - destruct (gone (kid x)); [f_equal|]; exact IH.
Qed.

Lemma gone_new : forall gone l i, gone (kid i) = false ->
  filter (fun j => gone (kid j)) (l ++ [i]) = filter (fun j => gone (kid j)) l.
Proof.
  intros gone l i H. rewrite filter_app. cbn [filter]. rewrite H. apply app_nil_r.
Qed.

(** A plan made from the rest of the items is the rest of the plan, and no
    plan touches an item left out. *)
Lemma plan_rest : forall gone src q s o, may_leave_out q s gone ->
  match plan_op strict src q s o with
  | Write fresh l =>
    plan_op strict src q (leave_out gone s) o = Write fresh (rest gone l) /\
    filter (fun i => gone (kid i)) l = filter (fun i => gone (kid i)) (items s)
  | Refuse r => plan_op strict src q (leave_out gone s) o = Refuse r
  end.
Proof.
  intros gone src q s o [Hs [Hn _]].
  assert (New : gone (next_id s) = false) by (apply Hn; lia).
  destruct o as [k sc b n ev | x ev | x n ev | xs k sc b n ev | x];
    unfold plan_op, leave_out; cbn [items next_id answers].
  - destruct (cite strict q ev) as [es|r]; [|reflexivity].
    rewrite (domain_rest gone q (items s) Hs).
    destruct (g_privacy strict && negb (within (domain q (items s)) sc)); [reflexivity|].
    destruct (if g_source strict then binding_closed src b else None); [reflexivity|].
    split; [rewrite rest_new by exact New; reflexivity | apply gone_new; exact New].
  - rewrite (target_rest gone true src q (items s) x Hs).
    destruct (target strict true src q (items s) x) as [i|r] eqn:T; [|reflexivity].
    destruct (cite strict q ev) as [es|r]; [|reflexivity].
    apply target_found in T. destruct T as [Hx _].
    split; [rewrite rest_update by (intro; reflexivity); reflexivity|].
    apply gone_update; [intro; reflexivity|]. intros y [Hy|[]]. subst y. exact (Hs x Hx).
  - rewrite (target_rest gone true src q (items s) x Hs).
    destruct (target strict true src q (items s) x) as [i|r] eqn:T; [|reflexivity].
    destruct (cite strict q ev) as [es|r]; [|reflexivity].
    apply target_found in T. destruct T as [Hx _].
    split; [rewrite rest_update by (intro; reflexivity); reflexivity|].
    apply gone_update; [intro; reflexivity|]. intros y [Hy|[]]. subst y. exact (Hs x Hx).
  - rewrite (gather_rest gone src q (items s) xs Hs).
    destruct (gather strict src q (items s) xs) as [found|r] eqn:G; [|reflexivity].
    destruct (cite strict q ev) as [es|r]; [|reflexivity].
    rewrite (domain_rest gone q (items s) Hs).
    destruct (g_privacy strict && negb (within (domain q (items s)) sc)); [reflexivity|].
    destruct (if g_source strict then binding_closed src b else None); [reflexivity|].
    split.
    + rewrite rest_new by exact New. rewrite rest_update by (intro; reflexivity). reflexivity.
    + rewrite gone_new by exact New. apply gone_update; [intro; reflexivity|].
      intros y Hy. apply Hs. exact (proj1 (gather_covers src q (items s) xs found G y Hy)).
  - rewrite (target_rest gone false src q (items s) x Hs).
    destruct (target strict false src q (items s) x) as [i|r] eqn:T; [|reflexivity].
    apply target_found in T. destruct T as [Hx _].
    split; [rewrite rest_update by (intro; reflexivity); reflexivity|].
    apply gone_update; [intro; reflexivity|]. intros y [Hy|[]]. subst y. exact (Hs x Hx).
Qed.

Lemma step_rest : forall cap gone src q s o, may_leave_out q s gone ->
  match apply_op strict cap src q s o with
  | Committed s' =>
    apply_op strict cap src q (leave_out gone s) o = Committed (leave_out gone s') /\
    may_leave_out q s' gone /\
    filter (fun i => gone (kid i)) (items s') = filter (fun i => gone (kid i)) (items s)
  | Rejected r => apply_op strict cap src q (leave_out gone s) o = Rejected r
  end.
Proof.
  intros cap gone src q s o H. pose proof (plan_rest gone src q s o H) as P. unfold apply_op.
  destruct (plan_op strict src q s o) as [fresh l|r]; [|rewrite P; reflexivity].
  destruct P as [P L]. rewrite P. destruct H as [Hs [Hn Hc]].
  assert (Hl : forall i, In i l -> gone (kid i) = true -> forall sc, in_core sc i = false).
  { intros i Hi G. apply Hc; [|exact G].
    assert (F : In i (filter (fun j => gone (kid j)) l)) by (apply filter_In; split; assumption).
    rewrite L in F. apply filter_In in F. exact (proj1 F). }
  unfold settle, leave_out. cbn [items next_id answers read_to].
  rewrite (grows_rest cap gone (items s) l Hc Hl).
  destruct (g_capacity strict && grows_past cap (items s) l); [reflexivity|].
  split; [reflexivity|]. split; [|exact L]. split; [exact Hs|]. split; [|exact Hl].
  intros x Hx. apply Hn. cbn [next_id] in Hx. destruct fresh; lia.
Qed.

Lemma run_rest : forall cap gone src q ops n s, may_leave_out q s gone ->
  let (s', whys) := run strict cap src q n s ops in
  run strict cap src q n (leave_out gone s) ops = (leave_out gone s', whys) /\
  filter (fun i => gone (kid i)) (items s') = filter (fun i => gone (kid i)) (items s).
Proof.
  intros cap gone src q ops. induction ops as [|o rest' IH]; intros n s H; cbn [run].
  - split; reflexivity.
  - pose proof (step_rest cap gone src q s o H) as A.
    destruct (apply_op strict cap src q s o) as [s1|why].
    + destruct A as [A [H1 L]]. rewrite A. specialize (IH (S n) s1 H1).
      destruct (run strict cap src q (S n) s1 rest') as [s' whys]. destruct IH as [R F].
      split; [exact R | rewrite F; exact L].
    + rewrite A. specialize (IH (S n) s H).
      destruct (run strict cap src q (S n) s rest') as [s' whys]. destruct IH as [R F].
      rewrite R. split; [reflexivity | exact F].
Qed.

(** An item the question does not show, in no core. *)
Definition idle (q : question) (s : store) (x : nat) : bool :=
  negb (existsb (Nat.eqb x) (shown q)) &&
  match find_item x (items s) with
  | Some i => negb (is_active i && core_kind (kkind i) && standing (kbind i))
  | None => false
  end.

Lemma idle_may_be_left_out : forall q s, inv s -> may_leave_out q s (idle q s).
Proof.
  intros q s [Hb [Hnd _]]. unfold idle. split; [|split].
  - intros x Hx.
    assert (E : existsb (Nat.eqb x) (shown q) = true)
      by (apply existsb_exists; exists x; split; [exact Hx | apply Nat.eqb_refl]).
    rewrite E. reflexivity.
  - intros x Hx. rewrite find_item_none; [apply andb_false_r|].
    intros y Hy E. specialize (Hb y Hy). lia.
  - intros i Hi G sc. apply andb_true_iff in G. destruct G as [_ G].
    rewrite (find_item_unique (items s) (kid i) i Hnd Hi eq_refl) in G.
    apply negb_true_iff in G. unfold in_core. rewrite G. reflexivity.
Qed.

(** The durable store reads, for one answer, only what the question shows
    and the items of every core. The refusals are the same as for the whole
    store. When there are none, the items it read become what they become
    there, and the ones it left out are not changed there either. *)
Theorem answer_needs_part : forall cap src q s ops, inv s ->
  let (s', whys) := commit_answer cap src q s ops in
  commit_answer cap src q (leave_out (idle q s) s) ops = (leave_out (idle q s) s', whys) /\
  filter (fun i => idle q s (kid i)) (items s') = filter (fun i => idle q s (kid i)) (items s).
Proof.
  intros cap src q s ops H.
  pose proof (run_rest cap (idle q s) src q ops 0 s (idle_may_be_left_out q s H)) as R.
  unfold commit_answer. destruct (run strict cap src q 0 s ops) as [s' whys].
  destruct R as [R F]. rewrite R. destruct whys; split; try reflexivity. exact F.
Qed.

(** * Each guard is needed *)

Definition ex_cap (_ : scope) : nat := 1.
Definition ex_open (_ : nat) : source_state := Open.
Definition ex_ended (_ : nat) : source_state := Ended.
Definition ex_rule : item :=
  mk_item 0 Constraint Keeper_wide Standing 1 [mk_evidence 7 None] Active.
Definition ex_store : store := mk_store 1 1 0 [ex_rule].
(** Row 7 is public. *)
Definition ex_units : list evidence := [mk_evidence 7 None].
Definition ex_question : question := mk_question [0] ex_units 5.
(** The same question with row 9, which came from a conversation with
    actor 1 alone. *)
Definition ex_private_question : question :=
  mk_question [0] (ex_units ++ [mk_evidence 9 (Some 1)]) 5.

(** The empty answer always commits, so the model can move past any
    question by writing nothing. *)
Example empty_answer_commits :
  forall cap src q s,
    commit_answer cap src q s []
    = (mk_store (next_id s) (S (answers s)) (Nat.max (read_to s) (upto q)) (items s), []).
Proof. reflexivity. Qed.

(** Without the shown check, an operation changes an item the model never
    saw. *)
Example shown_guard_needed : ~ only_shown_change (mk_guards false true true true true true).
Proof.
  intro H.
  assert (C : In ex_rule
                (items (mk_store 1 1 0 [mk_item 0 Constraint Keeper_wide Standing 1
                                          [mk_evidence 7 None] (Retracted 1)]))).
  { apply (H ex_cap ex_open (mk_question [] ex_units 5) ex_store (Retract 0)).
    - apply valid_inv. reflexivity.
    - reflexivity.
    - left. reflexivity.
    - simpl. intros []. }
  vm_compute in C. destruct C as [C|[]]. discriminate C.
Qed.

(** Without the evidence check, the model cites a row the question never
    held, and the writer takes it as public. *)
Example evidence_guard_needed : ~ evidence_traced (mk_guards true false true true true true).
Proof.
  intro H.
  assert (C : In (mk_evidence 8 None) (units ex_question)
              \/ exists j, In j (items ex_store) /\ In (mk_evidence 8 None) (kevidence j)).
  { apply (H ex_cap ex_open ex_question ex_store (Create Lesson Keeper_wide Standing 1 [8])
             (mk_store 2 1 0 [ex_rule; mk_item 1 Lesson Keeper_wide Standing 1
                                         [mk_evidence 8 None] Active])
             (mk_item 1 Lesson Keeper_wide Standing 1 [mk_evidence 8 None] Active)).
    - reflexivity.
    - right. left. reflexivity.
    - intros [E|[]]. vm_compute in E. discriminate E.
    - left. reflexivity. }
  destruct C as [C|[j [Hj Hjs]]].
  - vm_compute in C. destruct C as [C|[]]. discriminate C.
  - simpl in Hj. destruct Hj as [Hj|[]]. subst j.
    vm_compute in Hjs. destruct Hjs as [Hjs|[]]. discriminate Hjs.
Qed.

(** Without the active check, a retracted item is retracted again in a
    later answer. *)
Example active_guard_needed : ~ final_items_stay (mk_guards true true false true true true).
Proof.
  intro H.
  assert (C : In (mk_item 0 Lesson Keeper_wide Standing 1 [mk_evidence 7 None] (Retracted 0))
                (items (mk_store 1 1 0 [mk_item 0 Lesson Keeper_wide Standing 1
                                          [mk_evidence 7 None] (Retracted 1)]))).
  { apply (H ex_cap ex_open ex_question
             (mk_store 1 1 0 [mk_item 0 Lesson Keeper_wide Standing 1
                                [mk_evidence 7 None] (Retracted 0)])
             (Retract 0)).
    - apply valid_inv. reflexivity.
    - reflexivity.
    - left. reflexivity.
    - reflexivity. }
  vm_compute in C. destruct C as [C|[]]. discriminate C.
Qed.

(** Without the source check, a new item is bound to a source that has
    already ended. *)
Example source_guard_needed : ~ writes_need_open (mk_guards true true true false true true).
Proof.
  intro H.
  assert (C : source_open ex_ended
                (kbind (mk_item 1 Lesson Keeper_wide (Until_ends 5) 1
                          [mk_evidence 7 None] Active)) = true).
  { apply (H ex_cap ex_ended ex_question ex_store
             (Create Lesson Keeper_wide (Until_ends 5) 1 [7])
             (mk_store 2 1 0 [ex_rule; mk_item 1 Lesson Keeper_wide (Until_ends 5) 1
                                         [mk_evidence 7 None] Active])).
    - apply valid_inv. reflexivity.
    - reflexivity.
    - right. left. reflexivity.
    - intros [E|[]]. vm_compute in E. discriminate E.
    - reflexivity. }
  vm_compute in C. discriminate C.
Qed.

(** Without the privacy check, a question that holds row 9 from actor 1
    writes an item every turn receives. The model cited only the public row
    7, yet what it wrote may repeat row 9. *)
Example privacy_guard_needed : ~ writes_within (mk_guards true true true true false true).
Proof.
  intro H.
  assert (C : within (domain ex_private_question (items ex_store))
                (kscope (mk_item 1 Lesson Keeper_wide Standing 1 [mk_evidence 7 None] Active))
              = true).
  { apply (H ex_cap ex_open ex_private_question ex_store (Create Lesson Keeper_wide Standing 1 [7])
             (mk_store 2 1 0 [ex_rule; mk_item 1 Lesson Keeper_wide Standing 1
                                         [mk_evidence 7 None] Active])).
    - apply valid_inv. reflexivity.
    - reflexivity.
    - right. left. reflexivity.
    - intros [E|[]]. vm_compute in E. discriminate E. }
  vm_compute in C. discriminate C.
Qed.

(** Without the capacity check, the core every turn receives grows past its
    capacity. *)
Example capacity_guard_needed :
  ~ core_never_grows_past (mk_guards true true true true true false).
Proof.
  intro H.
  assert (C : bucket Keeper_wide
                (items (mk_store 2 1 0 [ex_rule; mk_item 1 Constraint Keeper_wide Standing 1
                                                   [mk_evidence 7 None] Active]))
              <= Nat.max (ex_cap Keeper_wide) (bucket Keeper_wide (items ex_store))).
  { apply (H ex_cap ex_open ex_question ex_store (Create Constraint Keeper_wide Standing 1 [7])).
    reflexivity. }
  vm_compute in C. lia.
Qed.

(** Leaving out an item of a core as well lets an answer grow it past its
    capacity. *)
Example core_must_be_read :
  let q := mk_question [] ex_units 5 in
  let o := Create Preference Keeper_wide Standing 1 [7] in
  snd (commit_answer ex_cap ex_open q ex_store [o]) = [(0, Core_full)] /\
  snd (commit_answer ex_cap ex_open q (leave_out (Nat.eqb 0) ex_store) [o]) = [].
Proof. split; reflexivity. Qed.
