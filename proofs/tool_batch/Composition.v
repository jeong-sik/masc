(** Response-level execution admission feeds the batch planner. A response
    outside the driver ToolUse branch produces no execution plan; an executable
    response uses exactly the underlying planner. The same admission decides
    which tool rows the response's stream leaves. *)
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

(** One stop reason ends a response's stream and admits its calls. With a plan
    every announced call keeps its row, because the plan runs it. Without one
    the calls that ran while the stream was open keep theirs, and only those. *)
Theorem the_rows_and_the_plan_follow_one_stop :
  forall (row A R : Type) (ran : row -> bool) rows stop conflict terminal
    resource_scopes execution_mode_of scheduled,
    D.rows_after ran (fun _ => true) (D.Provider_stopped stop) rows =
    match @plan_response A R stop conflict terminal resource_scopes
            execution_mode_of scheduled with
    | Some _ => rows
    | None => filter ran rows
    end.
Proof.
  intros. unfold D.rows_after, plan_response.
  destruct (D.tool_execution_admitted stop) eqn:Hadmitted.
  - rewrite (filter_ext _ (fun _ => true)).
    + induction rows as [|one rows IH]; simpl; [reflexivity|now rewrite IH].
    + intro one. unfold D.keeps_tool_row. rewrite Hadmitted. now destruct (ran one).
  - apply filter_ext. intro one. unfold D.keeps_tool_row. rewrite Hadmitted.
    now destruct (ran one).
Qed.

(** Three announced calls of which the first ran inside the stream: a pause
    leaves its row and no plan, a tool stop leaves all three rows to a plan. *)
Example a_pause_and_a_tool_stop :
  let calls := [(1, true); (2, false); (3, false)] in
  let after stop := D.rows_after snd (fun _ => true) (D.Provider_stopped stop) calls in
  after D.Pause_turn = [(1, true)] /\ after D.Stop_tool_use = calls.
Proof. split; reflexivity. Qed.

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

(** A restart reads the recorded response again. The journal has the results
    of some of its calls. *)
Inductive resumed (A R : Type) : Type :=
| Results_replayed
| Batch_planned (plan : B.plan A R).

Arguments Results_replayed {A R}.
Arguments Batch_planned {A R} _.

(** [begun], [started] and [settled] come from the journal. [terminal],
    [resource_scopes] and [execution_mode_of] come from the tools of this
    process. They can differ from the tools that the first process had. *)
Definition resume_response {A R : Type}
    (stop : D.response_stop_class)
    (conflict : R -> R -> bool)
    (begun : bool) (started terminal : A -> bool) (refuse : A -> A)
    (resource_scopes : A -> option (list R))
    (execution_mode_of : A -> B.execution_mode)
    (calls : list A) (settled : list nat) : option (resumed A R) :=
  match plan_response stop conflict terminal resource_scopes execution_mode_of
          (B.Recovery.readmit begun started terminal refuse calls) with
  | None => None
  | Some plan =>
      Some
        (match B.Recovery.next_step calls settled with
         | B.Recovery.Run_batch => Batch_planned plan
         | B.Recovery.Replay => Results_replayed
         end)
  end.

(** No call of the response is lost on the way, and no recorded result is
    taken back. Either all results are in the journal, or the new plan has
    every call at the place it has in the response. A call that is refused by
    itself has no result there. A plan that refuses every call is possible
    only while the journal has no call of the response. *)
Theorem a_resumed_call_has_its_result_or_its_place_in_the_plan :
  forall A R stop conflict begun started terminal refuse resource_scopes execution_mode_of
    (calls : list A) settled,
    D.tool_execution_admitted stop = true ->
    (forall place, In place settled ->
       exists call, nth_error calls place = Some call /\ started call = true) ->
    (forall call, In call calls ->
       started call = true -> terminal call = true -> calls = [call]) ->
    (forall call, terminal (refuse call) = false) ->
    exists outcome,
      @resume_response A R stop conflict begun started terminal refuse
        resource_scopes execution_mode_of calls settled = Some outcome /\
      forall place call,
        nth_error calls place = Some call ->
        match outcome with
        | Results_replayed => In place settled
        | Batch_planned (B.Rejected_terminal_mix _) => begun = false
        | Batch_planned (B.Plan_admitted batches) =>
            nth_error (B.plan_values (B.Plan_admitted batches)) place = Some call \/
            (nth_error (B.plan_values (B.Plan_admitted batches)) place = Some (refuse call) /\
             ~ In place settled)
        end.
Proof.
  intros A R stop conflict begun started terminal refuse resource_scopes execution_mode_of
    calls settled Hstop Hjournal Halone Hrefuse.
  unfold resume_response, plan_response. rewrite Hstop.
  destruct (B.Recovery.next_step calls settled) eqn:Hnext;
    eexists; (split; [reflexivity|]); intros place call Hcall; cbn beta iota.
  - pose proof (B.create_values_preserved A R conflict terminal resource_scopes
      execution_mode_of (B.Recovery.readmit begun started terminal refuse calls)) as Hvalues.
    destruct (B.create conflict terminal resource_scopes execution_mode_of
      (B.Recovery.readmit begun started terminal refuse calls))
      as [batches|rejected] eqn:Hplan.
    + rewrite Hvalues.
      destruct (B.Recovery.only_a_waiting_call_is_refused_alone A begun started terminal refuse
        calls place call Hcall) as [Hkept|[Hrefused [Hwaits _]]]; [left; exact Hkept|].
      right. split; [exact Hrefused|]. intro Hin.
      destruct (Hjournal place Hin) as [recorded [Hrecorded Hstarted]].
      rewrite Hcall in Hrecorded. injection Hrecorded as <-. congruence.
    + destruct begun; [exfalso|reflexivity].
      unfold B.create, B.plan_admission, B.plan_using in Hplan.
      destruct (B.terminal_admission terminal
        (B.Recovery.readmit true started terminal refuse calls)) eqn:Hadmission;
        try discriminate Hplan.
      exact (B.Recovery.a_begun_batch_is_not_refused A started terminal refuse calls _
        Hrefuse Halone Hadmission).
  - apply (proj1 (B.Recovery.a_replay_has_every_result _ calls settled) Hnext).
    apply nth_error_Some. rewrite Hcall. discriminate.
Qed.
