(** Keeper turn choice after queue intake. The input reasons have already
    passed their own admission checks. A channel names the trigger that
    opens a turn. Accompanying work can include an independent schedule.
    Observation, permissions, clocks, execution and queue ACKs stay outside. *)
From Coq Require Import Bool List.
Import ListNotations.

Section Queue.
Context {A : Type}.
Variable scheduled : A -> bool.

(** Partition in one pass. Preserve input order and multiplicity of the
    reactive triggers, with at most one bit for any number of due signals. *)
Fixpoint collect (rows : list A) (seen : bool) (rev : list A) :=
  match rows with
  | [] => (seen, rev_append rev [])
  | h :: t =>
      if scheduled h then collect t true rev else collect t seen (h :: rev)
  end.

Definition separate (rows : list A) := collect rows false [].

Lemma collect_spec rows seen acc :
  collect rows seen acc =
    (seen || existsb scheduled rows,
     rev acc ++ filter (fun x => negb (scheduled x)) rows).
Proof.
  revert seen acc. induction rows as [|h t IH]; intros seen acc.
  - cbn [collect existsb filter]. rewrite rev_append_rev, orb_false_r. reflexivity.
  - cbn [collect existsb filter]. destruct (scheduled h).
    + rewrite IH. destruct seen; reflexivity.
    + rewrite IH. cbn [rev negb filter]. rewrite <- app_assoc. reflexivity.
Qed.

Theorem separates_all rows :
  separate rows =
    (existsb scheduled rows, filter (fun x => negb (scheduled x)) rows).
Proof. unfold separate. rewrite collect_spec. reflexivity. Qed.

Theorem due_in_queue rows :
  fst (separate rows) = true <-> exists r, In r rows /\ scheduled r = true.
Proof. rewrite separates_all. apply existsb_exists. Qed.

Theorem reactive_in_queue rows r :
  In r (snd (separate rows)) <-> In r rows /\ scheduled r = false.
Proof.
  rewrite separates_all. cbn [snd]. rewrite filter_In, negb_true_iff. reflexivity.
Qed.
End Queue.

Inductive wake :=
| Periodic
| Attention
| Deferred (periodic_due : bool).

Definition at_boundary w :=
  match w with Periodic => true | Attention => false | Deferred due => due end.

Definition deferred w :=
  match w with Periodic | Attention => false | Deferred _ => true end.

Record inputs := {
  source : wake;
  paused : bool;
  reactive_enabled : bool;
  proactive_enabled : bool;
  queued_schedule : bool;
  observed_schedule : bool;
  approval_carried : bool
}.

Definition requested s := queued_schedule s || observed_schedule s.

(** Inspect_backlog asks the adapter for an actual backlog reason, if any.
    Resume_lane accompanies a reaction. On the autonomous channel it is
    instead the leading reason, followed by the ordinary cycle marker. *)
Inductive duty :=
| Inspect_backlog
| Serve_schedule
| Carry_approval
| Resume_lane.

Definition duties (backlog due approval resume : bool) : list duty :=
  let tail := if resume then [Resume_lane] else [] in
  let tail := if approval then Carry_approval :: tail else tail in
  let tail := if due then Serve_schedule :: tail else tail in
  if backlog then Inspect_backlog :: tail else tail.

Theorem duty_membership backlog due approval resume :
  let work := duties backlog due approval resume in
  (In Inspect_backlog work <-> backlog = true) /\
  (In Serve_schedule work <-> due = true) /\
  (In Carry_approval work <-> approval = true) /\
  (In Resume_lane work <-> resume = true).
Proof. destruct backlog, due, approval, resume; cbn; intuition congruence. Qed.

Theorem duties_distinct backlog due approval resume :
  NoDup (duties backlog due approval resume).
Proof.
  destruct backlog, due, approval, resume; cbn; repeat constructor; cbn; intuition congruence.
Qed.

Inductive refusal := Reactions_disabled | Autonomy_disabled | No_boundary.

Inductive choice (A : Type) :=
| Paused (reactive_pending : bool)
| React (first : A) (rest : list A) (work : list duty)
| Autonomous (resuming : bool) (work : list duty)
| Skip (why : refusal).
Arguments Paused {A}.
Arguments React {A} _ _ _.
Arguments Autonomous {A} _ _.
Arguments Skip {A} _.

Definition reactive_work s :=
  duties (at_boundary (source s) && proactive_enabled s)
    (requested s) (approval_carried s) (deferred (source s)).

Definition autonomous_work s := duties true (requested s) (approval_carried s) false.

Definition authorized s :=
  requested s || deferred (source s) ||
  (at_boundary (source s) && (proactive_enabled s || approval_carried s)).

Section Decision.
Context {A : Type}.

Definition fallback s (suppressed : bool) : choice A :=
  if authorized s then Autonomous (deferred (source s)) (autonomous_work s)
  else if suppressed then Skip Reactions_disabled
  else if proactive_enabled s then Skip No_boundary
  else Skip Autonomy_disabled.

Definition pending (reactions : list A) :=
  match reactions with [] => false | _ :: _ => true end.

Definition decide s (reactions : list A) :=
  if paused s then Paused (pending reactions)
  else match reactions with
       | [] => fallback s false
       | h :: t =>
           if reactive_enabled s then React h t (reactive_work s)
           else fallback s true
       end.

Definition runs (result : choice A) :=
  match result with
  | React _ _ _ | Autonomous _ _ => true
  | Paused _ | Skip _ => false
  end.

Definition work (result : choice A) :=
  match result with
  | React _ _ xs | Autonomous _ xs => xs
  | Paused _ | Skip _ => []
  end.

Theorem paused_iff s rs preferred :
  decide s rs = Paused preferred <->
  paused s = true /\ preferred = pending rs.
Proof.
  unfold decide, fallback. destruct (paused s), rs, (reactive_enabled s),
    (authorized s), (proactive_enabled s); intuition congruence.
Qed.

Theorem reaction_iff s rs h t xs :
  decide s rs = React h t xs <->
  paused s = false /\ reactive_enabled s = true /\
  rs = h :: t /\ xs = reactive_work s.
Proof.
  unfold decide, fallback. destruct (paused s), rs, (reactive_enabled s),
    (authorized s), (proactive_enabled s); intuition congruence.
Qed.

Theorem autonomous_iff s rs resuming xs :
  decide s rs = Autonomous resuming xs <->
  paused s = false /\ (rs = [] \/ reactive_enabled s = false) /\
  authorized s = true /\ resuming = deferred (source s) /\ xs = autonomous_work s.
Proof.
  unfold decide, fallback. destruct (paused s), rs, (reactive_enabled s),
    (authorized s), (proactive_enabled s); intuition congruence.
Qed.

Theorem skip_iff s rs why :
  decide s rs = Skip why <->
  paused s = false /\ authorized s = false /\
  ((rs <> [] /\ reactive_enabled s = false /\ why = Reactions_disabled) \/
   (rs = [] /\ proactive_enabled s = false /\ why = Autonomy_disabled) \/
   (rs = [] /\ proactive_enabled s = true /\ why = No_boundary)).
Proof.
  unfold decide, fallback. destruct (paused s), rs, (reactive_enabled s),
    (authorized s), (proactive_enabled s); intuition congruence.
Qed.

Theorem runs_iff s rs :
  runs (decide s rs) = true <->
  paused s = false /\
  ((rs <> [] /\ reactive_enabled s = true) \/ authorized s = true).
Proof.
  unfold decide, fallback. destruct (paused s), rs, (reactive_enabled s),
    (authorized s), (proactive_enabled s); cbn [runs]; intuition congruence.
Qed.

Theorem output_distinct s rs : NoDup (work (decide s rs)).
Proof.
  unfold decide, fallback. destruct (paused s), rs, (reactive_enabled s),
    (authorized s), (proactive_enabled s); cbn [work];
    try apply duties_distinct; constructor.
Qed.

Theorem schedule_once s rs :
  In Serve_schedule (work (decide s rs)) <->
  paused s = false /\ (queued_schedule s = true \/ observed_schedule s = true).
Proof.
  rewrite <- orb_true_iff. fold (requested s).
  destruct (decide s rs) as [p|h t xs|d xs|why] eqn:E; cbn [work In].
  - apply paused_iff in E. intuition congruence.
  - apply reaction_iff in E as [P [_ [_ ->]]]. unfold reactive_work.
    rewrite (proj1 (proj2 (duty_membership _ _ _ _))). tauto.
  - apply autonomous_iff in E as [P [_ [_ [_ ->]]]]. unfold autonomous_work.
    rewrite (proj1 (proj2 (duty_membership _ _ _ _))). tauto.
  - apply skip_iff in E as [_ [D _]]. unfold authorized in D.
    rewrite !orb_false_iff in D. intuition congruence.
Qed.

Theorem approval_carried_iff s rs :
  In Carry_approval (work (decide s rs)) <->
  runs (decide s rs) = true /\ approval_carried s = true.
Proof.
  destruct (decide s rs) as [p|h t xs|d xs|why] eqn:E; cbn [work In runs]; try intuition congruence.
  - apply reaction_iff in E as [_ [_ [_ ->]]]. unfold reactive_work.
    rewrite (proj1 (proj2 (proj2 (duty_membership _ _ _ _)))). tauto.
  - apply autonomous_iff in E as [_ [_ [_ [_ ->]]]]. unfold autonomous_work.
    rewrite (proj1 (proj2 (proj2 (duty_membership _ _ _ _)))). tauto.
Qed.

Theorem suppression_preserves_requested_work s h t :
  paused s = false -> reactive_enabled s = false -> requested s = true ->
  decide s (h :: t) = Autonomous (deferred (source s)) (autonomous_work s).
Proof.
  intros P R D. apply autonomous_iff. unfold authorized. rewrite D. cbn. auto.
Qed.

Theorem deferred_resumes_without_tick s rs periodic :
  paused s = false -> source s = Deferred periodic ->
  runs (decide s rs) = true.
Proof.
  intros P W. apply runs_iff. split; [assumption|right].
  unfold authorized. rewrite W. destruct (requested s); reflexivity.
Qed.

Theorem approval_waits_for_boundary s :
  paused s = false -> requested s = false -> approval_carried s = true ->
  proactive_enabled s = false ->
  (source s = Attention -> decide s [] = Skip Autonomy_disabled) /\
  (source s = Periodic -> decide s [] = Autonomous false (autonomous_work s)).
Proof.
  intros P D C G. unfold decide, fallback, authorized. split; intro W;
    rewrite P, D, W, C, G; reflexivity.
Qed.
End Decision.
