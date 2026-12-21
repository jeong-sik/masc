(** One Keeper turn, under the same roster snapshot for hearing, graph
    construction and routing. The graph conservatively includes group idle
    events and every possible group receiver. A presence in the graph is
    not a promise that a gate will open or a receiver will run. *)
From Stdlib Require Import List Bool Lia.
From MascPatchbayHeardAt Require PatchbayHeardAtLaws.
From MascPatchbayLoop Require PatchbayLoopLaws.
Import ListNotations.
Module H := PatchbayHeardAtLaws.
Module R := H.Roster.
Module L := PatchbayLoopLaws.

Module Routing.
Section Roster.
Context {Group Row : Type}.
Variable group : Row -> Group.
Variable same : Group -> Group -> bool.
Variable contains : Row -> bool.
Hypothesis exact : forall a b, same a b = true <-> a = b.
Variable rows : list Row.

(** The implicit direct address is the Keeper itself. [groups] is the
    ordered extra part of Patchbay_signal.heard_at for that Keeper. *)
Definition groups :=
  match H.heard_decide H.SK_Keeper H.FK_Turn_closed false with
  | H.HS_Source_and_groups => R.groups group same contains rows
  | _ => []
  end.

Definition at_group g :=
  match R.lookup group same g rows with
  | Some roster => contains roster
  | None => false
  end.

Theorem same_source g : In g groups <-> at_group g = true.
Proof.
  unfold groups, at_group. cbn [H.heard_decide].
  rewrite R.member_iff by assumption.
  destruct (R.lookup _ _ _ _) as [row|].
  - split; [intros [x [E C]]; congruence|]. intro C. exists row. auto.
  - split; [intros [x [E _]]|]; discriminate.
Qed.

Theorem one_address : NoDup groups.
Proof. apply R.once. exact exact. Qed.

(** Candidate edges for one receiver and one patch/cable label. A way can
    traverse utilities. The adapter supplies the combined filters and the
    exact match of delivery label and target in the eligible set (see
    [live_targets_iff]). The first jack either names
    this Keeper or a group. Other first jacks cannot hear its turn end. *)
Record way := cable {
  owner : option Group;
  observed : L.heard;
  starts : L.started;
  excludes : bool;
  actor : bool;
  labelled : bool
}.

Definition listens w :=
  match owner w with None => True | Some g => In g groups end.

Definition passes w :=
  L.continues L.W_Turn (observed w) false (starts w) (excludes w) (actor w).

Definition edge w :=
  let source := match owner w with None => true | Some g => at_group g end in
  source && labelled w && passes w.

Theorem edge_iff w :
  edge w = true <-> listens w /\ labelled w = true /\ passes w = true.
Proof.
  unfold edge, listens. rewrite !andb_true_iff.
  destruct (owner w); [rewrite same_source|]; tauto.
Qed.

(** [out.all] on a group also represents the idle event, which names no
    actor. Even when that over-approximates a particular delivery, every
    actual unfiltered, actor-eligible group wake is included. *)
Theorem group_wake g port wake exclude self :
  In g groups -> (port = L.OP_All \/ port = L.OP_Turn_closed) ->
  wake <> L.WK_Carry -> (exclude && self) = false ->
  edge (cable (Some g) (L.hears L.OK_Group port L.FL_None)
    (L.starts L.IP_Keeper_inbox wake) exclude self true) = true.
Proof.
  intros Source Port Live Keep. rewrite edge_iff. split; [exact Source|].
  split; [reflexivity|].
  destruct Port as [->| ->]; destruct wake; try contradiction;
    destruct exclude, self; try discriminate; reflexivity.
Qed.

Theorem no_carry g port f exclude self label :
  edge (cable (Some g) (L.hears L.OK_Group port f)
    (L.starts L.IP_Group L.WK_Carry) exclude self label) = false.
Proof.
  unfold edge, passes, L.continues. simpl.
  now rewrite !andb_false_r.
Qed.

Section Live.
Context {Keeper Person : Type}.
Variable same_person : Person -> Person -> bool.
Hypothesis person_identity : forall x y, same_person x y = true <-> x = y.
Variable standing_of : Person -> L.Recipients.standing.
Variable authority : L.Recipients.authority Person.
Variable receiver : Keeper -> L.Recipients.receiver Person.
Variable actor_is : Keeper -> bool.
Variable port : L.out_kind.
Variable wake : L.wake_kind.
Variable exclude : bool.
Variable enough : list Keeper -> bool.
Variable required : nat.
Hypothesis threshold : forall ys, enough ys = true <-> required <= length ys.

Definition verdict k :=
  L.Recipients.admission same_person standing_of authority (fun _ => receiver k).
Definition can_receive k := L.Recipients.admitted (verdict k).
Definition turns k :=
  L.continues L.W_Turn (L.hears L.OK_Group port L.FL_None) false
    (L.starts L.IP_Group wake) exclude (actor_is k).

(** The receiver-side restriction cannot erase the membership of a
    sender. A group jack can still be the source of a different cable. *)
Definition live_targets g members :=
  if at_group g then L.Recipients.targets can_receive turns enough members else [].

Theorem live_targets_iff g members k :
  In k (live_targets g members) <->
  In g groups /\ In k members /\ (exists vouched, verdict k = L.Recipients.Allow vouched) /\
  turns k = true /\ required <= length (L.Recipients.eligible can_receive turns members).
Proof.
  unfold live_targets. rewrite same_source.
  destruct (at_group g); [|simpl; intuition discriminate].
  rewrite L.Recipients.targets_iff, threshold.
  assert (Receive : can_receive k = true <->
                    exists vouched, verdict k = L.Recipients.Allow vouched).
  { unfold can_receive, L.Recipients.admitted.
    destruct (verdict k) as [v| |w]; split.
    - intros _. exists v. reflexivity.
    - intros _. reflexivity.
    - intros Bad. discriminate Bad.
    - intros [v Bad]. discriminate Bad.
    - intros Bad. discriminate Bad.
    - intros [v Bad]. discriminate Bad. }
  rewrite Receive. tauto.
Qed.

(** In a group, a Keeper that takes rows only from some patches is reached
    by an operator's patch or by its own person's patch. *)
Theorem group_authority g members k :
  In k (live_targets g members) ->
  In g groups /\
  (authority = L.Recipients.Operator \/ receiver k = L.Recipients.Open \/
   exists p, authority = L.Recipients.Owned p /\ receiver k = L.Recipients.Person p /\
             standing_of p = L.Recipients.Active).
Proof.
  rewrite live_targets_iff. intros (Heard&_&[vouched Allowed]&_&_).
  split; [exact Heard|]. unfold verdict in Allowed.
  apply L.Recipients.allow_iff in Allowed; [|exact person_identity].
  destruct Allowed as [[-> _]|[[Reached _]|[p (->&Active&Reached&_)]]];
    [left; reflexivity|right; left; exact Reached|right; right; eauto].
Qed.
End Live.

Section Graph.
Context {Node : Type}.
Variable equal : Node -> Node -> bool.
Hypothesis identity : forall a b, equal a b = true <-> a = b.
Variable succ : Node -> list Node.
Variable nodes : list Node.
Hypothesis closed : forall x y, In x nodes -> In y (succ x) -> In y nodes.

Definition withheld ways origin target :=
  L.hold Node equal (existsb edge ways) origin
    (fun _ => L.reached_from Node equal succ nodes target).

Theorem withheld_iff ways origin target :
  In target nodes ->
  withheld ways origin target = true <->
  (exists w, In w ways /\ listens w /\ labelled w = true /\ passes w = true) /\
  L.reach Node (L.delivers Node succ) target origin.
Proof.
  intro Destination. unfold withheld.
  rewrite (L.hold_iff Node equal identity succ nodes _ _ _ Destination closed).
  rewrite existsb_exists. split.
  - intros [[w [InWays Yes]] Back]. apply edge_iff in Yes. eauto 6.
  - intros [[w [InWays Yes]] Back]. apply edge_iff in Yes. eauto 6.
Qed.

(** Any path of actual later deliveries is also a path in this graph.
    Withholding happens before different cables' wakes are coalesced. *)
Theorem delivered_cannot_return ways origin target w (later : Node -> Node -> Prop) :
  In target nodes -> In w ways -> listens w -> labelled w = true -> passes w = true ->
  (forall x y, later x y -> In y (succ x)) ->
  withheld ways origin target = false ->
  ~ L.reach Node later target origin.
Proof.
  intros InNodes Cable Heard Label Continues Subset Sent Back.
  assert (Return : L.reach Node (L.delivers Node succ) target origin).
  { eapply L.reach_mono; [|exact Back]. exact Subset. }
  assert (Withhold : withheld ways origin target = true).
  { apply withheld_iff; [assumption|]. eauto 8. }
  congruence.
Qed.

Theorem self_wake g port wake ways origin :
  In g groups -> In origin nodes ->
  (port = L.OP_All \/ port = L.OP_Turn_closed) ->
  wake <> L.WK_Carry ->
  In (cable (Some g) (L.hears L.OK_Group port L.FL_None)
       (L.starts L.IP_Keeper_inbox wake) false true true) ways ->
  withheld ways origin origin = true.
Proof.
  intros Heard NodeHere Port Start Way.
  pose proof (group_wake g port wake false true Heard Port Start eq_refl) as Found.
  apply edge_iff in Found. apply withheld_iff; [assumption|].
  split; [eauto|apply L.reach_refl].
Qed.
End Graph.
End Roster.

(** Two rows of the same group and one Keeper. A match in a later row
    used to ring the cable even when the graph used an earlier nonmatch. *)
Definition group_of (_ : bool) := tt.
Definition unit_eq (_ _ : unit) := true.
Definition member (b : bool) := b.
Definition loop_way := cable (Some tt) L.H_Turn_end L.S_Turn false true true.
Definition self rows :=
  withheld group_of unit_eq member rows Bool.eqb (fun _ => [true]) [true]
    [loop_way] true true.

Theorem duplicate_control :
  groups group_of unit_eq member [false;true] = [] /\
  at_group group_of unit_eq member [false;true] tt = false /\
  self [false;true] = false /\
  groups group_of unit_eq member [true;false;true] = [tt] /\
  self [true;false;true] = true /\
  In tt (map group_of (filter member [false;true])).
Proof. repeat split; simpl; auto. Qed.

(* Keeper [true] belongs to the one person [tt]; Keeper [false] is the
   operator's. A quorum of two needs both. *)
Definition pair standing (a : L.Recipients.authority unit) :=
  live_targets group_of unit_eq member [true] unit_eq (fun _ => standing) a
    (fun b : bool => if b then L.Recipients.Person tt else L.Recipients.Open)
    (fun _ => false) L.OP_Turn_closed L.WK_Now false
    (fun xs => Nat.leb 2 (length xs)) tt [false;true].

Theorem mixed_control :
  pair L.Recipients.Active L.Recipients.Shared = [] /\
  pair L.Recipients.Active L.Recipients.Operator = [false;true] /\
  pair L.Recipients.Active (L.Recipients.Owned tt) = [false;true] /\
  pair L.Recipients.Inactive (L.Recipients.Owned tt) = [] /\
  groups group_of unit_eq member [true] = [tt].
Proof. repeat split; reflexivity. Qed.
End Routing.

(** A cable out of a group, from a normalized Keeper and a matching
    output port. The adapter uses [heard_at] again for an absent address,
    asking only whether that Keeper could be heard in that group on a
    second reading. It never adds this address to the known roster. *)
Module Listening.
Module C := L.Cable.
Module P := L.Source.
Definition group_origin source fact referenced known possible :=
  match H.heard_decide source fact referenced with
  | H.HS_Source_and_groups | H.HS_Source_and_keeper_groups =>
      C.hearing known (fun _ => possible)
  | H.HS_Source_only | H.HS_Source_and_board_wildcard | H.HS_Source_and_goal_wildcard
  | H.HS_Source_and_keeper =>
      C.Silent
  end.

Theorem possible_iff source fact referenced known possible :
  group_origin source fact referenced known possible = C.Possible <->
  known = false /\ possible = true /\
  ((source = H.SK_Tasks /\ referenced = true /\
      (fact = H.FK_Task_submitted \/ fact = H.FK_Task_created)) \/
   (source = H.SK_Verifier /\ referenced = true /\ fact = H.FK_Verification_verdict) \/
   (source = H.SK_Keeper /\ (fact = H.FK_Turn_closed \/ fact = H.FK_Approval))).
Proof.
  unfold group_origin. destruct source, fact, referenced; simpl;
    try (rewrite (proj2 (C.hearing_iff _ _))); intuition discriminate.
Qed.

Definition report {A : Type} (why : A) (action : C.decision) :=
  match action with
  | C.Check_source | C.Check_links | C.Check_gate => [P.Retry why]
  | C.Pass | C.Shut | C.Skip => []
  end.

Theorem retained {A : Type} (why : A) rule stop pre post
    origin condition read :
  origin <> C.Silent -> condition <> C.Filtered -> read tt <> C.Gate_shuts ->
  (origin = C.Possible \/ condition = C.Needs_links \/ read tt = C.Gate_unread) ->
  P.run rule stop (pre ++ report why (C.route origin condition read) ++ post)
    <> P.Advance.
Proof.
  intros Heard Matches Gate Gap.
  pose proof (proj2 (C.waiting_iff origin condition read)
    (conj Heard (conj Matches (conj Gate Gap)))) as Wait.
  destruct Wait as [-> | [-> | ->]]; apply P.preserves_retry.
Qed.

Theorem task_or_verdict {A : Type} (why : A) rule stop pre post
    source fact condition read could :
  could tt = true ->
  (source = H.SK_Tasks /\ (fact = H.FK_Task_submitted \/ fact = H.FK_Task_created)
   \/ source = H.SK_Verifier /\ fact = H.FK_Verification_verdict) ->
  condition <> C.Filtered -> read tt <> C.Gate_shuts ->
  let origin := group_origin source fact true false true in
  C.restrict (C.route origin condition read) could = C.Check_source /\
  P.run rule stop (pre ++ report why (C.restrict (C.route origin condition read) could) ++ post)
    <> P.Advance.
Proof.
  intros Eligible Signal Pass Open.
  assert (Heard : group_origin source fact true false true = C.Possible).
  { apply possible_iff. intuition. }
  cbv zeta. rewrite Heard, C.keep_possible by exact Eligible. split.
  - unfold C.route. destruct condition, (read tt); intuition discriminate.
  - apply retained; intuition discriminate.
Qed.

Theorem shut {A : Type} (why : A) source fact seen condition :
  report why (C.route (group_origin source fact seen false true) condition
    (fun _ => C.Gate_shuts)) = [].
Proof.
  destruct (C.shut_is_final (group_origin source fact seen false true) condition
    (fun _ => C.Gate_shuts) eq_refl) as [-> | ->]; reflexivity.
Qed.

(** Even an uncertain origin cannot block an impossible direct
    delivery or a quorum too large for this collection of files. *)
Theorem insufficient {A : Type} (why : A) source fact referenced known possible
    condition read required eligible files :
  eligible + files < required ->
  let origin := group_origin source fact referenced known possible in
  report why (C.restrict (C.route origin condition read)
                (fun _ => L.Recipients.enough required eligible files)) = [].
Proof.
  intro Short. cbv zeta.
  assert (No : L.Recipients.enough required eligible files = false).
  { destruct (L.Recipients.enough required eligible files) eqn:Flag; [|reflexivity].
    apply L.Recipients.enough_iff in Flag. lia. }
  destruct (C.reject_impossible
    (C.route (group_origin source fact referenced known possible) condition read)
    (fun _ => L.Recipients.enough required eligible files) No) as [-> | [-> | ->]];
    reflexivity.
Qed.

Module A := L.Roles.

(** Even with an open gate, a verdict produced in one group cannot
    complete the quorum of another with the same missing declaration.
    The same declaration would suffice if no other group required it. *)
Theorem double_count {K : Type} (same : K -> K -> bool) (sender : K) present :
  same sender sender = true ->
  let origin := group_origin H.SK_Verifier H.FK_Verification_verdict true false true in
  let pending := C.route origin C.Matches (fun _ => C.Gate_opens) in
  C.restrict pending (fun _ => A.capacity same (Some sender) (S present) present [sender])
    = C.Skip /\
  C.restrict pending (fun _ => A.capacity same None (S present) present [sender])
    = C.Check_source.
Proof.
  intro Refl. cbv zeta.
  assert (Open : A.capacity same None (S present) present [sender] = true).
  { unfold A.capacity. apply L.Recipients.enough_iff. simpl. lia. }
  assert (Heard : group_origin H.SK_Verifier H.FK_Verification_verdict true false true
                   = C.Possible) by reflexivity.
  rewrite Heard. cbn [C.route C.restrict].
  rewrite A.singleton_short by exact Refl. rewrite Open. auto.
Qed.

(** Other members cannot stand in for a known but restricted owner.
    Only an unresolved access decision for that owner can justify waiting. *)
Theorem owner_wait {K : Type} (k : K) eligible denied missing seat unknown :
  eligible k = false -> denied k = true ->
  let origin := group_origin H.SK_Tasks H.FK_Task_submitted true true false in
  let pending := C.route origin C.Matches (fun _ => C.Gate_unread) in
  let target := A.owner (Some k) eligible denied missing seat in
  C.restrict pending (fun _ => A.viable unknown seat target) =
    if unknown k then C.Check_gate else C.Skip.
Proof.
  intros Absent Denied. cbv zeta.
  destruct (A.restricted_owner k eligible denied missing seat unknown Absent Denied)
    as [_ Only].
  assert (Heard : group_origin H.SK_Tasks H.FK_Task_submitted true true false
                   = C.Heard) by reflexivity.
  rewrite Heard. cbn [C.route C.restrict]. rewrite Only. reflexivity.
Qed.

(** A missing declaration cannot both produce this event and provide
    the idle member of a different group. Negation is evaluated under
    the same source assumption, even inside a conjunction. *)
Theorem idle_conflict {G K : Type} (equal : G -> G -> bool) (same : K -> K -> bool)
    source gid sender other :
  equal source gid = false -> same sender sender = true ->
  let heard := group_origin H.SK_Tasks H.FK_Task_submitted true false true in
  let reserved := A.reserve equal gid (Some (source, sender)) in
  let test := A.idle same false reserved A.Listed [sender] in
  C.route heard C.Matches (fun _ => C.both other (C.invert (C.invert test))) = C.Skip /\
  C.route heard C.Matches (fun _ => C.invert test) = C.Check_source.
Proof.
  intros Different Refl. cbv zeta.
  rewrite C.invert_twice, (A.single_sender_idle same equal source gid sender Different Refl).
  destruct other; split; reflexivity.
Qed.

Theorem idle_repair {G K : Type} (equal : G -> G -> bool) (same : K -> K -> bool)
    source gid sender other unread :
  equal source gid = false -> same other sender = false -> In other unread ->
  let heard := group_origin H.SK_Tasks H.FK_Task_submitted true false true in
  let reserved := A.reserve equal gid (Some (source, sender)) in
  let test := A.idle same false reserved A.Listed unread in
  test = C.Gate_unread /\ C.route heard C.Matches (fun _ => test) = C.Check_source.
Proof.
  intros Different Free Member. cbv zeta.
  assert (Wait : A.idle same false (A.reserve equal gid (Some (source, sender)))
                   A.Listed unread = C.Gate_unread).
  { apply A.idle_uncertain. split; [reflexivity|right]. exists other.
    split; [exact Member|]. unfold A.reserve. rewrite Different. simpl. rewrite Free. reflexivity. }
  rewrite Wait. split; reflexivity.
Qed.

Theorem missing_direct {B : Type} (why : B) source fact referenced known possible
    condition read allowed uncertain absent :
  absent tt = true ->
  let origin := group_origin source fact referenced known possible in
  report why (C.restrict (C.route origin condition read)
                 (fun _ => C.direct allowed uncertain absent)) = [].
Proof.
  intro Missing. cbv zeta.
  assert (No : C.direct allowed uncertain absent = false).
  { unfold C.direct. rewrite Missing. destruct (allowed || uncertain tt); reflexivity. }
  destruct (C.reject_impossible
    (C.route (group_origin source fact referenced known possible) condition read)
    (fun _ => C.direct allowed uncertain absent) No) as [-> | [-> | ->]];
    reflexivity.
Qed.

Module D := L.Declaration.

(* [retry_at_receiver] reports what an open direct input can still
   owe at the identity check, before any queue operation. *)
Definition retry_at_receiver {B : Type} (allowed : bool) (why : B) (file : @D.decision B) :=
  if allowed then
    match file with
    | D.Retry detail => [P.Retry detail]
    | D.Enqueue _ | D.Absent => []
    end
  else if D.absent file then [] else [P.Retry why].

Definition direct_report {B : Type} allowed uncertain (why : B)
    (file : @D.decision B) action :=
  let filtered := C.restrict action
    (fun _ => C.direct allowed (fun _ => uncertain) (fun _ => D.absent file)) in
  match filtered with
  | C.Pass =>
      if allowed || uncertain then retry_at_receiver allowed why file else []
  | C.Skip | C.Shut | C.Check_source | C.Check_gate | C.Check_links =>
      report why filtered
  end.

(** When the Keeper directory is missing, the same failed lookup must
    retain a kept source before or after the filter and gate open. *)
Theorem lost_directory {B : Type} (why detail : B) parent allowed uncertain
    known condition gate rule stop pre post :
  parent tt = Some detail ->
  allowed || uncertain = true ->
  condition <> C.Filtered -> gate <> C.Gate_shuts ->
  let origin := group_origin H.SK_Tasks H.FK_Task_submitted true known true in
  let file := D.classify D.Missing parent in
  P.run rule stop (pre ++ direct_report allowed uncertain why file
    (C.route origin condition (fun _ => gate)) ++ post) <> P.Advance.
Proof.
  intros Missing Access Matches Open. cbv zeta.
  assert (File : D.classify D.Missing parent = D.Retry detail).
  { apply D.retry_iff. split; [discriminate|exact Missing]. }
  rewrite File. unfold direct_report. rewrite C.keep_possible.
  - rewrite Access. destruct known, condition, gate; try contradiction;
      cbn [group_origin H.heard_decide C.hearing C.route report];
      try apply P.preserves_retry; destruct allowed; apply P.preserves_retry.
  - apply C.direct_iff. split; [apply orb_true_iff; exact Access|reflexivity].
Qed.

Theorem known_absence {B : Type} (why : B) parent allowed uncertain
    source fact referenced known possible condition gate :
  parent tt = None ->
  let from := group_origin source fact referenced known possible in
  direct_report allowed uncertain why (D.classify D.Missing parent)
    (C.route from condition gate) = [].
Proof.
  intro Known. cbv zeta.
  assert (File : D.classify (@D.Missing B) parent = D.Absent).
  { unfold D.classify. rewrite Known. reflexivity. }
  rewrite File. destruct (C.route _ _ _), allowed, uncertain; reflexivity.
Qed.

(** A possible owner who is also the required producer in that group
    cannot be replaced by another member even without a directory bound. *)
Theorem unlisted_producer {K : Type} (sender : K) eligible denied missing
    unknown check :
  eligible sender = false -> denied sender = true -> unknown sender = false ->
  let source := group_origin H.SK_Verifier H.FK_Verification_verdict true false true in
  let seat := A.possible (@A.Unlisted K) check in
  let target := A.owner (Some sender) eligible denied missing seat in
  C.restrict (C.route source C.Matches (fun _ => C.Gate_opens))
    (fun _ => A.viable unknown seat target) = C.Skip.
Proof.
  intros Outside Denied Known. cbv zeta.
  destruct (A.restricted_owner sender eligible denied missing
    (A.possible (@A.Unlisted K) check) unknown Outside Denied) as [_ Only].
  assert (Pending :
    C.route (group_origin H.SK_Verifier H.FK_Verification_verdict true false true)
      C.Matches (fun _ => C.Gate_opens) = C.Check_source) by reflexivity.
  rewrite Pending. cbn [C.restrict]. rewrite Only, Known. reflexivity.
Qed.

Module J := L.Joint.

(** A single declaration may supply an idle witness and the missing
    seat in that group. Two different groups require two files even
    when all but one of the receiving seats are already confirmed. *)
Theorem idle_seat {G K : Type} (same : G -> G -> bool) (key : K -> K -> bool)
    gate target candidate present :
  same gate gate = true -> same gate target = false ->
  let from := group_origin H.SK_Tasks H.FK_Task_submitted true true false in
  let read := A.idle key false None A.Listed [candidate] in
  let action := C.route from C.Matches (fun _ => read) in
  let claims := J.require same (J.Atom gate) true J.empty in
  let seats := J.deficit (fun _ => true) (S present) present [candidate] in
  let check := fun gid files => C.restrict action
    (fun _ => J.fits same (fun _ => true) claims files (Some gid) seats) in
  check target 1 = C.Skip /\ check target 2 = C.Check_gate /\ check gate 1 = C.Check_gate.
Proof.
  intros Refl Other. cbv zeta.
  assert (One : J.deficit (fun _ => true) (S present) present [candidate] = 1).
  { change (S present - present - 0 = 1). lia. }
  rewrite One. simpl. unfold J.fits, J.add. simpl. rewrite Refl, Other. auto.
Qed.

Theorem impossible_gate {G : Type} (same : G -> G -> bool) gate slots known
    possible condition read needs target seats :
  same gate gate = true ->
  let from := group_origin H.SK_Tasks H.FK_Task_submitted true known possible in
  let d := J.require same (J.Both (J.Atom gate) (J.Invert (J.Atom gate))) true J.empty in
  let action := C.restrict (C.route from condition read)
    (fun _ => J.fits same needs d slots target seats) in
  action = C.Pass \/ action = C.Shut \/ action = C.Skip.
Proof.
  intro Refl. cbv zeta. apply C.reject_impossible.
  unfold J.fits. simpl. unfold J.add. simpl. rewrite Refl. reflexivity.
Qed.

(** Composing a realised assignment with [Cable.restrict] cannot
    silently drop this source. The other checks (filter, owner and
    eligible recipient capacity) are taken as successful here. *)
Theorem keep_assignment {G K B : Type} (same : G -> G -> bool)
    (assign : K -> G) names needs part (holds : G -> bool) target seats
    (together : G -> G -> bool) (accept : option K -> bool) known condition read (why : B) rule stop pre post :
  (forall a b, same a b = true <-> a = b) ->
  J.allows holds part true ->
  (forall x y, holds x = true -> holds y = true -> together x y = true) ->
  (forall g, holds g = true -> needs g = true ->
     exists k, In k names /\ assign k = g) ->
  seats <= length (filter (fun k => negb (J.separate same target (assign k))) names) ->
  accept None = true ->
  (forall g k, target = Some g -> In k names -> assign k = g -> accept (Some k) = true) ->
  condition <> C.Filtered -> read tt <> C.Gate_shuts ->
  (known = false \/ condition = C.Needs_links \/ read tt = C.Gate_unread) ->
  let origin := group_origin H.SK_Tasks H.FK_Task_submitted true known true in
  let check := fun d =>
    J.coherent together d && J.fits same needs d (length names) target seats &&
    match target with
    | Some gid => accept (J.essential same needs d gid names)
    | None => true
    end in
  let pending := C.restrict (C.route origin condition read)
    (fun _ => J.permits same check part) in
  P.run rule stop (pre ++ report why pending ++ post) <> P.Advance.
Proof.
  intros Exact Allowed Compatible Members Count Free Owner Filter Open Gap. cbv zeta.
  rewrite C.keep_possible.
  - apply retained; try assumption.
    + destruct known; discriminate.
    + destruct Gap as [->|Other]; [left; reflexivity|right; exact Other].
  - eapply (J.permits_keeps same Exact _ holds); [|exact Allowed].
    intros d [Unique Consistent].
    assert (Has : forall g, In g (J.yes d) -> needs g = true ->
                    exists k, In k names /\ assign k = g).
    { intros g Required. apply Members. apply (proj1 Consistent g Required). }
    apply andb_true_iff. split.
    + apply andb_true_iff. split.
      * eapply (J.coherent_witness together holds d); auto.
      * eapply (J.assignment_fits same Exact assign names needs d target seats holds); auto.
    + destruct target as [gid|]; [|reflexivity].
      destruct (J.essential same needs d gid names) as [k|] eqn:Forced; [|exact Free].
      apply (Owner gid k eq_refl).
      * unfold J.essential in Forced. destruct names as [|v [|next rest]]; try discriminate.
        destruct (needs gid && L.mem G same gid (J.yes d)); inversion Forced. left. reflexivity.
      * exact (J.forced_member same Exact assign names needs d gid k Has Forced).
Qed.
End Listening.
