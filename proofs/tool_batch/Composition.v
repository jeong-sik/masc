(** Response-level execution admission feeds the batch planner. A response
    outside the driver ToolUse branch produces no execution plan; an executable
    response uses exactly the underlying planner. *)
From Stdlib Require Import List Bool.
From MascToolDispatch Require ToolDispatchLaws.
From MascToolBatch Require ToolBatchLaws.
Import ListNotations.
Module D := ToolDispatchLaws.
Module B := ToolBatchLaws.

Definition plan_response {A R : Type}
    (stop : D.response_stop_class)
    (conflict : R -> R -> bool) (terminal : A -> bool)
    (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> B.execution_mode) (scheduled : list A)
    : option (B.plan A R) :=
  if D.tool_execution_admitted stop
  then Some (B.create conflict terminal resource_scopes execution_mode_of scheduled)
  else None.

Theorem non_executable_response_has_no_plan :
  forall A R stop conflict terminal resource_scopes execution_mode_of scheduled,
    stop <> D.Stop_tool_use ->
    @plan_response A R stop conflict terminal resource_scopes execution_mode_of scheduled = None.
Proof.
  intros A R stop conflict terminal resource_scopes execution_mode_of scheduled Hstop.
  unfold plan_response. rewrite (D.non_tool_stop_cannot_execute stop Hstop). reflexivity.
Qed.

Theorem executable_response_uses_batch_plan :
  forall A R conflict terminal resource_scopes execution_mode_of scheduled,
    @plan_response A R D.Stop_tool_use conflict terminal resource_scopes execution_mode_of scheduled =
      Some (B.create conflict terminal resource_scopes execution_mode_of scheduled).
Proof. reflexivity. Qed.

(** Use the same terminal isolation and response admission as the generic
    plan even when the producer's index puts unrelated identities together. *)
Theorem indexed_response_plan :
  forall A R I (m : B.Resource.model R I), B.Resource.sound_identity m ->
  forall stop terminal scopes mode (calls : list A),
    plan_response stop (B.Resource.conflict m) terminal scopes mode calls =
    if D.tool_execution_admitted stop
    then Some (B.plan_resources m scopes mode (B.terminal_admission terminal calls))
    else None.
Proof.
  intros A R I m H stop terminal scopes mode calls.
  unfold plan_response, B.create. rewrite B.plan_resources_exact by assumption.
  reflexivity.
Qed.
