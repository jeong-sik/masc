(** The loop reader indexes ways by module kind and slug. For a walk
    the enclosing patch is part of the address too. Model an indexed
    bucket after resolving open Gates, Switch branches and rosters. *)
From Stdlib Require Import List Bool.
From MascPatchWalk Require PatchWalkLaws.
From MascPatchbayHeardAt Require PatchbayHeardAtLaws.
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
  Forall passing (first w :: filters w) /\
  L.starts (inlet w) (wake w) <> L.S_Nothing /\
  In n (receivers w) /\ allowed w n = true /\
  enough w (L.Recipients.eligible (allowed w) (continues w) (receivers w)) = true.

Lemma continues_iff w n :
  continues w n = true <->
  Forall passing (first w :: filters w) /\
  L.starts (inlet w) (wake w) <> L.S_Nothing.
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
    unfold targets. rewrite L.Recipients.targets_iff, continues_iff. tauto.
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

(** Which cables the end of a walk starts. The event's source is
    [walk:<id>]. Two patches may declare that name, and the event names no
    patch. [Patchbay_signal.heard_at] says where the event is heard. The
    walk's host ([Patchbay_walk_host]) picks the patch and the cable ids from
    the walk's receipt, and the router ([Patchbay_engine.route]) takes them
    from [step_walk_end]. Filters, gates and receivers come after this choice
    and are not part of it. *)
Module WalkEnd.
Module H := PatchbayHeardAtLaws.
Module C := L.Cable.

Inductive address (Slug Site : Type) := Walk (w : Slug) | Elsewhere (m : Site).
Arguments Walk {Slug Site}.
Arguments Elsewhere {Slug Site}.

Section Step.
Context {Patch Slug Site Id Beyond Rest : Type}.
Variable same_patch : Patch -> Patch -> bool.
Variable same : address Slug Site -> address Slug Site -> bool.
Variable same_id : Id -> Id -> bool.
Hypothesis patch_exact : forall p q, same_patch p q = true <-> p = q.
Hypothesis exact : forall a b, same a b = true <-> a = b.
Hypothesis id_exact : forall a b, same_id a b = true <-> a = b.

Record event := {
  source : address Slug Site;
  fact : H.fact_class;
  keeper : bool
}.

(** [beyond] is the rest of a cable: its filter, its gate and the jack that
    it leads to. [rest] is the rest of the patch. *)
Record cable := { id : Id; owner : address Slug Site; beyond : Beyond }.
Record doc := { patch : Patch; cables : list cable; rest : Rest }.

(** From the adapter: the kind of every other module, and whether a
    cable's port takes the event's fact. The router also keeps a schedule
    tick to its own Keeper's inbox. The end of a walk is no tick. *)
Variable kind : Site -> H.source_kind.
Variable port : event -> cable -> bool.

(** [wider] is what the adapter adds to the source for any other shape: a
    wildcard, a Keeper, or groups from the rosters. *)
Definition heard_at (wider : H.heard_shape -> list (address Slug Site)) e :=
  source e ::
  match H.heard_decide
          (match source e with Walk _ => H.SK_Other | Elsewhere m => kind m end)
          (fact e) (keeper e) with
  | H.HS_Source_only => []
  | shape => wider shape
  end.

(** [known] uses the rosters as read. [assumed] is the second hearing,
    with a membership that those rosters could not settle. The router asks
    for it at a group's jack only. *)
Variables known assumed : H.heard_shape -> list (address Slug Site).
Definition origin e c :=
  if port e c then
    C.hearing (existsb (same (owner c)) (heard_at known e))
      (fun _ => existsb (same (owner c)) (heard_at assumed e))
  else C.Silent.
Definition starts e (x : Patch * cable) :=
  match origin e (snd x) with
  | C.Silent => false
  | C.Heard | C.Possible => true
  end.

Definition all_of d := map (pair (patch d)) (cables d).
Definition recorded ids d :=
  filter (fun x => existsb (same_id (id (snd x))) ids) (all_of d).

Inductive reach := Every_cable | Walk_cables (p : Patch) (ids : list Id).
Definition started r e docs :=
  filter (starts e)
    match r, source e with
    | Every_cable, Elsewhere _ => flat_map all_of docs
    | Walk_cables p ids, Walk _ =>
        flat_map (recorded ids) (W.Fanout.on_patch same_patch patch p docs)
    | Every_cable, Walk _ | Walk_cables _ _, Elsewhere _ => []
    end.

Definition ended w :=
  {| source := Walk w; fact := H.FK_Other; keeper := false |}.

(** Under any rosters the end of a walk is heard at the jacks of that
    walk's name and nowhere else. It is never a possible hearing that has
    to wait for a roster. *)
Theorem heard_at_itself w c :
  origin (ended w) c =
  if port (ended w) c && same (owner c) (Walk w) then C.Heard else C.Silent.
Proof.
  unfold origin. cbn. rewrite orb_false_r. unfold C.hearing.
  destruct (port _ c), (same (owner c) _); reflexivity.
Qed.

Lemma starts_iff w x :
  starts (ended w) x = true <->
  owner (snd x) = Walk w /\ port (ended w) (snd x) = true.
Proof.
  unfold starts. rewrite heard_at_itself, <- exact.
  destruct (port _ _), (same _ _); simpl; intuition discriminate.
Qed.

Lemma all_of_iff d p c : In (p, c) (all_of d) <-> patch d = p /\ In c (cables d).
Proof.
  unfold all_of. rewrite in_map_iff. split.
  - intros [x [E I]]. inversion E. subst. auto.
  - intros [E I]. subst. eauto.
Qed.

(** Whichever step routes the end of a walk, a cable it starts belongs to
    the patch that the step names, has one of the ids the step was given,
    and leaves a walk of that name by a port that takes the event. The
    ordinary step starts none. *)
Theorem started_iff r w docs p c :
  In (p, c) (started r (ended w) docs) <->
  exists ids d, r = Walk_cables p ids /\ In d docs /\ patch d = p /\
    In c (cables d) /\ In (id c) ids /\
    owner c = Walk w /\ port (ended w) c = true.
Proof.
  unfold started. rewrite filter_In, starts_iff. cbn [source ended snd].
  destruct r as [|q ids].
  - simpl. split; [tauto|]. intros [ids [d [E _]]]. discriminate.
  - rewrite in_flat_map. unfold recorded. split.
    + intros [[d [Mine There]] [From Port]].
      apply (W.Fanout.on_patch_iff _ patch_exact) in Mine as [Present Named].
      apply filter_In in There as [There Kept].
      apply all_of_iff in There as [Same There]. cbn in Kept.
      apply existsb_exists in Kept as [i [Recorded Equal]].
      apply id_exact in Equal. subst i.
      exists ids, d. subst. tauto.
    + intros [ids' [d [E [Present [Named [There [Recorded [From Port]]]]]]]].
      inversion E. subst. split; [|auto]. exists d. split.
      * now apply (W.Fanout.on_patch_iff _ patch_exact).
      * apply filter_In. split; [now apply all_of_iff|].
        apply existsb_exists. exists (id c). split; [assumption|now apply id_exact].
Qed.

(** [Patchbay_engine.walk_end_cables]. *)
Definition waiting w d :=
  map id (filter (fun c => same (owner c) (Walk w) && port (ended w) c) (cables d)).

Lemma waiting_iff w d i :
  In i (waiting w d) <->
  exists c, id c = i /\ In c (cables d) /\ owner c = Walk w /\
    port (ended w) c = true.
Proof.
  unfold waiting. rewrite in_map_iff. setoid_rewrite filter_In.
  setoid_rewrite andb_true_iff. setoid_rewrite exact. firstorder.
Qed.

(** The receipt of a walk. [d] is the patch as it is when the receipt
    settles: when the walk ends, or later if the patches did not read then or
    the server stopped. The receipt then keeps the ids of [waiting], each
    pending, and [rev d], a hash of the patch as TOML. Each pass that sends
    the result reads the patch again. [now] is that reading, or [None] when
    the patch is gone, disabled or refused. The host asks [decide_send] about
    every kept id. It allows the ids of [waiting] while the hash is the kept
    one, and none after an edit. *)
Section Receipt.
Context {Rev : Type}.
Variable rev : doc -> Rev.
Variable same_rev : Rev -> Rev -> bool.
Hypothesis rev_exact : forall a b, same_rev (rev a) (rev b) = true <-> a = b.

Definition decide w d now (r : Id * W.recipient_status) :=
  W.decide_send (snd r)
    match now with
    | Some n =>
        same_rev (rev n) (rev d) && existsb (same_id (fst r)) (waiting w n)
    | None => false
    end.
Definition send_now w d now rs :=
  flat_map (fun r =>
    match decide w d now r with
    | W.Send_now => [fst r]
    | W.No_send _ => []
    end) rs.

(** The status that an id has after the pass decided and before its send. *)
Definition decided w d now r :=
  match decide w d now r with W.Send_now => snd r | W.No_send s => s end.

Lemma send_now_iff w d now rs i :
  In i (send_now w d now rs) <->
  now = Some d /\ In i (waiting w d) /\ In (i, W.Recipient_pending) rs.
Proof.
  unfold send_now. rewrite in_flat_map. split.
  - intros [[j st] [There Sent]]. unfold decide in Sent. cbn in Sent.
    destruct st; [|contradiction..]. destruct now as [n|]; [|contradiction].
    destruct (same_rev (rev n) (rev d)) eqn:Same; [|contradiction].
    apply rev_exact in Same. subst n. cbn in Sent.
    destruct (existsb (same_id j) (waiting w d)) eqn:Waits; [|contradiction].
    destruct Sent as [<-|[]]. apply existsb_exists in Waits as [k [Waits E]].
    apply id_exact in E. subst k. auto.
  - intros [-> [Waits There]]. exists (i, W.Recipient_pending).
    split; [assumption|]. unfold decide. cbn.
    rewrite (proj2 (rev_exact d d) eq_refl). cbn.
    rewrite (proj2 (existsb_exists _ _)); [now left|].
    exists i. split; [assumption|now apply id_exact].
Qed.

(** Of the patches in the pass's reading, [docs] are those that the router
    keeps for the step. While the patch is one of them as it stood when the
    receipt settled, each cable that still waits for the result starts. None
    is dropped before its filter and its gate are asked. *)
Theorem every_recorded_cable_starts w d rs docs i :
  In d docs -> In i (waiting w d) -> In (i, W.Recipient_pending) rs ->
  exists c, id c = i /\ In c (cables d) /\
    In (patch d, c)
      (started (Walk_cables (patch d) (send_now w d (Some d) rs)) (ended w)
        docs).
Proof.
  intros Present Waits There. pose proof Waits as Leaves.
  apply waiting_iff in Leaves as [c [<- [Mine [From Port]]]].
  exists c. repeat split; [assumption|]. apply started_iff.
  exists (send_now w d (Some d) rs), d. repeat split; try assumption.
  now apply send_now_iff.
Qed.

(** Nothing else starts when the router goes by the patch that the host read.
    The result then goes out only on a cable that waits for it, as that cable
    stood when the receipt settled, so it reaches no receiver that was wired
    later. The condition holds because the host's comparison and the route
    share one reading of the patches. Two readings would not give it
    ([a_save_between_the_readings]). *)
Theorem no_later_receiver w d now rs docs p c :
  (forall x, In x docs -> patch x = patch d -> Some x = now) ->
  In (p, c)
    (started (Walk_cables (patch d) (send_now w d now rs)) (ended w) docs) ->
  p = patch d /\ In c (cables d) /\ In (id c, W.Recipient_pending) rs.
Proof.
  intros Read Start. apply started_iff in Start as
    [ids [x [E [Present [Named [Mine [Sent _]]]]]]].
  injection E as <- <-. apply send_now_iff in Sent as [Now [_ There]].
  specialize (Read _ Present Named). rewrite Now in Read.
  injection Read as ->. auto.
Qed.

(** When the host finds the patch edited, gone, disabled or refused, it sends
    nothing. Every cable that still waited is closed, and the receipt can
    emit. *)
Theorem edited_patch_gets_nothing w d now rs :
  now <> Some d ->
  send_now w d now rs = [] /\
  W.receipt_next W.Receipt_settled (W.Step_emit (map (decided w d now) rs)) =
    Some W.Receipt_emitted.
Proof.
  intro Edited.
  assert (forall r, decide w d now r = W.No_send
    match snd r with
    | W.Recipient_accepted => W.Recipient_accepted
    | W.Recipient_pending | W.Recipient_undeliverable =>
        W.Recipient_undeliverable
    end) as None_allowed.
  { intros [i st]. unfold decide. cbn.
    destruct now as [n|]; [|now destruct st].
    destruct (same_rev (rev n) (rev d)) eqn:Same; [|now destruct st].
    apply rev_exact in Same. congruence. }
  split.
  - unfold send_now. induction rs as [|r rs IH]; [reflexivity|]. cbn.
    now rewrite None_allowed.
  - cbn. rewrite (proj2 (W.all_settled_iff _)); [reflexivity|].
    rewrite in_map_iff. intros [r [E _]]. unfold decided in E.
    rewrite None_allowed in E. now destruct (snd r).
Qed.
End Receipt.

(** The loop reader indexes the cables of every patch by the address they
    leave and then takes one patch's part ([ReturnPath.following]). Given
    the same patches, each receiver that the reader accepts for a started
    cable ([ReturnPath.accepts]) is a step out of that walk in its graph. A
    [carry] row into a Keeper or a group opens no turn and is no step.
    [ways] are the paths of a first cable through relays. *)
Definition indexed w docs :=
  filter (fun x => same (owner (snd x)) (Walk w)) (flat_map all_of docs).

Theorem reader_follows {Node : Type} (ways : Patch * cable -> list (ReturnPath.way))
    allowed enough p ids w docs x v (n : Node) :
  (forall y u, In u (ways y) -> ReturnPath.patch u = fst y) ->
  In x (started (Walk_cables p ids) (ended w) docs) ->
  In v (ways x) -> ReturnPath.accepts allowed enough v n ->
  In n (ReturnPath.following same_patch allowed enough p
          (flat_map ways (indexed w docs))).
Proof.
  intros Keeps Start Way Accepts. destruct x as [q c].
  apply started_iff in Start as
    [ids' [d [E [Present [Named [There [_ [From _]]]]]]]].
  injection E as <- <-.
  apply (ReturnPath.following_iff _ patch_exact). exists v. split.
  - apply in_flat_map. exists (p, c). split; [|assumption].
    apply filter_In. split; [|now apply exact].
    apply in_flat_map. exists d. split; [assumption|now apply all_of_iff].
  - split; [exact (Keeps _ _ Way)|assumption].
Qed.
End Step.

(** Patch 1 recorded ids 0 and 1, and cable 1 was then rewired to leave
    another module. Patch 2 declares a walk of the same name. Hearing and
    the ids alone also start patch 2's cable 0. The patch and the ids alone
    also start the rewired one. *)
Definition same_address (a b : address nat nat) :=
  match a, b with
  | Walk v, Walk w => Nat.eqb v w
  | Elsewhere m, Elsewhere n => Nat.eqb m n
  | Walk _, Elsewhere _ | Elsewhere _, Walk _ => false
  end.
Definition leaving := {| id := 0; owner := @Walk nat nat 7; beyond := 1 |}.
Definition rewired :=
  {| id := 1; owner := @Elsewhere nat nat 0; beyond := 1 |}.
Definition first := {| patch := 1; cables := [leaving; rewired]; rest := tt |}.
Definition second := {| patch := 2; cables := [leaving]; rest := tt |}.

Theorem neither_check_alone :
  let other := fun _ : nat => H.SK_Keeper in
  let port := fun _ _ => true in
  let roster := fun _ => [] in
  let hears := starts same_address other port roster roster (ended 7) in
  let picked := recorded Nat.eqb [0; 1] in
  started Nat.eqb same_address Nat.eqb other port roster roster
    (Walk_cables 1 [0; 1]) (ended 7) [first; second] = [(1, leaving)] /\
  filter hears (flat_map picked [first; second]) = [(1, leaving); (2, leaving)] /\
  flat_map picked (W.Fanout.on_patch Nat.eqb patch 1 [first; second]) =
    [(1, leaving); (1, rewired)].
Proof. repeat split. Qed.

(** Why the comparison and the route share one reading. If the router read
    the patch once more after the host compared it, a patch saved in between
    could lead cable 0 to another receiver, and the result would start that
    cable. *)
Definition led_away := {| id := 0; owner := @Walk nat nat 7; beyond := 2 |}.
Definition saved := {| patch := 1; cables := [led_away]; rest := tt |}.

Theorem a_save_between_the_readings (same_rev : doc -> doc -> bool) :
  let other := fun _ : nat => H.SK_Keeper in
  let port := fun _ _ => true in
  let roster := fun _ => [] in
  let before := {| patch := 1; cables := [leaving]; rest := tt |} in
  let ids := send_now same_address Nat.eqb port (fun d => d) same_rev 7 before
    (Some before) [(0, W.Recipient_pending)] in
  same_rev before before = true ->
  started Nat.eqb same_address Nat.eqb other port roster roster
    (Walk_cables 1 ids) (ended 7) [saved] = [(1, led_away)].
Proof.
  intros other port roster before ids Same. subst ids. unfold send_now, decide.
  cbn. now rewrite Same.
Qed.
End WalkEnd.
