(** Keeper turn choice after queue intake. The input reasons have already
    passed their own admission checks. A channel names the trigger that
    opens a turn. Accompanying work can include an independent schedule.
    Observation, permissions, clocks, execution and queue ACKs stay outside. *)
From Stdlib Require Import Bool List.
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
  (* An approved Task, or a Patchbay work event whose cable chose carry, is
     pending. *)
  carried : bool
}.

Definition requested s := queued_schedule s || observed_schedule s.

(** Resume_lane accompanies a reaction. On the autonomous channel it is
    instead the leading reason, followed by the ordinary cycle marker. *)
Inductive duty :=
| Serve_schedule
| Serve_carried
| Resume_lane.

Definition duties (due carry resume : bool) : list duty :=
  let tail := if resume then [Resume_lane] else [] in
  let tail := if carry then Serve_carried :: tail else tail in
  if due then Serve_schedule :: tail else tail.

Theorem duty_membership due carry resume :
  let work := duties due carry resume in
  (In Serve_schedule work <-> due = true) /\
  (In Serve_carried work <-> carry = true) /\
  (In Resume_lane work <-> resume = true).
Proof. destruct due, carry, resume; cbn; intuition congruence. Qed.

Theorem duties_distinct due carry resume : NoDup (duties due carry resume).
Proof.
  destruct due, carry, resume; cbn; repeat constructor; cbn; intuition congruence.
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
  duties (requested s) (carried s) (deferred (source s)).

Definition autonomous_work s := duties (requested s) (carried s) false.

Definition authorized s :=
  requested s || deferred (source s) ||
  (at_boundary (source s) && (proactive_enabled s || carried s)).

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
    rewrite (proj1 (duty_membership _ _ _)). tauto.
  - apply autonomous_iff in E as [P [_ [_ [_ ->]]]]. unfold autonomous_work.
    rewrite (proj1 (duty_membership _ _ _)). tauto.
  - apply skip_iff in E as [_ [D _]]. unfold authorized in D.
    rewrite !orb_false_iff in D. intuition congruence.
Qed.

Theorem carried_iff s rs :
  In Serve_carried (work (decide s rs)) <->
  runs (decide s rs) = true /\ carried s = true.
Proof.
  destruct (decide s rs) as [p|h t xs|d xs|why] eqn:E; cbn [work In runs]; try intuition congruence.
  - apply reaction_iff in E as [_ [_ [_ ->]]]. unfold reactive_work.
    rewrite (proj1 (proj2 (duty_membership _ _ _))). tauto.
  - apply autonomous_iff in E as [_ [_ [_ [_ ->]]]]. unfold autonomous_work.
    rewrite (proj1 (proj2 (duty_membership _ _ _))). tauto.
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

Theorem carried_waits_for_boundary s :
  paused s = false -> requested s = false -> carried s = true ->
  proactive_enabled s = false ->
  (source s = Attention -> decide s [] = Skip Autonomy_disabled) /\
  (source s = Periodic -> decide s [] = Autonomous false (autonomous_work s)).
Proof.
  intros P D C G. unfold decide, fallback, authorized. split; intro W;
    rewrite P, D, W, C, G; reflexivity.
Qed.

(** A cycle with the source [Attention], as every cycle before the self-wake is
    due unless it resumes a deferred suffix, runs for input alone: a waiting
    reaction or a due schedule opens its turn, and an empty queue opens none. *)
Theorem before_boundary_only_input_runs s rs :
  source s = Attention ->
  runs (decide s rs) = true <->
  paused s = false /\
  ((rs <> [] /\ reactive_enabled s = true) \/ requested s = true).
Proof.
  intro W. rewrite runs_iff. unfold authorized. rewrite W.
  cbn [deferred at_boundary andb]. rewrite !orb_false_r. reflexivity.
Qed.
End Decision.

(** One transition from the outcome recorded by the heartbeat loop to
    the next self-wake. An admitted schedule and an actual reaction are
    independent facts. An early decision can still end without a turn. *)
Module Cadence.

Inductive status :=
| Succeeded | Failed | Without_turn | Blocked | Rejected
| Interrupted | Crashed | Busy | Rested.

Inductive channel := Reactive | Scheduled | Undecided.

Definition served result (acked has_schedule : bool) :=
  match result with
  | Succeeded => acked && has_schedule
  | Failed | Without_turn | Blocked | Rejected | Interrupted | Crashed
  | Busy | Rested => false
  end.

Definition ran result :=
  match result with
  | Succeeded | Failed | Interrupted | Crashed => true
  | Without_turn | Blocked | Rejected | Busy | Rested => false
  end.

Definition reaction result ch :=
  match ch with
  | Reactive => ran result
  | Scheduled | Undecided => false
  end.

Definition retry_at_boundary result ch :=
  match result with
  | Failed | Interrupted | Crashed => reaction result ch
  | Succeeded | Without_turn | Blocked | Rejected | Busy | Rested => false
  end.

Inductive action :=
| Keep
| Pull_in
| Reaction_at_boundary
| Schedule_alone
| Self_wake
| Hold_stage.

Definition settle (rollover stall_retry : bool) w result ch (delivered : bool) :=
  if rollover || stall_retry then Keep
  else if reaction result ch then
    if delivered || at_boundary w then Reaction_at_boundary else Pull_in
  else if delivered then Schedule_alone
  else match w, ch with
       | Periodic, (Scheduled | Reactive) => Self_wake
       | Periodic, Undecided | Deferred true, _ => Hold_stage
       | Attention, _ | Deferred false, _ => Keep
       end.

(** The pending queue is an effect. Inspect it only on the paths
    authorized to consume an additional pending signal. *)
Inductive route := Resume | Waiting | Ordinary.
Inductive launch := Immediately | Inspect_pending | Sleep.

Definition next_cycle path (rollover acked : bool) :=
  match path, rollover with
  | Resume, _ | Ordinary, true => Immediately
  | Waiting, _ | Ordinary, false => if acked then Inspect_pending else Sleep
  end.

Theorem served_iff result acked due :
  served result acked due = true <->
  result = Succeeded /\ acked = true /\ due = true.
Proof. destruct result, acked, due; cbn; intuition congruence. Qed.

Theorem reaction_iff result ch :
  reaction result ch = true <->
  ch = Reactive /\
  (result = Succeeded \/ result = Failed \/ result = Interrupted \/ result = Crashed).
Proof. destruct result, ch; cbn; intuition congruence. Qed.

Theorem retry_iff result ch :
  retry_at_boundary result ch = true <->
  ch = Reactive /\ (result = Failed \/ result = Interrupted \/ result = Crashed).
Proof. destruct result, ch; cbn; intuition congruence. Qed.

Theorem retry_preserves_boundary w result ch delivered rollover stall :
  rollover = true \/ stall = true ->
  settle rollover stall w result ch delivered = Keep.
Proof. destruct rollover, stall; cbn; intuition congruence. Qed.

Theorem served_action w result ch acked due :
  served result acked due = true ->
  settle false false w result ch (served result acked due) =
    match ch with Reactive => Reaction_at_boundary | Scheduled | Undecided => Schedule_alone end.
Proof.
  intro S. apply served_iff in S as [-> [-> ->]]. destruct ch; reflexivity.
Qed.

Theorem pulls_only_before_boundary w result ch delivered :
  settle false false w result ch delivered = Pull_in <->
  reaction result ch = true /\ delivered = false /\ at_boundary w = false.
Proof.
  unfold settle. cbn [orb]. destruct (reaction result ch), delivered, w as [| |[]], ch; cbn; intuition congruence.
Qed.

Theorem deferred_never_backs_off periodic result ch delivered :
  settle false false (Deferred periodic) result ch delivered <> Self_wake.
Proof.
  unfold settle. destruct (reaction result ch), delivered, periodic, ch; discriminate.
Qed.

Theorem next_cycle_immediate_iff path rollover acked :
  next_cycle path rollover acked = Immediately <->
  path = Resume \/ (path = Ordinary /\ rollover = true).
Proof. destruct path, rollover, acked; cbn; intuition congruence. Qed.

Theorem consult_queue_iff path rollover acked :
  next_cycle path rollover acked = Inspect_pending <->
  acked = true /\ (path = Waiting \/ (path = Ordinary /\ rollover = false)).
Proof. destruct path, rollover, acked; cbn; intuition congruence. Qed.

(** The actual idle state is extracted. Time and the origin of the
    periodic boundary remain opaque. The stage and activity operations
    are instantiated from the heartbeat suite in Composition.v. *)
Record policy (Stage Activity : Type) := {
  initial : Stage;
  quiet : Activity;
  reacted : Activity;
  effective : bool -> Stage -> Stage;
  next_stage : Activity -> Stage -> Stage
}.
Arguments initial {_ _}.
Arguments quiet {_ _}.
Arguments reacted {_ _}.
Arguments effective {_ _}.
Arguments next_stage {_ _}.

Record idle (B T S A : Type) := {
  boundary : B;
  boundary_stage : S;
  first_reaction_at : option T;
  since_self_wake : A
}.
Arguments boundary {_ _ _ _}.
Arguments boundary_stage {_ _ _ _}.
Arguments first_reaction_at {_ _ _ _}.
Arguments since_self_wake {_ _ _ _}.

Section Update.
Context {B T S A : Type}.
Variable p : policy S A.

Definition reset (b : B) (s : S) (a : A) : idle B T S A :=
  {| boundary := b; boundary_stage := s; first_reaction_at := None; since_self_wake := a |}.

Definition stage (i : idle B T S A) :=
  effective p (match first_reaction_at i with Some _ => true | None => false end)
    (boundary_stage i).

Definition advance (now : T) (completed : B) act (i : idle B T S A) :=
  match act with
  | Keep => i
  | Pull_in =>
      {| boundary := boundary i;
         boundary_stage := boundary_stage i;
         first_reaction_at :=
           match first_reaction_at i with Some t => Some t | None => Some now end;
         since_self_wake := reacted p |}
  | Reaction_at_boundary => reset completed (initial p) (reacted p)
  | Schedule_alone => reset completed (initial p) (since_self_wake i)
  | Self_wake => reset completed (next_stage p (since_self_wake i) (stage i)) (quiet p)
  | Hold_stage => reset completed (stage i) (since_self_wake i)
  end.

Theorem unfinished_unchanged now b w result ch delivered rollover stall i :
  rollover = true \/ stall = true ->
  advance now b (settle rollover stall w result ch delivered) i = i.
Proof. intro E. rewrite retry_preserves_boundary by assumption. reflexivity. Qed.

Theorem pull_in_preserves_origin now b i :
  let later := advance now b Pull_in i in
  boundary later = boundary i /\ boundary_stage later = boundary_stage i /\
  since_self_wake later = reacted p /\
  first_reaction_at later = Some (match first_reaction_at i with Some t => t | None => now end).
Proof. cbn. destruct (first_reaction_at i); auto. Qed.

Theorem pull_in_idempotent now later b c i :
  advance later c Pull_in (advance now b Pull_in i) = advance now b Pull_in i.
Proof. cbn. destruct (first_reaction_at i); reflexivity. Qed.

Theorem schedule_preserves_activity now b i :
  advance now b Schedule_alone i = reset b (initial p) (since_self_wake i).
Proof. reflexivity. Qed.

Theorem any_reaction_remembered now b w result ch delivered i :
  reaction result ch = true ->
  since_self_wake (advance now b (settle false false w result ch delivered) i) = reacted p.
Proof.
  intro R. unfold settle. rewrite R. destruct (delivered || at_boundary w); reflexivity.
Qed.

Theorem self_wake_consumes_reaction now b i :
  since_self_wake (advance now b Self_wake i) = quiet p /\
  first_reaction_at (advance now b Self_wake i) = None.
Proof. split; reflexivity. Qed.

(** A turn that ran for input before the boundary leaves the boundary where it
    was. Only a due schedule that the turn served moves it. *)
Theorem early_cycle_keeps_boundary now b w result ch i :
  at_boundary w = false ->
  boundary (advance now b (settle false false w result ch false) i) = boundary i.
Proof.
  intro W. unfold settle. rewrite W. cbn [orb].
  destruct (reaction result ch); [reflexivity|].
  destruct w as [| |[|]]; try discriminate W; reflexivity.
Qed.
End Update.
End Cadence.

(** A terminal releases a queue selection and may also supply a confirmed
    receipt. Cancellation or supersession during a turn releases a row
    without evidence that this turn completed that work. A failed follow-up
    leaves the durable receipt in place and records a queue failure. *)
Module Receipt.
(** [Left_for_next]: the turn settled what it took and gives this row to the
    next turn on purpose, as the approval of a call that the Keeper has not made
    yet. [Retained]: the row should have ended here and did not. *)
Inductive terminal := Retained | Left_for_next | Withdrawn | Followup_failed | Confirmed.

Definition resolved t :=
  match t with
  | Retained => false
  | Left_for_next | Withdrawn | Followup_failed | Confirmed => true
  end.

Definition ended t :=
  match t with
  | Retained | Left_for_next => false
  | Withdrawn | Followup_failed | Confirmed => true
  end.

Definition confirmed t :=
  match t with
  | Retained | Left_for_next | Withdrawn | Followup_failed => false
  | Confirmed => true
  end.

Inductive batch := Incomplete | Released | Delivered.

Definition summarize ts :=
  match ts with
  | [] => Incomplete
  | _ :: _ =>
      if forallb confirmed ts then Delivered
      else if forallb resolved ts && existsb ended ts then Released
      else Incomplete
  end.

Definition settled b :=
  match b with Incomplete => false | Released | Delivered => true end.

Definition complete b :=
  match b with Incomplete | Released => false | Delivered => true end.

Lemma resolved_row t : resolved t = true <-> t <> Retained.
Proof. destruct t; cbn; intuition congruence. Qed.

Lemma confirmed_row t : confirmed t = true <-> t = Confirmed.
Proof. destruct t; cbn; intuition congruence. Qed.

Lemma confirmed_resolved ts : forallb confirmed ts = true -> forallb resolved ts = true.
Proof.
  rewrite !forallb_forall. intros all t mem.
  apply all in mem. apply confirmed_row in mem. subst. reflexivity.
Qed.

(** The next cycle may look at the queue at once when no row failed to end and
    one did end. A turn that only left rows behind would find them again. *)
Theorem settled_iff ts :
  settled (summarize ts) = true <->
  ~ In Retained ts /\ exists t, In t ts /\ ended t = true.
Proof.
  assert (E : settled (summarize ts) = true <->
              forallb resolved ts = true /\ existsb ended ts = true).
  { destruct ts as [|h t]; [cbn; intuition congruence|].
    unfold summarize. destruct (forallb confirmed (h :: t)) eqn:D.
    - rewrite (confirmed_resolved _ D). cbn [forallb] in D.
      apply andb_true_iff in D as [H _]. apply confirmed_row in H. subst h.
      cbn. intuition congruence.
    - destruct (forallb resolved (h :: t)), (existsb ended (h :: t));
        cbn; intuition congruence. }
  rewrite E, forallb_forall, existsb_exists. split.
  - intros [all one]. split; [|exact one].
    intro M. specialize (all Retained M). discriminate.
  - intros [M one]. split; [|exact one].
    intros t member. apply resolved_row. intro E'. subst. contradiction.
Qed.

Theorem a_row_left_for_the_next_turn ts result has_schedule :
  In Left_for_next ts -> ~ In Retained ts ->
  (Cadence.next_cycle Cadence.Ordinary false (settled (summarize ts)) =
     Cadence.Inspect_pending <-> exists t, In t ts /\ ended t = true) /\
  Cadence.served result (complete (summarize ts)) has_schedule = false.
Proof.
  intros L N. split.
  - rewrite Cadence.consult_queue_iff, settled_iff. intuition.
  - apply not_true_is_false. intro S. apply Cadence.served_iff in S as [_ [S _]].
    revert S. unfold complete, summarize. destruct ts as [|h t]; [discriminate|].
    destruct (forallb confirmed (h :: t)) eqn:All;
      [|destruct (_ && _); discriminate].
    rewrite forallb_forall in All. specialize (All _ L). discriminate.
Qed.

(** The rule before had no word for such a row. It read as one that failed to
    end, and the next turn waited for the periodic tick. *)
Theorem bug_a_left_row_waited_for_the_tick :
  let next ts := Cadence.next_cycle Cadence.Ordinary false (settled (summarize ts)) in
  next [Confirmed; Retained] = Cadence.Sleep /\
  next [Confirmed; Left_for_next] = Cadence.Inspect_pending.
Proof. split; reflexivity. Qed.

Theorem delivered_iff ts :
  complete (summarize ts) = true <->
  ts <> [] /\ forall t, In t ts -> t = Confirmed.
Proof.
  assert (E : complete (summarize ts) = true <->
              ts <> [] /\ forallb confirmed ts = true).
  { destruct ts as [|h t]; [cbn; intuition congruence|].
    unfold summarize. destruct (forallb confirmed (h :: t)),
      (forallb resolved (h :: t) && existsb ended (h :: t)); cbn; intuition congruence. }
  rewrite E, forallb_forall. setoid_rewrite confirmed_row. reflexivity.
Qed.

Theorem service_iff result ts has_schedule :
  Cadence.served result (complete (summarize ts)) has_schedule = true <->
  result = Cadence.Succeeded /\ ts <> [] /\
  (forall t, In t ts -> t = Confirmed) /\ has_schedule = true.
Proof. rewrite Cadence.served_iff, delivered_iff. tauto. Qed.

Theorem nonreceipt_anywhere result left right t has_schedule :
  t <> Confirmed ->
  Cadence.served result (complete (summarize (left ++ t :: right))) has_schedule = false.
Proof.
  intro N. apply not_true_is_false. intro E.
  apply service_iff in E as [_ [_ [all _]]]. apply N, all.
  apply in_or_app. right. left. reflexivity.
Qed.

Theorem withdrawal_releases_no_service result ts due :
  In Withdrawn ts -> ~ In Retained ts ->
  settled (summarize ts) = true /\
  Cadence.served result (complete (summarize ts)) due = false.
Proof.
  intros W P. split.
  - apply settled_iff. split; [assumption|]. exists Withdrawn. split; [assumption|reflexivity].
  - apply not_true_is_false. intro E.
    apply service_iff in E as [_ [_ [all _]]]. specialize (all Withdrawn W). discriminate.
Qed.

Theorem settled_as_ack_mutant :
  let ts := [Confirmed; Withdrawn; Confirmed] in
  Cadence.served Cadence.Succeeded (settled (summarize ts)) true = true /\
  Cadence.served Cadence.Succeeded (complete (summarize ts)) true = false.
Proof. split; reflexivity. Qed.
End Receipt.

(** A checkpoint can acknowledge delivered attention. A retained result
    or scheduled occurrence needs a completed turn. A withdrawal observed
    in the same transaction ends the wait without supplying a receipt. *)
Module Checkpoint.
Module R := Receipt.

Inductive source := Attention_delivered | Preserve_and_rotate.
Inductive action := Attempt_ack | Keep_pending | Release_withdrawn.

Definition may_ack src :=
  match src with Attention_delivered => true | Preserve_and_rotate => false end.

Definition decide src (withdrawn : bool) :=
  if may_ack src then Attempt_ack
  else if withdrawn then Release_withdrawn else Keep_pending.

Definition terminal src withdrawn (attention : R.terminal) :=
  match decide src withdrawn with
  | Attempt_ack => attention
  | Keep_pending => R.Retained
  | Release_withdrawn => R.Withdrawn
  end.

Theorem ack_attention_only src gone :
  decide src gone = Attempt_ack <-> src = Attention_delivered.
Proof. destruct src, gone; cbn; intuition discriminate. Qed.

Theorem release_iff src gone :
  decide src gone = Release_withdrawn <-> src = Preserve_and_rotate /\ gone = true.
Proof. destruct src, gone; cbn; intuition congruence. Qed.

Theorem unconfirmed_retained attention :
  terminal Preserve_and_rotate false attention = R.Retained.
Proof. reflexivity. Qed.

Theorem no_checkpoint_receipt left right gone attention :
  let ts := left ++ terminal Preserve_and_rotate gone attention :: right in
  Cadence.served Cadence.Succeeded (R.complete (R.summarize ts)) true = false.
Proof. apply R.nonreceipt_anywhere. destruct gone; discriminate. Qed.

Theorem checkpoint_queue_check_iff left right gone attention :
  let ts := left ++ terminal Preserve_and_rotate gone attention :: right in
  Cadence.next_cycle Cadence.Ordinary false (R.settled (R.summarize ts)) =
      Cadence.Inspect_pending <->
  gone = true /\ ~ In R.Retained left /\ ~ In R.Retained right.
Proof.
  cbv zeta. rewrite Cadence.consult_queue_iff, R.settled_iff, in_app_iff.
  destruct gone; cbn [terminal decide may_ack In].
  - assert (E : exists t, In t (left ++ R.Withdrawn :: right) /\ R.ended t = true).
    { exists R.Withdrawn. split; [apply in_or_app; right; now left|reflexivity]. }
    intuition congruence.
  - intuition congruence.
Qed.

Theorem dropped_observation_mutant :
  let ts := [terminal Preserve_and_rotate true R.Retained; R.Confirmed] in
  let missed := [R.Retained; R.Confirmed] in
  R.settled (R.summarize ts) = true /\
  R.complete (R.summarize ts) = false /\
  R.settled (R.summarize missed) = false.
Proof. repeat split; reflexivity. Qed.
End Checkpoint.

(** A cycle can make progress without completing the work it saw.
    Classify the turn once, before attempting any queue writes. A queue
    failure changes the final status but cannot undo a committed receipt.
    Retain only the data needed by the two downstream effects. *)
Module Exit.
Inductive outcome (Meta Route : Type) :=
| Completed (meta : Meta)
| Checkpointed
| Rolled_over
| Input_required
| Failed (route : Route)
| Rested
| Without_turn.
Arguments Completed {Meta Route} _.
Arguments Checkpointed {Meta Route}.
Arguments Rolled_over {Meta Route}.
Arguments Input_required {Meta Route}.
Arguments Failed {Meta Route} _.
Arguments Rested {Meta Route}.
Arguments Without_turn {Meta Route}.

Inductive disposition :=
| Batch_ack_completed
| Batch_ack_attention_only
| Batch_no_action.

Inductive settlement (Route : Type) :=
| Recorded
| After_answer (failure : Route)
| Pending.
Arguments Recorded {Route}.
Arguments After_answer {Route} _.
Arguments Pending {Route}.

Inductive report (Meta : Type) :=
| Success (announcement : option Meta)
| Failure
| Rest
| Inactive
| Queue_failure.
Arguments Success {Meta} _.
Arguments Failure {Meta}.
Arguments Rest {Meta}.
Arguments Inactive {Meta}.
Arguments Queue_failure {Meta}.

Definition records d :=
  match d with
  | Batch_ack_completed | Batch_ack_attention_only => true
  | Batch_no_action => false
  end.

Section Result.
Context {Meta Route : Type}.

Definition batch (x : outcome Meta Route) :=
  match x with
  | Completed _ => Batch_ack_completed
  | Checkpointed => Batch_ack_attention_only
  | Rolled_over | Input_required | Failed _ | Rested | Without_turn => Batch_no_action
  end.

Definition continuation (observed : Route -> bool) (x : outcome Meta Route) : settlement Route :=
  match x with
  | Failed r => if observed r then After_answer r else Pending
  | _ => if records (batch x) then Recorded else Pending
  end.

Definition finish (x : outcome Meta Route) (queue_failed : bool) : report Meta :=
  if queue_failed then Queue_failure else
  match x with
  | Completed meta => Success (Some meta)
  | Checkpointed | Rolled_over | Input_required => Success None
  | Failed _ => Failure
  | Rested => Rest
  | Without_turn => Inactive
  end.

Definition status (r : report Meta) :=
  match r with
  | Success _ => Cadence.Succeeded
  | Failure => Cadence.Failed
  | Rest => Cadence.Rested
  | Inactive => Cadence.Without_turn
  | Queue_failure => Cadence.Crashed
  end.

Theorem authority (observed : Route -> bool) (x : outcome Meta Route) :
  (batch x = Batch_ack_completed <-> exists m, x = Completed m) /\
  (batch x = Batch_ack_attention_only <-> x = Checkpointed) /\
  (records (batch x) = true <-> continuation observed x = Recorded).
Proof.
  destruct x; cbn; try (split; [split; [discriminate|intros [? H]; discriminate]|]);
    try (intuition discriminate).
  - split; [split; [eauto|auto]|intuition discriminate].
  - destruct (observed route); intuition discriminate.
Qed.

Theorem failure_receipt (observed : Route -> bool) x r :
  continuation observed x = After_answer r <->
  x = Failed r /\ observed r = true /\ batch x = Batch_no_action.
Proof.
  destruct x; cbn; try (intuition discriminate).
  destruct (observed route) eqn:E; intuition congruence.
Qed.

Theorem announced x failed m :
  finish x failed = Success (Some m) <-> x = Completed m /\ failed = false.
Proof. destruct x,failed; cbn; intuition congruence. Qed.

Theorem progressed x failed :
  status (finish x failed) = Cadence.Succeeded <->
  failed = false /\
    ((exists m, x = Completed m) \/ x = Checkpointed \/ x = Rolled_over \/ x = Input_required).
Proof.
  rewrite <- (proj1 (authority (fun _ => false) x)).
  destruct x, failed; cbn; intuition discriminate.
Qed.
End Result.
End Exit.
