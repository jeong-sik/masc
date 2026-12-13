(** At the hand-off from admission to a single Keeper turn, a schedule
    is ready even if the store count has gone back to zero. The observed
    and queued reasons surrounding it need not be unique or disjoint. *)
From Coq Require Import Bool List.
From MascKeeperHeartbeat Require KeeperHeartbeatLaws.
From MascKeeperCycle Require KeeperCycleLaws.
Import ListNotations.
Module H := KeeperHeartbeatLaws.
Module K := KeeperCycleLaws.

Section Intake.
Context {A : Type}.
Variable scheduled : A -> bool.
Variable queue : list A.

Theorem now_to_one_duty s (rs : list A) sk :
  K.queued_schedule s = fst (K.separate scheduled queue) ->
  K.paused s = false ->
  (exists r, In r queue /\ scheduled r = true) ->
  H.stimulus_wake_policy_of H.Ik_scheduled_wake sk = H.Wp_now /\
  K.runs (K.decide s rs) = true /\
  In K.Serve_schedule (K.work (K.decide s rs)) /\
  NoDup (K.work (K.decide s rs)).
Proof.
  intros Q P D. apply K.due_in_queue in D. rewrite <- Q in D.
  split; [apply H.own_async_and_scheduled_always_now; auto|].
  split.
  - apply K.runs_iff. split; [assumption|right].
    unfold K.authorized, K.requested. rewrite D. reflexivity.
  - split; [apply K.schedule_once; auto|apply K.output_distinct].
Qed.

Theorem simultaneous_reaction s h t :
  K.queued_schedule s = fst (K.separate scheduled queue) ->
  K.paused s = false -> K.reactive_enabled s = true ->
  (exists r, In r queue /\ scheduled r = true) ->
  K.decide s (h :: t : list A) = K.React h t (K.reactive_work s) /\
  In K.Serve_schedule (K.reactive_work s).
Proof.
  intros Q P R D.
  assert (E : K.decide s (h :: t) = K.React h t (K.reactive_work s))
    by (apply K.reaction_iff; auto).
  split; auto.
  pose proof (now_to_one_duty s (h :: t) H.Sk_system Q P D) as [_ [_ [M _]]].
  rewrite E in M. exact M.
Qed.

Theorem suppressed_reaction s h t :
  K.queued_schedule s = fst (K.separate scheduled queue) ->
  K.paused s = false -> K.reactive_enabled s = false ->
  (exists r, In r queue /\ scheduled r = true) ->
  K.decide s (h :: t : list A) =
    K.Autonomous (K.deferred (K.source s)) (K.autonomous_work s).
Proof.
  intros Q P R D. apply K.suppression_preserves_requested_work; auto.
  apply K.due_in_queue in D. unfold K.requested. rewrite Q, D. reflexivity.
Qed.

Theorem approved_task_waits s auth :
  K.paused s = false -> K.requested s = false ->
  K.approval_carried s = true -> K.proactive_enabled s = false ->
  H.task_verdict_wake_policy H.Ik_task_outcome_approved auth = H.Wp_carry /\
  (K.source s = K.Attention -> K.runs (K.decide s ([] : list A)) = false) /\
  (K.source s = K.Periodic ->
    In K.Carry_approval (K.work (K.decide s ([] : list A)))).
Proof.
  intros P D C G.
  destruct (@K.approval_waits_for_boundary A s P D C G) as [wait serve].
  split; [apply (proj1 H.task_verdict_wake_policy_laws)|].
  split; intro W.
  - rewrite (wait W). reflexivity.
  - apply K.approval_carried_iff. rewrite (serve W). auto.
Qed.
End Intake.

(** These controls would break the hand-off with one queue schedule,
    one mention, disabled autonomy and no remaining store count. *)
Theorem dropping_mixed_schedule_mutant :
  let s := K.Build_inputs K.Attention false true false true false false in
  let rows := [true; false; true] in
  K.separate (fun b => b) rows = (true, [false]) /\
  K.decide s [false] = K.React false [] [K.Serve_schedule] /\
  K.decide s [false] <> K.React false [] [].
Proof. cbn. intuition discriminate. Qed.

Theorem suppressing_all_work_mutant :
  let s := K.Build_inputs K.Attention false false false true false false in
  K.decide s [false] = K.Autonomous false [K.Inspect_backlog; K.Serve_schedule] /\
  K.decide s [false] <> K.Skip K.Reactions_disabled.
Proof. cbn. intuition discriminate. Qed.
