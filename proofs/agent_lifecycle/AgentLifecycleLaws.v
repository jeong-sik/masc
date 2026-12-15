(** Status updates within one invocation. The caller serializes reports and
    discards the old snapshot when starting another invocation. A refusal
    changes no field. A refresh may update the snapshot without moving. *)
From Coq Require Import List Bool.
Import ListNotations.

Inductive status := Accepted | Ready | Running | Completed | Failed.
Inductive decision := Move | Refresh | Invalid | Closed.

Definition decide (current requested : status) : decision :=
  match current, requested with
  | Completed, _ | Failed, _ => Closed
  | Accepted, Accepted | Ready, Ready | Running, Running => Refresh
  | Accepted, Ready | Ready, Running | Running, Ready
  | Running, Completed | _, Failed => Move
  | _, _ => Invalid
  end.

Definition terminal (s : status) :=
  match decide s s with Closed => true | _ => false end.

Definition successors (s : status) :=
  filter (fun t => match decide s t with Move => true | _ => false end)
         [Accepted; Ready; Running; Completed; Failed].

Definition edge (s t : status) :=
  (s = Accepted /\ (t = Ready \/ t = Failed)) \/
  (s = Ready /\ (t = Running \/ t = Failed)) \/
  (s = Running /\ (t = Ready \/ t = Completed \/ t = Failed)).

Theorem move_iff s t : decide s t = Move <-> edge s t.
Proof. destruct s, t; unfold edge; simpl; intuition congruence. Qed.

Theorem terminal_iff s : terminal s = true <-> s = Completed \/ s = Failed.
Proof. destruct s; cbv; intuition congruence. Qed.

Theorem refresh_iff s t :
  decide s t = Refresh <-> s = t /\ terminal s = false.
Proof. destruct s, t; cbv; intuition congruence. Qed.

Theorem closed_iff s t : decide s t = Closed <-> terminal s = true.
Proof. destruct s, t; cbv; intuition congruence. Qed.

Theorem invalid_iff s t :
  decide s t = Invalid <-> terminal s = false /\ s <> t /\ ~ edge s t.
Proof. rewrite <- move_iff. destruct s, t; cbv; intuition congruence. Qed.

Theorem successors_iff s t : In t (successors s) <-> edge s t.
Proof. rewrite <- move_iff. destruct s, t; cbv; intuition congruence. Qed.

Theorem successors_unique s : NoDup (successors s).
Proof.
  destruct s; cbv; repeat constructor; simpl; intuition congruence.
Qed.

Definition advance s t :=
  match decide s t with Move | Refresh => t | Invalid | Closed => s end.

Theorem unchanged_on_refusal s t :
  decide s t = Closed \/ decide s t = Invalid -> advance s t = s.
Proof. unfold advance. intros [H|H]; rewrite H; reflexivity. Qed.

Theorem changed_iff s t : advance s t <> s <-> edge s t.
Proof. rewrite <- move_iff. destruct s, t; cbv; intuition congruence. Qed.

Fixpoint run (s : status) (updates : list status) : status :=
  match updates with
  | [] => s
  | next :: rest => run (advance s next) rest
  end.

Theorem run_app s before after :
  run s (before ++ after) = run (run s before) after.
Proof. revert s. induction before as [|r rs IH]; simpl; auto. Qed.

Theorem terminal_absorbs s updates :
  terminal s = true -> run s updates = s.
Proof.
  intros End. induction updates as [|r rs IH]; simpl; auto.
  rewrite unchanged_on_refusal. exact IH. left. now apply closed_iff.
Qed.

Theorem one_completion s t :
  s <> Completed -> advance s t = Completed -> s = Running /\ t = Completed.
Proof. destruct s, t; cbv; intuition congruence. Qed.

(** Every successful history from a fresh acceptance includes the update
    that completed a running agent, even with arbitrary refused reports. *)
Theorem completed_iff s updates :
  s <> Completed ->
  (run s updates = Completed <->
   exists before after,
     updates = before ++ Completed :: after /\ run s before = Running).
Proof.
  intros Start. split.
  - revert s Start. induction updates as [|t ts IH]; intros s Start Done.
    + simpl in Done. contradiction.
    + simpl in Done.
      assert (Split : advance s t = Completed \/ advance s t <> Completed)
        by (destruct (advance s t); intuition discriminate).
      destruct Split as [Next|Next].
      * destruct (one_completion s t Start Next) as [-> ->].
        exists [], ts. auto.
      * destruct (IH _ Next Done) as [pre [post [Eq Reach]]].
        exists (t :: pre), post. simpl. now rewrite Eq, Reach.
  - intros [pre [post [-> Reach]]].
    rewrite run_app, Reach. simpl. apply terminal_absorbs. reflexivity.
Qed.

Theorem multiround_completion n :
  run Ready (concat (repeat [Running; Ready] n) ++ [Running; Completed]) = Completed.
Proof. induction n; simpl; auto. Qed.

Theorem cannot_skip_execution : run Accepted [Ready; Completed] = Ready.
Proof. reflexivity. Qed.

Module Snapshot.

Section Merge.
Context {A : Type}.

Definition prefer (first fallback : option A) :=
  match first with Some value => Some value | None => fallback end.

Definition owner (agent : A) (previous supplied : option A) :=
  prefer supplied (prefer previous (Some agent)).

Theorem explicit_assignment default prior worker :
  owner default prior (Some worker) = Some worker.
Proof. reflexivity. Qed.

Theorem preserves_assignment default worker :
  owner default (Some worker) None = Some worker.
Proof. reflexivity. Qed.

Theorem default_only_when_unassigned default :
  owner default None None = Some default.
Proof. reflexivity. Qed.

Theorem assignment_is_total default previous supplied :
  exists worker, owner default previous supplied = Some worker.
Proof. destruct previous, supplied; eexists; reflexivity. Qed.

Theorem first_observation (prior : A) update :
  prefer (Some prior) update = Some prior.
Proof. reflexivity. Qed.

Theorem record_new_observation (value : A) :
  prefer None (Some value) = Some value.
Proof. reflexivity. Qed.

End Merge.
End Snapshot.

Module Recovery.

(** A durable turn has already collected its response. Enter its replay
    without simulating a provider call or reporting a new token. [None]
    refuses the replay. [Some []] means it is already running. *)
Definition route {S : Type} (equal : S -> S -> bool) (final : S -> bool)
    (ready running : S) (current : option S) : option (list S) :=
  match current with
  | None => Some [ready; running]
  | Some s =>
    if final s then None
    else if equal s running then Some []
    else if equal s ready then Some [running]
    else Some [ready; running]
  end.

Section Status.
Variable equal : status -> status -> bool.
Hypothesis eq_spec : forall x y, equal x y = true <-> x = y.
Definition reports := route equal terminal Ready Running.

Theorem absent : reports None = Some [Ready; Running].
Proof. reflexivity. Qed.

Theorem final_refused s : reports (Some s) = None <-> terminal s = true.
Proof.
  unfold reports, route. destruct (terminal s), (equal s Running), (equal s Ready);
    simpl; intuition discriminate.
Qed.

Theorem accepted : reports (Some Accepted) = Some [Ready; Running].
Proof.
  unfold reports, route. cbn [terminal decide].
  destruct (equal Accepted Running) eqn:H. apply eq_spec in H. discriminate.
  destruct (equal Accepted Ready) eqn:K. apply eq_spec in K. discriminate.
  reflexivity.
Qed.

Theorem ready : reports (Some Ready) = Some [Running].
Proof.
  unfold reports, route. cbn [terminal decide].
  destruct (equal Ready Running) eqn:H. apply eq_spec in H. discriminate.
  rewrite (proj2 (eq_spec Ready Ready) eq_refl). reflexivity.
Qed.

Theorem running : reports (Some Running) = Some [].
Proof.
  unfold reports, route. cbn [terminal decide].
  rewrite (proj2 (eq_spec Running Running) eq_refl). reflexivity.
Qed.

Fixpoint permitted (s : status) (steps : list status) : Prop :=
  match steps with
  | [] => True
  | t :: ts => edge s t /\ permitted t ts
  end.

Theorem replay_enters_running s steps :
  reports (Some s) = Some steps ->
  permitted s steps /\ run s steps = Running.
Proof.
  destruct s.
  - rewrite accepted. intros H. inversion H. cbv. intuition congruence.
  - rewrite ready. intros H. inversion H. cbv. intuition congruence.
  - rewrite running. intros H. inversion H. cbv. split; constructor.
  - discriminate.
  - discriminate.
Qed.

Theorem replay_outcomes s steps :
  reports (Some s) = Some steps ->
  run s (steps ++ [Completed]) = Completed /\
  run s (steps ++ [Failed]) = Failed /\
  run s (steps ++ [Ready]) = Ready.
Proof.
  intros H. apply replay_enters_running in H as [_ E].
  rewrite !run_app, E. repeat split.
Qed.
End Status.

Theorem direct_completion_refused : decide Accepted Completed = Invalid.
Proof. reflexivity. Qed.
End Recovery.
