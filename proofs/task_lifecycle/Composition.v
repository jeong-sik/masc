(** One live Goal and Task identity, in commit order. [Attach] records
    creation of a link, so a read or a repeat that writes nothing is
    omitted. A Task may already be underway when the link is created.
    The Goal membership lock and the authoritative backlog read supply
    one pair of states. Deletion of either identity ends this history. *)
From Coq Require Import List Bool.
From MascGoalPhase Require GoalPhaseLaws.
From MascTaskLifecycle Require TaskLifecycleLaws.
Import ListNotations.
Module G := GoalPhaseLaws.
Module T := TaskLifecycleLaws.

Inductive event :=
| Goal (a : G.action)
| Work (e : T.lifecycle_event)
| Revise
| Attach.

Fixpoint tasks (log : list event) :=
  match log with
  | [] => []
  | Work e :: tail => e :: tasks tail
  | _ :: tail => tasks tail
  end.

(** An edit invalidates proof evidence. Keep Goal actions only for the
    final criterion, including any suspension and human confirmation. *)
Fixpoint revised (log : list event) :=
  match log with
  | [] => false
  | Revise :: _ => true
  | _ :: tail => revised tail
  end.

Fixpoint current (log : list event) :=
  match log with
  | [] => []
  | Goal a :: tail =>
    if revised tail then current tail else a :: current tail
  | _ :: tail => current tail
  end.

Section Pair.
Context {actor task_id stamp verification text : Type}.
Local Notation state := (T.status actor stamp verification text).
Local Notation task_step := (T.step actor task_id stamp verification text).
Local Notation task_trace := (T.trace actor task_id stamp verification text).

Inductive run : G.phase -> state -> bool -> list event ->
                G.phase -> state -> bool -> Prop :=
| Stop g t linked : run g t linked [] g t linked
| Advance g t b a h es g' t' b' :
    G.step g a h ->
    run h t b es g' t' b' -> run g t b (Goal a :: es) g' t' b'
| Progress g t b e u es g' t' b' :
    task_step t e u ->
    run g u b es g' t' b' -> run g t b (Work e :: es) g' t' b'
| Edit g t b es g' t' b' :
    run (G.criterion_changed g) t b es g' t' b' ->
    run g t b (Revise :: es) g' t' b'
| Link g t es g' t' b' :
    G.accepts_task g = true -> ~ T.terminal actor stamp verification text t ->
    run g t true es g' t' b' -> run g t false (Attach :: es) g' t' b'.

Theorem task_projection g t b es g' t' b' :
  run g t b es g' t' b' -> task_trace t (tasks es) t'.
Proof.
  intro H. induction H; simpl; auto.
  - constructor.
  - econstructor; eauto.
Qed.

Theorem goal_projection g t b es g' t' b' :
  run g t b es g' t' b' ->
  exists start, G.trace start (current es) g' /\
    (if revised es then G.unproven start else start = g).
Proof.
  intro H. induction H; simpl.
  - exists g. split; [constructor|reflexivity].
  - destruct IHrun as (start & Trace & Origin).
    destruct (revised es).
    + exists start. auto.
    + subst start. exists g. split; [econstructor; eauto|reflexivity].
  - assumption.
  - destruct IHrun as (start & Trace & Origin).
    exists start. split; [assumption|]. destruct (revised es); [assumption|].
    subst start. apply G.criterion_changed_invariants.
  - assumption.
Qed.

Theorem one_link g t b es g' t' b' :
  run g t b es g' t' b' ->
  (b = true -> b' = true /\ ~ In Attach es) /\
  (In Attach es -> b = false /\ b' = true).
Proof.
  intro H. induction H; simpl; intuition congruence.
Qed.

Theorem closed_refuses_link g t b es g' t' b' :
  g = G.Completed \/ g = G.Dropped \/ T.terminal actor stamp verification text t ->
  ~ run g t b (Attach :: es) g' t' b'.
Proof.
  intros Closed H. inversion H; subst.
  match goal with A : G.accepts_task _ = true |- _ => apply G.accepts_task_iff in A end.
  tauto.
Qed.

Theorem current_proof_and_confirmation g t b es t' b' :
  run g t b es G.Completed t' b' ->
  G.unproven g \/ revised es = true ->
  exists pre middle post,
    current es = pre ++ G.Record_proof_proven :: middle ++ G.Confirm_completion :: post.
Proof.
  intros Path Fresh.
  destruct (goal_projection _ _ _ _ _ _ _ Path) as (start & Trace & Origin).
  apply (G.trace_from_unproven_to_completed start); [|exact Trace].
  destruct (revised es); intuition congruence.
Qed.

(** No order between the two protocols is assumed. The order within
    each is necessary even if all Task work took place during a pause. *)
Theorem both_complete b es b' producer finished notes :
  run G.Executing T.Todo b es G.Completed (T.Done producer finished notes) b' ->
  (exists pre middle post,
    current es = pre ++ G.Record_proof_proven :: middle ++ G.Confirm_completion :: post) /\
  (exists pre first second post,
    tasks es = pre ++ T.Ev_agent T.Claim ::
      first ++ T.Ev_agent T.Submit_for_verification ::
      second ++ T.Ev_verdict T.Verdict_approved :: post).
Proof.
  intro Path. split.
  - eapply current_proof_and_confirmation; [exact Path|]. left. exact I.
  - eapply T.two_boundary_completion_trace. eapply task_projection. exact Path.
Qed.
End Pair.

(** A witness from the actual deciders. A Task may join a paused Goal.
    The Task's approval does not complete the Goal or clear its pause. *)
Definition complete_work :=
  [Attach; Work (T.Ev_agent T.Claim); Work (T.Ev_agent T.Submit_for_verification);
   Work (T.Ev_verdict T.Verdict_approved)].

Local Notation example_run := (@run nat nat nat nat nat).

Lemma work_then_goal tail g :
  example_run (G.Paused G.Resume_executing) (T.Done 1 4 None) true
    tail g (T.Done 1 4 None) true ->
  example_run (G.Paused G.Resume_executing) T.Todo false
    (complete_work ++ tail) g (T.Done 1 4 None) true.
Proof.
  intro Later. cbn [complete_work app].
  apply Link; [reflexivity|simpl; auto|].
  eapply Progress with (u := T.Claimed 1 2).
  { exact (T.Step_agent nat nat nat nat nat (fun _ => 7) (Nat.eqb 1) 1 0 2 None T.Claim
      T.Todo (T.Build_decision (T.Claimed 1 2) (Some 0)) eq_refl). }
  eapply Progress with (u := T.AwaitingVerification 1 2 3 7).
  { exact (T.Step_agent nat nat nat nat nat (fun _ => 7) (Nat.eqb 1) 1 0 3 None
      T.Submit_for_verification (T.Claimed 1 2)
      (T.Build_decision (T.AwaitingVerification 1 2 3 7) None) eq_refl). }
  eapply Progress with (u := T.Done 1 4 None).
  { exact (T.Step_verdict nat nat nat nat nat true Nat.eqb T.Verdict_approved 0 7 4 None
      (T.AwaitingVerification 1 2 3 7)
      (T.Build_verdict_outcome (T.Build_decision (T.Done 1 4 None) None) 1 7) eq_refl). }
  exact Later.
Qed.

Theorem approved_while_paused :
  example_run (G.Paused G.Resume_executing) T.Todo false complete_work
    (G.Paused G.Resume_executing) (T.Done 1 4 None) true.
Proof. apply (work_then_goal []); constructor. Qed.

Theorem revision_and_completion :
  example_run G.Executing T.Todo false
    (Goal G.Request_complete :: Goal G.Record_proof_proven :: Goal G.Pause ::
     Revise :: complete_work ++ [Goal G.Resume; Goal G.Request_complete;
       Goal G.Record_proof_proven; Goal G.Confirm_completion])
    G.Completed (T.Done 1 4 None) true.
Proof.
  eapply Advance with (h := G.Verifying); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Awaiting_confirmation); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Paused G.Resume_awaiting_confirmation);
    [apply G.Step_move; reflexivity|].
  apply Edit. apply work_then_goal.
  eapply Advance with (h := G.Executing); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Verifying); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Awaiting_confirmation); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Completed); [apply G.Step_move; reflexivity|].
  constructor.
Qed.

Theorem stale_proof_control :
  let es := [Goal G.Record_proof_proven; Revise; Work (T.Ev_verdict T.Verdict_approved);
             Goal G.Confirm_completion] in
  current es = [G.Confirm_completion] /\
  forall g t b t' b', ~ @run nat nat nat nat nat g t b es G.Completed t' b'.
Proof.
  cbv zeta. split; [reflexivity|].
  intros g t b t' b' H.
  destruct (current_proof_and_confirmation _ _ _ _ _ _ H (or_intror eq_refl))
    as (pre & mid & post & X).
  destruct pre as [|h [|i tail]]; discriminate.
Qed.
