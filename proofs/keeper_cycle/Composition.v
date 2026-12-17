(** At the hand-off from admission to a single Keeper turn, a schedule
    is ready even if the store count has gone back to zero. The observed
    and queued reasons surrounding it need not be unique or disjoint. *)
From Stdlib Require Import Bool List.
From MascKeeperHeartbeat Require KeeperHeartbeatLaws.
From MascKeeperCycle Require KeeperCycleLaws.
From MascKeeperStateMachine Require KeeperStateMachineLaws.
From MascTurnPhase Require Composition.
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
  K.carried s = true -> K.proactive_enabled s = false ->
  H.task_verdict_wake_policy H.Ik_task_outcome_approved auth = H.Wp_carry /\
  (K.source s = K.Attention -> K.runs (K.decide s ([] : list A)) = false) /\
  (K.source s = K.Periodic ->
    In K.Serve_carried (K.work (K.decide s ([] : list A)))).
Proof.
  intros P D C G.
  destruct (@K.carried_waits_for_boundary A s P D C G) as [wait serve].
  split; [apply (proj1 H.task_verdict_wake_policy_laws)|].
  split; intro W.
  - rewrite (wait W). reflexivity.
  - apply K.carried_iff. rewrite (serve W). auto.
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

(** The policy supplied by Keeper_keepalive_signal.idle_policy. The
    monotonic clock value and the boundary made from it are opaque.
    Nothing here requires a particular configured base duration. *)
Module C := K.Cadence.

Definition policy : C.policy H.idle_backoff_stage H.idle_activity :=
  {| C.initial := H.Stage_30m;
     C.quiet := H.Act_quiet_since_self_wake;
     C.reacted := H.Act_reacted_since_self_wake;
     C.effective := H.effective_idle_stage;
     C.next_stage := H.next_self_wake_stage |}.

Section Timing.
Context {B T : Type}.
Abbreviation state := (C.idle B T H.idle_backoff_stage H.idle_activity).
Variables (now later last : T) (b c d : B) (i : state).

Theorem mixed_turn_resets_twice w :
  let action := C.settle false false w C.Succeeded C.Reactive
    (C.served C.Succeeded true true) in
  let mixed := C.advance policy now b action i in
  let next := C.advance policy later c C.Self_wake mixed in
  let after := C.advance policy last d C.Self_wake next in
  C.boundary mixed = b /\ C.stage policy mixed = H.Stage_30m /\
  C.boundary next = c /\ C.stage policy next = H.Stage_30m /\
  C.stage policy after = H.Stage_1h.
Proof. repeat split; reflexivity. Qed.

Theorem only_a_real_reaction_resets_next w result ch :
  C.stage policy
    (C.advance policy later c C.Self_wake
       (C.advance policy now b
          (C.settle false false w result ch true) i)) = H.Stage_30m <->
  C.reaction result ch = true \/
  C.since_self_wake i = H.Act_reacted_since_self_wake.
Proof.
  unfold C.settle. destruct (C.reaction result ch).
  - cbn. intuition.
  - cbn. destruct (C.since_self_wake i); cbn; intuition congruence.
Qed.

Theorem pulled_reaction_resets_next w result ch :
  C.reaction result ch = true -> K.at_boundary w = false ->
  let pulled := C.advance policy now b (C.settle false false w result ch false) i in
  C.stage policy pulled = H.Stage_30m /\
  C.stage policy (C.advance policy later c C.Self_wake pulled) = H.Stage_30m.
Proof.
  intros R W. unfold C.settle. rewrite R, W. cbn.
  destruct (C.first_reaction_at i); split; reflexivity.
Qed.

Theorem mixed_turn_uses_admitted_duty {A : Type} s (h : A) t w :
  K.paused s = false -> K.reactive_enabled s = true ->
  K.queued_schedule s = true -> K.source s = w ->
  K.decide s (h :: t) = K.React h t (K.reactive_work s) /\
  In K.Serve_schedule (K.work (K.decide s (h :: t))) /\
  (forall result acked due,
     C.served result acked due = true ->
     C.advance policy now b
       (C.settle false false w result C.Reactive (C.served result acked due)) i =
       C.reset b H.Stage_30m H.Act_reacted_since_self_wake).
Proof.
  intros P R Q W. split; [apply K.reaction_iff; auto|].
  split; [apply K.schedule_once; auto|].
  intros result acked due D. rewrite C.served_action by assumption. reflexivity.
Qed.

(** The old schedule-first branch discarded the simultaneous reaction.
    At a quiet cap this specifically advances one stage too soon. *)
Theorem schedule_first_mutant w :
  let quiet : state := C.reset d H.Stage_2h H.Act_quiet_since_self_wake in
  let actual := C.settle false false w C.Succeeded C.Reactive true in
  let after action :=
    C.stage policy (C.advance policy later c C.Self_wake
      (C.advance policy now b action quiet)) in
  after actual = H.Stage_30m /\ after C.Schedule_alone = H.Stage_1h /\
  after actual <> after C.Schedule_alone.
Proof. cbn. intuition discriminate. Qed.
End Timing.

Module R := K.Receipt.

(** The dispatch adapter computes has_schedule from exactly the revalidated
    selection list. One terminal per entry is collected after the turn. *)
Definition outcome w ch ts has_schedule :=
  C.settle false false w C.Succeeded ch
    (C.served C.Succeeded (R.complete (R.summarize ts)) has_schedule).

Theorem service_needs_every_receipt ts :
  outcome K.Attention C.Scheduled ts true = C.Schedule_alone <->
  ts <> [] /\ forall t, In t ts -> t = R.Confirmed.
Proof.
  unfold outcome. rewrite <- R.delivered_iff.
  destruct (R.complete (R.summarize ts)); cbn; intuition discriminate.
Qed.

Theorem mid_turn_withdrawal ts has_schedule :
  In R.Withdrawn ts -> ~ In R.Retained ts ->
  C.next_cycle C.Ordinary false (R.settled (R.summarize ts)) = C.Inspect_pending /\
  outcome K.Attention C.Scheduled ts has_schedule = C.Keep /\
  outcome K.Attention C.Reactive ts has_schedule = C.Pull_in.
Proof.
  intros W N.
  destruct (R.withdrawal_releases_no_service C.Succeeded ts has_schedule W N) as [E S].
  unfold outcome. rewrite E, S. repeat split; reflexivity.
Qed.

Theorem retained_blocks_both ts has_schedule :
  In R.Retained ts ->
  C.next_cycle C.Ordinary false (R.settled (R.summarize ts)) = C.Sleep /\
  outcome K.Attention C.Scheduled ts has_schedule = C.Keep.
Proof.
  intro I.
  assert (E : R.settled (R.summarize ts) = false).
  { apply not_true_is_false. rewrite R.settled_iff. tauto. }
  assert (D : R.complete (R.summarize ts) = false).
  { apply not_true_is_false. rewrite R.delivered_iff.
    intros [_ all]. specialize (all R.Retained I). discriminate. }
  unfold outcome. rewrite E, D. split; reflexivity.
Qed.

Theorem withdrawal_preserves_pulled_deadline {B T : Type} (now : T) (b : B)
    (i : C.idle B T H.idle_backoff_stage H.idle_activity) ts first :
  In R.Withdrawn ts -> ~ In R.Retained ts -> C.first_reaction_at i = Some first ->
  let updated := C.advance policy now b (outcome K.Attention C.Reactive ts true) i in
  C.boundary updated = C.boundary i /\
  C.boundary_stage updated = C.boundary_stage i /\
  C.first_reaction_at updated = Some first /\
  C.since_self_wake updated = H.Act_reacted_since_self_wake.
Proof.
  intros W N F. destruct (mid_turn_withdrawal ts true W N) as [_ [_ P]].
  rewrite P. cbn. rewrite F. auto.
Qed.

Theorem confirmed_reaction_resets_next {B T : Type} (now later : T) (b c : B)
    (i : C.idle B T H.idle_backoff_stage H.idle_activity) w ts :
  ts <> [] -> (forall t, In t ts -> t = R.Confirmed) ->
  let mixed := C.advance policy now b (outcome w C.Reactive ts true) i in
  C.boundary mixed = b /\
  C.stage policy mixed = H.Stage_30m /\
  C.stage policy (C.advance policy later c C.Self_wake mixed) = H.Stage_30m.
Proof.
  intros N all. assert (D : R.complete (R.summarize ts) = true)
    by (apply R.delivered_iff; auto).
  unfold outcome. rewrite D. repeat split; reflexivity.
Qed.

(** Queue disposition and the final cycle report share one outcome.
    Each admitted member carries its own observed result. A missing
    continuation or failed terminal write is represented by Retained.
    A schedule is always preserved through a checkpoint. *)
Module Service.
Module X := K.Exit.
Module A := K.Checkpoint.
Inductive family := Schedule | Work | Attention.
Record member := Member {
  source : family;
  withdrawn : bool;
  attempted : R.terminal
}.

Definition policy f :=
  match f with
  | Schedule | Work => A.Preserve_and_rotate
  | Attention => A.Attention_delivered
  end.
Definition scheduled m := match source m with Schedule => true | _ => false end.
Definition settle d m :=
  match d with
  | X.Batch_ack_completed => attempted m
  | X.Batch_ack_attention_only =>
      A.terminal (policy (source m)) (withdrawn m) (attempted m)
  | X.Batch_no_action => R.Retained
  end.

Section Cycle.
Context {Meta Route : Type}.
Definition terminals (x : X.outcome Meta Route) rows :=
  map (settle (X.batch x)) rows.
Definition served x failed rows :=
  C.served (X.status (X.finish x failed))
    (R.complete (R.summarize (terminals x rows))) (existsb scheduled rows).

Lemma due_completed (x : X.outcome Meta Route) m :
  scheduled m = true -> settle (X.batch x) m = R.Confirmed ->
  exists meta, x = X.Completed meta.
Proof.
  destruct m as [[] [] t], x; cbn; intros; try discriminate; eauto.
Qed.

Theorem service_iff x failed rows :
  served x failed rows = true <->
  (exists meta, x = X.Completed meta) /\ failed = false /\
  (exists m, In m rows /\ scheduled m = true) /\
  (forall m, In m rows -> attempted m = R.Confirmed).
Proof.
  unfold served, terminals. rewrite R.service_iff, existsb_exists.
  split.
  - intros [Success [_ [All [m [I Due]]]]].
    destruct (due_completed x m Due (All _ (in_map _ _ _ I))) as [meta ->].
    destruct failed; [discriminate|]. split; [eauto|].
    split; [reflexivity|]. split; [eauto|].
    intros n J. exact (All _ (in_map _ _ _ J)).
  - intros [[meta ->] [-> [[m [I Due]] Each]]].
    split; [reflexivity|]. split.
    + intro Empty. pose proof (in_map (settle (X.batch (@X.Completed Meta Route meta))) rows m I)
        as Seen. rewrite Empty in Seen. contradiction.
    + split; [|eauto]. intros t J. apply in_map_iff in J as [n [<- H]]. exact (Each n H).
Qed.

Theorem announcement_iff x failed rows :
  served x failed rows = true <->
  (exists m, X.finish x failed = X.Success (Some m)) /\
  (exists m, In m rows /\ scheduled m = true) /\
  (forall m, In m rows -> attempted m = R.Confirmed).
Proof.
  rewrite service_iff. split.
  - intros [[m E] [Ok Rest]]. split; [exists m; now apply X.announced|exact Rest].
  - intros [[m Announce] Rest]. apply X.announced in Announce as [E Ok].
    split; [now exists m|now split].
Qed.
End Cycle.

Module D := MascTurnPhase.Composition.Provider.
Module S := KeeperStateMachineLaws.
Module G := MascTurnPhase.Composition.G.
Module F := MascTurnPhase.Composition.F.

(** Runtime_agent.Completed, a typed checkpoint, and the two paths to
    input wait after installation. Roll-over and failure are covered by
    service_iff. An operator interruption exits the loop separately. *)
Definition result plan r : X.outcome unit unit :=
  match plan with
  | S.Phase_executable S.Running =>
    match r with
    | D.Answer => X.Completed tt
    | D.Checkpoint => X.Checkpointed
    | D.AwaitInput | D.InputError => X.Input_required
    end
  | S.Registry_phase_missing => X.Failed tt
  | S.Supervisor_stopped | S.Phase_not_executable _ | S.Phase_executable _ => X.Without_turn
  end.

Lemma completion plan r :
  (exists m, result plan r = X.Completed m) <->
  plan = S.Phase_executable S.Running /\ D.deferred r = false.
Proof.
  split.
  - intros [[] E]. destruct plan as [| |p|p]; try discriminate.
    destruct p,r; cbn in *; try discriminate; auto.
  - intros [-> E]. destruct r; try discriminate. now exists tt.
Qed.

(** [D.audit] constructs a balanced tool trace. Use [service_audit] below
    for the events actually received by the projection. *)
Theorem balanced_provider_service {Entry : Type} stopped phase (lookup : unit -> option Entry)
    intervals r failed rows :
  let plan := S.plan_turn S.can_execute_turn stopped phase lookup in
  served (result plan r) failed rows = true <->
  G.follows F.init_composite (D.audit plan intervals r) (D.outcome r) /\
  D.observed D.idle (D.entering :: D.installed :: D.executing :: D.observations intervals) /\
  D.deferred r = false /\ failed = false /\
  (exists m, In m rows /\ scheduled m = true) /\
  (forall m, In m rows -> attempted m = R.Confirmed).
Proof.
  cbv zeta. rewrite service_iff, completion, S.plan_from_one_entry,
    (D.dispatch_iff stopped phase lookup).
  destruct (D.close_running intervals r) as [_ [Obs _]]. tauto.
Qed.


Module Pairs := MascTurnPhase.Composition.Pairing.
Module N := MascTurnPhase.Composition.Drain.
Module Tail := MascTurnPhase.Composition.Settlement.
Module B := F.ToolBus.

Definition emitted n rows :=
  if B.waiting n then rows else rows ++ D.audit_tail [] D.Answer.
Definition last n := if B.waiting n then N.live n else D.done.

(** The pure projection, assuming the gate and tool observations were
    recorded. A served schedule does not imply a complete audit. *)
Theorem service_audit plan r failed batch events :
  served (result plan r) failed batch = true ->
  let '(n, rows) := N.drain 0 events in
  let trace :=
    G.transitions plan ++ (F.Act_runtime_routed, D.waiting) ::
      (F.Act_provider_responded, D.streaming) :: emitted n rows in
  G.follows F.init_composite trace (last n) /\
  (last n = D.done <-> n = 0) /\
  (n <> 0 -> ~ G.follows (last n) (D.audit_tail [] D.Answer) D.done).
Proof.
  rewrite service_iff, completion. intros [[-> Answered] _].
  pose proof (Tail.success_or_prefix events) as History.
  destruct (N.drain 0 events) as [n rows].
  destruct n; cbv zeta; destruct History as [Prefix Ended].
  - split; [simpl; intuition|]. split; [split; reflexivity|tauto].
  - split; [simpl; intuition|]. split; [split; discriminate|]. exact (fun _ => Ended).
Qed.

(** The call keys in [keys] need only cover the observed stream, and
    start with no outstanding calls. A return with a different key
    cannot discharge an obligation. Rejected orphan returns and drops
    affect coverage independently of the ending phase. *)
Theorem provider_service {Entry Key : Type}
    stopped phase (lookup : unit -> option Entry) r failed batch
    (same : forall x y : Key, {x = y} + {x <> y}) keys items lost orphan :
  NoDup keys -> Forall (fun item => In (fst item) keys) items ->
  let plan := S.plan_turn S.can_execute_turn stopped phase lookup in
  served (result plan r) failed batch = true ->
  let '(remaining, accepted) := Pairs.route same (fun _ => 0) items in
  let '(pending, rows) := N.drain 0 accepted in
  let trace :=
    G.transitions plan ++ (F.Act_runtime_routed, D.waiting) ::
      (F.Act_provider_responded, D.streaming) :: emitted pending rows in
  (exists e, lookup tt = Some e /\ stopped e = false /\ phase e = S.Running) /\
  r = D.Answer /\ pending = Pairs.total keys remaining /\
  G.follows F.init_composite trace (last pending) /\
  (last pending = D.done <-> Pairs.total keys remaining = 0) /\
  (B.complete (B.view pending lost orphan) = true <->
     last pending = D.done /\ lost = 0 /\ orphan = false).
Proof.
  intros Unique All plan Served.
  pose proof (Pairs.conserved same keys (fun _ => 0) items Unique All) as Count.
  assert (Zero : Pairs.total keys (fun _ => 0) = 0).
  { clear. induction keys as [|k ks IH]; simpl; auto. }
  rewrite Zero in Count.
  destruct (Pairs.route same (fun _ => 0) items) as [remaining accepted].
  pose proof (service_audit _ _ _ _ accepted Served) as Trace.
  destruct (N.drain 0 accepted) as [n rows]. simpl in Count.
  destruct Trace as [Follows [Done _]].
  rewrite service_iff, completion in Served.
  destruct Served as [[Plan Answer] _].
  unfold plan in Plan. apply S.plan_from_one_entry in Plan as [_ Owner].
  cbv zeta. split; [exact Owner|]. split; [destruct r; simpl in *; congruence|].
  split; [exact Count|]. split; [exact Follows|].
  rewrite <- Count, Done. split; [reflexivity|].
  destruct n,lost,orphan; cbn; intuition discriminate.
Qed.

Theorem missing_entry {Entry : Type} stopped phase (lookup : unit -> option Entry) r rows :
  lookup tt = None ->
  let p := S.plan_turn S.can_execute_turn stopped phase lookup in
  let x := result p r in
  G.finish p = G.missing /\ X.status (X.finish x false) = C.Failed /\
  served x false rows = false.
Proof. intro Missing. unfold S.plan_turn. rewrite Missing. repeat split; reflexivity. Qed.

Theorem operator_interrupt complete due :
  C.served C.Interrupted complete due = false.
Proof. reflexivity. Qed.

Theorem outstanding_control :
  let x := result (S.Phase_executable S.Running) D.Answer in
  let '(n, rows) := N.drain 0 [B.Called] in
  served x false [Member Schedule false R.Confirmed] = true /\
  n = 1 /\ last n = D.tool /\ emitted n rows = rows /\
  ~ G.follows (last n) (D.audit_tail [] D.Answer) D.done.
Proof. cbn. intuition discriminate. Qed.

Theorem checkpoint_control :
  let x := @X.Checkpointed unit unit in
  let rows := [Member Attention false R.Confirmed; Member Schedule true R.Confirmed] in
  X.status (X.finish x false) = C.Succeeded /\
  R.settled (R.summarize (terminals x rows)) = true /\
  existsb scheduled rows = true /\ served x false rows = false.
Proof. repeat split; reflexivity. Qed.
End Service.
