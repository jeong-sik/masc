(** The loop reader indexes ways by module kind and slug. For a walk
    the enclosing patch is part of the address too. Model an indexed
    bucket after resolving open Gates, Switch branches and rosters. *)
From Coq Require Import List Bool.
From MascPatchWalk Require PatchWalkLaws.
From MascPatchbayLoop Require PatchbayLoopLaws.
Import ListNotations.
Module W := PatchWalkLaws.
Module L := PatchbayLoopLaws.

Module ReturnPath.
Definition hearing f := L.hears L.OK_Walk L.OP_Walk_end f.

(** The filters a walk's end passes: none, or the walk's own answer
    pointer ([L.hears] reads the latter as every end, see there). *)
Definition passes g :=
  match g with L.FL_None | L.FL_Walk_result_ref => true | _ => false end.
Definition passing g := g = L.FL_None \/ g = L.FL_Walk_result_ref.

Definition keep h f :=
  match hearing f with
  | L.H_Nothing => L.H_Nothing
  | _ => h
  end.

Lemma filters_exact filters f :
  fold_left keep filters (hearing f) =
  if forallb passes (f :: filters) then L.H_Walk_end else L.H_Nothing.
Proof.
  assert (Closed : forall gs, fold_left keep gs L.H_Nothing = L.H_Nothing).
  { induction gs as [|g gs IH]; [reflexivity|].
    destruct g; simpl; exact IH. }
  assert (Open : forall gs, fold_left keep gs L.H_Walk_end =
                   if forallb passes gs then L.H_Walk_end else L.H_Nothing).
  { induction gs as [|g gs IH]; [reflexivity|].
    destruct g; simpl; first [exact IH | exact (Closed gs)]. }
  destruct f; simpl; first [exact (Open filters) | exact (Closed filters)].
Qed.

Section Index.
Context {Patch Node : Type}.
Variable eqb : Patch -> Patch -> bool.
Hypothesis exact : forall p q, eqb p q = true <-> p = q.

Record way := wire {
  patch : Patch;
  first : L.filter_kind;
  filters : list L.filter_kind;
  inlet : L.in_kind;
  wake : L.wake_kind;
  exclude_actor : bool;
  receivers : list Node
}.

Variable allowed : way -> Node -> bool.
Variable enough : way -> list Node -> bool.

(** No Keeper is the emitting actor of a sessionless walk. *)
Definition continues w (_ : Node) :=
  L.continues L.W_Walk (fold_left keep (filters w) (hearing (first w)))
    false (L.starts (inlet w) (wake w)) (exclude_actor w) false.
Definition targets w :=
  L.Recipients.targets (allowed w) (continues w) (enough w) (receivers w).
Definition following owner bucket :=
  flat_map targets (W.Fanout.on_patch eqb patch owner bucket).

Definition accepts w n :=
  let start := L.starts (inlet w) (wake w) in
  Forall passing (first w :: filters w) /\
  (start = L.S_Turn \/ start = L.S_Action \/ start = L.S_Refresh) /\
  In n (receivers w) /\ allowed w n = true /\
  enough w (L.Recipients.eligible (allowed w) (continues w) (receivers w)) = true.

Lemma continues_iff w n :
  continues w n = true <->
  Forall passing (first w :: filters w) /\
  let start := L.starts (inlet w) (wake w) in
  start = L.S_Turn \/ start = L.S_Action \/ start = L.S_Refresh.
Proof.
  unfold continues. rewrite filters_exact.
  assert (Clean : forall gs, Forall passing gs <-> forallb passes gs = true).
  { intros gs. rewrite Forall_forall, forallb_forall.
    split; intros H g I; specialize (H g I); unfold passing in *;
      destruct g; simpl in *; intuition congruence. }
  rewrite Clean.
  destruct (forallb _ _); unfold L.continues;
    destruct (L.starts (inlet w) (wake w)); simpl; intuition congruence.
Qed.

Theorem following_iff owner bucket n :
  In n (following owner bucket) <->
  exists w, In w bucket /\ patch w = owner /\ accepts w n.
Proof.
  unfold following. rewrite in_flat_map. split; intros [w Evidence]; exists w.
  - destruct Evidence as [Member Target].
    apply (W.Fanout.on_patch_iff _ exact) in Member.
    unfold targets in Target. rewrite L.Recipients.targets_iff, continues_iff in Target.
    unfold accepts. tauto.
  - destruct Evidence as [Member [Scope A]]. unfold accepts in A.
    split; [now apply (W.Fanout.on_patch_iff _ exact)|].
    unfold targets. rewrite L.Recipients.targets_iff, continues_iff. cbn zeta in *. tauto.
Qed.

(** On a fully checked declaration set each way has a first
    cable. The last cable can instead leave a relay. Tie the declaration
    and the graph edge to the same patch even in that case. *)
Theorem declared_source {Slug App : Type}
    (equal_walk : Patch * Slug -> Patch * Slug -> bool)
    (equal_app : App -> App -> bool) declarations cables
    (first_cable : way -> W.cable (Patch * Slug) App) slug owner bucket n :
  (forall a b, equal_walk a b = true <-> a = b) ->
  W.check equal_walk equal_app declarations cables = [] ->
  (forall w, In w bucket ->
    In (first_cable w) cables /\
    exists port, W.cable_from (first_cable w) = W.From_walk (patch w, slug) port) ->
  In n (following owner bucket) ->
  exists d, In d declarations /\ W.wd_id d = (owner, slug).
Proof.
  intros Equal Checked Indexed Reached.
  apply following_iff in Reached as [w [Member [Address _]]].
  destruct (Indexed w Member) as [Cable [port Source]].
  rewrite Address in Source.
  destruct (W.checked_walk_ends_are_declared equal_walk equal_app Equal
            declarations cables _ Checked Cable) as [From _].
  exact (From _ port Source).
Qed.

Theorem unrelated_patch owner prefix suffix w :
  patch w <> owner ->
  following owner (prefix ++ w :: suffix) = following owner (prefix ++ suffix).
Proof.
  intro Different. unfold following.
  now rewrite (W.Fanout.insert_foreign _ exact _ _ _ _ _ Different).
Qed.

(** Certify the actual call to [hold]. The add-on action is admitted
    from the originating turn. A direct wire or a relay takes its
    result into the walk. Its indexed return then closes the cycle. *)
Theorem withheld_through_walk edge equal_node succ nodes origin action walk owner bucket w :
  (forall a b : Node, equal_node a b = true <-> a = b) ->
  In action nodes ->
  (forall a b, In a nodes -> In b (succ a) -> In b nodes) ->
  In walk (succ action) ->
  (forall v, In v (following owner bucket) -> In v (succ walk)) ->
  In w bucket -> patch w = owner -> accepts w origin ->
  L.hold Node equal_node edge origin
    (fun _ => L.reached_from Node equal_node succ nodes action) = true <-> edge = true.
Proof.
  intros Eq Start Closed Enter Project Member Same Accept.
  rewrite (L.hold_iff _ _ Eq _ _ _ _ _ Start Closed).
  split; [tauto|]. intro Match. split; [assumption|].
  apply (L.reach_step _ _ _ walk); [|apply Project, following_iff; eauto].
  apply (L.reach_step _ _ _ action); [constructor|exact Enter].
Qed.

(** A bucket indexed by slug alone can contain other patches. No
    number of those occurrences creates even a first outgoing step. *)
Theorem isolated owner bucket :
  (forall w, In w bucket -> patch w <> owner) ->
  following owner bucket = [].
Proof.
  intro Foreign. destruct (following owner bucket) as [|n ns] eqn:E; [reflexivity|].
  assert (H : In n (following owner bucket)) by (rewrite E; now left).
  apply following_iff in H as [w [I [Same _]]]. contradiction (Foreign w I).
Qed.

End Index.

(** Unscoped owner lookup creates an edge to a Keeper in patch 2.
    The valid same-name walk belongs to patch 1. *)
Definition other_wire := @wire nat nat 2 L.FL_None [] L.IP_Keeper_inbox
                          L.WK_Now true [0].

Theorem slug_only_mutant :
  let yes := fun _ : @way nat nat => fun _ : nat => true in
  let enough := fun _ : @way nat nat => fun _ : list nat => true in
  following Nat.eqb yes enough 1 [other_wire] = [] /\
  following Nat.eqb yes enough 2 [other_wire] = [0] /\
  flat_map (targets yes enough) [other_wire] = [0].
Proof. repeat split. Qed.
End ReturnPath.
