(** Pure Tool batch admission and resource-DAG planning. The OCaml adapter
    converts provider Tool_contract values to these closed types and executes
    the returned plan without changing its durable wave coordinates. *)

From Stdlib Require Import List Bool PeanoNat Lia.
Import ListNotations.

Inductive execution_mode : Type := Concurrent | Serial.

Record scoped_node (A R : Type) : Type := {
  local_index : nat;
  value : A;
  predecessors : list nat;
  batch_offset : nat;
  node_scopes : list R
}.

Arguments local_index {A R} _.
Arguments value {A R} _.
Arguments predecessors {A R} _.
Arguments batch_offset {A R} _.
Arguments node_scopes {A R} _.

Record scoped_group (A R : Type) : Type := {
  nodes : list (scoped_node A R);
  batch_sizes : list (nat * nat)
}.

Arguments nodes {A R} _.
Arguments batch_sizes {A R} _.

Inductive execution_batch (A R : Type) : Type :=
| Concurrent_batch (values : list A)
| Serial_batch (value : A)
| Scoped_batch (group : scoped_group A R).

Arguments Concurrent_batch {A R} _.
Arguments Serial_batch {A R} _.
Arguments Scoped_batch {A R} _.

Inductive plan (A R : Type) : Type :=
| Plan_admitted (batches : list (execution_batch A R))
| Rejected_terminal_mix (values : list A).

Arguments Plan_admitted {A R} _.
Arguments Rejected_terminal_mix {A R} _.

(** Keep the conflict function fully applied on the pairwise scan.
    Partial application in nested [existsb] would allocate predicate
    closures for every pair, even when the graph has no edges. *)
Fixpoint conflicts_with {R : Type}
    (conflict : R -> R -> bool) (occupied : R) (right : list R) : bool :=
  match right with
  | [] => false
  | head :: tail =>
      if conflict occupied head then true else conflicts_with conflict occupied tail
  end.

Fixpoint scopes_conflict {R : Type}
    (conflict : R -> R -> bool) (left right : list R) : bool :=
  match left with
  | [] => false
  | head :: tail =>
      if conflicts_with conflict head right then true else scopes_conflict conflict tail right
  end.

Theorem scopes_conflict_exact :
  forall R conflict (left right : list R),
    scopes_conflict conflict left right =
    existsb (fun occupied => existsb (conflict occupied) right) left.
Proof.
  intros R conflict left right.
  assert (H : forall x, conflicts_with conflict x right = existsb (conflict x) right).
  { intro x. induction right as [|head tail IH]; [reflexivity|].
    cbn [conflicts_with existsb]. rewrite IH. destruct (conflict x head); reflexivity. }
  induction left as [|head tail IH]; [reflexivity|].
  cbn [scopes_conflict existsb]. rewrite H, IH.
  destruct (existsb (conflict head) right); reflexivity.
Qed.

Definition predecessor_nodes {A R : Type}
    (conflict : R -> R -> bool) (scopes : list R)
    (prior : list (scoped_node A R)) : list (scoped_node A R) :=
  filter (fun node => scopes_conflict conflict (node_scopes node) scopes) prior.

Definition make_node {A R : Type}
    (conflict : R -> R -> bool) (index : nat) (current : A * list R)
    (prior : list (scoped_node A R)) : scoped_node A R :=
  let matches := predecessor_nodes conflict (snd current) prior in
  {| local_index := index
   ; value := fst current
   ; predecessors := map local_index matches
   ; batch_offset :=
       match matches with
       | [] => 0
       | _ :: _ => S (fold_left (fun offset node => Nat.max offset (batch_offset node)) matches 0)
       end
   ; node_scopes := snd current
  |}.

Fixpoint build_nodes_acc {A R : Type}
    (conflict : R -> R -> bool) (next : nat)
    (prior : list (scoped_node A R)) (calls : list (A * list R))
    : list (scoped_node A R) :=
  match calls with
  | [] => prior
  | current :: rest =>
      let node := make_node conflict next current prior in
      build_nodes_acc conflict (S next) (prior ++ [node]) rest
  end.

(** Keep the specification above in provider order. The extracted builder
    keeps the visited prefix newest first, so extending it never copies a
    prefix. One traversal accumulates both the ordered dependency indices
    and the next wave, without materializing a list of matching nodes. *)
Definition collect_edge {A R : Type} (conflict : R -> R -> bool) (scopes : list R)
    (acc : list nat * nat) (prior : scoped_node A R) : list nat * nat :=
  if scopes_conflict conflict (node_scopes prior) scopes
  then (local_index prior :: fst acc, Nat.max (S (batch_offset prior)) (snd acc))
  else acc.

(** Pass the two accumulators directly. The fold specification above
    builds a transient pair per edge when extracted literally. *)
Fixpoint collect_edges {A R : Type} (conflict : R -> R -> bool) (scopes : list R)
    (prior : list (scoped_node A R)) (edges : list nat) (wave : nat) :=
  match prior with
  | [] => (edges, wave)
  | x :: xs =>
      if scopes_conflict conflict (node_scopes x) scopes
      then collect_edges conflict scopes xs (local_index x :: edges)
             (Nat.max (S (batch_offset x)) wave)
      else collect_edges conflict scopes xs edges wave
  end.

Lemma collect_edges_fold :
  forall A R conflict scopes prior edges wave,
    @collect_edges A R conflict scopes prior edges wave =
    fold_left (collect_edge conflict scopes) prior (edges, wave).
Proof.
  intros A R conflict scopes prior. induction prior as [|x xs IH];
    intros edges wave; [reflexivity|].
  cbn [collect_edges fold_left]. unfold collect_edge.
  destruct (scopes_conflict conflict (node_scopes x) scopes); apply IH.
Qed.

Definition make_node_rev {A R : Type}
    (conflict : R -> R -> bool) (index : nat) (current : A * list R)
    (visited : list (scoped_node A R)) : scoped_node A R :=
  let '(edges, wave) :=
      collect_edges conflict (snd current) visited [] 0 in
  {| local_index := index; value := fst current; predecessors := edges;
     batch_offset := wave; node_scopes := snd current |}.

Fixpoint build_nodes_rev {A R : Type}
    (conflict : R -> R -> bool) (next : nat)
    (visited : list (scoped_node A R)) (calls : list (A * list R))
    : list (scoped_node A R) :=
  match calls with
  | [] => rev visited
  | current :: rest =>
      build_nodes_rev conflict (S next)
        (make_node_rev conflict next current visited :: visited) rest
  end.

Definition max_offset {A R : Type} (planned : list (scoped_node A R)) : nat :=
  fold_left (fun offset node => Nat.max offset (batch_offset node)) planned 0.

Definition count_offset {A R : Type} (offset : nat)
    (planned : list (scoped_node A R)) : nat :=
  length (filter (fun node => Nat.eqb (batch_offset node) offset) planned).

(** A digital search tree. Each branch stores one complete key. Only
    unequal keys need another routing bit. Starting at the low bit keeps
    consecutive wave numbers balanced. No ordering premise on the input. *)
Module Slots.
  Inductive t (X : Type) :=
  | Empty
  | Branch (slot : nat) (here : X) (odd even : t X).
  Arguments Empty {X}.
  Arguments Branch {X} _ _ _ _.

  Fixpoint get {X : Type} (default : X) (key depth : nat) (tree : t X) : X :=
    match tree with
    | Empty => default
    | Branch slot here odd even =>
        if Nat.eqb key slot then here
        else get default key (S depth) (if Nat.testbit key depth then odd else even)
    end.

  Fixpoint change {X : Type} (default : X) (key depth : nat)
      (f : X -> X) (tree : t X) : t X :=
    match tree with
    | Empty => Branch key (f default) Empty Empty
    | Branch slot here odd even =>
        if Nat.eqb key slot then Branch slot (f here) odd even
        else if Nat.testbit key depth
        then Branch slot here (change default key (S depth) f odd) even
        else Branch slot here odd (change default key (S depth) f even)
    end.

  Theorem get_change :
    forall X (default : X) tree key depth f query,
      get default query depth (change default key depth f tree) =
      if Nat.eqb query key then f (get default query depth tree)
      else get default query depth tree.
  Proof.
    intros X default tree. induction tree as [|slot here odd IHo even IHe];
      intros key depth f query; cbn [change get].
    - destruct (Nat.eqb query key), (Nat.testbit query depth); reflexivity.
    - destruct (Nat.eqb_spec key slot) as [->|Hkey].
      + cbn [get]. destruct (Nat.eqb query slot); reflexivity.
      + destruct (Nat.testbit key depth) eqn:Hbit; cbn [get];
          destruct (Nat.eqb_spec query key) as [->|Hquery].
        all: try (rewrite (proj2 (Nat.eqb_neq _ _) Hkey), Hbit;
          rewrite ?IHo, ?IHe, Nat.eqb_refl; reflexivity).
        all: destruct (Nat.eqb query slot), (Nat.testbit query depth);
          try reflexivity; rewrite ?IHo, ?IHe, (proj2 (Nat.eqb_neq _ _) Hquery); reflexivity.
  Qed.
End Slots.

(** A posting contains the earlier calls for one key, newest first. A
    producer may repeat a key or hold several claims on the same resource.
    Store one occurrence per call. Unite postings in provider order so the
    existing edge fold can still build increasing predecessor indices. *)
Module Posting.
Section Calls.
  Context {A R : Type}.
  Local Abbreviation node := (scoped_node A R).
  Local Abbreviation index := (Slots.t (list node)).

  Definition newer (x y : node) := local_index y < local_index x.

  Inductive ordered : list node -> Prop :=
  | none : ordered []
  | more : forall head tail, Forall (newer head) tail -> ordered tail ->
      ordered (head :: tail).

  Definition push (x : node) (prior : list node) :=
    match prior with
    | [] => [x]
    | head :: _ =>
        if Nat.eqb (local_index x) (local_index head) then prior else x :: prior
    end.

  Fixpoint record (x : node) (keys : list nat) (table : index) : index :=
    match keys with
    | [] => table
    | key :: rest => record x rest (Slots.change [] key 0 (push x) table)
    end.

  Definition carries (keys : list nat) (key : nat) :=
    existsb (fun k => Nat.eqb key k) keys.

  Lemma push_twice : forall x prior, push x (push x prior) = push x prior.
  Proof.
    intros x [|head tail]; cbn [push].
    - rewrite Nat.eqb_refl. reflexivity.
    - destruct (Nat.eqb (local_index x) (local_index head)) eqn:E;
        cbn [push]; rewrite ?E, ?Nat.eqb_refl; reflexivity.
  Qed.

  Lemma get_record :
    forall x keys table key,
      Slots.get [] key 0 (record x keys table) =
      let prior := Slots.get [] key 0 table in
      if carries keys key then push x prior else prior.
  Proof.
    intros x keys. induction keys as [|head rest IH]; intros table key; [reflexivity|].
    cbn [record]. rewrite IH, Slots.get_change. unfold carries. cbn [existsb].
    destruct (Nat.eqb key head), (existsb _ rest); try reflexivity. apply push_twice.
  Qed.

  Fixpoint union (left right : list node) {struct left} : list node :=
    match left with
    | [] => right
    | x :: xs =>
        let fix insert ys :=
          match ys with
          | [] => left
          | y :: tail =>
              if Nat.ltb (local_index x) (local_index y) then y :: insert tail
              else if Nat.ltb (local_index y) (local_index x) then x :: union xs ys
              else x :: union xs tail
          end
        in insert right
    end.

  Lemma union_left :
    forall head left right, Forall (newer head) right ->
      union (head :: left) right = head :: union left right.
  Proof.
    intros head left [|y tail] H.
    - destruct left; reflexivity.
    - inversion H as [|? ? Hnew _]; subst. unfold newer in Hnew. cbn [union].
      rewrite (proj2 (Nat.ltb_ge _ _) (Nat.lt_le_incl _ _ Hnew)), (proj2 (Nat.ltb_lt _ _) Hnew).
      reflexivity.
  Qed.

  Lemma union_right :
    forall head left right, Forall (newer head) left ->
      union left (head :: right) = head :: union left right.
  Proof.
    intros head [|x xs] right H; [reflexivity|].
    inversion H as [|? ? Hnew _]; subst. unfold newer in Hnew. cbn [union].
    rewrite (proj2 (Nat.ltb_lt _ _) Hnew). reflexivity.
  Qed.

  Lemma filtered_before :
    forall (P : node -> Prop) keep prior,
      Forall P prior -> Forall P (filter keep prior).
  Proof.
    intros P keep prior H. rewrite Forall_forall in *. intros x Hin.
    apply filter_In in Hin. apply H. tauto.
  Qed.

  Lemma union_filters :
    forall prior p q, ordered prior ->
      union (filter p prior) (filter q prior) =
      filter (fun x => p x || q x) prior.
  Proof.
    intros prior p q H. induction H as [|head tail Hnew _ IH]; [reflexivity|].
    cbn [filter]. destruct (p head), (q head); cbn [orb].
    - cbn [union]. rewrite Nat.ltb_irrefl, IH. reflexivity.
    - rewrite union_left, IH; [reflexivity|apply filtered_before; assumption].
    - rewrite union_right, IH; [reflexivity|apply filtered_before; assumption].
    - exact IH.
  Qed.

  Definition valid (publish : node -> list nat) (prior : list node) (table : index) :=
    forall key, Slots.get [] key 0 table =
      filter (fun x => carries (publish x) key) prior.

  Theorem record_valid :
    forall publish x prior table, Forall (newer x) prior -> valid publish prior table ->
      valid publish (x :: prior) (record x (publish x) table).
  Proof.
    intros publish x prior table Hnew Hvalid key.
    rewrite get_record, Hvalid. cbn [filter]. destruct (carries (publish x) key); [|reflexivity].
    pose proof (filtered_before _ (fun y => carries (publish y) key) prior Hnew) as H.
    destruct (filter _ prior) as [|head rest]; [reflexivity|].
    inversion H as [|? ? Hhead _]; subst. unfold newer in Hhead. cbn [push].
    rewrite (proj2 (Nat.eqb_neq _ _) (not_eq_sym (Nat.lt_neq _ _ Hhead))). reflexivity.
  Qed.

  (** Calls that always claim several resources together produce identical
      postings. A contained posting adds no candidates. Reuse the covering
      list without allocating another copy of the common prefix. *)
  Fixpoint subsumes (left right : list node) {struct left} : bool :=
    match left, right with
    | _, [] => true
    | [], _ :: _ => false
    | x :: xs, y :: ys =>
        if Nat.ltb (local_index x) (local_index y) then false
        else if Nat.ltb (local_index y) (local_index x) then subsumes xs right
        else subsumes xs ys
    end.

  (** Stream distinct indices into a reversed prefix. An exhausted input
      shares the remaining suffix and the host call stack stays bounded. *)
  Fixpoint union_rev (left right acc : list node) {struct left} : list node :=
    match left with
    | [] => rev_append acc right
    | x :: xs =>
        let fix insert ys prefix :=
          match ys with
          | [] => rev_append prefix left
          | y :: tail =>
              if Nat.ltb (local_index x) (local_index y) then insert tail (y :: prefix)
              else if Nat.ltb (local_index y) (local_index x) then union_rev xs ys (x :: prefix)
              else union_rev xs tail (x :: prefix)
          end
        in insert right acc
    end.

  Lemma union_rev_exact :
    forall left right acc, union_rev left right acc = rev acc ++ union left right.
  Proof.
    intros left. induction left as [|x xs IH]; intro right.
    - intro acc. apply rev_append_rev.
    - induction right as [|y tail IHright]; intro acc.
      + apply rev_append_rev.
      + cbn [union_rev union].
        destruct (Nat.ltb (local_index x) (local_index y)).
        * specialize (IHright (y :: acc)). cbn [rev] in IHright.
          rewrite <- app_assoc in IHright. exact IHright.
        * destruct (Nat.ltb (local_index y) (local_index x));
            rewrite IH; cbn [rev]; rewrite <- app_assoc; reflexivity.
  Qed.

  Definition combine (left right : list node) :=
    if subsumes left right then left
    else if subsumes right left then right
    else union_rev left right [].

  Lemma union_absorbed :
    forall left right, subsumes left right = true -> union left right = left.
  Proof.
    induction left as [|x xs IH]; intros [|y ys] H;
      cbn [subsumes union] in *; try reflexivity; try discriminate.
    destruct (Nat.ltb (local_index x) (local_index y)); [discriminate|].
    destruct (Nat.ltb (local_index y) (local_index x)); f_equal; apply IH; assumption.
  Qed.

  Lemma empty_left : forall right, combine [] right = right.
  Proof. intros [|x xs]; reflexivity. Qed.

  (** Only postings selected from the same ordered history can be
      interchanged. A bare index does not identify an arbitrary node. *)
  Lemma combine_filters :
    forall prior p q, ordered prior ->
      combine (filter p prior) (filter q prior) = filter (fun x => p x || q x) prior.
  Proof.
    intros prior p q Ho. unfold combine.
    destruct (subsumes (filter p prior) (filter q prior)) eqn:H.
    - rewrite <- union_filters by assumption. symmetry. apply union_absorbed. assumption.
    - destruct (subsumes (filter q prior) (filter p prior)) eqn:Hrev.
      + rewrite <- (union_absorbed _ _ Hrev), union_filters by assumption.
        apply filter_ext. intro x. apply orb_comm.
      + rewrite union_rev_exact, union_filters by assumption. reflexivity.
  Qed.

  Definition add_posting (table : index) (acc : list node) (key : nat) :=
    combine (Slots.get [] key 0 table) acc.

  (** Each nonempty level holds the union of a power of two postings.
      Carry across occupied levels, then drain from small to large. A key
      visiting the oldest predecessor last cannot force every intermediate
      union to copy the entire prefix. An empty list is a vacant level. *)
  Fixpoint carry (run : list node) (levels : list (list node)) :=
    match levels with
    | [] => [run]
    | [] :: rest => run :: rest
    | previous :: rest => [] :: carry (combine previous run) rest
    end.

  Definition enqueue (table : index) (levels : list (list node)) (key : nat) :=
    match Slots.get [] key 0 table with
    | [] => levels
    | run => carry run levels
    end.

  Fixpoint drain (levels : list (list node)) (acc : list node) :=
    match levels with
    | [] => acc
    | run :: rest => drain rest (combine run acc)
    end.

  Definition gather_runs (keys : list nat) (table : index) :=
    drain (fold_left (enqueue table) keys []) [].

  Definition selected (prior run : list node) :=
    exists p, run = filter p prior.

  Lemma selected_empty : forall prior, selected prior [].
  Proof. intro prior. exists (fun _ => false). symmetry. apply filter_false. Qed.

  Lemma selected_combine : forall prior a b,
    ordered prior -> selected prior a -> selected prior b -> selected prior (combine a b).
  Proof.
    intros prior a b Ho [p ->] [q ->].
    rewrite combine_filters by assumption. eexists. reflexivity.
  Qed.

  Lemma combine_assoc : forall prior a b c,
    ordered prior -> selected prior a -> selected prior b -> selected prior c ->
    combine (combine a b) c = combine a (combine b c).
  Proof.
    intros prior a b c Ho [p ->] [q ->] [r ->].
    rewrite !combine_filters by assumption.
    apply filter_ext. intro x. symmetry. apply orb_assoc.
  Qed.

  Lemma carry_exact :
    forall prior levels run, ordered prior -> Forall (selected prior) levels ->
    selected prior run ->
    Forall (selected prior) (carry run levels) /\
    forall acc, selected prior acc ->
      drain (carry run levels) acc = drain levels (combine run acc).
  Proof.
    intros prior levels run Ho Hlevels. revert run.
    induction Hlevels as [|previous rest Hprevious Hrest IH]; intros run Hrun.
    - split; [constructor; [assumption|constructor]|reflexivity].
    - destruct previous as [|x xs].
      + split; [constructor; assumption|].
        intros acc _. cbn [carry drain]. rewrite empty_left. reflexivity.
      + specialize (IH _ (selected_combine _ _ _ Ho Hprevious Hrun)) as [Hcarry Heq].
        split.
        * constructor; [apply selected_empty|assumption].
        * intros acc Hacc. cbn [carry drain].
          rewrite empty_left.
          rewrite Heq, (combine_assoc prior) by assumption. reflexivity.
  Qed.

  Lemma drain_prefix :
    forall prior levels, ordered prior -> Forall (selected prior) levels ->
      selected prior (drain levels []) /\
      forall acc, selected prior acc ->
        drain levels acc = combine acc (drain levels []).
  Proof.
    intros prior levels Ho Hlevels.
    induction Hlevels as [|run rest Hrun Hrest [Htail IH]].
    - split; [apply selected_empty|].
      intros [|x xs] _. all: reflexivity.
    - assert (Hunit : combine run [] = run) by (destruct run; reflexivity).
      cbn [drain]. rewrite Hunit, (IH run Hrun).
      split; [apply (selected_combine _ _ _ Ho Hrun Htail)|].
      intros acc Hacc. rewrite IH by (apply (selected_combine _ _ _ Ho Hrun Hacc)).
      rewrite (combine_assoc prior) by assumption.
      destruct Hrun as [p ->], Hacc as [q ->], Htail as [r ->].
      rewrite !combine_filters by assumption.
      apply filter_ext. intro x. destruct (p x), (q x); reflexivity.
  Qed.

  Lemma gather_runs_fold :
    forall publish prior table keys, ordered prior -> valid publish prior table ->
    gather_runs keys table = fold_left (add_posting table) keys [].
  Proof.
    intros publish prior table keys Ho Hv.
    assert (H : forall levels, Forall (selected prior) levels ->
      drain (fold_left (enqueue table) keys levels) [] =
      fold_left (add_posting table) keys (drain levels [])).
    { induction keys as [|key rest IH]; intros levels Hlevels; [reflexivity|].
      cbn [fold_left]. unfold enqueue at 2. unfold add_posting at 2.
      assert (Hsel : selected prior (Slots.get [] key 0 table)) by (rewrite Hv; eexists; reflexivity).
      destruct (Slots.get [] key 0 table) as [|x xs].
      - rewrite empty_left. apply IH. assumption.
      - destruct (carry_exact _ _ _ Ho Hlevels Hsel) as [Hcarry Hdrain].
        rewrite IH, Hdrain by auto using selected_empty.
        replace (combine (x :: xs) []) with (x :: xs) by reflexivity.
        rewrite (proj2 (drain_prefix _ _ Ho Hlevels) _ Hsel). reflexivity. }
    apply (H [] (Forall_nil _)).
  Qed.

  Theorem gather_runs_exact :
    forall publish prior table keys, ordered prior -> valid publish prior table ->
      gather_runs keys table = filter (fun x => existsb (carries (publish x)) keys) prior.
  Proof.
    intros publish prior table keys Horder Hvalid.
    rewrite (gather_runs_fold _ _ _ _ Horder Hvalid).
    assert (H : forall selected,
      fold_left (add_posting table) keys (filter selected prior) =
      filter (fun x => selected x || existsb (carries (publish x)) keys) prior).
    { induction keys as [|key rest IH]; intro selected.
      - cbn [fold_left existsb]. apply filter_ext. intro x. rewrite orb_false_r. reflexivity.
      - cbn [fold_left existsb]. unfold add_posting at 2.
        rewrite Hvalid, combine_filters, IH by assumption.
        apply filter_ext. intro x. destruct (selected x), (carries (publish x) key); reflexivity. }
    specialize (H (fun _ => false)). rewrite filter_false in H. exact H.
  Qed.

  (** Only remember subscriptions with an actual posting. Repeated claims
      on an ancestor should never re-merge the same candidates.
      The visited flags belong to this query, never to the shared index. *)
  Fixpoint active (keys : list nat) (table : index)
      (seen : Slots.t bool) (acc : list nat) : list nat :=
    match keys with
    | [] => acc
    | key :: rest =>
        if Slots.get false key 0 seen then active rest table seen acc else
        match Slots.get [] key 0 table with
        | [] => active rest table seen acc
        | _ :: _ => active rest table
            (Slots.change false key 0 (fun _ => true) seen) (key :: acc)
        end
    end.

  Theorem active_exact :
    forall keys table seen acc k,
      In k (active keys table seen acc) <->
      In k acc \/ (In k keys /\ Slots.get [] k 0 table <> [] /\ Slots.get false k 0 seen = false).
  Proof.
    intros keys table. induction keys as [|key rest IH]; intros seen acc k; [simpl; tauto|].
    cbn [active]. destruct (Slots.get false key 0 seen) eqn:Hseen.
    - rewrite IH. cbn [In]. destruct (Nat.eq_dec key k) as [->|H].
      + rewrite Hseen. intuition discriminate.
      + tauto.
    - destruct (Slots.get [] key 0 table) as [|x xs] eqn:Hget.
      + rewrite IH. cbn [In]. destruct (Nat.eq_dec key k) as [->|H].
        * rewrite Hget. tauto.
        * tauto.
      + rewrite IH, Slots.get_change. cbn [In].
        destruct (Nat.eqb_spec k key) as [->|H].
        * rewrite Hget, Hseen. intuition discriminate.
        * intuition congruence.
  Qed.

  Lemma active_unique : forall keys table seen acc,
    NoDup acc -> (forall k, In k acc -> Slots.get false k 0 seen = true) ->
    NoDup (active keys table seen acc).
  Proof.
    intros keys table. induction keys as [|key rest IH]; intros seen acc Hdup Hseen; [assumption|].
    cbn [active]. destruct (Slots.get false key 0 seen) eqn:Hin; [auto|].
    destruct (Slots.get [] key 0 table) as [|x xs]; [auto|].
    apply IH.
    - constructor; [intro H; specialize (Hseen _ H); congruence|assumption].
    - intros k H. rewrite Slots.get_change. destruct (Nat.eqb_spec k key) as [->|Hneq];
        [reflexivity|]. apply Hseen. destruct H; [congruence|assumption].
  Qed.

  Definition gather (keys : list nat) (table : index) :=
    match keys with
    | [] => []
    | [key] => Slots.get [] key 0 table
    | _ :: _ :: _ =>
        match active keys table Slots.Empty [] with
        | [] => []
        | [key] => Slots.get [] key 0 table
        | many => gather_runs many table
        end
    end.

  Lemma gather_active :
    forall keys table, gather keys table =
    gather_runs (active keys table Slots.Empty []) table.
  Proof.
    intros [|key [|head rest]] table; [reflexivity| |].
    - cbn [gather active Slots.get]. destruct (Slots.get [] key 0 table) as [|x xs] eqn:H;
        [reflexivity|]. unfold gather_runs. cbn [fold_left]. unfold enqueue. rewrite H. reflexivity.
    - unfold gather. destruct (active _ _ _ _) as [|k [|k' ks]]; try reflexivity.
      unfold gather_runs. cbn [fold_left]. unfold enqueue. destruct (Slots.get [] k 0 table); reflexivity.
  Qed.

  Lemma gather_empty : forall keys, gather keys Slots.Empty = [].
  Proof.
    intro keys. rewrite gather_active.
    assert (H : active keys Slots.Empty Slots.Empty [] = []).
    { induction keys; [reflexivity|assumption]. }
    rewrite H. reflexivity.
  Qed.

  Theorem gather_exact :
    forall publish prior table keys, ordered prior -> valid publish prior table ->
      gather keys table = filter (fun x => existsb (carries (publish x)) keys) prior.
  Proof.
    intros publish prior table keys Horder Hvalid. rewrite gather_active.
    rewrite (gather_runs_exact _ _ _ _ Horder Hvalid).
    apply filter_ext_in. intros x Hx. apply eq_true_iff_eq.
    rewrite !existsb_exists. split; intros [k [Hk Htest]]; exists k; split; try assumption.
    - apply active_exact in Hk. cbn [In] in Hk. tauto.
    - apply active_exact. right. split; [assumption|]. split; [|reflexivity].
      assert (Hin : In x (Slots.get [] k 0 table)).
      { rewrite Hvalid. apply filter_In. auto. }
      intro Hempty. rewrite Hempty in Hin. contradiction.
  Qed.
End Calls.
End Posting.

Definition count_wave {A R : Type} (table : Slots.t nat) (node : scoped_node A R) :=
  Slots.change 0 (batch_offset node) 0 S table.

Lemma count_waves_exact :
  forall A R (planned : list (scoped_node A R)) table offset,
    Slots.get 0 offset 0 (fold_left count_wave planned table) =
    Slots.get 0 offset 0 table + count_offset offset planned.
Proof.
  intros A R planned. induction planned as [|node rest IH]; intros table offset.
  - unfold count_offset. simpl. lia.
  - cbn [fold_left]. rewrite IH. unfold count_wave, count_offset.
    rewrite Slots.get_change. cbn [filter].
    rewrite (Nat.eqb_sym offset). destruct (Nat.eqb (batch_offset node) offset);
      simpl; lia.
Qed.

Lemma offset_from_seed :
  forall A R (prior : list (scoped_node A R)) seed,
    fold_left (fun best node => Nat.max best (batch_offset node)) prior seed =
    Nat.max seed (max_offset prior).
Proof.
  intros A R prior. unfold max_offset. induction prior as [|head rest IH]; intro seed.
  - simpl. lia.
  - cbn [fold_left]. rewrite (IH (Nat.max seed (batch_offset head))),
      (IH (Nat.max 0 (batch_offset head))). lia.
Qed.

Lemma maximum_cons :
  forall A R (node : scoped_node A R) rest,
    max_offset (node :: rest) = Nat.max (batch_offset node) (max_offset rest).
Proof.
  intros. unfold max_offset at 1. cbn [fold_left]. apply offset_from_seed.
Qed.

Lemma count_other_wave :
  forall A R (node : scoped_node A R) rest offset,
    batch_offset node <> offset ->
    count_offset offset (node :: rest) = count_offset offset rest.
Proof.
  intros A R node rest offset H. unfold count_offset.
  cbn [filter]. rewrite (proj2 (Nat.eqb_neq _ _) H). reflexivity.
Qed.

(** Count adjacent waves directly. Returning to an earlier wave or skipping
    an offset needs the general table. No input-size cutoff. *)
Fixpoint count_runs {A R : Type} (planned : list (scoped_node A R))
    (wave size : nat) (done : list (nat * nat)) : option (list (nat * nat)) :=
  match planned with
  | [] => Some (rev ((wave, size) :: done))
  | node :: rest =>
      if Nat.eqb (batch_offset node) wave then count_runs rest wave (S size) done
      else if Nat.eqb (batch_offset node) (S wave)
           then count_runs rest (S wave) 1 ((wave, size) :: done)
           else None
  end.

Lemma count_runs_exact :
  forall A R (planned : list (scoped_node A R)) wave size done result,
    count_runs planned wave size done = Some result ->
    (forall earlier, earlier < wave -> count_offset earlier planned = 0) /\
    result = rev done ++ (wave, size + count_offset wave planned) ::
      map (fun n => (n, count_offset n planned))
        (seq (S wave) (max_offset planned - wave)).
Proof.
  intros A R planned. induction planned as [|node rest IH];
    intros wave size done result H; cbn [count_runs] in H.
  - inversion H; subst. unfold count_offset, max_offset.
    cbn [rev filter length fold_left Nat.sub seq map]. rewrite Nat.add_0_r. auto.
  - rewrite maximum_cons. destruct (Nat.eqb_spec (batch_offset node) wave) as [Hsame|Hother].
    + apply IH in H as [Hlower Hresult]. split.
      * intros earlier He. rewrite count_other_wave by lia. auto.
      * rewrite Hresult, Hsame.
        replace (Nat.max wave (max_offset rest) - wave) with (max_offset rest - wave) by lia.
        assert (Hsize : size + count_offset wave (node :: rest) =
                        S size + count_offset wave rest).
        { unfold count_offset. cbn [filter]. rewrite Hsame, Nat.eqb_refl. simpl. lia. }
        rewrite Hsize. f_equal. f_equal. apply map_ext_in.
        intros n Hin. apply in_seq in Hin. rewrite count_other_wave by lia. reflexivity.
    + destruct (Nat.eqb_spec (batch_offset node) (S wave)) as [Hnext|Hskip]; [|discriminate].
      apply IH in H as [Hlower Hresult]. split.
      * intros earlier He. rewrite count_other_wave by lia. apply Hlower. lia.
      * rewrite Hresult, Hnext, count_other_wave by assumption.
        rewrite (Hlower wave), Nat.add_0_r by lia.
        replace (Nat.max (S wave) (max_offset rest) - wave)
          with (S (max_offset rest - S wave)) by lia.
        cbn [rev seq map]. rewrite <- app_assoc. cbn [app]. f_equal. f_equal.
        assert (Hsize : count_offset (S wave) (node :: rest) = S (count_offset (S wave) rest)).
        { unfold count_offset. cbn [filter]. rewrite Hnext, Nat.eqb_refl. reflexivity. }
        rewrite Hsize. cbn [Nat.add]. f_equal. apply map_ext_in.
        intros n Hin. apply in_seq in Hin. rewrite count_other_wave by lia. reflexivity.
Qed.

Definition tabulate {X : Type} (n : nat) (f : nat -> X) := map f (seq 0 n).

Definition compute_batch_sizes {A R : Type}
    (planned : list (scoped_node A R)) : list (nat * nat) :=
  match planned with
  | [] => []
  | _ :: _ =>
      match count_runs planned 0 0 [] with
      | Some sizes => sizes
      | None =>
          let sizes := fold_left count_wave planned Slots.Empty in
          tabulate (S (max_offset planned))
            (fun offset => (offset, Slots.get 0 offset 0 sizes))
      end
  end.

Theorem compute_batch_sizes_exact :
  forall A R (planned : list (scoped_node A R)),
    compute_batch_sizes planned =
    match planned with
    | [] => []
    | _ :: _ => map (fun offset => (offset, count_offset offset planned))
        (seq 0 (S (max_offset planned)))
    end.
Proof.
  intros A R [|node rest]; [reflexivity|].
  unfold compute_batch_sizes. destruct (count_runs (node :: rest) 0 0 []) eqn:H.
  - apply count_runs_exact in H as [_ H]. rewrite H, Nat.sub_0_r. reflexivity.
  - apply map_ext. intros offset. rewrite count_waves_exact. reflexivity.
Qed.

Definition build_scoped_group {A R : Type}
    (conflict : R -> R -> bool) (calls : list (A * list R))
    : scoped_group A R :=
  let planned := build_nodes_rev conflict 0 [] calls in
  {| nodes := planned; batch_sizes := compute_batch_sizes planned |}.

(** Keys only narrow the search. Keep the producer's exact predicate on
    every candidate, even when unrelated identities use the same slot. *)
Section Indexed.
  Context {A R : Type}.
  Local Abbreviation node := (scoped_node A R).
  Variable conflict : R -> R -> bool.
  Variables publish request : R -> list nat.

  Definition covered := forall left right, conflict left right = true ->
    exists key, In key (publish left) /\ In key (request right).

  Definition keys_of (keys : R -> list nat) (scopes : list R) :=
    match scopes with
    | [] => []
    | [scope] => keys scope
    | _ :: _ :: _ => flat_map keys scopes
    end.

  Lemma keys_of_spec : forall keys scopes, keys_of keys scopes = flat_map keys scopes.
  Proof.
    intros keys [|x [|y rest]]; try reflexivity. cbn [keys_of flat_map]. apply eq_sym, app_nil_r.
  Qed.

  Definition posted (x : node) := keys_of publish (node_scopes x).

  Definition candidates (scopes : list R) (table : Slots.t (list node)) :=
    match table with
    | Slots.Empty => []
    | Slots.Branch _ _ _ _ => Posting.gather (keys_of request scopes) table
    end.

  Fixpoint build_indexed (next : nat) (visited : list node)
      (table : Slots.t (list node)) (calls : list (A * list R)) : list node :=
    match calls with
    | [] => rev visited
    | current :: rest =>
        let chosen := candidates (snd current) table in
        let x := make_node_rev conflict next current chosen in
        match rest with
        | [] => rev (x :: visited)
        | _ :: _ => build_indexed (S next) (x :: visited)
            (Posting.record x (posted x) table) rest
        end
    end.

  Definition build_indexed_group (calls : list (A * list R)) :=
    let planned := build_indexed 0 [] Slots.Empty calls in
    {| nodes := planned; batch_sizes := compute_batch_sizes planned |}.

  Lemma candidate_retained :
    covered -> forall x scopes, scopes_conflict conflict (node_scopes x) scopes = true ->
      existsb (Posting.carries (posted x)) (keys_of request scopes) = true.
  Proof.
    intros Hcover x scopes H. rewrite scopes_conflict_exact in H.
    apply existsb_exists in H as [left [Hin H]].
    apply existsb_exists in H as [right [Hright H]].
    destruct (Hcover left right H) as [key [Hout Hwant]].
    apply existsb_exists. exists key. split.
    - rewrite keys_of_spec. apply in_flat_map. exists right. auto.
    - unfold Posting.carries. apply existsb_exists. exists key. split.
      + unfold posted. rewrite keys_of_spec. apply in_flat_map. exists left. auto.
      + apply Nat.eqb_refl.
  Qed.

  Lemma collect_candidates :
    covered -> forall prior table scopes seed, Posting.ordered prior ->
      Posting.valid posted prior table ->
      fold_left (collect_edge conflict scopes) (candidates scopes table) seed =
      fold_left (collect_edge conflict scopes) prior seed.
  Proof.
    intros Hcover prior table scopes seed Horder Hvalid.
    assert (Hquery : candidates scopes table = Posting.gather (keys_of request scopes) table).
    { destruct table; [|reflexivity]. unfold candidates.
      symmetry. apply Posting.gather_empty. }
    rewrite Hquery, (Posting.gather_exact _ _ _ _ Horder Hvalid).
    clear Hvalid Horder. revert seed.
    induction prior as [|x rest IH]; intros seed; [reflexivity|].
    cbn [filter]. destruct (existsb _ _) eqn:Hit.
    - apply IH.
    - cbn [fold_left]. rewrite IH. f_equal. unfold collect_edge.
      destruct (scopes_conflict conflict (node_scopes x) scopes) eqn:Hconflict; [|reflexivity].
      rewrite (candidate_retained Hcover _ _ Hconflict) in Hit. discriminate.
  Qed.

  Theorem build_indexed_exact :
    covered -> forall calls next visited table,
      Posting.ordered visited ->
      Forall (fun x => local_index x < next) visited ->
      Posting.valid posted visited table ->
      build_indexed next visited table calls = build_nodes_rev conflict next visited calls.
  Proof.
    intros Hcover calls. induction calls as [|current rest IH];
      intros next visited table Horder Hbefore Hvalid; [reflexivity|].
    assert (Hnode : make_node_rev conflict next current (candidates (snd current) table) =
                    make_node_rev conflict next current visited).
    { unfold make_node_rev. rewrite !collect_edges_fold, (collect_candidates Hcover _ _ _ _ Horder Hvalid). reflexivity. }
    cbn [build_indexed build_nodes_rev]. rewrite Hnode.
    assert (Hindex : local_index (make_node_rev conflict next current visited) = next).
    { unfold make_node_rev. destruct (collect_edges _ _ _ _ _). reflexivity. }
    set (x := make_node_rev conflict next current visited) in *.
    assert (Hnew : Forall (Posting.newer x) visited).
    { unfold Posting.newer. rewrite Hindex. assumption. }
    destruct rest as [|head tail]; [reflexivity|]. apply IH.
    - constructor; assumption.
    - constructor; [lia|]. rewrite Forall_forall in *. intros y Hin. specialize (Hbefore y Hin). lia.
    - apply Posting.record_valid; assumption.
  Qed.

  Theorem indexed_group_exact :
    covered -> forall calls, build_indexed_group calls = build_scoped_group conflict calls.
  Proof.
    intros Hcover calls. unfold build_indexed_group, build_scoped_group.
    rewrite (build_indexed_exact Hcover); try constructor; reflexivity.
  Qed.
End Indexed.

(** The planner observes the conflict rule only on the declared claims of
    this group. Index projections can discard identities outside it. *)
Lemma scoped_group_ext :
  forall A R (allowed : R -> Prop) (f g : R -> R -> bool) (calls : list (A * list R)),
    (forall x y, allowed x -> allowed y -> f x y = g x y) ->
    (forall call, In call calls -> Forall allowed (snd call)) ->
    build_scoped_group f calls = build_scoped_group g calls.
Proof.
  intros A R allowed f g calls Hagree Hcalls.
  assert (Hscopes : forall xs ys, Forall allowed xs -> Forall allowed ys ->
     scopes_conflict f xs ys = scopes_conflict g xs ys).
  { intros xs ys Hxs Hys. rewrite Forall_forall in Hxs, Hys.
    rewrite !scopes_conflict_exact. apply eq_true_iff_eq.
    rewrite !existsb_exists. split; intros [x [Hx H]]; apply existsb_exists in H as [y [Hy H]];
      exists x; split; try assumption; apply existsb_exists; exists y; split; try assumption.
    - rewrite <- Hagree by auto. assumption.
    - rewrite Hagree by auto. assumption. }
  assert (Hnodes : forall next visited,
    Forall (fun x => Forall allowed (node_scopes x)) visited ->
    build_nodes_rev f next visited calls = build_nodes_rev g next visited calls).
  { induction calls as [|call rest IH]; intros next visited Hvisited; [reflexivity|].
    assert (Hcall : Forall allowed (snd call)) by (apply Hcalls; left; reflexivity).
    assert (Hcollect : forall edges wave,
      collect_edges f (snd call) visited edges wave = collect_edges g (snd call) visited edges wave).
    { induction Hvisited as [|x xs Hx _ Htail]; intros edges wave; [reflexivity|].
      cbn [collect_edges]. rewrite Hscopes by assumption.
      destruct (scopes_conflict g (node_scopes x) (snd call)); apply Htail. }
    assert (Hnode : make_node_rev f next call visited = make_node_rev g next call visited).
    { unfold make_node_rev. rewrite Hcollect. reflexivity. }
    cbn [build_nodes_rev]. rewrite Hnode. apply IH.
    - intros item Hin. apply Hcalls. right. assumption.
    - constructor; [|assumption]. unfold make_node_rev. destruct (collect_edges _ _ _ _ _). assumption. }
  unfold build_scoped_group. rewrite Hnodes by constructor. reflexivity.
Qed.

(** A parent write blocks its descendants, a child write blocks a reader
    of that parent, and merely sharing ancestry never blocks siblings.
    The adapter supplies identities. Its slot function need only be stable,
    and may even put every identity into the same bucket. *)
Module Resource.
  Inductive access := Read | Write.
  Inductive relation := Occupant | Descendant.

  Record model (R I : Type) := {
    writes : R -> bool;
    occupied : R -> I;
    ancestors : R -> list I;
    same : I -> I -> bool;
    family : I -> nat;
    slot : access -> relation -> I -> nat
  }.
  Arguments writes {R I} _ _.
  Arguments occupied {R I} _ _.
  Arguments ancestors {R I} _ _.
  Arguments same {R I} _ _ _.
  Arguments family {R I} _ _.
  Arguments slot {R I} _ _ _ _.

  (** The leaf contract can call this same rule without importing the
      planner's model or the index into its public interface. *)
  Definition claims_conflict {R I : Type}
      (writer : R -> bool) (identity : R -> I) (parents : R -> list I)
      (equal : I -> I -> bool) (left right : R) :=
    if writer left || writer right then
      let l := identity left in
      let r := identity right in
      if equal l r then true
      else if conflicts_with equal l (parents right) then true
      else conflicts_with equal r (parents left)
    else false.

  (** A read-only region has no edges. Reuse the node constructor on
      the empty candidate list and retain every original claim. *)
  Fixpoint read_nodes {A R : Type} (next : nat) (visited : list (scoped_node A R))
      (calls : list (A * list R)) :=
    match calls with
    | [] => rev visited
    | current :: rest =>
        read_nodes (S next) (make_node_rev (fun _ _ => false) next current [] :: visited) rest
    end.

  Section Model.
    Context {R I : Type} (m : model R I).

    Definition conflict := claims_conflict (writes m) (occupied m) (ancestors m) (same m).
    Definition access_of (x : R) := if writes m x then Write else Read.

    Definition publish (x : R) :=
      let mode := access_of x in
      slot m mode Occupant (occupied m x) ::
        map (slot m mode Descendant) (ancestors m x).

    Definition probe (mode : access) (x : R) :=
      slot m mode Occupant (occupied m x) ::
      slot m mode Descendant (occupied m x) ::
      map (slot m mode Occupant) (ancestors m x).

    Definition request (x : R) :=
      match access_of x with
      | Read => probe Write x
      | Write => probe Write x ++ probe Read x
      end.

    Definition sound_identity := forall a b, same m a b = true -> a = b.

    Lemma member :
      sound_identity -> forall x xs, conflicts_with (same m) x xs = true -> In x xs.
    Proof.
      intros H x xs. induction xs as [|y ys IH]; cbn [conflicts_with]; [discriminate|].
      destruct (same m x y) eqn:E.
      - intros _. left. symmetry. auto.
      - intro Hin. right. auto.
    Qed.

    Lemma requested :
      forall left right k, writes m left || writes m right = true ->
      In k (probe (access_of left) right) -> In k (request right).
    Proof.
      intros left right k. unfold request, access_of.
      destruct (writes m left), (writes m right); cbn [orb]; intros H Hin;
        try discriminate; try assumption; apply in_or_app; auto.
    Qed.

    Theorem keys_cover_conflicts : sound_identity -> covered conflict publish request.
    Proof.
      intros H left right. unfold conflict, claims_conflict.
      destruct (writes m left || writes m right) eqn:Hw; [|discriminate].
      destruct (same m (occupied m left) (occupied m right)) eqn:Heq.
      - intros _. exists (slot m (access_of left) Occupant (occupied m left)). split.
        + left. reflexivity.
        + apply (requested left); [exact Hw|]. apply H in Heq. rewrite Heq. left. reflexivity.
      - destruct (conflicts_with (same m) (occupied m left) (ancestors m right)) eqn:Ha.
        + intros _. exists (slot m (access_of left) Occupant (occupied m left)). split.
          * left. reflexivity.
          * apply (requested left); [exact Hw|]. right. right. apply in_map. apply member; assumption.
        + intro Hb. exists (slot m (access_of left) Descendant (occupied m right)). split.
          * right. apply in_map. apply member; assumption.
          * apply (requested left); [exact Hw|]. right. left. reflexivity.
    Qed.

    Definition readers (claims : list R) :=
      forallb (fun x => negb (writes m x)) claims.

    Lemma read_pair :
      forall xs ys, readers xs = true -> readers ys = true ->
      scopes_conflict conflict xs ys = false.
    Proof.
      intros xs ys Hx Hy. unfold readers in Hx, Hy.
      rewrite forallb_forall in Hx, Hy. rewrite scopes_conflict_exact.
      destruct (existsb _ xs) eqn:H; [|reflexivity].
      apply existsb_exists in H as [x [Hxin H]].
      apply existsb_exists in H as [y [Hyin H]].
      specialize (Hx x Hxin). specialize (Hy y Hyin).
      apply negb_true_iff in Hx, Hy. unfold conflict, claims_conflict in H.
      rewrite Hx, Hy in H. discriminate.
    Qed.

    Lemma read_nodes_exact :
      forall A (calls : list (A * list R)) next visited,
        forallb (fun c => readers (snd c)) calls = true ->
        Forall (fun x => readers (node_scopes x) = true) visited ->
        read_nodes next visited calls = build_nodes_rev conflict next visited calls.
    Proof.
      intros A calls. induction calls as [|current rest IH]; intros next visited Hcalls Hbefore;
        [reflexivity|].
      cbn [forallb] in Hcalls. apply andb_true_iff in Hcalls as [Hcurrent Hrest].
      assert (Hempty : collect_edges conflict (snd current) visited [] 0 = ([], 0)).
      { induction Hbefore as [|x xs Hx _ Htail]; [reflexivity|].
        cbn [collect_edges]. rewrite read_pair by assumption. assumption. }
      assert (Hnode : make_node_rev conflict next current visited = make_node_rev (fun _ _ => false) next current []).
      { unfold make_node_rev. rewrite Hempty. reflexivity. }
      cbn [read_nodes build_nodes_rev]. rewrite Hnode. apply IH; [assumption|].
      constructor; assumption.
    Qed.

    Definition same_primary_writer {A : Type} (first : R) (call : A * list R) :=
      match snd call with
      | [] => false
      | primary :: _ =>
          writes m primary && same m (occupied m first) (occupied m primary)
      end.

    Definition common_writer {A : Type} (calls : list (A * list R)) :=
      match calls with
      | (_, primary :: _) :: rest =>
          writes m primary && forallb (same_primary_writer primary) rest
      | (_, []) :: _ | [] => false
      end.

    (** One call needs no search. With a single claim on either side of
        a pair, the direct comparison is already linear in claim count.
        Two calls may still each have an arbitrary number of claims. *)
    Definition single_claim (scopes : list R) :=
      match scopes with [] | [_] => true | _ :: _ :: _ => false end.

    Definition linear_pair {A : Type} (calls : list (A * list R)) :=
      match calls with
      | [x; y] => single_claim (snd x) || single_claim (snd y)
      | [] | [_] | _ :: _ :: _ :: _ => false
      end.

  End Model.

  Section Occupancy.
    Context {R I : Type} (m : model R I).

    (** Only a class occupied by some call can give an ancestor a matching
        owner. A coarser class or a collision only retains extra ancestors. *)
    Definition mark (seen : Slots.t bool) (x : R) :=
      let key := family m (occupied m x) in
      if Slots.get false key 0 seen then seen
      else Slots.change false key 0 (fun _ => true) seen.

    Definition observe {A : Type} (seen : Slots.t bool) (call : A * list R) :=
      fold_left mark (snd call) seen.

    Definition visible (seen : Slots.t bool) (id : I) :=
      Slots.get false (family m id) 0 seen.

    Lemma mark_visible :
      forall xs seen x, In x xs \/ visible seen (occupied m x) = true ->
        visible (fold_left mark xs seen) (occupied m x) = true.
    Proof.
      induction xs as [|y ys IH]; intros seen x H.
      - destruct H as [[]|H]. assumption.
      - cbn [fold_left]. apply IH. cbn [In] in H. destruct H as [[<-|Hin]|H].
        + right. unfold mark, visible. destruct (Slots.get _ _ _ seen) eqn:E; [assumption|].
          rewrite Slots.get_change, Nat.eqb_refl. reflexivity.
        + left. assumption.
        + right. unfold mark, visible in *. destruct (Slots.get false (family m (occupied m y)) 0 seen); [assumption|].
          rewrite Slots.get_change, H. destruct (Nat.eqb _ _); reflexivity.
    Qed.

    Lemma observed_visible :
      forall A (calls : list (A * list R)) seen x,
        (exists call, In call calls /\ In x (snd call)) \/ visible seen (occupied m x) = true ->
        visible (fold_left observe calls seen) (occupied m x) = true.
    Proof.
      intros A calls. induction calls as [|current rest IH]; intros seen x H.
      - destruct H as [[c [[] _]]|H]. assumption.
      - cbn [fold_left]. apply IH. destruct H as [[call [[<-|Hin] Hx]]|H].
        + right. apply mark_visible. auto.
        + left. exists call. auto.
        + right. apply mark_visible. auto.
    Qed.

    Definition restricted (seen : Slots.t bool) : model R I :=
      {| writes := writes m; occupied := occupied m; same := same m;
         ancestors := fun x => filter (visible seen) (ancestors m x);
         slot := slot m; family := family m |}.

    Lemma visible_match :
      sound_identity m -> forall seen x xs, visible seen x = true ->
      conflicts_with (same m) x (filter (visible seen) xs) = conflicts_with (same m) x xs.
    Proof.
      intros H seen x xs Hx. induction xs as [|y ys IH]; [reflexivity|].
      cbn [filter conflicts_with].
      destruct (same m x y) eqn:Heq.
      - assert (Hy : visible seen y = true) by (rewrite <- (H x y Heq); assumption).
        rewrite Hy. cbn [conflicts_with]. rewrite Heq. reflexivity.
      - destruct (visible seen y); [|assumption]. cbn [conflicts_with]. rewrite Heq. assumption.
    Qed.

    Definition has_ancestors {A : Type} (calls : list (A * list R)) :=
      existsb (fun call =>
        existsb (fun x => match ancestors m x with [] => false | _ :: _ => true end)
          (snd call)) calls.

    Definition indexed {A : Type} (calls : list (A * list R)) :=
      let local :=
        if has_ancestors calls then restricted (fold_left observe calls Slots.Empty)
        else m in
      build_indexed_group (conflict local) (publish local) (request local) calls.

    Theorem indexed_exact : sound_identity m -> forall A (calls : list (A * list R)),
      indexed calls = build_scoped_group (conflict m) calls.
    Proof.
      intros H A calls. unfold indexed. destruct (has_ancestors calls).
      2: { apply indexed_group_exact. apply keys_cover_conflicts. exact H. }
      set (seen := fold_left observe calls Slots.Empty).
      rewrite indexed_group_exact by (apply keys_cover_conflicts; exact H).
      apply (scoped_group_ext _ _ (fun x => visible seen (occupied m x) = true)).
      - intros x y Hx Hy. unfold conflict, claims_conflict.
        cbn [restricted writes occupied ancestors same].
        rewrite (visible_match H seen _ _ Hx), (visible_match H seen _ _ Hy). reflexivity.
      - intros call Hin. apply Forall_forall. intros x Hx.
        apply observed_visible. left. exists call. auto.
    Qed.

    Definition group {A : Type} (calls : list (A * list R)) : scoped_group A R :=
      match calls with
      | [] | [_] => build_scoped_group (conflict m) calls
      | _ :: _ :: _ =>
          if forallb (fun c => readers m (snd c)) calls then
            let planned := read_nodes 0 [] calls in
            {| nodes := planned; batch_sizes := compute_batch_sizes planned |}
          else if linear_pair calls || common_writer m calls then build_scoped_group (conflict m) calls
          else indexed calls
      end.

    Theorem group_exact : sound_identity m -> forall A (calls : list (A * list R)),
      group calls = build_scoped_group (conflict m) calls.
    Proof.
      intros H A [|x [|y rest]]; try reflexivity.
      unfold group. destruct (forallb _ _) eqn:Hreads.
      - rewrite (read_nodes_exact m) by (assumption || constructor). reflexivity.
      - destruct (linear_pair _ || common_writer m _); [reflexivity|].
        apply indexed_exact. exact H.
    Qed.
  End Occupancy.
End Resource.

Fixpoint take_scoped {A R : Type}
    (resource_scopes : A -> option (list R)) (calls : list A)
    : (list (A * list R) * list A) :=
  match calls with
  | [] => ([], [])
  | current :: rest =>
      match resource_scopes current with
      | Some scopes =>
          let (prefix, tail) := take_scoped resource_scopes rest in
          ((current, scopes) :: prefix, tail)
      | None => ([], current :: rest)
      end
  end.

Fixpoint take_concurrent {A R : Type}
    (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (calls : list A)
    : (list A * list A) :=
  match calls with
  | [] => ([], [])
  | current :: rest =>
      match resource_scopes current, execution_mode_of current with
      | None, Concurrent =>
          let (prefix, tail) := take_concurrent resource_scopes execution_mode_of rest in
          (current :: prefix, tail)
      | None, Serial | Some _, Concurrent | Some _, Serial => ([], current :: rest)
      end
  end.

Fixpoint partition_batches {A R : Type}
    (group : list (A * list R) -> scoped_group A R)
    (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (fuel : nat) (calls : list A)
    : list (execution_batch A R) :=
  match fuel with
  | 0 => []
  | S remaining =>
      match calls with
      | [] => []
      | current :: rest =>
          match resource_scopes current, execution_mode_of current with
          | Some _, Concurrent | Some _, Serial =>
              let (scoped, tail) := take_scoped resource_scopes (current :: rest) in
              Scoped_batch (group scoped) ::
                partition_batches group resource_scopes execution_mode_of remaining tail
          | None, Concurrent =>
              let (concurrent, tail) :=
                take_concurrent resource_scopes execution_mode_of (current :: rest) in
              Concurrent_batch concurrent ::
                partition_batches group resource_scopes execution_mode_of remaining tail
          | None, Serial =>
              Serial_batch current ::
                partition_batches group resource_scopes execution_mode_of remaining rest
          end
      end
  end.

Definition execution_batches_fuel {A R : Type}
    (conflict : R -> R -> bool)
    (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (fuel : nat) (calls : list A) :=
  partition_batches (build_scoped_group conflict) resource_scopes execution_mode_of fuel calls.

Lemma partition_batches_ext :
  forall A R (first second : list (A * list R) -> scoped_group A R),
    (forall scoped, first scoped = second scoped) ->
    forall scopes mode fuel calls,
      partition_batches first scopes mode fuel calls =
      partition_batches second scopes mode fuel calls.
Proof.
  intros A R first second Hagree scopes mode fuel.
  induction fuel as [|fuel IH]; intros [|x rest]; try reflexivity.
  cbn [partition_batches]. destruct (scopes x), (mode x);
    destruct (take_scoped scopes (x :: rest));
    destruct (take_concurrent scopes mode (x :: rest));
    rewrite ?Hagree, IH; reflexivity.
Qed.

Definition execution_batches {A R : Type}
    (conflict : R -> R -> bool)
    (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (calls : list A)
    : list (execution_batch A R) :=
  execution_batches_fuel conflict resource_scopes execution_mode_of (length calls) calls.

Fixpoint terminal_count {A : Type} (terminal : A -> bool) (calls : list A) : nat :=
  match calls with
  | [] => 0
  | current :: rest =>
      match terminal current with
      | true => S (terminal_count terminal rest)
      | false => terminal_count terminal rest
      end
  end.

(** Decide terminal isolation before resource acquisition. Preparation at
    the OCaml boundary may enrich an admitted call but never changes the
    admission constructor or invokes a rejected producer. *)
Inductive admission (A : Type) : Type :=
| Ordinary_calls (calls : list A)
| Isolated_terminal (only : A)
| Refused_mix (calls : list A).

Arguments Ordinary_calls {A} _.
Arguments Isolated_terminal {A} _.
Arguments Refused_mix {A} _.

Definition terminal_admission {A : Type} (terminal : A -> bool) (scheduled : list A) : admission A :=
  match terminal_count terminal scheduled, scheduled with
  | 0, _ => Ordinary_calls scheduled
  | 1, [only] => Isolated_terminal only
  | _, _ => Refused_mix scheduled
  end.

Definition plan_using {A R : Type}
    (group : list (A * list R) -> scoped_group A R)
    (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (decision : admission A) : plan A R :=
  match decision with
  | Ordinary_calls calls =>
      Plan_admitted (partition_batches group resource_scopes execution_mode_of (length calls) calls)
  | Isolated_terminal only => Plan_admitted [Serial_batch only]
  | Refused_mix calls => Rejected_terminal_mix calls
  end.

Definition plan_admission {A R : Type}
    (conflict : R -> R -> bool) (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (decision : admission A) : plan A R :=
  plan_using (build_scoped_group conflict) resource_scopes execution_mode_of decision.

Definition plan_resources {A R I : Type}
    (m : Resource.model R I) (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (decision : admission A) : plan A R :=
  plan_using (Resource.group m) resource_scopes execution_mode_of decision.

Theorem plan_resources_exact :
  forall A R I (m : Resource.model R I), Resource.sound_identity m ->
  forall scopes mode (decision : admission A),
    plan_resources m scopes mode decision =
    plan_admission (Resource.conflict m) scopes mode decision.
Proof.
  intros A R I m H scopes mode decision. destruct decision; try reflexivity.
  unfold plan_admission, plan_resources, plan_using.
  f_equal. apply partition_batches_ext. apply Resource.group_exact. assumption.
Qed.

Definition create {A R : Type}
    (conflict : R -> R -> bool) (terminal : A -> bool)
    (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (scheduled : list A) : plan A R :=
  plan_admission conflict resource_scopes execution_mode_of (terminal_admission terminal scheduled).

Fixpoint effective_limit (limits : list (option nat)) : option nat :=
  match limits with
  | [] => None
  | None :: rest => effective_limit rest
  | Some current :: rest =>
      match effective_limit rest with
      | Some other => Some (Nat.min current other)
      | None => Some current
      end
  end.

Definition batch_values {A R : Type} (batch : execution_batch A R) : list A :=
  match batch with
  | Concurrent_batch values => values
  | Serial_batch value => [value]
  | Scoped_batch group => map value (nodes group)
  end.

Definition plan_values {A R : Type} (candidate : plan A R) : list A :=
  match candidate with
  | Plan_admitted batches => flat_map batch_values batches
  | Rejected_terminal_mix values => values
  end.

Theorem effective_limit_none_iff_all_none :
  forall limits,
    effective_limit limits = None <-> (forall limit, In limit limits -> limit = None).
Proof.
  induction limits as [|current rest IH]; split.
  - intros _ limit []; reflexivity.
  - intros _; reflexivity.
  - destruct current as [current|]; simpl.
    + destruct (effective_limit rest); discriminate.
    + intro H. pose proof (proj1 IH H) as Hnone. intros limit [->|Hin].
      * reflexivity.
      * apply Hnone; exact Hin.
  - intro H. destruct current as [current|]; simpl in H |- *.
    + exfalso. specialize (H (Some current) (or_introl eq_refl)). discriminate.
    + apply (proj2 IH). intros limit Hin. apply H. right; exact Hin.
Qed.

Theorem effective_limit_some_least :
  forall limits chosen,
    effective_limit limits = Some chosen ->
    forall other, In (Some other) limits -> chosen <= other.
Proof.
  induction limits as [|current rest IH]; intros chosen H other Hin.
  - discriminate.
  - destruct current as [current|]; simpl in H.
    + destruct (effective_limit rest) as [other_limit|] eqn:E.
      * injection H as Hchosen. subst chosen. simpl in Hin.
        destruct Hin as [Hin|Hin].
        -- injection Hin as Hother. subst other. apply Nat.le_min_l.
        -- eapply Nat.le_trans; [apply Nat.le_min_r|].
           apply (IH other_limit eq_refl other Hin).
      * injection H as Hchosen. subst chosen. simpl in Hin.
        destruct Hin as [Hin|Hin].
        -- injection Hin as Hother. subst other. apply Nat.le_refl.
        -- pose proof (proj1 (effective_limit_none_iff_all_none rest) E) as Hnone.
           specialize (Hnone (Some other) Hin). discriminate.
    + simpl in Hin. destruct Hin as [Hin|Hin]; [discriminate|].
      exact (IH chosen H other Hin).
Qed.

Theorem effective_limit_some_member :
  forall limits chosen,
    effective_limit limits = Some chosen ->
    In (Some chosen) limits.
Proof.
  induction limits as [|current rest IH]; intros chosen H.
  - discriminate.
  - destruct current as [current|]; simpl in H.
    + destruct (effective_limit rest) as [other_limit|] eqn:E.
      * injection H as Hchosen. subst chosen. simpl.
        destruct (Nat.min_dec current other_limit) as [Hmin|Hmin]; rewrite Hmin.
        -- left; reflexivity.
        -- right. apply IH. reflexivity.
      * injection H as Hchosen. subst chosen. left; reflexivity.
    + right. apply IH. exact H.
Qed.

Theorem effective_limit_some_positive :
  forall limits chosen,
    Forall (fun limit => match limit with Some value => 0 < value | None => True end) limits ->
    effective_limit limits = Some chosen ->
    0 < chosen.
Proof.
  intros limits chosen Hpositive Hresult.
  rewrite Forall_forall in Hpositive.
  apply (Hpositive (Some chosen)).
  apply effective_limit_some_member. exact Hresult.
Qed.

Theorem make_node_predecessors_decreasing :
  forall A R conflict index current prior k,
    (forall node, In node prior -> local_index node < index) ->
    In k (predecessors (@make_node A R conflict index current prior)) ->
    k < index.
Proof.
  intros A R conflict index current prior k Hbound Hin.
  unfold make_node, predecessor_nodes in Hin.
  apply in_map_iff in Hin as [node [Hindex Hnode]].
  rewrite <- Hindex. apply Hbound.
  apply filter_In in Hnode as [Hnode _]; exact Hnode.
Qed.

Theorem make_node_conflict_predecessor :
  forall A R conflict index current prior node,
    In node prior ->
    scopes_conflict conflict (node_scopes node) (snd current) = true ->
    In (local_index node) (predecessors (@make_node A R conflict index current prior)).
Proof.
  intros A R conflict index current prior node Hin Hconflict.
  unfold make_node, predecessor_nodes.
  apply in_map_iff. exists node. split; [reflexivity|].
  apply filter_In. split; [exact Hin|exact Hconflict].
Qed.

Theorem make_node_offset :
  forall A R conflict index current prior,
    batch_offset (@make_node A R conflict index current prior) =
      match predecessor_nodes conflict (snd current) prior with
      | [] => 0
      | _ :: _ =>
          S (fold_left (fun offset node => Nat.max offset (batch_offset node))
            (predecessor_nodes conflict (snd current) prior) 0)
      end.
Proof. reflexivity. Qed.

Theorem build_nodes_acc_indices :
  forall A R conflict next prior calls node,
    (forall existing, In existing prior -> local_index existing < next) ->
    In node (@build_nodes_acc A R conflict next prior calls) ->
    local_index node < next + length calls.
Proof.
  intros A R conflict next prior calls. revert next prior.
  induction calls as [|current rest IH]; intros next prior node Hbound Hin; simpl in Hin.
  - specialize (Hbound node Hin). lia.
  - replace (next + length (current :: rest)) with (S next + length rest) by (simpl; lia).
    apply (IH (S next) (prior ++ [@make_node A R conflict next current prior]) node).
    + intros existing Hin_existing. apply in_app_iff in Hin_existing as [Hin_existing|Hin_existing].
      * specialize (Hbound existing Hin_existing). lia.
      * simpl in Hin_existing. destruct Hin_existing as [Heq|[]].
        subst existing. simpl. lia.
    + exact Hin.
Qed.

Theorem build_nodes_acc_values :
  forall A R conflict next prior calls,
    map value (@build_nodes_acc A R conflict next prior calls) =
      map value prior ++ map fst calls.
Proof.
  intros A R conflict next prior calls. revert next prior.
  induction calls as [|current rest IH]; intros next prior; simpl.
  - rewrite app_nil_r. reflexivity.
  - rewrite IH, map_app. simpl. rewrite <- app_assoc. reflexivity.
Qed.

Theorem build_nodes_acc_acyclic :
  forall A R conflict next prior calls,
    (forall existing, In existing prior -> local_index existing < next) ->
    (forall existing k, In existing prior -> In k (predecessors existing) -> k < local_index existing) ->
    forall node k,
      In node (@build_nodes_acc A R conflict next prior calls) ->
      In k (predecessors node) -> k < local_index node.
Proof.
  intros A R conflict next prior calls. revert next prior.
  induction calls as [|current rest IH]; intros next prior Hbound Hacyclic node k Hin Hpred; simpl in Hin.
  - exact (Hacyclic node k Hin Hpred).
  - apply (IH (S next) (prior ++ [@make_node A R conflict next current prior])).
    + intros existing Hin_existing. apply in_app_iff in Hin_existing as [Hin_existing|Hin_existing].
      * specialize (Hbound existing Hin_existing). lia.
      * simpl in Hin_existing. destruct Hin_existing as [Heq|[]].
        subst existing. simpl. lia.
    + intros existing j Hin_existing Hj. apply in_app_iff in Hin_existing as [Hin_existing|Hin_existing].
      * exact (Hacyclic existing j Hin_existing Hj).
      * simpl in Hin_existing. destruct Hin_existing as [Heq|[]].
        subst existing.
        exact (make_node_predecessors_decreasing A R conflict next current prior j Hbound Hj).
    + exact Hin.
    + exact Hpred.
Qed.

Lemma collect_edges_exact :
  forall A R conflict scopes (prior : list (scoped_node A R)),
    fold_left (collect_edge conflict scopes) (rev prior) ([], 0) =
      let matches := predecessor_nodes conflict scopes prior in
      (map local_index matches, match matches with
        | [] => 0
        | _ :: _ => S (max_offset matches)
        end).
Proof.
  intros A R conflict scopes prior. unfold predecessor_nodes.
  induction prior as [|head rest IH]; [reflexivity|].
  cbn [rev]. rewrite fold_left_app, IH. cbn [fold_left filter].
  unfold collect_edge. destruct (scopes_conflict conflict (node_scopes head) scopes);
    [|reflexivity].
  cbn [fst snd map]. unfold max_offset at 2. cbn [fold_left].
  rewrite offset_from_seed. destruct (filter _ rest); [unfold max_offset; simpl; rewrite Nat.max_0_r; reflexivity|].
  reflexivity.
Qed.

Theorem make_node_rev_exact :
  forall A R conflict index current prior,
    @make_node_rev A R conflict index current (rev prior) =
    make_node conflict index current prior.
Proof.
  intros. unfold make_node_rev, make_node. rewrite collect_edges_fold, collect_edges_exact.
  destruct (predecessor_nodes conflict (snd current) prior); reflexivity.
Qed.

Theorem build_nodes_rev_exact :
  forall A R conflict next prior calls,
    @build_nodes_rev A R conflict next (rev prior) calls =
    build_nodes_acc conflict next prior calls.
Proof.
  intros A R conflict next prior calls. revert next prior.
  induction calls as [|current rest IH]; intros next prior.
  - apply rev_involutive.
  - cbn [build_nodes_rev build_nodes_acc]. rewrite make_node_rev_exact.
    rewrite <- IH, rev_app_distr. reflexivity.
Qed.

Theorem scoped_group_refines_spec :
  forall A R conflict calls,
    @build_scoped_group A R conflict calls =
    let planned := build_nodes_acc conflict 0 [] calls in
    {| nodes := planned; batch_sizes := compute_batch_sizes planned |}.
Proof.
  intros. unfold build_scoped_group.
  pose proof (build_nodes_rev_exact A R conflict 0 [] calls) as Heq.
  cbn [rev] in Heq. rewrite Heq. reflexivity.
Qed.

Theorem batch_sizes_complete_and_counted :
  forall A R planned offset,
    planned <> [] ->
    offset <= @max_offset A R planned ->
    In (offset, @count_offset A R offset planned) (@compute_batch_sizes A R planned).
Proof.
  intros A R planned offset Hnonempty Hbound. destruct planned as [|node rest]; [contradiction|].
  rewrite compute_batch_sizes_exact.
  apply in_map_iff. exists offset. split; [reflexivity|].
  apply in_seq. lia.
Qed.

(** The executor can index sizes directly by each zero-based wave offset. *)
Theorem batch_sizes_indexed :
  forall A R (planned : list (scoped_node A R)) node,
    In node planned ->
    nth_error (compute_batch_sizes planned) (batch_offset node) =
      Some (batch_offset node, count_offset (batch_offset node) planned).
Proof.
  intros A R planned node Hin. set (offset := batch_offset node).
  assert (Hbound : offset <= max_offset planned).
  { unfold max_offset.
    assert (H : forall seed, offset <= seed \/ In node planned ->
       offset <= fold_left (fun best current => Nat.max best (batch_offset current)) planned seed).
    { clear Hin. induction planned as [|head rest IH]; intros seed H.
      - simpl in *. tauto.
      - simpl in *. apply IH. destruct H as [H | [H | H]].
        + left. lia.
        + subst head. left. unfold offset. lia.
        + right. exact H. }
    apply H. right. exact Hin. }
  destruct planned as [|head rest]; [contradiction|].
  rewrite compute_batch_sizes_exact, nth_error_map.
  replace (nth_error (seq 0 (S (max_offset (head :: rest)))) offset)
    with (Some offset); [reflexivity|].
  symmetry. rewrite nth_error_nth' with (d := 0).
  - rewrite seq_nth; [reflexivity | lia].
  - rewrite length_seq. lia.
Qed.

Theorem batch_sizes_empty :
  forall A R, @compute_batch_sizes A R [] = [].
Proof. reflexivity. Qed.

Theorem take_scoped_values :
  forall A R resource_scopes calls,
    map fst (fst (@take_scoped A R resource_scopes calls)) ++
      snd (@take_scoped A R resource_scopes calls) = calls.
Proof.
  intros A R resource_scopes calls. induction calls as [|current rest IH]; simpl; [reflexivity|].
  destruct (resource_scopes current) as [scopes|] eqn:E.
  - destruct (@take_scoped A R resource_scopes rest) as [prefix tail] eqn:Take.
    simpl in *. rewrite <- IH. reflexivity.
  - reflexivity.
Qed.

Theorem take_concurrent_values :
  forall A R resource_scopes execution_mode_of calls,
    fst (@take_concurrent A R resource_scopes execution_mode_of calls) ++
      snd (@take_concurrent A R resource_scopes execution_mode_of calls) = calls.
Proof.
  intros A R resource_scopes execution_mode_of calls.
  induction calls as [|current rest IH]; simpl; [reflexivity|].
  destruct (resource_scopes current) as [scopes|] eqn:Scopes;
    destruct (execution_mode_of current) eqn:Mode; simpl; try reflexivity.
  destruct (@take_concurrent A R resource_scopes execution_mode_of rest) as [prefix tail] eqn:Take.
  simpl in *. rewrite <- IH. reflexivity.
Qed.

Theorem scoped_group_values :
  forall A R conflict calls,
    map value (nodes (@build_scoped_group A R conflict calls)) = map fst calls.
Proof.
  intros A R conflict calls. rewrite scoped_group_refines_spec. simpl.
  apply build_nodes_acc_values.
Qed.

Theorem take_scoped_tail_length :
  forall A R resource_scopes current rest scopes,
    resource_scopes current = Some scopes ->
    length (snd (@take_scoped A R resource_scopes (current :: rest))) <= length rest.
Proof.
  intros A R resource_scopes current rest scopes Hscope.
  pose proof (take_scoped_values A R resource_scopes (current :: rest)) as H.
  apply (f_equal (@length A)) in H.
  rewrite length_app, length_map in H. simpl in H.
  rewrite Hscope in H. destruct (take_scoped resource_scopes rest) as [prefix tail] eqn:E.
  simpl in H.
  assert (1 <= length (fst (@take_scoped A R resource_scopes (current :: rest)))) as Hprefix.
  { simpl. rewrite Hscope, E. simpl. lia. }
  simpl in Hprefix |- *. rewrite Hscope, E in Hprefix |- *. simpl in Hprefix |- *. lia.
Qed.

Theorem take_concurrent_tail_length :
  forall A R resource_scopes execution_mode_of current rest,
    resource_scopes current = None ->
    execution_mode_of current = Concurrent ->
    length (snd (@take_concurrent A R resource_scopes execution_mode_of (current :: rest))) <= length rest.
Proof.
  intros A R resource_scopes execution_mode_of current rest Hscope Hmode.
  pose proof (take_concurrent_values A R resource_scopes execution_mode_of (current :: rest)) as H.
  apply (f_equal (@length A)) in H.
  rewrite length_app in H. simpl in H. rewrite Hscope, Hmode in H.
  destruct (take_concurrent resource_scopes execution_mode_of rest) as [prefix tail] eqn:E.
  simpl in H.
  assert (1 <= length (fst (@take_concurrent A R resource_scopes execution_mode_of (current :: rest)))) as Hprefix.
  { simpl. rewrite Hscope, Hmode, E. simpl. lia. }
  simpl in Hprefix |- *. rewrite Hscope, Hmode, E in Hprefix |- *. simpl in Hprefix |- *. lia.
Qed.

Theorem execution_batches_fuel_values :
  forall A R conflict resource_scopes execution_mode_of fuel calls,
    length calls <= fuel ->
    flat_map batch_values (@execution_batches_fuel A R conflict resource_scopes execution_mode_of fuel calls) = calls.
Proof.
  intros A R conflict resource_scopes execution_mode_of fuel.
  unfold execution_batches_fuel. induction fuel as [|fuel IH]; intros calls Hlength.
  - destruct calls; [reflexivity| simpl in Hlength; lia].
  - destruct calls as [|current rest]; [reflexivity|].
    cbn [partition_batches]. destruct (resource_scopes current) as [scopes|] eqn:Scopes;
      destruct (execution_mode_of current) eqn:Mode; simpl.
    + destruct (@take_scoped A R resource_scopes (current :: rest)) as [prefix tail] eqn:Take.
      pose proof Take as Take'. simpl in Take'. rewrite Scopes in Take'.
      rewrite Scopes. rewrite Take'.
      cbn [batch_values]. rewrite scoped_group_refines_spec. simpl. rewrite build_nodes_acc_values, IH.
      * pose proof (take_scoped_values A R resource_scopes (current :: rest)) as Hvalues.
        rewrite Take in Hvalues. exact Hvalues.
      * specialize (take_scoped_tail_length A R resource_scopes current rest scopes Scopes) as Htail.
        rewrite Take in Htail. simpl in Htail, Hlength |- *. lia.
    + destruct (@take_scoped A R resource_scopes (current :: rest)) as [prefix tail] eqn:Take.
      pose proof Take as Take'. simpl in Take'. rewrite Scopes in Take'.
      rewrite Scopes. rewrite Take'.
      cbn [batch_values]. rewrite scoped_group_refines_spec. simpl. rewrite build_nodes_acc_values, IH.
      * pose proof (take_scoped_values A R resource_scopes (current :: rest)) as Hvalues.
        rewrite Take in Hvalues. exact Hvalues.
      * specialize (take_scoped_tail_length A R resource_scopes current rest scopes Scopes) as Htail.
        rewrite Take in Htail. simpl in Htail, Hlength |- *. lia.
    + destruct (@take_concurrent A R resource_scopes execution_mode_of (current :: rest))
        as [prefix tail] eqn:Take.
      pose proof Take as Take'. simpl in Take'. rewrite Scopes, Mode in Take'.
      rewrite Scopes, Mode. rewrite Take'.
      simpl. rewrite IH.
      * pose proof (take_concurrent_values A R resource_scopes execution_mode_of (current :: rest)) as Hvalues.
        rewrite Take in Hvalues. exact Hvalues.
      * specialize (take_concurrent_tail_length A R resource_scopes execution_mode_of current rest Scopes Mode) as Htail.
        rewrite Take in Htail. simpl in Htail, Hlength |- *. lia.
    + simpl. rewrite IH; [reflexivity| simpl in Hlength; lia].
Qed.

Theorem execution_batches_values :
  forall A R conflict resource_scopes execution_mode_of calls,
    flat_map batch_values (@execution_batches A R conflict resource_scopes execution_mode_of calls) = calls.
Proof.
  intros A R conflict resource_scopes execution_mode_of calls.
  unfold execution_batches. apply execution_batches_fuel_values. apply Nat.le_refl.
Qed.

Theorem create_without_terminal_admitted :
  forall A R conflict terminal resource_scopes execution_mode_of scheduled,
    terminal_count terminal scheduled = 0 ->
    @create A R conflict terminal resource_scopes execution_mode_of scheduled =
      Plan_admitted (@execution_batches A R conflict resource_scopes execution_mode_of scheduled).
Proof. intros. unfold create, terminal_admission. rewrite H. reflexivity. Qed.

Theorem create_single_terminal_serial :
  forall A R conflict terminal resource_scopes execution_mode_of only,
    terminal_count terminal [only] = 1 ->
    @create A R conflict terminal resource_scopes execution_mode_of [only] =
      Plan_admitted [Serial_batch only].
Proof. intros. unfold create, terminal_admission. rewrite H. reflexivity. Qed.

Theorem create_multiple_terminals_rejected :
  forall A R conflict terminal resource_scopes execution_mode_of scheduled,
    terminal_count terminal scheduled >= 2 ->
    @create A R conflict terminal resource_scopes execution_mode_of scheduled =
      Rejected_terminal_mix scheduled.
Proof.
  intros A R conflict terminal resource_scopes execution_mode_of scheduled Hcount.
  unfold create, terminal_admission. destruct (terminal_count terminal scheduled) as [| [| count]] eqn:E;
    try lia. destruct scheduled; reflexivity.
Qed.

Theorem create_terminal_with_siblings_rejected :
  forall A R conflict terminal resource_scopes execution_mode_of scheduled,
    terminal_count terminal scheduled = 1 ->
    length scheduled > 1 ->
    @create A R conflict terminal resource_scopes execution_mode_of scheduled =
      Rejected_terminal_mix scheduled.
Proof.
  intros A R conflict terminal resource_scopes execution_mode_of scheduled Hcount Hlength.
  unfold create, terminal_admission. rewrite Hcount. destruct scheduled as [|first [|second rest]]; simpl in Hlength;
    try lia. reflexivity.
Qed.

Theorem create_values_preserved :
  forall A R conflict terminal resource_scopes execution_mode_of scheduled,
    plan_values (@create A R conflict terminal resource_scopes execution_mode_of scheduled) = scheduled.
Proof.
  intros A R conflict terminal resource_scopes execution_mode_of scheduled.
  unfold create, terminal_admission. destruct (terminal_count terminal scheduled) as [| [| count]] eqn:E.
  - simpl. apply execution_batches_values.
  - destruct scheduled as [|only [|next rest]]; reflexivity.
  - reflexivity.
Qed.
