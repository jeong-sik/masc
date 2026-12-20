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

Definition make_node_rev {A R : Type}
    (conflict : R -> R -> bool) (index : nat) (current : A * list R)
    (visited : list (scoped_node A R)) : scoped_node A R :=
  let '(edges, wave) :=
      fold_left (collect_edge conflict (snd current)) visited ([], 0) in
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

Definition compute_batch_sizes {A R : Type}
    (planned : list (scoped_node A R)) : list (nat * nat) :=
  match planned with
  | [] => []
  | _ :: _ =>
      map (fun offset => (offset, count_offset offset planned))
        (seq 0 (S (max_offset planned)))
  end.

Definition build_scoped_group {A R : Type}
    (conflict : R -> R -> bool) (calls : list (A * list R))
    : scoped_group A R :=
  let planned := build_nodes_rev conflict 0 [] calls in
  {| nodes := planned; batch_sizes := compute_batch_sizes planned |}.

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

Fixpoint execution_batches_fuel {A R : Type}
    (conflict : R -> R -> bool)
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
              Scoped_batch (build_scoped_group conflict scoped) ::
                execution_batches_fuel conflict resource_scopes execution_mode_of remaining tail
          | None, Concurrent =>
              let (concurrent, tail) :=
                take_concurrent resource_scopes execution_mode_of (current :: rest) in
              Concurrent_batch concurrent ::
                execution_batches_fuel conflict resource_scopes execution_mode_of remaining tail
          | None, Serial =>
              Serial_batch current ::
                execution_batches_fuel conflict resource_scopes execution_mode_of remaining rest
          end
      end
  end.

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

Definition plan_admission {A R : Type}
    (conflict : R -> R -> bool) (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> execution_mode) (decision : admission A) : plan A R :=
  match decision with
  | Ordinary_calls calls =>
      Plan_admitted (execution_batches conflict resource_scopes execution_mode_of calls)
  | Isolated_terminal only => Plan_admitted [Serial_batch only]
  | Refused_mix calls => Rejected_terminal_mix calls
  end.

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
  intros. unfold make_node_rev, make_node. rewrite collect_edges_exact.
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
  unfold compute_batch_sizes.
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
  unfold compute_batch_sizes. rewrite nth_error_map.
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
  induction fuel as [|fuel IH]; intros calls Hlength.
  - destruct calls; [reflexivity| simpl in Hlength; lia].
  - destruct calls as [|current rest]; [reflexivity|].
    cbn [execution_batches_fuel]. destruct (resource_scopes current) as [scopes|] eqn:Scopes;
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
