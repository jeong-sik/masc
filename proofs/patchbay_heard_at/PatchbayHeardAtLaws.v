(** Patchbay heard-at address-set laws: which addresses hear one trigger
    envelope, by source kind and fact class, with mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to
    [lib/patchbay_heard_at_laws/patchbay_heard_at_laws.{ml,mli}].

    The wake decision table (coalescing, Sample & Hold, stall announcement)
    is proved by the separate [patchbay_wake] suite; this suite covers only
    the heard-address shape that suite does not mention.

    Outside the Rocq proof boundary (in
    [lib/patchbay/patchbay_signal.ml]):
    - Module-address parsing ([keeper_and_group_addrs]) and the actual
      group roster ([groups_of_keeper]), address-list deduplication, and
      trigger-envelope construction. *)

From Coq Require Import List Bool.
Import ListNotations.

(** Source module kinds, abstracting the payloads the heard-at rule never
    reads. Only the goal/board wildcard split and the keeper/tasks/verifier
    kinds influence the shape. *)
Inductive source_kind :=
| SK_Goal_specific
| SK_Goal_all
| SK_Board_sub
| SK_Board_all
| SK_Tasks
| SK_Verifier
| SK_Keeper
| SK_Other.

Definition all_source_kinds : list source_kind :=
  [ SK_Goal_specific; SK_Goal_all; SK_Board_sub; SK_Board_all
  ; SK_Tasks; SK_Verifier; SK_Keeper; SK_Other ].

(** Fact classes: only task submission and creation, verification verdict,
    turn close, and patch stall expand the heard set beyond the source
    itself. *)
Inductive fact_class :=
| FK_Task_submitted
| FK_Task_created
| FK_Verification_verdict
| FK_Turn_closed
| FK_Patch_stalled
| FK_Other.

Definition all_fact_classes : list fact_class :=
  [ FK_Task_submitted; FK_Task_created; FK_Verification_verdict
  ; FK_Turn_closed; FK_Patch_stalled; FK_Other ].

(** Shape of the heard-address list beyond the source address itself,
    which every shape includes. *)
Inductive heard_shape :=
| HS_Source_only
| HS_Source_and_goal_wildcard
| HS_Source_and_board_wildcard
| HS_Source_and_groups
| HS_Source_and_keeper_groups.

Definition all_heard_shapes : list heard_shape :=
  [ HS_Source_only; HS_Source_and_goal_wildcard; HS_Source_and_board_wildcard
  ; HS_Source_and_groups; HS_Source_and_keeper_groups ].

(** [has_keeper] says the envelope carries a keeper reference for this
    shape: the actor of a submitted or created task, or the producer of a
    verdict.
    It is consulted only for tasks and verifier sources. *)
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
      | FK_Turn_closed | FK_Patch_stalled => HS_Source_and_groups
      | _ => HS_Source_only
      end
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

Theorem groups_only_from_keeper_close_or_stall :
  forall source fact has_keeper,
    heard_decide source fact has_keeper = HS_Source_and_groups ->
    source = SK_Keeper /\
    (fact = FK_Turn_closed \/ fact = FK_Patch_stalled).
Proof.
  intros s f h H; destruct s; destruct f; destruct h; simpl in H;
    try discriminate; split; try reflexivity;
    try (left; reflexivity); try (right; reflexivity).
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

Theorem keeper_source_expands_groups_exactly_on_close_or_stall :
  forall fact has_keeper,
    (heard_decide SK_Keeper fact has_keeper = HS_Source_and_groups <->
     fact = FK_Turn_closed \/ fact = FK_Patch_stalled) /\
    (heard_decide SK_Keeper fact has_keeper = HS_Source_only <->
     fact <> FK_Turn_closed /\ fact <> FK_Patch_stalled).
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
