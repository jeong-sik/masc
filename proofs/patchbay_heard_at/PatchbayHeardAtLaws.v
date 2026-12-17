(** Patchbay heard-at address-set laws: which addresses hear one trigger
    envelope, by source kind and fact class, with mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to
    [lib/patchbay_heard_at_laws/patchbay_heard_at_laws.{ml,mli}].

    Outside the Rocq proof boundary (in
    [lib/patchbay/patchbay_signal.ml]):
    - Module-address parsing ([keeper_and_group_addrs]) and the roster data,
      the membership test within one row, address-list deduplication, and
      trigger-envelope construction. *)

From Stdlib Require Import List Bool.
Import ListNotations.

(** Source module kinds, abstracting the payloads the heard-at rule never
    reads. Only the goal/board wildcard split and the
    keeper/group/tasks/verifier kinds influence the shape. *)
Inductive source_kind :=
| SK_Goal_specific
| SK_Goal_all
| SK_Board_sub
| SK_Board_all
| SK_Tasks
| SK_Verifier
| SK_Keeper
| SK_Group
| SK_Other.

Definition all_source_kinds : list source_kind :=
  [ SK_Goal_specific; SK_Goal_all; SK_Board_sub; SK_Board_all
  ; SK_Tasks; SK_Verifier; SK_Keeper; SK_Group; SK_Other ].

(** Fact classes: only task submission and creation, verification verdict,
    turn close, an approval's moments, and the end of a group's check expand
    the heard set beyond the source itself. *)
Inductive fact_class :=
| FK_Task_submitted
| FK_Task_created
| FK_Verification_verdict
| FK_Turn_closed
| FK_Approval
| FK_Check_ended
| FK_Other.

Definition all_fact_classes : list fact_class :=
  [ FK_Task_submitted; FK_Task_created; FK_Verification_verdict
  ; FK_Turn_closed; FK_Approval; FK_Check_ended; FK_Other ].

(** Shape of the heard-address list beyond the source address itself,
    which every shape includes. *)
Inductive heard_shape :=
| HS_Source_only
| HS_Source_and_goal_wildcard
| HS_Source_and_board_wildcard
| HS_Source_and_groups
| HS_Source_and_keeper_groups
| HS_Source_and_keeper.

Definition all_heard_shapes : list heard_shape :=
  [ HS_Source_only; HS_Source_and_goal_wildcard; HS_Source_and_board_wildcard
  ; HS_Source_and_groups; HS_Source_and_keeper_groups
  ; HS_Source_and_keeper ].

(** [has_keeper] says the envelope carries a keeper reference for this
    shape: the actor of a submitted or created task, the producer of a
    verdict, or the Keeper that started a group's check.
    It is consulted only for tasks, verifier and group sources.

    A check's end comes from the group that defines the check, so the group
    is the source and no membership is read: a Keeper that moved to another
    group while its check ran is heard at the group the check is of, and not
    at its new one. *)
Definition heard_decide (source : source_kind) (fact : fact_class)
    (has_keeper : bool) : heard_shape :=
  match source with
  | SK_Goal_specific => HS_Source_and_goal_wildcard
  | SK_Goal_all => HS_Source_only
  | SK_Board_sub => HS_Source_and_board_wildcard
  | SK_Board_all => HS_Source_only
  | SK_Tasks =>
      if has_keeper then
        (match fact with
         | FK_Task_submitted | FK_Task_created => HS_Source_and_keeper_groups
         | _ => HS_Source_only
         end)
      else HS_Source_only
  | SK_Verifier =>
      if has_keeper then
        (match fact with
         | FK_Verification_verdict => HS_Source_and_keeper_groups
         | _ => HS_Source_only
         end)
      else HS_Source_only
  | SK_Keeper =>
      match fact with
      | FK_Turn_closed | FK_Approval => HS_Source_and_groups
      | _ => HS_Source_only
      end
  | SK_Group =>
      if has_keeper then
        (match fact with
         | FK_Check_ended => HS_Source_and_keeper
         | _ => HS_Source_only
         end)
      else HS_Source_only
  | SK_Other => HS_Source_only
  end.

Theorem goal_wildcard_only_from_specific_goal :
  forall source fact has_keeper,
    heard_decide source fact has_keeper = HS_Source_and_goal_wildcard ->
    source = SK_Goal_specific.
Proof.
  intros s f h H; destruct s; destruct f; destruct h; simpl in H;
    try discriminate; reflexivity.
Qed.

Theorem board_wildcard_only_from_sub_board :
  forall source fact has_keeper,
    heard_decide source fact has_keeper = HS_Source_and_board_wildcard ->
    source = SK_Board_sub.
Proof.
  intros s f h H; destruct s; destruct f; destruct h; simpl in H;
    try discriminate; reflexivity.
Qed.

Theorem groups_only_from_keeper_close_or_approval :
  forall source fact has_keeper,
    heard_decide source fact has_keeper = HS_Source_and_groups ->
    source = SK_Keeper /\ (fact = FK_Turn_closed \/ fact = FK_Approval).
Proof.
  intros s f h H; destruct s; destruct f; destruct h; simpl in H;
    try discriminate;
    (split; [ reflexivity | first [ left; reflexivity | right; reflexivity ] ]).
Qed.

Theorem keeper_groups_only_from_tasks_or_verifier_with_keeper :
  forall source fact has_keeper,
    heard_decide source fact has_keeper = HS_Source_and_keeper_groups ->
    (source = SK_Tasks /\
     (fact = FK_Task_submitted \/ fact = FK_Task_created) /\
     has_keeper = true) \/
    (source = SK_Verifier /\ fact = FK_Verification_verdict /\
     has_keeper = true).
Proof.
  intros s f h H; destruct s; destruct f; destruct h; simpl in H;
    try discriminate.
  - left; repeat split; left; reflexivity.
  - left; repeat split; right; reflexivity.
  - right; repeat split; reflexivity.
Qed.

(** The Keeper alone is added exactly for a group's check with the Keeper that
    started it, and never for the Keeper's other groups. *)
Theorem keeper_alone_exactly_from_a_groups_check_with_keeper :
  forall source fact has_keeper,
    heard_decide source fact has_keeper = HS_Source_and_keeper <->
    source = SK_Group /\ fact = FK_Check_ended /\ has_keeper = true.
Proof.
  intros s f h; split.
  - destruct s; destruct f; destruct h; simpl; intro H;
      try discriminate; repeat split; reflexivity.
  - intros [Source [Fact Keeper]]; subst; reflexivity.
Qed.

Theorem specific_goal_and_sub_board_always_expand_to_wildcard :
  (forall fact has_keeper,
      heard_decide SK_Goal_specific fact has_keeper =
      HS_Source_and_goal_wildcard) /\
  (forall fact has_keeper,
      heard_decide SK_Board_sub fact has_keeper =
      HS_Source_and_board_wildcard) /\
  (forall fact has_keeper,
      heard_decide SK_Goal_all fact has_keeper = HS_Source_only) /\
  (forall fact has_keeper,
      heard_decide SK_Board_all fact has_keeper = HS_Source_only) /\
  (forall fact has_keeper,
      heard_decide SK_Other fact has_keeper = HS_Source_only).
Proof.
  split; [| split; [| split; [| split]]];
    intros f h; destruct f; destruct h; reflexivity.
Qed.

Theorem keeper_source_expands_groups_exactly_on_close_or_approval :
  forall fact has_keeper,
    (heard_decide SK_Keeper fact has_keeper = HS_Source_and_groups <->
     (fact = FK_Turn_closed \/ fact = FK_Approval)) /\
    (heard_decide SK_Keeper fact has_keeper = HS_Source_only <->
     (fact <> FK_Turn_closed /\ fact <> FK_Approval)).
Proof.
  intros f h; destruct f; destruct h; simpl; repeat split;
    intuition congruence.
Qed.

Theorem tasks_and_verifier_expand_keeper_groups_exactly_with_keeper :
  (forall fact,
      heard_decide SK_Tasks fact true = HS_Source_and_keeper_groups <->
      fact = FK_Task_submitted \/ fact = FK_Task_created) /\
  (forall fact,
      heard_decide SK_Verifier fact true = HS_Source_and_keeper_groups <->
      fact = FK_Verification_verdict) /\
  (forall fact, heard_decide SK_Tasks fact false = HS_Source_only) /\
  (forall fact, heard_decide SK_Verifier fact false = HS_Source_only).
Proof.
  split; [| split; [| split]]; intros f; destruct f; simpl; repeat split;
    intuition congruence.
Qed.

Theorem heard_enumerations_complete_and_nodup :
  (forall k, In k all_source_kinds) /\
  (forall f, In f all_fact_classes) /\
  (forall s, In s all_heard_shapes) /\
  NoDup all_source_kinds /\
  NoDup all_fact_classes /\
  NoDup all_heard_shapes.
Proof.
  split; [| split; [| split; [| split; [| split]]]].
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
Qed.

(** The engine uses the first roster row naming a group for delivery,
    dispatch and the loop graph. Hearing must agree with that choice even
    when two caller-supplied rows disagree. Keep the first group order. *)
Module Roster.
Section Rows.
Context {Row Group : Type}.
Variable group : Row -> Group.
Variable same : Group -> Group -> bool.
Variable contains : Row -> bool.

Fixpoint lookup (wanted : Group) (rows : list Row) : option Row :=
  match rows with
  | [] => None
  | row :: rest => if same wanted (group row) then Some row else lookup wanted rest
  end.

Fixpoint groups (rows : list Row) : list Group :=
  match rows with
  | [] => []
  | row :: rest =>
    let name := group row in
    let tail := filter (fun g => negb (same g name)) (groups rest) in
    if contains row then name :: tail else tail
  end.

Hypothesis exact : forall a b, same a b = true <-> a = b.

Theorem member_iff rows wanted :
  In wanted (groups rows) <->
  exists row, lookup wanted rows = Some row /\ contains row = true.
Proof.
  induction rows as [|r rows IH]; simpl.
  - split; [tauto|intros [? [E _]]; discriminate].
  - destruct (same wanted (group r)) eqn:Name.
    + assert (Id := proj1 (exact _ _) Name).
      destruct (contains r) eqn:Hit; simpl; rewrite filter_In, Name; simpl.
      * split; [intros; exists r; auto|intros; auto].
      * split; [intuition discriminate|]. intros [x [E H]]. congruence.
    + assert (Other : wanted <> group r) by (rewrite <- exact; congruence).
      destruct (contains r); simpl; rewrite filter_In, Name, IH; simpl; intuition congruence.
Qed.

Theorem once rows : NoDup (groups rows).
Proof.
  induction rows as [|r rows IH]; simpl; [constructor|].
  destruct (contains r).
  - constructor.
    + rewrite filter_In. intros [_ Kept].
      rewrite (proj2 (exact _ _) eq_refl) in Kept. discriminate.
    + now apply NoDup_filter.
  - now apply NoDup_filter.
Qed.

Theorem first_row row rows :
  In (group row) (groups (row :: rows)) <-> contains row = true.
Proof.
  rewrite member_iff. simpl. rewrite (proj2 (exact _ _) eq_refl).
  split; [intros [x [E H]]; congruence|]. intro H. exists row. auto.
Qed.
End Rows.
End Roster.
