(** Patchbay loop laws: which cable deliveries follow one another with no
    Keeper choosing it, and which of them close a loop, with mechanized
    proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable core to
    [lib/patchbay_loop_laws/patchbay_loop_laws.{ml,mli}].

    A turn can close and its group can fall idle. An add-on can report
    completion or a change of output after a new reading. A deliberation
    or named walk can end. Each event may start more work without a
    Keeper choosing that step. A loop of such deliveries turns until
    somebody breaks it.

    The first part reads the kinds of a cable's jacks, filter and wake: what
    the cable hears of those events, and what its delivery starts. The second
    part is the search. [reached_from] lists the nodes a node leads to, and
    is proved to list exactly those. Two facts follow that the patchbay
    stands on: patches in which no delivery leads back to where it came from
    have no loop, and withholding every delivery that leaves a turn and leads
    back to it leaves no loop through a turn.

    Outside the Rocq proof boundary (in [lib/patchbay/patchbay_loop.ml]):
    - Reading a cable into the kinds below; the names of Keepers, groups,
      add-ons and actions; the group rosters.
    - Building the successor function and the node list from the cables. The
      theorems ask that the node list holds every successor of its nodes. *)

From Stdlib Require Import List Bool Arith Permutation Lia.
Import ListNotations.

(** * What a cable hears and what its delivery starts *)

(** The module a cable leaves. A Keeper, group, add-on, Fusion or
    named walk can make an event that follows work with nobody choosing it. *)
Inductive owner_kind :=
| OK_Keeper
| OK_Group
| OK_Addon
| OK_Fusion
| OK_Walk
| OK_Other.

(** The out port a cable leaves. [OP_Other] is every port the rule does not
    read: a Task's, a Goal's, a tool's, an approval's. *)
Inductive out_kind :=
| OP_All
| OP_Turn_closed
| OP_All_idle
| OP_Action_completed
| OP_Addon_output
| OP_Fusion_settled
| OP_Fusion_degraded
| OP_Walk_end
| OP_Other.

(** The cable's [when] filter. [FL_Addon_output_ref], [FL_Fusion_run_ref]
    and [FL_Walk_result_ref] ask for the pointer that an add-on's event, a
    Fusion's end and a walk's answer carry. *)
Inductive filter_kind :=
| FL_None
| FL_Addon_output_ref
| FL_Fusion_run_ref
| FL_Walk_result_ref
| FL_Other.

(** What a cable hears of the events that follow work. [H_Action_end] is the
    completion of the one action its port names; [H_Addon_work_end] is an
    add-on's output or its [out.all], which follow any of its actions and
    its new readings. *)
Inductive heard :=
| H_Nothing
| H_Turn_end
| H_All_idle
| H_Turn_end_and_all_idle
| H_Action_end
| H_Addon_work_end
| H_Fusion_end
| H_Walk_end.

(** A turn's end and a group falling idle carry no pointer, so a filtered
    cable does not hear them. An add-on's event carries one [addon_output]
    pointer and a Fusion's end one [fusion_run] pointer; a filter that asks
    for any other pointer stops them. *)
Definition hears (o : owner_kind) (p : out_kind) (f : filter_kind) : heard :=
  match o with
  | OK_Keeper =>
      match f with
      | FL_None =>
          match p with
          | OP_Turn_closed | OP_All => H_Turn_end
          | _ => H_Nothing
          end
      | _ => H_Nothing
      end
  | OK_Group =>
      match f with
      | FL_None =>
          match p with
          | OP_Turn_closed => H_Turn_end
          | OP_All_idle => H_All_idle
          | OP_All => H_Turn_end_and_all_idle
          | _ => H_Nothing
          end
      | _ => H_Nothing
      end
  | OK_Addon =>
      match f with
      | FL_None | FL_Addon_output_ref =>
          match p with
          | OP_Action_completed => H_Action_end
          | OP_Addon_output | OP_All => H_Addon_work_end
          | _ => H_Nothing
          end
      | _ => H_Nothing
      end
  | OK_Fusion =>
      match f with
      | FL_None | FL_Fusion_run_ref =>
          match p with
          | OP_Fusion_settled | OP_Fusion_degraded | OP_All => H_Fusion_end
          | _ => H_Nothing
          end
      | _ => H_Nothing
      end
  | OK_Walk =>
      (* A walk has its three named end jacks and no catch-all jack. Its
         answer carries one [walk_result] pointer; a block or a failure
         carries none. [OP_Walk_end] stands for all three, so a cable that
         asks for the pointer is read as hearing every end of the walk:
         more than it hears, which keeps a cycle through it in sight. *)
      match p, f with
      | OP_Walk_end, (FL_None | FL_Walk_result_ref) => H_Walk_end
      | _, _ => H_Nothing
      end
  | OK_Other => H_Nothing
  end.

(** The in jack a cable enters. [IP_Group] is any of a group's three jacks:
    each can hand the event to any member. *)
Inductive in_kind :=
| IP_Keeper_inbox
| IP_Group
| IP_Addon_act
| IP_Addon_refresh
| IP_Fusion_deliberate
| IP_Walk_run.

Inductive wake_kind :=
| WK_Now
| WK_At_tick
| WK_Carry.

(** What a delivery starts at the in jack. *)
Inductive started :=
| S_Nothing
| S_Turn
| S_Action
| S_Refresh
| S_Deliberation
| S_Walk.

(** A [carry] row opens no turn as it arrives: it waits for the receiver's
    next one. A refresh makes the add-on read again. What it reads may be
    what the turn before it changed, or a value that is never twice the
    same, so the output it changes follows it as an action's output follows
    the action. *)
Definition starts (i : in_kind) (w : wake_kind) : started :=
  match i with
  | IP_Keeper_inbox | IP_Group =>
      match w with
      | WK_Now | WK_At_tick => S_Turn
      | WK_Carry => S_Nothing
      end
  | IP_Addon_act => S_Action
  | IP_Addon_refresh => S_Refresh
  | IP_Fusion_deliberate => S_Deliberation
  | IP_Walk_run => S_Walk
  end.

(** The work whose end an event follows. *)
Inductive work :=
| W_Turn
| W_Action
| W_Refresh
| W_Deliberation
| W_Walk.

(** Whether what the cable hears follows the end of [w]. [same_action] says
    that the port names the action that ended; a new reading completes no
    action. Whether the cable leaves the Keeper, a group of the Keeper, the
    add-on or the Fusion that did the work is decided outside. *)
Definition follows (w : work) (h : heard) (same_action : bool) : bool :=
  match w with
  | W_Turn =>
      match h with
      | H_Turn_end | H_All_idle | H_Turn_end_and_all_idle => true
      | _ => false
      end
  | W_Action =>
      match h with
      | H_Action_end => same_action
      | H_Addon_work_end => true
      | _ => false
      end
  | W_Refresh =>
      match h with
      | H_Addon_work_end => true
      | _ => false
      end
  | W_Deliberation =>
      match h with
      | H_Fusion_end => true
      | _ => false
      end
  | W_Walk =>
      match h with
      | H_Walk_end => true
      | _ => false
      end
  end.

(** Both deliberate and walk inputs require a record reference. A turn end
    carries none. A walk's answer carries one and its other two ends carry
    none: [hears] reads the three as one, so a walk's end counts as carrying
    it, and a cycle through a walk's answer stays in sight. *)
Definition asks (w : work) (s : started) : bool :=
  match s with
  | S_Nothing => false
  | S_Turn | S_Action | S_Refresh => true
  | S_Deliberation | S_Walk =>
      match w with
      | W_Turn => false
      | W_Action | W_Refresh | W_Deliberation | W_Walk => true
      end
  end.

(** Whether the Keeper a cable would wake is left out. Only a turn's end
    names who made it; a group's [out.all] also carries the group falling
    idle, which names nobody. *)
Definition leaves_out (h : heard) (exclude_actor receiver_is_actor : bool) :
    bool :=
  match h with
  | H_Turn_end => exclude_actor && receiver_is_actor
  | _ => false
  end.

(** Whether the end of [w] goes on, through a cable that hears [h] and
    starts [s], into the next delivery. *)
Definition continues (w : work) (h : heard) (same_action : bool)
    (s : started) (exclude_actor receiver_is_actor : bool) : bool :=
  follows w h same_action && asks w s
  && negb (leaves_out h exclude_actor receiver_is_actor).

Theorem a_filtered_cable_hears_no_turn :
  forall o p f,
    (o = OK_Keeper \/ o = OK_Group) -> f <> FL_None ->
    hears o p f = H_Nothing.
Proof.
  intros o p f [Ho | Ho] Hf; subst o; destruct f; destruct p; simpl;
    try reflexivity; exfalso; apply Hf; reflexivity.
Qed.

Theorem a_module_end_passes_only_its_own_pointer :
  forall p,
    hears OK_Addon p FL_Fusion_run_ref = H_Nothing /\
    hears OK_Addon p FL_Other = H_Nothing /\
    hears OK_Addon p FL_Walk_result_ref = H_Nothing /\
    hears OK_Fusion p FL_Addon_output_ref = H_Nothing /\
    hears OK_Fusion p FL_Walk_result_ref = H_Nothing /\
    hears OK_Fusion p FL_Other = H_Nothing /\
    hears OK_Walk p FL_Addon_output_ref = H_Nothing /\
    hears OK_Walk p FL_Fusion_run_ref = H_Nothing /\
    hears OK_Walk p FL_Other = H_Nothing.
Proof.
  intro p; destruct p; simpl; repeat split; reflexivity.
Qed.

Theorem only_a_group_hears_all_idle :
  forall o p f,
    hears o p f = H_All_idle \/ hears o p f = H_Turn_end_and_all_idle ->
    o = OK_Group.
Proof.
  intros o p f H; destruct o; destruct p; destruct f; simpl in H;
    destruct H as [H | H]; try discriminate; reflexivity.
Qed.

Theorem carry_starts_no_turn_and_a_module_reads_no_wake :
  starts IP_Keeper_inbox WK_Carry = S_Nothing /\
  starts IP_Group WK_Carry = S_Nothing /\
  (forall w, starts IP_Addon_act w = S_Action) /\
  (forall w, starts IP_Fusion_deliberate w = S_Deliberation) /\
  (forall w, starts IP_Addon_refresh w = S_Refresh).
Proof.
  repeat split; intro w; destruct w; reflexivity.
Qed.

Theorem follows_exactly :
  forall h same_action,
    (follows W_Turn h same_action = true <->
     h = H_Turn_end \/ h = H_All_idle \/ h = H_Turn_end_and_all_idle) /\
    (follows W_Action h same_action = true <->
     (h = H_Action_end /\ same_action = true) \/ h = H_Addon_work_end) /\
    (follows W_Refresh h same_action = true <-> h = H_Addon_work_end) /\
    (follows W_Deliberation h same_action = true <-> h = H_Fusion_end) /\
    (follows W_Walk h same_action = true <-> h = H_Walk_end).
Proof.
  intros h sa; destruct h; destruct sa; simpl; repeat split;
    intuition congruence.
Qed.

Theorem walk_hearing_iff owner port filter :
  hears owner port filter = H_Walk_end <->
    owner = OK_Walk /\ port = OP_Walk_end /\
    (filter = FL_None \/ filter = FL_Walk_result_ref).
Proof. destruct owner, port, filter; simpl; intuition congruence. Qed.

Theorem walk_input_iff work wake :
  asks work (starts IP_Walk_run wake) = true <-> work <> W_Turn.
Proof. destruct work; simpl; intuition congruence. Qed.

Theorem walk_end_iff owner port filter same next wake exclude actor :
  continues W_Walk (hears owner port filter) same (starts next wake) exclude actor = true <->
  (owner = OK_Walk /\ port = OP_Walk_end /\
     (filter = FL_None \/ filter = FL_Walk_result_ref)) /\
    starts next wake <> S_Nothing.
Proof.
  rewrite <- walk_hearing_iff.
  unfold continues. destruct (hears owner port filter), (starts next wake); simpl; intuition congruence.
Qed.

Theorem a_turn_end_asks_no_fusion :
  asks W_Turn S_Deliberation = false /\
  asks W_Action S_Deliberation = true /\
  asks W_Refresh S_Deliberation = true /\
  asks W_Deliberation S_Deliberation = true /\
  asks W_Walk S_Deliberation = true /\
  (forall w, asks w S_Nothing = false) /\
  (forall w, asks w S_Turn = true) /\
  (forall w, asks w S_Action = true) /\
  (forall w, asks w S_Refresh = true).
Proof.
  repeat split; intro w; destruct w; reflexivity.
Qed.

Theorem only_the_actor_of_a_turn_end_is_left_out :
  forall h exclude_actor receiver_is_actor,
    leaves_out h exclude_actor receiver_is_actor = true <->
    (h = H_Turn_end /\ exclude_actor = true /\ receiver_is_actor = true).
Proof.
  intros h e r; destruct h; destruct e; destruct r; simpl; split;
    intuition congruence.
Qed.

Theorem continues_exactly :
  forall w h same_action s exclude_actor receiver_is_actor,
    continues w h same_action s exclude_actor receiver_is_actor = true <->
    (follows w h same_action = true /\ asks w s = true /\
     leaves_out h exclude_actor receiver_is_actor = false).
Proof.
  intros w h sa s e r; unfold continues;
    destruct (follows w h sa); destruct (asks w s);
    destruct (leaves_out h e r); simpl; intuition congruence.
Qed.

(** * The nodes a node leads to *)

Section Reach.
  Variable A : Type.
  Variable eqb : A -> A -> bool.
  Hypothesis eqb_eq : forall x y, eqb x y = true <-> x = y.

  (** The deliveries the end of a node's work makes: the nodes they start. *)
  Variable succ : A -> list A.

  Fixpoint mem (x : A) (l : list A) : bool :=
    match l with
    | [] => false
    | y :: l' => if eqb x y then true else mem x l'
    end.

  (** The elements of [xs] that [seen] does not hold, each once, and [seen]
      with them. *)
  Fixpoint add_new (xs seen : list A) : list A * list A :=
    match xs with
    | [] => ([], seen)
    | x :: xs' =>
        if mem x seen then add_new xs' seen
        else
          let (fresh, seen') := add_new xs' (x :: seen) in
          (x :: fresh, seen')
    end.

  (** One round adds the successors of [frontier] that [seen] does not hold.
      [fuel] is spent one element a round, and a round that adds nothing
      ends the search. *)
  Fixpoint closure (fuel frontier seen : list A) : list A :=
    match fuel with
    | [] => seen
    | _ :: fuel' =>
        match add_new (flat_map succ frontier) seen with
        | ([], _) => seen
        | (x :: fresh, seen') => closure fuel' (x :: fresh) seen'
        end
    end.

  (** The nodes [start] leads to, [start] among them. [nodes] is every node:
      one round at most for each. *)
  Definition reached_from (nodes : list A) (start : A) : list A :=
    closure nodes [start] [start].

  (** [reach step x y]: [y] is [x], or some steps away from it. *)
  Inductive reach (step : A -> A -> Prop) (x : A) : A -> Prop :=
  | reach_refl : reach step x x
  | reach_step : forall y z, reach step x y -> step y z -> reach step x z.

  Definition delivers (x y : A) : Prop := In y (succ x).

  Lemma mem_In : forall x l, mem x l = true <-> In x l.
  Proof.
    intros x l; induction l as [| y l IH]; simpl.
    - split; [discriminate | intros []].
    - destruct (eqb x y) eqn:E.
      + apply eqb_eq in E; subst y. split; intros _; [left; reflexivity | reflexivity].
      + rewrite IH. split.
        * intro H; right; exact H.
        * intros [H | H].
          -- subst y. assert (Hx : eqb x x = true) by (apply eqb_eq; reflexivity).
             rewrite Hx in E; discriminate.
          -- exact H.
  Qed.

  Lemma mem_not_In : forall x l, mem x l = false -> ~ In x l.
  Proof.
    intros x l H Hin. apply mem_In in Hin. rewrite Hin in H. discriminate.
  Qed.

  Lemma add_new_spec :
    forall xs seen fresh seen',
      add_new xs seen = (fresh, seen') ->
      (forall y, In y seen' <-> In y fresh \/ In y seen) /\
      (forall y, In y fresh -> In y xs) /\
      (forall y, In y xs -> In y seen') /\
      (NoDup seen -> NoDup seen') /\
      length seen' = length fresh + length seen.
  Proof.
    induction xs as [| x xs IH]; intros seen fresh seen' H; simpl in H.
    - inversion H; subst fresh seen'. repeat split.
      + intro Hy; right; exact Hy.
      + intros [[] | Hy]; exact Hy.
      + intros y [].
      + intros y [].
      + intro Hnd; exact Hnd.
    - destruct (mem x seen) eqn:M.
      + destruct (IH _ _ _ H) as (I1 & I2 & I3 & I4 & I5).
        repeat split.
        * apply I1.
        * apply I1.
        * intros y Hy; right; apply I2; exact Hy.
        * intros y [Hy | Hy].
          -- subst y. apply I1. right. apply mem_In. exact M.
          -- apply I3; exact Hy.
        * exact I4.
        * exact I5.
      + destruct (add_new xs (x :: seen)) as [f s] eqn:E.
        inversion H; subst fresh seen'.
        destruct (IH _ _ _ E) as (I1 & I2 & I3 & I4 & I5).
        repeat split.
        * intro Hy. apply I1 in Hy. simpl in Hy. simpl. tauto.
        * intro Hy. apply I1. simpl in Hy. simpl. tauto.
        * intros y [Hy | Hy]; [left; exact Hy | right; apply I2; exact Hy].
        * intros y [Hy | Hy].
          -- subst y. apply I1. right. left. reflexivity.
          -- apply I3; exact Hy.
        * intro Hnd. apply I4. constructor; [apply mem_not_In; exact M | exact Hnd].
        * rewrite I5. simpl. lia.
  Qed.

  Lemma closure_sound :
    forall (P : A -> Prop),
      (forall x y, P x -> In y (succ x) -> P y) ->
      forall fuel frontier seen,
        (forall x, In x frontier -> P x) ->
        (forall x, In x seen -> P x) ->
        forall y, In y (closure fuel frontier seen) -> P y.
  Proof.
    intros P Hstep. induction fuel as [| a fuel IH]; intros frontier seen Hf Hs y; simpl.
    - apply Hs.
    - destruct (add_new (flat_map succ frontier) seen) as [fresh seen'] eqn:E.
      destruct (add_new_spec _ _ _ _ E) as (I1 & I2 & _ & _ & _).
      assert (Hfresh : forall x, In x fresh -> P x).
      { intros x Hx. apply I2 in Hx. apply in_flat_map in Hx.
        destruct Hx as (z & Hz & Hxz).
        apply (Hstep z x); [apply Hf; exact Hz | exact Hxz]. }
      destruct fresh as [| x fresh].
      + apply Hs.
      + apply (IH (x :: fresh) seen').
        * exact Hfresh.
        * intros z Hz. apply I1 in Hz. destruct Hz as [Hz | Hz];
            [apply Hfresh; exact Hz | apply Hs; exact Hz].
  Qed.

  (** Every node of [seen] that is not in [frontier] has its successors in
      [seen]. *)
  Definition closed_but (frontier seen : list A) : Prop :=
    forall x, In x seen -> ~ In x frontier ->
              forall y, In y (succ x) -> In y seen.

  Lemma closure_closed :
    forall nodes,
      (forall x y, In x nodes -> In y (succ x) -> In y nodes) ->
      forall fuel frontier seen,
        NoDup seen -> incl seen nodes -> incl frontier seen ->
        closed_but frontier seen ->
        length nodes < length fuel + length seen ->
        incl seen (closure fuel frontier seen) /\
        (forall x, In x (closure fuel frontier seen) ->
                   forall y, In y (succ x) ->
                             In y (closure fuel frontier seen)).
  Proof.
    intros nodes Hnodes.
    induction fuel as [| a fuel IH];
      intros frontier seen Hnd Hin Hfr Hcl Hlen; simpl.
    - pose proof (NoDup_incl_length Hnd Hin) as Hle. simpl in Hlen. lia.
    - destruct (add_new (flat_map succ frontier) seen) as [fresh seen'] eqn:E.
      destruct (add_new_spec _ _ _ _ E) as (I1 & I2 & I3 & I4 & I5).
      assert (Hnext : forall x, In x seen -> forall y, In y (succ x) -> In y seen').
      { intros x Hx y Hy. destruct (mem x frontier) eqn:M.
        - apply I3. apply in_flat_map. exists x. split; [apply mem_In; exact M | exact Hy].
        - apply I1. right. apply (Hcl x Hx (mem_not_In _ _ M) y Hy). }
      destruct fresh as [| z fresh].
      + split.
        * apply incl_refl.
        * intros x Hx y Hy. pose proof (Hnext x Hx y Hy) as H.
          apply I1 in H. destruct H as [[] | H]; exact H.
      + assert (Hfresh_nodes : forall y, In y (z :: fresh) -> In y nodes).
        { intros y Hy. apply I2 in Hy. apply in_flat_map in Hy.
          destruct Hy as (x & Hx & Hxy).
          apply (Hnodes x y); [apply Hin; apply Hfr; exact Hx | exact Hxy]. }
        destruct (IH (z :: fresh) seen') as [J1 J2].
        * apply I4; exact Hnd.
        * intros y Hy. apply I1 in Hy. destruct Hy as [Hy | Hy];
            [apply Hfresh_nodes; exact Hy | apply Hin; exact Hy].
        * intros y Hy. apply I1. left. exact Hy.
        * intros x Hx Hnot y Hy. apply I1 in Hx. destruct Hx as [Hx | Hx].
          -- exfalso. apply Hnot. exact Hx.
          -- apply (Hnext x Hx y Hy).
        * rewrite I5. simpl. simpl in Hlen. lia.
        * split; [| exact J2].
          intros y Hy. apply J1. apply I1. right. exact Hy.
  Qed.

  (** [reached_from] lists only nodes that [start] leads to. *)
  Theorem reached_from_sound :
    forall nodes start y,
      In y (reached_from nodes start) -> reach delivers start y.
  Proof.
    intros nodes start y. unfold reached_from.
    apply (closure_sound (reach delivers start)).
    - intros x z Hx Hz. apply (reach_step delivers start x z); assumption.
    - intros x [Hx | []]; subst x; apply reach_refl.
    - intros x [Hx | []]; subst x; apply reach_refl.
  Qed.

  (** [reached_from] lists every node that [start] leads to, when [nodes]
      holds [start] and every successor of its nodes. *)
  Theorem reached_from_complete :
    forall nodes start,
      In start nodes ->
      (forall x y, In x nodes -> In y (succ x) -> In y nodes) ->
      forall y, reach delivers start y -> In y (reached_from nodes start).
  Proof.
    intros nodes start Hstart Hnodes.
    assert (H : incl [start] (reached_from nodes start) /\
                (forall x, In x (reached_from nodes start) ->
                           forall y, In y (succ x) ->
                                     In y (reached_from nodes start))).
    { unfold reached_from. apply (closure_closed nodes Hnodes).
      - constructor; [intros [] | constructor].
      - intros x [Hx | []]; subst x; exact Hstart.
      - apply incl_refl.
      - intros x Hx Hnot. exfalso. apply Hnot. exact Hx.
      - simpl. lia. }
    destruct H as [Hs Hc].
    intros y Hr. induction Hr as [| y z Hxy IH Hyz].
    - apply Hs. left. reflexivity.
    - apply (Hc y IH z Hyz).
  Qed.

  Lemma reach_mono :
    forall (r1 r2 : A -> A -> Prop),
      (forall x y, r1 x y -> r2 x y) ->
      forall x y, reach r1 x y -> reach r2 x y.
  Proof.
    intros r1 r2 H x y Hr. induction Hr as [| y z Hxy IH Hyz].
    - apply reach_refl.
    - apply (reach_step r2 x y z); [exact IH | apply H; exact Hyz].
  Qed.

  (** Saving: when no delivery leads back to the node it leaves, no node is
      on a loop. *)
  Theorem no_delivery_leads_back_no_loop :
    forall nodes,
      (forall x y, In x nodes -> In y (succ x) -> In y nodes) ->
      (forall u v, In u nodes -> In v (succ u) ->
                   ~ In u (reached_from nodes v)) ->
      forall u v, In u nodes -> In v (succ u) -> ~ reach delivers v u.
  Proof.
    intros nodes Hnodes Hnone u v Hu Huv Hr.
    apply (Hnone u v Hu Huv).
    apply (reached_from_complete nodes v (Hnodes u v Hu Huv) Hnodes u Hr).
  Qed.

  (** Routing: [carried u v] says the delivery from [u] to [v] is made. When
      every delivery that leaves a turn and leads back to it is withheld, no
      delivery that is made leaves a turn and comes back to it through
      deliveries that are made. *)
  Theorem withholding_breaks_every_loop_through_a_turn :
    forall nodes (turn : A -> bool) (carried : A -> A -> bool),
      (forall x y, In x nodes -> In y (succ x) -> In y nodes) ->
      (forall u v, In u nodes -> In v (succ u) -> turn u = true ->
                   In u (reached_from nodes v) -> carried u v = false) ->
      forall k v,
        In k nodes -> turn k = true -> In v (succ k) -> carried k v = true ->
        ~ reach (fun x y => In y (succ x) /\ carried x y = true) v k.
  Proof.
    intros nodes turn carried Hnodes Hwith k v Hk Hturn Hkv Hcar Hr.
    assert (Hr' : reach delivers v k).
    { apply (reach_mono (fun x y => In y (succ x) /\ carried x y = true) delivers);
        [| exact Hr].
      intros x y [Hxy _]. exact Hxy. }
    apply (reached_from_complete nodes v (Hnodes k v Hk Hkv) Hnodes k) in Hr'.
    rewrite (Hwith k v Hk Hkv Hturn Hr') in Hcar. discriminate.
  Qed.
  (** Routing uses the cached reachability walk only when this patch,
      cable and target identify a real edge from the ended turn. *)
  Definition hold (edge : bool) (turn : A) (walk : unit -> list A) :=
    if edge then mem turn (walk tt) else false.

  Theorem hold_iff nodes edge turn target :
    In target nodes ->
    (forall x y, In x nodes -> In y (succ x) -> In y nodes) ->
    hold edge turn (fun _ => reached_from nodes target) = true <->
    edge = true /\ reach delivers target turn.
  Proof.
    intros Target Closed. unfold hold. destruct edge; [|intuition discriminate].
    rewrite mem_In. split.
    - intro H. split; [reflexivity|now apply reached_from_sound in H].
    - intros [_ H]. now apply reached_from_complete.
  Qed.
End Reach.

(** Graph edges for an event are bounded by receiver admission. A person's
    Keeper may hear a cable as sender even when the same patch cannot
    wake it. Test the quorum after authority and actor exclusion. *)
Module Recipients.
(** Whose rows a patch may queue at a Keeper. An operator's patch reaches
    every Keeper and vouches for the turn its row opens. A person's own
    patch reaches the operator's Keepers and vouches only at that person's
    Keepers. A shared patch reaches only the operator's Keepers. The patch
    of a stopped owner reaches no one. What cannot be read yet waits.
    [vouched] is the flag the row carries to the turn. *)
Inductive authority (U : Type) := Operator | Owned (u : U) | Shared.
Inductive standing := Active | Inactive | Unread_owner.
Inductive receiver (U : Type) := Open | Person (v : U) | Disabled | Unread.
Inductive withhold := Operator_patch_required | Owner_mismatch | Patch_owner_inactive.
Inductive verdict := Allow (vouched : bool) | Await | Withhold (w : withhold).

Arguments Operator {U}. Arguments Owned {U} u. Arguments Shared {U}.
Arguments Open {U}. Arguments Person {U} v. Arguments Disabled {U}. Arguments Unread {U}.

Section Admission.
Context {U : Type} (same : U -> U -> bool) (standing_of : U -> standing).
Hypothesis identity : forall x y, same x y = true <-> x = y.

(** An operator's patch reads neither the owner nor the receiver. A
    person's patch reads the receiver only while its owner is active. *)
Definition admission (a : authority U) (r : unit -> receiver U) :=
  match a with
  | Operator => Allow true
  | Shared =>
      match r tt with
      | Open => Allow false
      | Person _ | Disabled => Withhold Operator_patch_required
      | Unread => Await
      end
  | Owned u =>
      match standing_of u with
      | Inactive => Withhold Patch_owner_inactive
      | Unread_owner => Await
      | Active =>
          match r tt with
          | Open => Allow false
          | Person v => if same u v then Allow true else Withhold Owner_mismatch
          | Disabled => Withhold Operator_patch_required
          | Unread => Await
          end
      end
  end.

Theorem allow_iff a r vouched :
  admission a r = Allow vouched <->
    (a = Operator /\ vouched = true) \/
    (r tt = Open /\ vouched = false /\
       (a = Shared \/ exists u, a = Owned u /\ standing_of u = Active)) \/
    (exists u, a = Owned u /\ standing_of u = Active /\ r tt = Person u /\ vouched = true).
Proof.
  unfold admission. destruct a as [|u|]; [|destruct (standing_of u) eqn:Standing|].
  - split; [intros [= <-]; auto|].
    intros [[_ ->]|[[_ [_ [Bad|[w [Bad _]]]]]|[w [Bad _]]]]; easy.
  - destruct (r tt) as [|v| |] eqn:Reached.
    + split; [intros [= <-]; right; left; eauto 7|].
      intros [[Bad _]|[[_ [-> _]]|[w [_ [_ [Bad _]]]]]]; easy.
    + destruct (same u v) eqn:Same.
      * apply identity in Same as <-.
        split; [intros [= <-]; right; right; eauto|].
        intros [[Bad _]|[[Bad _]|[w [[= <-] [_ [_ ->]]]]]]; easy.
      * split; [discriminate|].
        intros [[Bad _]|[[Bad _]|[w [[= <-] [_ [[= ->] _]]]]]];
          [easy|easy|rewrite (proj2 (identity u u) eq_refl) in Same; discriminate].
    + split; [discriminate|]. intros [[Bad _]|[[Bad _]|[w [_ [_ [Bad _]]]]]]; easy.
    + split; [discriminate|]. intros [[Bad _]|[[Bad _]|[w [_ [_ [Bad _]]]]]]; easy.
  - split; [discriminate|].
    intros [[Bad _]|[[_ [_ [Bad|[w [[= <-] Active']]]]]|[w [[= <-] [Active' _]]]]];
      [easy|easy|congruence|congruence].
  - split; [discriminate|].
    intros [[Bad _]|[[_ [_ [Bad|[w [[= <-] Active']]]]]|[w [[= <-] [Active' _]]]]];
      [easy|easy|congruence|congruence].
  - destruct (r tt) eqn:Reached; split; try discriminate.
    + intros [= <-]. right; left; auto.
    + intros [[Bad _]|[[_ [-> _]]|[w [Bad _]]]]; easy.
    + intros [[Bad _]|[[Bad _]|[w [Bad _]]]]; easy.
    + intros [[Bad _]|[[Bad _]|[w [Bad _]]]]; easy.
    + intros [[Bad _]|[[Bad _]|[w [Bad _]]]]; easy.
Qed.

(** A row that carries the vouched flag, the only row a person's Keeper
    opens a turn for, came from the operator or from the person whose
    Keeper receives it. *)
Theorem vouched_by_owner a r :
  admission a r = Allow true ->
  a = Operator \/ exists u, a = Owned u /\ standing_of u = Active /\ r tt = Person u.
Proof.
  rewrite allow_iff. intros [[-> _]|[[_ [Bad _]]|[u [-> [Active' [Reached _]]]]]];
    [left; reflexivity|discriminate|right; eauto].
Qed.

Theorem await_iff a r :
  admission a r = Await <->
    (a = Shared /\ r tt = Unread) \/
    (exists u, a = Owned u /\
       (standing_of u = Unread_owner \/ (standing_of u = Active /\ r tt = Unread))).
Proof.
  unfold admission. destruct a as [|u|].
  - split; [discriminate|]. intros [[Bad _]|[u [Bad _]]]; discriminate.
  - destruct (standing_of u) eqn:Standing.
    + destruct (r tt) as [|v| |] eqn:Reached;
        [| destruct (same u v) | |]; split; try discriminate;
        try (intros [[Bad _]|[w [[= <-] [Unread'|[_ Unread']]]]]; congruence).
      intros _. right. eauto.
    + split; [discriminate|].
      intros [[Bad _]|[w [[= <-] [Unread'|[Active' _]]]]]; congruence.
    + split; [intros _; right; eauto|reflexivity].
  - destruct (r tt) eqn:Reached; split; try discriminate;
      try (intros [[_ Unread']|[w [Bad _]]]; congruence).
    intros _. left. auto.
Qed.

(** An active owner's patch is withheld from another person's Keeper. *)
Theorem mismatch_iff a r :
  admission a r = Withhold Owner_mismatch <->
    exists u v, a = Owned u /\ standing_of u = Active /\ r tt = Person v /\ u <> v.
Proof.
  unfold admission. destruct a as [|u|].
  - split; [discriminate|intros (u&v&Bad&_); discriminate].
  - destruct (standing_of u) eqn:Standing.
    + destruct (r tt) as [|v| |] eqn:Reached;
        try (split; [discriminate|intros (w&x&Hw&_&Hx&_); discriminate Hx]).
      destruct (same u v) eqn:Same.
      * split; [discriminate|].
        intros (w&x&Hw&_&Hx&Differ). injection Hw as <-. injection Hx as <-.
        apply identity in Same. contradiction.
      * split; [intros _|reflexivity].
        exists u, v. split; [reflexivity|]. split; [exact Standing|].
        split; [reflexivity|]. intros Equal. subst v.
        rewrite (proj2 (identity u u) eq_refl) in Same. discriminate.
    + split; [discriminate|intros (w&x&Hw&Active'&_); congruence].
    + split; [discriminate|intros (w&x&Hw&Active'&_); congruence].
  - destruct (r tt); split; try discriminate; intros (w&x&Bad&_); discriminate.
Qed.

(** A stopped owner's patch reaches no one, whatever the receiver. *)
Theorem inactive_iff a r :
  admission a r = Withhold Patch_owner_inactive <->
    exists u, a = Owned u /\ standing_of u = Inactive.
Proof.
  unfold admission. destruct a as [|u|].
  - split; [discriminate|intros (u&Bad&_); discriminate].
  - destruct (standing_of u) eqn:Standing.
    + split; [|intros (w&Hw&Stopped); injection Hw as <-; congruence].
      destruct (r tt) as [|v| |]; try discriminate.
      destruct (same u v); discriminate.
    + split; [intros _; eauto|reflexivity].
    + split; [discriminate|intros (w&Hw&Stopped); injection Hw as <-; congruence].
  - split; [destruct (r tt); discriminate|intros (u&Bad&_); discriminate].
Qed.

(** A Keeper that is not open to every patch, and is not the patch owner's
    own, needs an operator's patch. *)
Theorem operator_required_iff a r :
  admission a r = Withhold Operator_patch_required <->
    (a = Shared /\ (r tt = Disabled \/ exists v, r tt = Person v)) \/
    (exists u, a = Owned u /\ standing_of u = Active /\ r tt = Disabled).
Proof.
  unfold admission. destruct a as [|u|].
  - split; [discriminate|intros [[Bad _]|(u&Bad&_)]; discriminate].
  - destruct (standing_of u) eqn:Standing.
    + destruct (r tt) as [|v| |] eqn:Reached.
      * split; [discriminate|intros [[Bad _]|(w&_&_&Bad)]; discriminate].
      * split; [destruct (same u v); discriminate|].
        intros [[Bad _]|(w&_&_&Bad)]; discriminate.
      * split; [intros _; right; eauto|reflexivity].
      * split; [discriminate|intros [[Bad _]|(w&_&_&Bad)]; discriminate].
    + split; [discriminate|intros [[Bad _]|(w&Hw&Active'&_)]; [discriminate|]].
      injection Hw as <-. congruence.
    + split; [discriminate|intros [[Bad _]|(w&Hw&Active'&_)]; [discriminate|]].
      injection Hw as <-. congruence.
  - destruct (r tt) as [|v| |] eqn:Reached.
    + split; [discriminate|intros [[_ [Bad|(v&Bad)]]|(u&Bad&_)]; discriminate].
    + split; [intros _; left; eauto|reflexivity].
    + split; [intros _; left; auto|reflexivity].
    + split; [discriminate|intros [[_ [Bad|(v&Bad)]]|(u&Bad&_)]; discriminate].
Qed.
End Admission.

Definition admitted v := match v with Allow _ => true | Await | Withhold _ => false end.
Definition awaits v := match v with Await => true | Allow _ | Withhold _ => false end.

Section Members.
Context {A : Type}.
Variables can_receive continues : A -> bool.
Variable enough : list A -> bool.
Definition eligible xs := filter (fun x => can_receive x && continues x) xs.
Definition targets xs := let ys := eligible xs in if enough ys then ys else [].

Theorem targets_iff xs x :
  In x (targets xs) <->
  In x xs /\ can_receive x = true /\ continues x = true /\ enough (eligible xs) = true.
Proof.
  unfold targets. destruct (enough _) eqn:Quorum.
  - unfold eligible. rewrite filter_In, andb_true_iff. tauto.
  - simpl. intuition discriminate.
Qed.

Theorem short xs required :
  (forall ys, enough ys = true <-> required <= length ys) ->
  length (eligible xs) < required -> targets xs = [].
Proof.
  intros Counts TooFew. unfold targets.
  destruct (enough _) eqn:Quorum; [apply Counts in Quorum; lia|reflexivity].
Qed.
End Members.
(** One observation per eligible recipient. A known holder keeps its
    place across changes in standing. If any receipt is unread, only
    an already satisfied request can be answered. *)
Inductive receipt := Receipt_found | Receipt_absent | Receipt_unread.

Section Seats.
Context {A : Type} (equal : A -> A -> bool) (lookup : A -> receipt).
Hypothesis identity : forall x y, equal x y = true <-> x = y.

Fixpoint survey (names : list A) : list A * bool :=
  match names with
  | [] => ([], false)
  | x :: rest =>
      let fact := lookup x in
      let '(owners, gap) := survey rest in
      match fact with
      | Receipt_found => (x :: owners, gap)
      | Receipt_absent => (owners, gap)
      | Receipt_unread => (owners, true)
      end
  end.

Definition found x :=
  match lookup x with Receipt_found => true | _ => false end.

Definition remaining owners ranked :=
  filter (fun k => negb (mem A equal k owners)) ranked.

(** [names] is in stable name order. [rank] returns the same names in
    standing order, rotated by the event id within each standing. *)
Definition assign required names (rank : unit -> list A) :=
  let '(owners, gap) := survey names in
  if Nat.leb required (length owners) then Some (firstn required owners)
  else if gap then None
  else Some (owners ++ firstn (required - length owners) (remaining owners (rank tt))).

Theorem surveyed names :
  fst (survey names) = filter found names /\
  (snd (survey names) = true <->
    exists x, In x names /\ lookup x = Receipt_unread).
Proof.
  induction names as [|x rest IH].
  - simpl. split; [reflexivity|]. split; [discriminate|intros [k [[] _]]].
  - cbn [survey]. destruct (survey rest) as [owners gap].
    cbn [fst snd] in IH. destruct IH as [-> IH].
    assert (Unread : (exists y, In y (x :: rest) /\ lookup y = Receipt_unread)
                  <-> lookup x = Receipt_unread \/ gap = true).
    { rewrite IH. split.
      - intros [y [[->|Inside] G]]. auto. right. eauto.
      - intros [Here|[y [Inside G]]]; [exists x|exists y]; simpl; auto. }
    rewrite Unread. cbn [filter]. unfold found.
    destruct (lookup x); simpl; intuition congruence.
Qed.

Theorem held_iff names x :
  In x (fst (survey names)) <-> In x names /\ lookup x = Receipt_found.
Proof.
  rewrite (proj1 (surveyed names)), filter_In.
  unfold found. destruct (lookup x); intuition congruence.
Qed.

Theorem wait_iff required names rank :
  assign required names rank = None <->
  length (fst (survey names)) < required /\
  exists x, In x names /\ lookup x = Receipt_unread.
Proof.
  rewrite <- (proj2 (surveyed names)). unfold assign.
  destruct (survey names) as [owners gap]. cbn [fst snd].
  destruct (Nat.leb_spec0 required (length owners)), gap; intuition (congruence || lia).
Qed.

Theorem retained required names rank chosen x :
  assign required names rank = Some chosen ->
  length (fst (survey names)) <= required ->
  In x names -> lookup x = Receipt_found -> In x chosen.
Proof.
  intros Assigned Count Member Known.
  assert (Kept : In x (fst (survey names))) by (apply held_iff; auto).
  unfold assign in Assigned. destruct (survey names) as [prior gap].
  cbn [fst] in Count, Kept.
  destruct (Nat.leb required (length prior)).
  - rewrite firstn_all2 in Assigned by assumption. congruence.
  - destruct gap; [discriminate|]. inversion Assigned; subst.
    apply in_or_app. auto.
Qed.

Lemma prefix_in n (xs : list A) x : In x (firstn n xs) -> In x xs.
Proof. intro I. rewrite <- (firstn_skipn n xs). apply in_or_app. auto. Qed.

Lemma prefix_unique n (xs : list A) : NoDup xs -> NoDup (firstn n xs).
Proof.
  intro N. rewrite <- (firstn_skipn n xs) in N.
  exact (NoDup_app_remove_r _ _ N).
Qed.

Theorem filled required names rank chosen :
  NoDup names -> Permutation names (rank tt) -> required <= length names ->
  assign required names rank = Some chosen ->
  NoDup chosen /\ length chosen = required /\
  forall x, In x chosen -> In x names /\ lookup x <> Receipt_unread.
Proof.
  intros Unique Order Enough Assigned.
  pose proof (proj1 (surveyed names)) as Filter.
  pose proof (held_iff names) as H.
  pose proof (proj2 (surveyed names)) as U.
  unfold assign in Assigned. destruct (survey names) as [owners gap].
  cbn [fst snd] in Filter,H,U.
  assert (ND : NoDup owners) by (rewrite Filter; now apply NoDup_filter).
  destruct (Nat.leb_spec0 required (length owners)) as [Full|Short].
  - inversion Assigned; subst chosen. split; [now apply prefix_unique|].
    rewrite length_firstn. split; [lia|]. intros x X.
    apply prefix_in, H in X. intuition congruence.
  - destruct gap; [discriminate|]. inversion Assigned; subst chosen.
    set (others := remaining owners (rank tt)).
    assert (Other : forall x, In x others <-> In x names /\ ~ In x owners).
    { intro x. unfold others, remaining. rewrite filter_In, negb_true_iff.
      rewrite <- (mem_In A equal identity x owners).
      assert (Equiv : In x (rank tt) <-> In x names).
      { split; eapply Permutation_in; [symmetry|]; eauto. }
      rewrite Equiv. destruct (mem A equal x owners); intuition congruence. }
    assert (NoOther : NoDup others).
    { apply NoDup_filter. eapply Permutation_NoDup; eauto. }
    assert (Distinct : forall x, In x owners -> ~ In x others).
    { intros x InO InS. now apply Other in InS; tauto. }
    assert (Same : Permutation names (owners ++ others)).
    { apply NoDup_Permutation; [assumption|now apply NoDup_app|].
      intro x. rewrite in_app_iff, Other, H.
      destruct (lookup x); intuition congruence. }
    split.
    + apply NoDup_app; [assumption|now apply prefix_unique|].
      intros x X Y. apply prefix_in in Y. exact (Distinct x X Y).
    + pose proof (Permutation_length Same) as Count.
      rewrite length_app in Count. rewrite length_app, length_firstn.
      split; [lia|]. intros x X.
      assert (InNames : In x names).
      { apply (Permutation_in x (Permutation_sym Same)).
        apply in_app_iff in X. apply in_or_app.
        destruct X as [X|X]; [left|right; apply prefix_in in X]; assumption. }
      split; [assumption|]. intro Bad.
      assert (false = true) by (apply U; exists x; auto). discriminate.
Qed.
End Seats.

(** [possible] names the additional recipients whose declarations or
    admission could not be determined. They have already passed the
    exclusions that are known. No such recipient can take a new seat. *)
Definition enough required present possible :=
  Nat.leb (required - present) possible.
Theorem enough_iff required present possible :
  enough required present possible = true <-> required <= present + possible.
Proof. unfold enough. rewrite Nat.leb_le. lia. Qed.

Inductive gap := Delivery_history | Membership | Sending_group.
Inductive allocation (A : Type) :=
| Assigned (chosen : list A) | Insufficient | Wait (reason : gap).
Arguments Assigned {A} _.
Arguments Insufficient {A}.
Arguments Wait {A} _.

Section Roster.
Context {A : Type} (equal : A -> A -> bool) (lookup : A -> receipt).
Definition absent (x : A) :=
  match lookup x with Receipt_absent => true | Receipt_found | Receipt_unread => false end.
Definition replaces (possible chosen : list A) :=
  match possible with
  | [] => false
  | _ :: _ => existsb absent chosen && existsb (fun x => negb (absent x)) possible
  end.

(** [required - length names] avoids adding two list lengths on the host.
    A provable shortage cannot become serviceable on rereading the same
    roster. Aliases without files can identify a past delivery but
    cannot fill an extra seat. When enough visible members exist the normal receipt decision
    still runs. Never replace a possible holder with a fresh delivery. *)
Definition allocate required names possible aliases rank :=
  if Nat.leb required (length names) then
    match assign equal lookup required names rank with
    | None => Wait Delivery_history
    | Some chosen =>
        if replaces (aliases ++ possible) chosen then Wait Delivery_history else Assigned chosen
    end
  else if enough required (length names) (length possible)
       then Wait Membership else Insufficient.

Theorem replacement_iff possible chosen :
  replaces possible chosen = true <->
  (exists k, In k chosen /\ lookup k = Receipt_absent) /\
  (exists k, In k possible /\ lookup k <> Receipt_absent).
Proof.
  assert (Fresh : forall k, absent k = true <-> lookup k = Receipt_absent).
  { intro k. unfold absent. destruct (lookup k); intuition discriminate. }
  assert (Possible : forall k, negb (absent k) = true <-> lookup k <> Receipt_absent).
  { intro k. unfold absent. destruct (lookup k); simpl; intuition discriminate. }
  destruct possible as [|x xs].
  - split; [discriminate|intros [_ [k [[] _]]]].
  - unfold replaces. rewrite andb_true_iff, !existsb_exists.
    setoid_rewrite Fresh. setoid_rewrite Possible. reflexivity.
Qed.

Theorem insufficient_iff required names possible aliases rank :
  allocate required names possible aliases rank = Insufficient <->
  length names + length possible < required.
Proof.
  unfold allocate, enough. destruct (Nat.leb_spec0 required (length names)).
  - split; [|lia]. destruct (assign _ _ _ _ _) as [chosen|]; [destruct (replaces _ chosen)|]; discriminate.
  - destruct (Nat.leb_spec0 (required - length names) (length possible)); intuition (try discriminate; lia).
Qed.

Theorem recoverable_iff required names possible aliases rank :
  allocate required names possible aliases rank = Wait Membership <->
  length names < required <= length names + length possible.
Proof.
  unfold allocate, enough. destruct (Nat.leb_spec0 required (length names)).
  - split; [|lia]. destruct (assign _ _ _ _ _) as [chosen|]; [destruct (replaces _ chosen)|]; discriminate.
  - destruct (Nat.leb_spec0 (required - length names) (length possible)); intuition (try discriminate; lia).
Qed.

Theorem assigned_iff required names possible aliases rank chosen :
  allocate required names possible aliases rank = Assigned chosen <->
  required <= length names /\
  assign equal lookup required names rank = Some chosen /\
  replaces (aliases ++ possible) chosen = false.
Proof.
  unfold allocate, enough. destruct (Nat.leb_spec0 required (length names)).
  - destruct (assign _ _ _ _ _) as [picked|]; [|intuition discriminate].
    destruct (replaces (aliases ++ possible) picked) eqn:Guard; split; try discriminate;
      intros; intuition congruence.
  - destruct (_ <=? _); split; [discriminate|lia|discriminate|lia].
Qed.
End Roster.
End Recipients.

(** The due occurrence of a schedule that cables join to its Keeper. The
    scheduler can queue it as a row of its own, which keeps where the result
    of the schedule goes. A cable can queue it as its row, which keeps the
    vouched flag. A person's Keeper opens a turn only for the second. *)
Module Tick.
Import Recipients.

(** What a turn on a person's Runtime reads of a queued row. *)
Inductive row := First_start | Cable_row (vouched : bool) | Other_row.

Definition opens_on_a_persons_runtime (queued : row) : bool :=
  match queued with
  | First_start => true
  | Cable_row vouched => vouched
  | Other_row => false
  end.

Section Writer.
Context {U W : Type}.

Inductive writer :=
| Scheduler_writes (wake : W)
| Cable_writes
| Owner_not_read
| Reply_needs_a_waking_cable
| Reply_has_no_row.

(** [waking] is the wake of the cables that wake the Keeper for the tick, if
    there is one. [needs_reply] says that the schedule names where its result
    goes. *)
Definition writer_of (waking : option W) (needs_reply : bool) (r : receiver U) : writer :=
  match r with
  | Open =>
      match waking with
      | Some wake => Scheduler_writes wake
      | None => if needs_reply then Reply_needs_a_waking_cable else Cable_writes
      end
  | Person _ | Disabled => if needs_reply then Reply_has_no_row else Cable_writes
  | Unread =>
      match waking with
      | Some _ => Owner_not_read
      | None => if needs_reply then Owner_not_read else Cable_writes
      end
  end.

Definition written (w : writer) (vouched : bool) : option row :=
  match w with
  | Scheduler_writes _ => Some Other_row
  | Cable_writes => Some (Cable_row vouched)
  | Owner_not_read | Reply_needs_a_waking_cable | Reply_has_no_row => None
  end.

(** Whether a turn of the Keeper takes the row. No turn of it is admitted
    while its owner is disabled or cannot be read. *)
Definition taken (actual : receiver U) (queued : row) : bool :=
  match actual with
  | Open => true
  | Person _ => opens_on_a_persons_runtime queued
  | Disabled | Unread => false
  end.

(** Whose Keeper it is when a turn of it is admitted: a disabled owner is
    active again by then. *)
Inductive admitted_later : receiver U -> receiver U -> Prop :=
| Open_stays : admitted_later Open Open
| Person_stays v : admitted_later (Person v) (Person v)
| Owner_active_again v : admitted_later Disabled (Person v).

Context (same : U -> U -> bool) (standing_of : U -> standing).
Hypothesis identity : forall x y, same x y = true <-> x = y.

(** Every row that an admitted tick leaves is one its Keeper takes, whether
    the pass read whose Keeper it is or could not. The row waits while the
    owner is disabled. When the schedule names where its result goes, the row
    is the scheduler's own. *)
Theorem a_row_of_a_tick_is_taken a r actual later waking needs_reply vouched queued :
  r tt = actual \/ r tt = Unread -> admitted_later actual later ->
  admission same standing_of a r = Allow vouched ->
  written (writer_of waking needs_reply (r tt)) vouched = Some queued ->
  taken later queued = true /\ (needs_reply = true -> queued = Other_row).
Proof.
  intros Read Later Allowed Row.
  apply (allow_iff same standing_of identity) in Allowed.
  assert (Vouched : r tt <> Open -> vouched = true).
  { intro Owned_by_someone. destruct Allowed as [[_ V]|[[Bad _]|[u [_ [_ [_ V]]]]]];
      [exact V|contradiction|exact V]. }
  destruct (r tt) as [|v| |]; destruct Read as [Same|Same]; try discriminate Same;
    try subst actual; inversion Later; subst;
    try (assert (vouched = true) as -> by (apply Vouched; discriminate));
    destruct waking, needs_reply; simpl in Row; try discriminate Row;
    injection Row as <-; split; try reflexivity; discriminate.
Qed.

(** An occurrence is refused for good only where no cable can help: the
    schedule names where its result goes, and the Keeper belongs to a
    person. *)
Theorem a_final_refusal_is_the_same_for_every_cable waking needs_reply r :
  writer_of waking needs_reply r = Reply_has_no_row <->
  needs_reply = true /\ ((exists v, r = Person v) \/ r = Disabled).
Proof.
  destruct r as [|v| |], waking, needs_reply; simpl; split; try discriminate;
    try (intros [Bad _]; discriminate Bad);
    try (intros [_ [[v' Bad]|Bad]]; discriminate Bad);
    intros _; split; eauto.
Qed.
End Writer.
Arguments writer : clear implicits.

(** The rows of one schedule in its Keeper's queue. The scheduler's row names
    its schedule. A cable's row names only the event it carried, so the events
    of the schedule's own occurrences, [ticks], tell whether it is one. *)
Section Waiting.
Context {E : Type} (same : E -> E -> bool).

Inductive origin := Scheduled (own : bool) | Carried (event : E) | Unrelated.

Definition of_schedule (ticks : list E) (from : origin) : bool :=
  match from with
  | Scheduled own => own
  | Carried event => existsb (same event) ticks
  | Unrelated => false
  end.

(** What an occurrence that is due leaves in the queue. A schedule that keeps
    pace with its Keeper ([paced]) holds it back while a row of an earlier one
    waits there. The row of any other schedule takes the place of the earlier
    ones. *)
Definition fire (paced : bool) (ticks : list E) (new : origin) (queue : list origin) :=
  if paced && existsb (of_schedule ticks) queue then queue
  else filter (fun row => negb (of_schedule ticks row)) queue ++ [new].

(** The queues that can come about. An edit can change whether the schedule
    keeps pace, so each firing says it. The Keeper reads one row or many, one
    after another, in any order and at any time, or never. *)
Inductive comes_about (ticks : list E) : list origin -> Prop :=
| Nothing_queued : comes_about ticks []
| Schedule_fires paced new queue :
    comes_about ticks queue -> of_schedule ticks new = true ->
    comes_about ticks (fire paced ticks new queue)
| Another_arrives other queue :
    comes_about ticks queue -> of_schedule ticks other = false ->
    comes_about ticks (queue ++ [other])
| Keeper_reads before row after :
    comes_about ticks (before ++ row :: after) -> comes_about ticks (before ++ after).

Lemma none_left ticks queue :
  filter (of_schedule ticks)
    (filter (fun row => negb (of_schedule ticks row)) queue) = [].
Proof.
  induction queue as [|row queue IH]; [reflexivity|]. simpl.
  destruct (of_schedule ticks row) eqn:Own; simpl; [exact IH|]. now rewrite Own.
Qed.

Lemma others_kept ticks queue :
  filter (fun row => negb (of_schedule ticks row))
    (filter (fun row => negb (of_schedule ticks row)) queue) =
  filter (fun row => negb (of_schedule ticks row)) queue.
Proof.
  induction queue as [|row queue IH]; [reflexivity|]. simpl.
  destruct (of_schedule ticks row) eqn:Own; simpl; [exact IH|]. now rewrite Own, IH.
Qed.

(** However often the schedule fires while nobody reads, at most one row of it
    waits. *)
Theorem one_row_of_a_schedule_waits ticks queue :
  comes_about ticks queue -> length (filter (of_schedule ticks) queue) <= 1.
Proof.
  intro History. induction History as
    [| paced new queue _ IH Own | other queue _ IH Other | before row after _ IH].
  - simpl. lia.
  - unfold fire. destruct (paced && existsb (of_schedule ticks) queue); [exact IH|].
    rewrite filter_app, none_left. simpl. rewrite Own. simpl. lia.
  - rewrite filter_app. simpl. rewrite Other, app_nil_r. exact IH.
  - rewrite filter_app, length_app in IH |- *. simpl in IH.
    destruct (of_schedule ticks row); simpl in IH; lia.
Qed.

(** A row of the schedule is there after each firing, the new one unless an
    earlier one holds it back. No row of anything else is touched. *)
Theorem a_firing_leaves_a_row paced ticks new queue :
  of_schedule ticks new = true ->
  existsb (of_schedule ticks) (fire paced ticks new queue) = true /\
  (In new (fire paced ticks new queue) \/
   paced = true /\ existsb (of_schedule ticks) queue = true) /\
  filter (fun row => negb (of_schedule ticks row)) (fire paced ticks new queue) =
    filter (fun row => negb (of_schedule ticks row)) queue.
Proof.
  intro Own. unfold fire.
  destruct (paced && existsb (of_schedule ticks) queue) eqn:Held.
  - apply andb_true_iff in Held as [Paced Waits].
    split; [exact Waits|]. split; [right; now split|reflexivity].
  - rewrite existsb_app, filter_app, others_kept. simpl. rewrite Own. simpl.
    split; [apply orb_true_r|]. split; [left; apply in_or_app; right; now left|].
    apply app_nil_r.
Qed.
End Waiting.

(** Person 3 joins a schedule to their own Keeper with a cable that wakes.
    The scheduler's row opens no turn there. The cable's row opens one. *)
Example the_schedulers_row_opens_no_turn :
  admission Nat.eqb (fun _ => Active) (Owned 3) (fun _ => Person 3) = Allow true /\
  written (Scheduler_writes tt) true = Some Other_row /\
  taken (Person 3) Other_row = false /\
  writer_of (Some tt) false (Person 3) = Cable_writes /\
  taken (Person 3) (Cable_row true) = true.
Proof. repeat split. Qed.

(** Occurrences 1 and 2 of a schedule that keeps pace are carried by a cable
    and nobody reads. The first waits alone. If only the scheduler's own rows
    counted as the schedule's, both would wait. *)
Example an_unread_tick_holds_the_next :
  let twice ticks :=
    fire Nat.eqb true ticks (Carried 2) (fire Nat.eqb true ticks (Carried 1) []) in
  twice [1; 2] = [Carried 1] /\ twice [] = [Carried 1; Carried 2] /\
  fire Nat.eqb false [1; 2] (Carried 2) [Unrelated; Carried 1] =
    [Unrelated; Carried 2].
Proof. repeat split. Qed.
End Tick.

(** A producer retains one submission across an entire pass. Keep
    the first retryable failure, or the first settled refusal when
    there was no retryable failure. A settled refusal can block a
    single-recipient source or a shutdown, not a running ordered feed. *)
Module Source.
Inductive policy := Keep_every_refusal | Keep_retryable.
Inductive report (A : Type) := Clear | Retry (why : A) | Final (why : A).
Arguments Clear {A}.
Arguments Retry {A} _.
Arguments Final {A} _.
Inductive decision (A : Type) := Advance | Keep (why : A) | Stopping (why : A).
Arguments Advance {A}.
Arguments Keep {A} _.
Arguments Stopping {A} _.
Section Pass.
Context {A : Type}.

Definition combine (prior next : report A) :=
  match prior, next with
  | Clear, _ | Final _, Retry _ => next
  | Final _, (Clear | Final _) | Retry _, _ => prior
  end.

Definition after (rule : policy) (stopping : unit -> bool) (result : report A) :=
  match result with
  | Clear => Advance
  | Retry why => if stopping tt then Stopping why else Keep why
  | Final why =>
      if stopping tt then Stopping why
      else match rule with Keep_every_refusal => Keep why | Keep_retryable => Advance end
  end.

Definition run rule stopping reports :=
  after rule stopping (fold_left combine reports Clear).

Theorem retry_sticks why rest :
  fold_left combine rest (Retry why) = Retry why.
Proof. induction rest; simpl; auto. Qed.

Theorem preserves_retry pre post why rule stopping :
  run rule stopping (pre ++ Retry why :: post) <> Advance.
Proof.
  unfold run. rewrite fold_left_app. destruct (fold_left combine pre Clear);
    cbn [fold_left combine]; rewrite retry_sticks; simpl;
    destruct (stopping tt); discriminate.
Qed.

Theorem first_retry pre post why rule stopping :
  (forall w, ~ In (Retry w) pre) ->
  run rule stopping (pre ++ Retry why :: post) =
    if stopping tt then Stopping why else Keep why.
Proof.
  intro NoneBefore.
  assert (H : forall (start : report A), (forall w, start <> Retry w) ->
            forall w, fold_left combine pre start <> Retry w).
  { induction pre as [|x xs IH]; intros start Fresh w.
    - apply Fresh.
    - simpl. apply IH.
      + intros v Found. apply (NoneBefore v). now right.
      + intros v. specialize (Fresh v). specialize (NoneBefore v).
        destruct start,x; simpl in *; intuition congruence. }
  unfold run. rewrite fold_left_app.
  specialize (H Clear ltac:(intros; discriminate)).
  destruct (fold_left combine pre Clear) as [|w|w]; [|contradiction (H w eq_refl)|];
    cbn [fold_left combine]; rewrite retry_sticks; reflexivity.
Qed.

Theorem final_iff why rule stopping :
  after rule stopping (Final why) = Advance <->
  rule = Keep_retryable /\ stopping tt = false.
Proof. unfold after. destruct (stopping tt), rule; intuition discriminate. Qed.

Theorem empty rule stopping : run rule stopping [] = Advance.
Proof. reflexivity. Qed.
End Pass.
End Source.

(** A cable can be a possible listener even when a file that decides
    its sending group is temporarily unreadable. A known filter or
    gate rejection rules out delivery independently of that file. *)
Module Cable.
Inductive origin := Heard | Possible | Silent.
Inductive gate := Gate_opens | Gate_shuts | Gate_unread.
Inductive condition := Matches | Needs_links | Filtered.
Inductive decision := Pass | Skip | Shut | Check_source | Check_gate | Check_links.

Definition hearing (known : bool) (possible : unit -> bool) :=
  if known then Heard else if possible tt then Possible else Silent.

Definition route from condition (read : unit -> gate) :=
  match from, condition with
  | Silent, _ | _, Filtered => Skip
  | Heard, Matches =>
      match read tt with
      | Gate_opens => Pass | Gate_unread => Check_gate | Gate_shuts => Shut
      end
  | Heard, Needs_links =>
      match read tt with
      | Gate_shuts => Shut | Gate_opens | Gate_unread => Check_links
      end
  | Possible, (Matches | Needs_links) =>
      match read tt with
      | Gate_shuts => Skip | Gate_opens | Gate_unread => Check_source
      end
  end.

Theorem hearing_iff known possible :
  (hearing known possible = Heard <-> known = true) /\
  (hearing known possible = Possible <-> known = false /\ possible tt = true).
Proof. unfold hearing. destruct known, (possible tt); intuition discriminate. Qed.

Theorem pass_iff from check read :
  route from check read = Pass <->
  from = Heard /\ check = Matches /\ read tt = Gate_opens.
Proof. unfold route. destruct from, check, (read tt); intuition discriminate. Qed.

Theorem waiting_iff from check read :
  (route from check read = Check_source \/
   route from check read = Check_links \/
   route from check read = Check_gate) <->
  from <> Silent /\ check <> Filtered /\ read tt <> Gate_shuts /\
  (from = Possible \/ check = Needs_links \/ read tt = Gate_unread).
Proof. unfold route. destruct from, check, (read tt); intuition discriminate. Qed.

Theorem shut_is_final from check read :
  read tt = Gate_shuts ->
  route from check read = Shut \/ route from check read = Skip.
Proof. unfold route. intros ->. destruct from, check; auto. Qed.

(** Conditions that could change on a reread only hold the source if
    a recipient could take a delivery. For decided events the ordinary
    interpreter can still report the actual refusal. *)
Definition restrict (action : decision) (could_receive : unit -> bool) :=
  match action with
  | Check_source | Check_gate | Check_links => if could_receive tt then action else Skip
  | Pass | Shut | Skip => action
  end.

Theorem keep_possible action possible :
  possible tt = true -> restrict action possible = action.
Proof. destruct action; simpl; intros H; try rewrite H; reflexivity. Qed.

Theorem reject_impossible action possible :
  possible tt = false ->
  restrict action possible = Pass \/ restrict action possible = Shut \/
  restrict action possible = Skip.
Proof. destruct action; simpl; intros H; try rewrite H; auto. Qed.

Definition both (left right : gate) :=
  match left, right with
  | Gate_shuts, _ | _, Gate_shuts => Gate_shuts
  | Gate_opens, Gate_opens => Gate_opens
  | Gate_unread, _ | _, Gate_unread => Gate_unread
  end.

Definition invert (g : gate) :=
  match g with
  | Gate_opens => Gate_shuts
  | Gate_shuts => Gate_opens
  | Gate_unread => Gate_unread
  end.

Theorem both_shut left right :
  both left right = Gate_shuts <-> left = Gate_shuts \/ right = Gate_shuts.
Proof. destruct left, right; simpl; intuition discriminate. Qed.

Theorem both_open left right :
  both left right = Gate_opens <-> left = Gate_opens /\ right = Gate_opens.
Proof. destruct left, right; simpl; intuition discriminate. Qed.

Theorem invert_twice g : invert (invert g) = g.
Proof. destruct g; reflexivity. Qed.

(** The direct Keeper admission check can disprove a retry. Only a
    definitive absence can do so when access is still uncertain. *)
Definition direct (allowed : bool) (uncertain absent : unit -> bool) :=
  if allowed || uncertain tt then negb (absent tt) else false.

Theorem direct_iff allowed uncertain absent :
  direct allowed uncertain absent = true <->
  (allowed = true \/ uncertain tt = true) /\ absent tt = false.
Proof.
  unfold direct. destruct allowed, (uncertain tt), (absent tt); simpl; intuition discriminate.
Qed.
End Cable.

(** A Keeper has one declaration and belongs to at most one group.
    [reserved] is the missing identity whose presence in a *different*
    sending group would be required for this cable to ring. *)
Module Roles.
Section Names.
Context {K : Type}.
Variable same : K -> K -> bool.
Definition free (reserved : option K) k :=
  match reserved with
  | Some sender => negb (same k sender)
  | None => true
  end.

Definition capacity reserved required present possible :=
  Recipients.enough required present (length (filter (free reserved) possible)).

Theorem single_group k names :
  same k k = true -> ~ In k (filter (free (Some k)) names).
Proof.
  intro Refl. rewrite filter_In. simpl. rewrite Refl. intuition discriminate.
Qed.

Theorem singleton_short k present :
  same k k = true -> capacity (Some k) (S present) present [k] = false.
Proof.
  intro Refl. unfold capacity. simpl. rewrite Refl. cbn [negb length].
  destruct (Recipients.enough (S present) present 0) eqn:Count; [|reflexivity].
  apply Recipients.enough_iff in Count. lia.
Qed.


(** A missing group is final. If the group file failed but the Keeper
    directory was listed, [Pending] still knows the identities that
    name this group. Only a failed Keeper listing defeats that bound. *)
Inductive roster :=
| Absent | Listed | Pending (declared : list K) | Unlisted.

Definition hidden (scan : roster) (unread : list K) :=
  match scan with
  | Absent | Unlisted => []
  | Listed => unread
  | Pending declared => declared ++ unread
  end.

Definition possible (scan : roster) (test : unit -> bool) :=
  match scan with
  | Unlisted => true
  | Absent => false
  | Listed | Pending _ => test tt
  end.

Definition reserve {G : Type} (equal : G -> G -> bool) (gid : G)
    (source : option (G * K)) :=
  match source with
  | Some (origin, sender) => if equal origin gid then None else Some sender
  | None => None
  end.

Definition idle (visible : bool) reserved scan unread :=
  if visible then Cable.Gate_opens
  else if possible scan (fun _ => capacity reserved 1 0 (hidden scan unread))
       then Cable.Gate_unread else Cable.Gate_shuts.

Theorem pending_bound declared unread reserved required :
  possible (Pending declared)
    (fun _ => capacity reserved required 0 (hidden (Pending declared) unread)) = true <->
  required <= length (filter (free reserved) (declared ++ unread)).
Proof. unfold possible, capacity, hidden. apply Recipients.enough_iff. Qed.

Theorem pending_short declared unread reserved required :
  length declared + length unread < required ->
  possible (Pending declared)
    (fun _ => capacity reserved required 0 (hidden (Pending declared) unread)) = false.
Proof.
  intro Short. destruct (possible _ _) eqn:Flag; [|reflexivity].
  apply pending_bound in Flag.
  assert (F : forall xs, length (filter (free reserved) xs) <= length xs).
  { induction xs as [|x xs IH]; simpl; [lia|]. destruct (free reserved x); simpl; lia. }
  specialize (F (declared ++ unread)). rewrite length_app in F. lia.
Qed.

Theorem idle_uncertain visible reserved scan unread :
  idle visible reserved scan unread = Cable.Gate_unread <->
  visible = false /\
  (scan = Unlisted \/ exists k, In k (hidden scan unread) /\ free reserved k = true).
Proof.
  assert (H : forall xs,
    capacity reserved 1 0 xs = true <-> exists k, In k xs /\ free reserved k = true).
  { intro xs. unfold capacity. rewrite Recipients.enough_iff.
    split.
    - intro Count. destruct (filter (free reserved) xs) as [|k rest] eqn:E; [simpl in Count; lia|].
      exists k. apply filter_In. rewrite E. left. reflexivity.
    - intros [k InBoth]. apply filter_In in InBoth.
      destruct (filter (free reserved) xs); simpl in *; [contradiction|lia]. }
  unfold idle. destruct visible; [intuition discriminate|].
  destruct scan; cbn [possible hidden].
  - split; [discriminate|intros [_ [E | [k [I _]]]]; [discriminate|contradiction]].
  - rewrite <- H; destruct (capacity _ _ _ _); intuition discriminate.
  - rewrite <- H; destruct (capacity _ _ _ _); intuition discriminate.
  - intuition.
Qed.

Theorem single_sender_idle {G : Type} (equal : G -> G -> bool) origin gid sender :
  equal origin gid = false -> same sender sender = true ->
  idle false (reserve equal gid (Some (origin,sender))) Listed [sender] = Cable.Gate_shuts.
Proof.
  intros Different Refl. unfold reserve. rewrite Different.
  unfold idle, possible, hidden. rewrite (singleton_short sender 0 Refl). reflexivity.
Qed.

(** What a Keeper does now. No wake reaches a stopped one: it is not idle, and
    it holds no group back. *)
Inductive member_status := Member_idle | Member_busy | Member_stopped.
Definition resting status :=
  match status with Member_idle => true | Member_busy | Member_stopped => false end.
Definition working status :=
  match status with Member_busy => true | Member_idle | Member_stopped => false end.

(** A group has nothing in progress: somebody is idle and nobody is busy. *)
Definition at_rest (group : list member_status) :=
  In Member_idle group /\ ~ In Member_busy group.

(** Whether the group's signal goes out when a turn ends. [members] are the
    Keepers known to be in the group. [unplaced] are the [hidden] ones, whose
    declaration could not be read: any of them may be a member. *)
Definition all_idle (scan : roster) (members unplaced : list member_status) :=
  match scan with
  | Absent => Cable.Gate_shuts
  | Unlisted | Pending _ => Cable.Gate_unread
  | Listed =>
      if existsb working members then Cable.Gate_shuts
      else if existsb resting members
      then if existsb working unplaced then Cable.Gate_unread else Cable.Gate_opens
      else if existsb resting unplaced then Cable.Gate_unread else Cable.Gate_shuts
  end.

(** The end of [k]'s turn asks for the group that [k] is known to be in, and
    for each group whose signal is [held] back. A turn can end without this
    question, or its Keeper can be placed elsewhere by then, so whose turn it
    was does not matter for a held signal. *)
Definition end_asks k (members : list K) (held : bool) := mem K same k members || held.

Lemma busy_in statuses :
  existsb working statuses = true <-> In Member_busy statuses.
Proof.
  rewrite existsb_exists. split; [|eauto].
  intros [status [Inside Busy]]. destruct status; (assumption || discriminate).
Qed.

Lemma idle_in statuses :
  existsb resting statuses = true <-> In Member_idle statuses.
Proof.
  rewrite existsb_exists. split; [|eauto].
  intros [status [Inside Idle]]. destruct status; (assumption || discriminate).
Qed.

Lemma nobody_busy statuses :
  existsb working statuses = false <-> ~ In Member_busy statuses.
Proof. rewrite <- busy_in, not_true_iff_false. reflexivity. Qed.

Lemma nobody_idle statuses :
  existsb resting statuses = false <-> ~ In Member_idle statuses.
Proof. rewrite <- idle_in, not_true_iff_false. reflexivity. Qed.

(** The signal goes out exactly when it is true whichever of the unplaced
    Keepers are in the group. *)
Theorem all_idle_is_said_only_when_true scan members unplaced :
  all_idle scan members unplaced = Cable.Gate_opens <->
  scan = Listed /\ forall joined, incl joined unplaced -> at_rest (members ++ joined).
Proof.
  unfold all_idle, at_rest. split.
  - destruct scan; try discriminate. split; [reflexivity|].
    destruct (existsb working members) eqn:Busy; [discriminate|].
    destruct (existsb resting members) eqn:Idle;
      [|destruct (existsb resting unplaced); discriminate].
    destruct (existsb working unplaced) eqn:Hidden; [discriminate|].
    apply nobody_busy in Busy, Hidden. apply idle_in in Idle.
    intros joined Within. rewrite !in_app_iff.
    split; [now left|]. intros [Known|Joined]; [tauto|]. apply Hidden, Within, Joined.
  - intros [-> True].
    destruct (True [] (incl_nil_l _)) as [Idle Busy]. rewrite app_nil_r in Idle, Busy.
    destruct (True unplaced (incl_refl _)) as [_ Hidden]. rewrite in_app_iff in Hidden.
    apply nobody_busy in Busy. apply idle_in in Idle. rewrite Busy, Idle.
    assert (Free : existsb working unplaced = false) by (apply nobody_busy; tauto).
    rewrite Free. reflexivity.
Qed.

(** It is refused for good only when it is false whichever of them are. *)
Theorem all_idle_is_denied_only_when_false members unplaced :
  all_idle Listed members unplaced = Cable.Gate_shuts <->
  forall joined, incl joined unplaced -> ~ at_rest (members ++ joined).
Proof.
  unfold all_idle, at_rest. split.
  - destruct (existsb working members) eqn:Busy.
    + intros _ joined _ [_ Free]. apply Free, in_or_app. left. now apply busy_in.
    + destruct (existsb resting members) eqn:Idle;
        [destruct (existsb working unplaced); discriminate|].
      destruct (existsb resting unplaced) eqn:Hidden; [discriminate|].
      apply nobody_idle in Idle, Hidden. intros _ joined Within [Someone _].
      apply in_app_iff in Someone as [Known|Joined]; [tauto|].
      apply Hidden, Within, Joined.
  - intros False.
    destruct (existsb working members) eqn:Busy; [reflexivity|].
    apply nobody_busy in Busy.
    destruct (existsb resting members) eqn:Idle.
    + apply idle_in in Idle. exfalso. apply (False [] (incl_nil_l _)).
      rewrite app_nil_r. tauto.
    + destruct (existsb resting unplaced) eqn:Hidden; [|reflexivity].
      apply idle_in in Hidden. exfalso. apply (False [Member_idle]).
      * intros status [<-|[]]. exact Hidden.
      * rewrite !in_app_iff. split; [right; now left|].
        intros [Known|[Bad|[]]]; [tauto|discriminate].
Qed.

(** The host's look at one group: whose turn ended, or [None] after a cycle
    that opened no turn, the roster, the members, the Keepers that could not be
    placed, and what each Keeper does then. The host reads the Keepers one after
    the other, so one of them can start work after it was read. *)
Record look := {
  ended : option K; read : roster; known : list K; lost : list K; doing : K -> member_status
}.

Definition answer (l : look) :=
  all_idle (read l) (map (doing l) (known l)) (map (doing l) (lost l)).

(** A cycle that opened no turn asks only for a signal held back. *)
Definition asked (held : bool) (l : look) : option Cable.gate :=
  if match ended l with Some k => end_asks k (known l) held | None => held end
  then Some (answer l) else None.

(** Asking holds the signal back, and sending it lets it go. The host lets it
    go right before it sends. A look that finds the group removed drops it. *)
Definition held_after (held : bool) (l : look) : bool :=
  match read l with
  | Absent => false
  | Listed | Pending _ | Unlisted =>
      match asked held l with
      | Some Cable.Gate_opens => false
      | Some Cable.Gate_shuts | Some Cable.Gate_unread => true
      | None => held
      end
  end.

(** A signal that was asked for and did not go out goes out at the first look
    that finds it true, whoever's turn ended then, or nobody's. No look until
    then may find the group removed. *)
Theorem a_held_signal_goes_out_when_it_is_true first between last :
  read first <> Absent ->
  (exists refused, asked false first = Some refused /\ refused <> Cable.Gate_opens) ->
  (forall l, In l between -> read l <> Absent /\ answer l <> Cable.Gate_opens) ->
  answer last = Cable.Gate_opens ->
  asked (fold_left held_after (first :: between) false) last = Some Cable.Gate_opens.
Proof.
  intros Stands [refused [First Refused]] Untrue Opens. cbn [fold_left].
  assert (Asks : forall l, asked true l = Some (answer l)).
  { intro l. unfold asked, end_asks.
    destruct (ended l); [now rewrite orb_true_r|reflexivity]. }
  assert (Kept : forall held l gate, read l <> Absent -> asked held l = Some gate ->
    gate <> Cable.Gate_opens -> held_after held l = true).
  { intros held l gate Here Asked Shut. unfold held_after. rewrite Asked.
    destruct (read l) eqn:Read; [congruence| | |]; destruct gate; congruence. }
  assert (Waits : forall looks,
    (forall l, In l looks -> read l <> Absent /\ answer l <> Cable.Gate_opens) ->
    fold_left held_after looks true = true).
  { induction looks as [|l looks IH]; intro Each; [reflexivity|]. cbn [fold_left].
    destruct (Each l (or_introl eq_refl)) as [Here Shut].
    rewrite (Kept true l (answer l) Here (Asks l) Shut).
    apply IH. intros l' Later. apply Each. now right. }
  rewrite (Kept false first refused Stands First Refused), (Waits between Untrue), Asks.
  now rewrite Opens.
Qed.

Section Ends.
Hypothesis identity : forall x y, same x y = true <-> x = y.
Variable status : K -> member_status.

(** The last turn to end in a group brings its signal: the end of a known
    member's turn asks, and so does any end once the signal was held back. *)
Theorem the_last_end_in_a_group_is_heard k held members unplaced :
  In k members \/ held = true ->
  (exists free, In free members /\ status free = Member_idle) ->
  (forall x, In x (members ++ unplaced) -> status x <> Member_busy) ->
  end_asks k members held = true /\
  all_idle Listed (map status members) (map status unplaced) = Cable.Gate_opens.
Proof.
  intros Asks [free [Known Idle]] Ended. split.
  - unfold end_asks. apply orb_true_iff. now rewrite (mem_In K same identity).
  - assert (Nobody : forall xs, incl xs (members ++ unplaced) ->
      existsb working (map status xs) = false).
    { intros xs Some_of. apply nobody_busy. intro Busy.
      apply in_map_iff in Busy as [x [Works X]]. exact (Ended x (Some_of x X) Works). }
    unfold all_idle.
    rewrite (Nobody members (incl_appl _ (incl_refl _))).
    rewrite (Nobody unplaced (incl_appr _ (incl_refl _))).
    assert (Someone : existsb resting (map status members) = true).
    { apply idle_in. rewrite <- Idle. now apply in_map. }
    rewrite Someone. reflexivity.
Qed.

(** The host ranks the idle ones first. *)
Definition idle_first ranked :=
  forall before k after, ranked = before ++ k :: after ->
  status k <> Member_idle -> forall later, In later after -> status later <> Member_idle.

(** Work that a cable hands to one member on this signal goes to an idle one.
    [eligible] are the members that the cable's patch may wake. When none of
    them is idle the work waits at a stopped one. It never goes to one that
    works. The signal and the choice use one reading of what each member does:
    a member that starts a turn between two readings can be chosen, and the
    work then waits in its queue. *)
Theorem work_on_the_signal_goes_to_a_free_member lookup members unplaced eligible
    possible aliases rank chosen :
  all_idle Listed (map status members) (map status unplaced) = Cable.Gate_opens ->
  incl eligible members ->
  (forall k, In k eligible -> lookup k <> Recipients.Receipt_found) ->
  Permutation eligible (rank tt) -> idle_first (rank tt) ->
  Recipients.allocate same lookup 1 eligible possible aliases rank =
    Recipients.Assigned chosen ->
  exists k, chosen = [k] /\ In k eligible /\ status k <> Member_busy /\
    ((exists free, In free eligible /\ status free = Member_idle) ->
     status k = Member_idle).
Proof.
  intros Opens Within Fresh Order First Assigned.
  apply Recipients.assigned_iff in Assigned as [Enough [Seat _]].
  assert (None_found : fst (Recipients.survey lookup eligible) = []).
  { rewrite (proj1 (Recipients.surveyed lookup eligible)).
    destruct (filter (Recipients.found lookup) eligible) as [|x rest] eqn:Found; [reflexivity|].
    assert (X : In x (filter (Recipients.found lookup) eligible)) by (rewrite Found; now left).
    apply filter_In in X as [X Receipt]. unfold Recipients.found in Receipt.
    specialize (Fresh x X). destruct (lookup x); congruence. }
  unfold Recipients.assign in Seat.
  destruct (Recipients.survey lookup eligible) as [owners gap].
  cbn [fst] in None_found. subst owners. cbn [length Nat.leb] in Seat.
  destruct gap; [discriminate|].
  assert (All : Recipients.remaining same [] (rank tt) = rank tt).
  { unfold Recipients.remaining. apply forallb_filter_id, forallb_forall.
    reflexivity. }
  rewrite All in Seat. cbn [app Nat.sub] in Seat.
  destruct (rank tt) as [|k after] eqn:Ranked.
  { apply Permutation_length in Order. simpl in Order. lia. }
  cbn [firstn] in Seat. injection Seat as <-.
  assert (Eligible : In k eligible)
    by (apply (Permutation_in k (Permutation_sym Order)); now left).
  exists k. split; [reflexivity|]. split; [exact Eligible|]. split.
  - intro Works. apply all_idle_is_said_only_when_true in Opens as [_ True].
    destruct (True [] (incl_nil_l _)) as [_ Free]. rewrite app_nil_r in Free.
    apply Free. rewrite <- Works. now apply in_map, Within.
  - intros [free [Free Idle]].
    apply (Permutation_in free Order) in Free as [->|Later]; [exact Idle|].
    destruct (status k) eqn:Standing; [reflexivity| |];
      exfalso; apply (First [] k after eq_refl) with (later := free);
      congruence || assumption.
Qed.
End Ends.

(** A member is idle and a Keeper that could not be placed works. Without that
    Keeper the answer would be the signal, and it may be false. *)
Example a_working_unread_keeper_holds_the_signal :
  all_idle Listed [Member_idle] [Member_busy] = Cable.Gate_unread /\
  all_idle Listed [Member_idle] [] = Cable.Gate_opens /\
  ~ at_rest ([Member_idle] ++ [Member_busy]).
Proof. repeat split. intros [_ Free]. apply Free. right. now left. Qed.

(** One that does not work holds nothing back. *)
Example an_unread_keeper_at_rest_holds_nothing :
  all_idle Listed [Member_idle; Member_stopped] [Member_stopped; Member_idle] =
    Cable.Gate_opens.
Proof. reflexivity. Qed.

Inductive target :=
| Named (k : K) | Restricted (k : K) | Unresolved | By_rank.
Definition owner (subject : option K) (eligible denied missing : K -> bool) (seat : bool) :=
  match subject with
  | None => By_rank
  | Some k =>
    if eligible k then Named k
    else if denied k then Restricted k
    else if missing k && seat then Unresolved
    else By_rank
  end.

Definition viable (unknown : K -> bool) (seat : bool) t :=
  match t with
  | Named _ => true
  | Restricted k => unknown k
  | Unresolved | By_rank => seat
  end.

Theorem restricted_owner k eligible denied missing seat unknown :
  eligible k = false -> denied k = true ->
  let t := owner (Some k) eligible denied missing seat in
  t = Restricted k /\ viable unknown seat t = unknown k.
Proof. intros Ineligible Denied. unfold owner. rewrite Ineligible, Denied. auto. Qed.

Theorem uncertain_owner k eligible denied missing seat :
  eligible k = false -> denied k = false ->
  owner (Some k) eligible denied missing seat = Unresolved <->
  missing k = true /\ seat = true.
Proof.
  intros Ineligible Allowed. unfold owner. rewrite Ineligible, Allowed.
  destruct (missing k), seat; simpl; intuition discriminate.
Qed.

Theorem fallback k eligible denied missing seat unknown :
  eligible k = false -> denied k = false -> missing k = false ->
  let t := owner (Some k) eligible denied missing seat in
  t = By_rank /\ viable unknown seat t = seat.
Proof. intros Without Allowed Absent. unfold owner. rewrite Without, Allowed, Absent. auto. Qed.
End Names.

(** Keeper 9 cannot be placed. The end of its turn asks for no group but those
    whose signal is held back. *)
Example an_unplaced_keeper_asks_only_for_held_signals :
  end_asks Nat.eqb 9 [1; 2] false = false /\ end_asks Nat.eqb 9 [1; 2] true = true.
Proof. split; reflexivity. Qed.

(** Keeper 1 ends its turn while Keeper 9 works. Then 9 is stopped and asks
    nothing. Keeper 5, of another group, ends a turn and brings the signal. *)
Example a_stopped_turn_does_not_lose_the_signal :
  let ends who nine := {|
    ended := Some who; read := Listed; known := [1; 2]; lost := [9];
    doing := fun k => if Nat.eqb k 9 then nine else Member_idle |} in
  let first := ends 1 Member_busy in
  asked Nat.eqb false first = Some Cable.Gate_unread /\
  asked Nat.eqb (held_after Nat.eqb false first) (ends 5 Member_stopped) =
    Some Cable.Gate_opens.
Proof. split; reflexivity. Qed.

(** Keeper 1 ends its turn while a row waits for Keeper 2. The next cycle of 2
    retires the row and opens no turn, and it brings the signal. With no signal
    held back, such a cycle asks for nothing. *)
Example a_row_retired_without_a_turn_does_not_lose_the_signal :
  let looks who two := {|
    ended := who; read := Listed; known := [1; 2]; lost := [];
    doing := fun k => if Nat.eqb k 2 then two else Member_idle |} in
  let first := looks (Some 1) Member_busy in
  asked Nat.eqb false first = Some Cable.Gate_shuts /\
  asked Nat.eqb (held_after Nat.eqb false first) (looks None Member_idle) =
    Some Cable.Gate_opens /\
  asked Nat.eqb false (looks None Member_idle) = None.
Proof. split; [|split]; reflexivity. Qed.
End Roles.

(** A file lookup can settle absence only inside a known directory.
    A file with unreadable contents is different from an unreadable
    directory. The former can have a durable queue, the latter needs a
    source retry. *)
Module Declaration.
Section Evidence.
Context {D : Type}.
Inductive file := Found | Missing | Unread (warning : D).
Inductive decision := Enqueue (warning : option D) | Absent | Retry (reason : D).

Definition classify (leaf : file) (parent_error : unit -> option D) :=
  let when_listed answer :=
    match parent_error tt with
    | Some reason => Retry reason
    | None => answer
    end in
  match leaf with
  | Found => Enqueue None
  | Missing => when_listed Absent
  | Unread warning => when_listed (Enqueue (Some warning))
  end.

Definition absent (result : decision) :=
  match result with Absent => true | Enqueue _ | Retry _ => false end.

Theorem absent_iff leaf parent :
  absent (classify leaf parent) = true <-> leaf = Missing /\ parent tt = None.
Proof. destruct leaf; simpl; destruct (parent tt); intuition discriminate. Qed.

Theorem retry_iff leaf parent reason :
  classify leaf parent = Retry reason <-> leaf <> Found /\ parent tt = Some reason.
Proof.
  destruct leaf; simpl; destruct (parent tt); intuition congruence.
Qed.

Theorem reads_file leaf parent warning :
  classify leaf parent = Enqueue warning <->
  (leaf = Found /\ warning = None) \/
  (exists detail, leaf = Unread detail /\ warning = Some detail /\ parent tt = None).
Proof.
  split.
  - destruct leaf; simpl; intros E.
    + inversion E. auto.
    + destruct (parent tt); discriminate.
    + destruct (parent tt); inversion E. right. eauto.
  - intros [[-> ->]|[detail [-> [-> Ready]]]]; [reflexivity|].
    simpl. rewrite Ready. reflexivity.
Qed.

Theorem missing_keeps_access (parent : unit -> option D) detail allowed uncertain :
  parent tt = Some detail ->
  Cable.direct allowed uncertain (fun _ => absent (classify Missing parent)) =
  (allowed || uncertain tt).
Proof.
  intro Error. unfold Cable.direct. simpl. rewrite Error. destruct allowed, (uncertain tt); reflexivity.
Qed.
End Evidence.
End Declaration.

(** Necessary membership conditions along one path. The same missing
    file may witness idleness and a seat in one group. A file cannot
    witness idleness in two groups. We do not enumerate assignments. *)
Module Joint.
Section Groups.
Context {G : Type}.
Variable same : G -> G -> bool.
Hypothesis exact : forall a b, same a b = true <-> a = b.

Inductive test :=
| Fixed (value : bool)
| Atom (key : G)
| Invert (part : test)
| Both (left right : test).
Record claims := Claims { yes : list G; no : list G }.
Definition empty := Claims [] [].
Definition add (g : G) xs := if mem G same g xs then xs else g :: xs.

(** A false conjunction alone does not require either operand to be
    false. No obligations may be imposed merely by choosing one. *)
Fixpoint require (t : test) (truth : bool) (prior : claims) : claims :=
  match t with
  | Fixed _ => prior
  | Atom g => if truth then Claims (add g (yes prior)) (no prior)
              else Claims (yes prior) (add g (no prior))
  | Invert part => require part (negb truth) prior
  | Both a b => if truth then require b true (require a true prior) else prior
  end.

Definition separate (target : option G) (g : G) :=
  match target with None => true | Some k => negb (same g k) end.

Definition fits (needs_file : G -> bool) (d : claims) (slots : nat)
    (target : option G) (missing : nat) :=
  let groups := filter needs_file (yes d) in
  negb (existsb (fun g => mem G same g (no d)) (yes d)) &&
  Nat.leb (length groups) slots &&
  Nat.leb missing (slots - length (filter (separate target) groups)).

Definition consistent (holds : G -> bool) d :=
  (forall g, In g (yes d) -> holds g = true) /\
  (forall g, In g (no d) -> holds g = false).

(** Each atomic proposition has one value in this routing snapshot,
    including approval state and assertions about a particular Goal. *)
Inductive allows (holds : G -> bool) : test -> bool -> Prop :=
| Fixed_ok : forall b, allows holds (Fixed b) b
| Atom_ok : forall g, allows holds (Atom g) (holds g)
| Invert_ok : forall t b, allows holds t b -> allows holds (Invert t) (negb b)
| Both_ok : forall a b x y, allows holds a x -> allows holds b y ->
    allows holds (Both a b) (x && y).


Fixpoint value (holds : G -> bool) t :=
  match t with
  | Fixed b => b
  | Atom g => holds g
  | Invert x => negb (value holds x)
  | Both x y => value holds x && value holds y
  end.

Theorem allows_iff holds part truth :
  allows holds part truth <-> value holds part = truth.
Proof.
  split.
  - intro Allowed. induction Allowed; simpl; congruence.
  - intros <-. induction part; simpl; constructor; assumption.
Qed.

(** These are the two alternatives visited for a false conjunction.
    Under a fixed reading they cover exactly the false cases, without
    ever exploring the same concrete reading on both sides. *)
Theorem disjoint_cases holds a b :
  let left := allows holds a false in
  let right := allows holds a true /\ allows holds b false in
  (allows holds (Both a b) false <-> left \/ right) /\ ~ (left /\ right).
Proof.
  cbv zeta. rewrite !allows_iff. simpl.
  destruct (value holds a), (value holds b); intuition discriminate.
Qed.

(** Different positive phase assertions can name the same Goal. *)
Definition coherent (together : G -> G -> bool) (d : claims) :=
  forallb (fun x => forallb (together x) (yes d)) (yes d).

Theorem coherent_witness together holds d :
  (forall x y, holds x = true -> holds y = true -> together x y = true) ->
  consistent holds d -> coherent together d = true.
Proof.
  intros Compatible [Yes _]. unfold coherent.
  apply forallb_forall. intros x X. apply forallb_forall. intros y Y.
  apply Compatible; auto.
Qed.

Lemma add_in g x xs : In x (add g xs) -> g = x \/ In x xs.
Proof. unfold add. destruct (mem G same g xs); simpl; auto. Qed.

Theorem demand_sound holds t truth :
  allows holds t truth ->
  forall prior, consistent holds prior -> consistent holds (require t truth prior).
Proof.
  intros Allowed. induction Allowed as [b|g|t b H IH|a b x y A IH B JH];
    intros prior S; simpl.
  - exact S.
  - destruct S as [Y N]. destruct (holds g) eqn:Value; split; simpl; auto;
      intros k InK; apply add_in in InK; destruct InK as [<-|InK]; auto.
  - rewrite negb_involutive. auto.
  - destruct x, y; simpl; auto.
Qed.

Lemma add_unique g xs : NoDup xs -> NoDup (add g xs).
Proof.
  intros ND. unfold add. destruct (mem G same g xs) eqn:Found; [exact ND|].
  constructor; [exact (mem_not_In G same exact g xs Found)|exact ND].
Qed.

Theorem demand_unique t truth prior :
  NoDup (yes prior) -> NoDup (yes (require t truth prior)).
Proof.
  revert truth prior. induction t; intros truth prior ND; simpl;
    try destruct truth; simpl; auto using add_unique.
Qed.

Theorem fits_iff needs d slots target missing :
  fits needs d slots target missing = true <->
  (forall g, In g (yes d) -> ~ In g (no d)) /\
  length (filter needs (yes d)) <= slots /\
  length (filter (separate target) (filter needs (yes d))) + missing <= slots.
Proof.
  assert (F : length (filter (separate target) (filter needs (yes d))) <=
              length (filter needs (yes d))).
  { induction (filter needs (yes d)) as [|g rest IH]; simpl; [lia|].
    destruct (separate target g); simpl; lia. }
  unfold fits. rewrite !andb_true_iff, negb_true_iff, !Nat.leb_le.
  assert (Opposite :
    existsb (fun g => mem G same g (no d)) (yes d) = false <->
    forall g, In g (yes d) -> ~ In g (no d)).
  { rewrite <- not_true_iff_false, existsb_exists. split.
    - intros No g Y N. apply No. exists g. split; auto. apply (mem_In G same exact); auto.
    - intros Disjoint [g [Y N]]. apply (Disjoint g Y). apply (mem_In G same exact); auto. }
  rewrite Opposite. intuition lia.
Qed.

Lemma split_count {K : Type} (p : K -> bool) names :
  length (filter p names) + length (filter (fun k => negb (p k)) names) =
  length names.
Proof.
  induction names as [|k tail IH]; simpl; [reflexivity|].
  destruct (p k); simpl; lia.
Qed.

(** Counterfactual check. Give each available declaration a real group
    assignment. If it can meet every required idle condition and still
    has the missing seats at the target, the check cannot reject it. *)
Theorem assignment_fits {K : Type} (assigned : K -> G) names needs d target
    missing holds :
  NoDup (yes d) -> consistent holds d ->
  (forall g, In g (yes d) -> needs g = true ->
     exists k, In k names /\ assigned k = g) ->
  missing <= length (filter (fun k => negb (separate target (assigned k))) names) ->
  fits needs d (length names) target missing = true.
Proof.
  intros ND [Y N] Supplies Seats. apply fits_iff.
  split; [intros g Yes No; specialize (Y g Yes); specialize (N g No); congruence|].
  set (groups := filter needs (yes d)).
  assert (All : forall g, In g groups -> exists k, In k names /\ assigned k = g).
  { intros g H. unfold groups in H. apply filter_In in H. apply Supplies; tauto. }
  assert (Unique : NoDup groups) by (apply NoDup_filter; exact ND).
  split.
  - rewrite <- (length_map assigned names). apply NoDup_incl_length; auto.
    intros g H. apply in_map_iff. destruct (All g H) as [k [I E]]. exists k. auto.
  - set (other := fun k => separate target (assigned k)).
    assert (Count : length (filter (separate target) groups) <= length (filter other names)).
    { rewrite <- (length_map assigned (filter other names)). apply NoDup_incl_length.
      - apply NoDup_filter. exact Unique.
      - intros g H. apply filter_In in H. destruct H as [I Needed].
        destruct (All g I) as [k [InK E]]. apply in_map_iff. exists k. split; [exact E|].
        apply filter_In. split; [exact InK|]. unfold other. rewrite E. exact Needed. }
    rewrite <- (split_count other names). apply Nat.add_le_mono; [exact Count|exact Seats].
Qed.

(** Evaluate each operand once for a given assignment. Only a fresh
    observation can split the search. A false left operand skips the
    right one. If a later gate fails, resume at a fresh choice rather
    than asking the same subtree for the opposite result. *)
Section Alternatives.
Variable accepts : claims -> bool.
Fixpoint explore (part : test) (d : claims)
    (finish : bool -> claims -> bool) : bool :=
  match part with
  | Fixed b => finish b d
  | Atom g =>
      if mem G same g (yes d) then finish true d
      else if mem G same g (no d) then finish false d
      else
        let branch := fun answer =>
          let next := require (Atom g) answer d in
          if accepts next then finish answer next else false in
        if branch false then true else branch true
  | Invert t => explore t d (fun result more => finish (negb result) more)
  | Both a b =>
      explore a d (fun result more =>
        if result then explore b more finish else finish false more)
  end.

Definition permits part :=
  let initial := require part true empty in
  if accepts initial then explore part initial (fun result _ => result) else false.

Fixpoint settled (d : claims) (part : test) : Prop :=
  match part with
  | Fixed _ => True
  | Atom g => In g (yes d) \/ In g (no d)
  | Invert t => settled d t
  | Both a b => settled d a /\ settled d b
  end.

Theorem settled_once holds part d :
  consistent holds d -> settled d part ->
  forall finish, explore part d finish = finish (value holds part) d.
Proof.
  intros [Y N]. induction part as [v|g|part IH|a IH b JH]; intros Known finish;
    cbn [explore value].
  - reflexivity.
  - destruct (mem G same g (yes d)) eqn:E.
    + apply (mem_In G same exact) in E. rewrite (Y g E). reflexivity.
    + destruct Known as [Already|Absent].
      * exfalso. exact (mem_not_In G same exact g _ E Already).
      * rewrite (N g Absent), (proj2 (mem_In G same exact g _) Absent). reflexivity.
  - rewrite IH by exact Known. reflexivity.
  - destruct Known as [A B]. rewrite IH by exact A.
    destruct (value holds a); [apply JH; exact B|reflexivity].
Qed.

Variable holds : G -> bool.
Definition witnessed d := NoDup (yes d) /\ consistent holds d.
Hypothesis successful : forall d, witnessed d -> accepts d = true.

Lemma extends t truth d :
  allows holds t truth -> witnessed d -> witnessed (require t truth d).
Proof.
  intros Allowed [Distinct Consistent]. split.
  - apply demand_unique; assumption.
  - eapply demand_sound; eauto.
Qed.

Theorem explore_keeps t truth :
  allows holds t truth ->
  forall d finish, witnessed d ->
    (forall next, witnessed next -> finish truth next = true) ->
    explore t d finish = true.
Proof.
  intro Allowed. apply allows_iff in Allowed. subst truth.
  induction t as [v|g|t IH|a IH b JH]; intros d finish W Done;
    cbn [explore value] in *.
  - auto.
  - destruct (mem G same g (yes d)) eqn:Y.
    + apply (mem_In G same exact) in Y. rewrite (proj1 (proj2 W) g Y) in Done. auto.
    + destruct (mem G same g (no d)) eqn:N.
      * apply (mem_In G same exact) in N. rewrite (proj2 (proj2 W) g N) in Done. auto.
      * pose proof (extends _ _ _ (Atom_ok holds g) W) as Next.
        pose proof (successful _ Next) as Accepted. specialize (Done _ Next).
        destruct (holds g); rewrite Accepted, Done; [|reflexivity].
        destruct (accepts (require (Atom g) false d)); [destruct (finish false _)|]; reflexivity.
  - apply IH; auto.
  - apply IH; [exact W|]. intros next Seen.
    destruct (value holds a); cbn [andb] in Done; auto.
Qed.

Theorem permits_keeps part :
  allows holds part true -> permits part = true.
Proof.
  intro Allowed. unfold permits.
  assert (Init : witnessed (require part true empty)).
  { apply extends; [exact Allowed|]. split; [constructor|split; simpl; tauto]. }
  rewrite successful by exact Init. eapply explore_keeps; eauto.
Qed.
End Alternatives.

(** The only possible idle member of a group must belong to it in
    every successful assignment, even for owner-directed delivery. *)
Definition essential {K : Type} (needs : G -> bool) d gid (files : list K) :=
  match files with
  | [k] => if needs gid && mem G same gid (yes d) then Some k else None
  | _ => None
  end.

Theorem forced_member {K : Type} (assigned : K -> G) files needs d gid k :
  (forall g, In g (yes d) -> needs g = true ->
     exists name, In name files /\ assigned name = g) ->
  essential needs d gid files = Some k -> assigned k = gid.
Proof.
  intros Supplies Forced. destruct files as [|name [|next rest]]; try discriminate.
  cbn [essential] in Forced.
  destruct (needs gid && mem G same gid (yes d)) eqn:Why; [|discriminate].
  apply andb_true_iff in Why as [Needed Positive].
  apply (mem_In G same exact) in Positive.
  destruct (Supplies gid Positive Needed) as [x [[<-|[]] Witness]].
  congruence.
Qed.

End Groups.

(** The remaining open seats have to come from the same pool of files
    as the other groups' idle members. A member with unresolved access
    but fixed membership is not part of that pool. *)
Definition deficit {K : Type} (flexible : K -> bool) required confirmed (possible : list K) :=
  required - confirmed - length (filter (fun k => negb (flexible k)) possible).

Theorem deficit_iff {K : Type} (flexible : K -> bool) required confirmed possible rooms :
  deficit flexible required confirmed possible <= rooms <->
  required <= confirmed + length (filter (fun k => negb (flexible k)) possible) + rooms.
Proof. unfold deficit. lia. Qed.
End Joint.
