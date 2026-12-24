(** The ACP host hands two values of an attempt's reading to the rules for a
    refused input: whether the attempt showed any activity, and whether the turn
    may be sent again. The walk over a lane gets its two lists of runtimes from
    the standing of each one. The list that a walk hands on reaches the heartbeat
    with the reading of the attempt that ended the walk. *)
From Stdlib Require Import List Bool Sorting.Permutation.
From MascKeeperCycle Require KeeperCycleLaws.
From MascKeeperFork Require KeeperForkLaws.
From MascRuntimeStanding Require RuntimeStandingLaws.
From MascRuntimeWalk Require RuntimeWalkLaws.
Import ListNotations.
Module C := KeeperCycleLaws.
Module F := KeeperForkLaws.
Module S := RuntimeStandingLaws.
Module W := RuntimeWalkLaws.

Section Refusal.
Context {call : Type} (same : call -> call -> bool).
Hypothesis same_name : forall a b, same a b = true <-> a = b.

(** [answered]: the model or one of MASC's tools answered in this attempt. *)
Definition activity (answered : bool) (r : W.effect_reading) : bool :=
  answered ||
  match r with
  | W.Effect_attempted => true
  | W.No_effect_observed | W.Observation_unavailable => false
  end.

(** A refusal passes for one of a request that did nothing only when no call of
    the attempt may have reached outside. *)
Theorem a_refused_body_reached_nothing answered rs :
  F.body_decision F.Provider_413 (activity answered (W.read same rs)) = F.Refused_body ->
  answered = false /\ ~ In W.Reached_outside rs /\
  (forall c, ~ W.unexplained_call c rs).
Proof.
  intro D. apply F.provider_body_before_activity in D. destruct D as [_ A].
  unfold activity in A. apply orb_false_iff in A. destruct A as [-> A].
  split; [reflexivity|].
  assert (N : W.read same rs <> W.Effect_attempted)
    by (intro E; rewrite E in A; discriminate A).
  rewrite (W.attempted_exactly_when same same_name) in N.
  split; [tauto|]. intros c U. apply N. right. now exists c.
Qed.

(** When the model had not answered and the client only worked on its own session,
    the refusal is one of the input, and a smaller input goes out in the same
    turn. The ACP host takes a plan list, a tool search and a wait for an answer,
    because the model asked for them. That leaves a compaction. *)
Theorem a_refusal_after_session_work_is_answered_smaller t rs :
  (forall r, In r rs -> exists c, r = W.Own_call c \/ r = W.Own_session_work c) ->
  (forall c, ~ W.unexplained_call c rs) ->
  W.reading t = W.read same rs ->
  W.step_saved t = false -> W.callers_own_input t = false -> W.goes_on t = false ->
  F.body_decision F.Provider_413 (activity false (W.read same rs)) = F.Refused_body /\
  F.local_retry (W.may_resend W.Smaller_request t) true true = true.
Proof.
  intros Only Explained R S I G.
  assert (M : W.may_resend W.Smaller_request t = true)
    by exact (W.a_turn_of_session_work_alone_may_go_again same same_name
                W.Smaller_request t rs Only Explained R S I G).
  split; [|now rewrite M].
  apply F.provider_body_before_activity. split; [reflexivity|].
  apply (W.resend_exactly_when same same_name W.Smaller_request t rs R) in M.
  destruct M as [Quiet _]. apply (W.nothing_observed_exactly_when same same_name) in Quiet.
  now rewrite Quiet.
Qed.

(** A branch whose history was cut goes out again only when the first try left
    nothing that could happen twice. *)
Theorem a_cut_branch_goes_again_only_after_nothing t rs reduced settled :
  W.reading t = W.read same rs ->
  F.local_retry (W.may_resend W.Smaller_request t) reduced settled = true ->
  W.nothing_left rs /\ W.callers_own_input t = false /\ W.goes_on t = false.
Proof.
  intros R L. apply F.local_retry_exact in L. destruct L as [M _].
  apply (W.resend_exactly_when same same_name W.Smaller_request t rs R) in M.
  destruct M as [Quiet [_ Cut]]. split; [exact Quiet|]. exact (Cut eq_refl).
Qed.

End Refusal.

Section Lane.
Context {runtime time recorder : Type}.
Context (before : time -> time -> bool) (rest_ends : S.rate_limit time -> time).
Context (account : runtime -> option (S.scope_rest time)).
Context (facts : runtime -> S.cell time recorder).
Context (demotion : runtime -> S.demotion) (known untried : runtime -> bool).

Definition stated_wait now r := S.Exact.stated before now (account r) (facts r).
Definition waits now r := match stated_wait now r with Some _ => true | None => false end.

(** The runtimes that are left, in the order of the walk. One that MASC has no
    settings for ([known] is false) goes behind the others. *)
Definition in_walk_order left :=
  S.CandidateOrder.order demotion (filter known left) ++
  filter (fun r => negb (known r)) left.

(** The walk splits them by the wait that a provider stated, and asks for its next
    step. *)
Definition next_of_lane f now left :=
  W.next_step untried f
    (filter (fun r => negb (waits now r)) (in_walk_order left))
    (filter (waits now) (in_walk_order left)).

Lemma a_split_keeps_all (here there : runtime -> bool) (rs : list runtime) :
  (forall r, there r = negb (here r)) ->
  Permutation rs (filter here rs ++ filter there rs).
Proof.
  intro Other. induction rs as [|r rs IH]; simpl; [constructor|].
  rewrite Other. destruct (here r); simpl.
  - now constructor.
  - now apply Permutation_cons_app.
Qed.

Lemma walk_order_keeps_all left : Permutation left (in_walk_order left).
Proof.
  eapply Permutation_trans.
  - apply (a_split_keeps_all known (fun r => negb (known r))). reflexivity.
  - apply Permutation_app_tail. apply S.CandidateOrder.keeps_every_occurrence.
Qed.

Lemma in_order_iff left r : In r (in_walk_order left) <-> In r left.
Proof.
  split; apply Permutation_in; [apply Permutation_sym|]; apply walk_order_keeps_all.
Qed.

(** The runtime that is asked next is inside no wait that a provider stated, and
    the walk keeps everybody else. *)
Theorem the_next_runtime_can_be_called f now left next others :
  next_of_lane f now left = W.Ask next others ->
  S.Exact.scope_hold before now (account next) = None /\
  S.Exact.rate_hold before now (facts next) = None /\
  Permutation left (next :: others).
Proof.
  intro H.
  set (t := W.Build_turn false false (W.progress_saved f) (W.left_behind f)).
  apply (W.asked_exactly_when untried f t) in H; [|reflexivity|reflexivity].
  destruct H as [_ [_ [_ [N E]]]].
  assert (I : In next (filter (fun r => negb (waits now r)) (in_walk_order left))).
  { destruct (filter _ _) as [|c cs]; [now contradiction N|].
    injection E as -> _. now left. }
  apply filter_In in I. destruct I as [_ I]. unfold waits, stated_wait in I.
  destruct (S.Exact.stated before now (account next) (facts next)) eqn:Free; [discriminate I|].
  assert (C : S.Exact.scope_hold before now (account next) = None /\
              S.Exact.rate_hold before now (facts next) = None).
  { apply (S.Exact.callable_iff before rest_ends).
    destruct (S.Exact.place before rest_ends now (account next) (facts next)) eqn:P;
      [now left|now right|].
    apply S.Exact.hold_iff in P. rewrite P in Free. discriminate Free. }
  destruct C as [Sc Ra]. split; [exact Sc|]. split; [exact Ra|]. rewrite E.
  eapply Permutation_trans; [apply walk_order_keeps_all|].
  apply a_split_keeps_all. intro r. symmetry. apply negb_involutive.
Qed.

(** A rest that MASC chose only moves a runtime back. After an attempt that left
    nothing behind, one runtime that is ready or resting is enough for the turn to
    go on. *)
Theorem one_callable_runtime_is_enough f t now left r :
  W.step_saved t = W.progress_saved f -> W.reading t = W.left_behind f ->
  W.may_resend W.Same_request t = true ->
  W.settled_only_here f = false -> W.another_may_serve f = true ->
  In r left ->
  S.Exact.place before rest_ends now (account r) (facts r) = S.Exact.Ready \/
  S.Exact.place before rest_ends now (account r) (facts r) = S.Exact.Resting ->
  exists next others, next_of_lane f now left = W.Ask next others.
Proof.
  intros Sv Rd M H A I P.
  assert (C : In r (filter (fun r => negb (waits now r)) (in_walk_order left))).
  { apply filter_In. split; [now apply in_order_iff|].
    unfold waits, stated_wait.
    destruct (S.Exact.stated before now (account r) (facts r)) as [until|] eqn:Held; [|reflexivity].
    apply (S.Exact.hold_iff before rest_ends) in Held. rewrite Held in P.
    destruct P as [P|P]; discriminate P. }
  unfold next_of_lane.
  destruct (filter (fun r => negb (waits now r)) (in_walk_order left)) as [|n o];
    [destruct C|].
  exists n, (o ++ filter (waits now) (in_walk_order left)).
  apply (W.asked_exactly_when untried f t _ _ _ _ Sv Rd).
  repeat split; try assumption. discriminate.
Qed.

(** The walk ends for want of a runtime only when each one left is inside a time
    that its provider stated. *)
Theorem the_walk_gives_up_only_on_held_runtimes f now left r :
  next_of_lane f now left = W.Nobody_to_ask -> In r left ->
  exists until,
    S.Exact.place before rest_ends now (account r) (facts r) = S.Exact.Held until.
Proof.
  intros H I.
  assert (N := W.gives_up_only_without_a_callable untried _ _ _ H).
  destruct (S.Exact.stated before now (account r) (facts r)) as [until|] eqn:Held.
  - exists until. now apply S.Exact.hold_iff.
  - assert (C : In r (filter (fun r => negb (waits now r)) (in_walk_order left))).
    { apply filter_In. split; [now apply in_order_iff|]. unfold waits, stated_wait. now rewrite Held. }
    rewrite N in C. destruct C.
Qed.

(** The turn that takes a handed list up starts with a runtime that no turn has
    tried, as long as one on the list neither rests nor has just failed. [behind]
    is the rest of the lane, the runtime that failed last. *)
Theorem the_next_turn_starts_with_an_untried_runtime
    f callable waiting next others behind r :
  W.next_step untried f callable waiting = W.Hand_over next others ->
  In r (next :: others) -> known r = true -> demotion r = S.Not_demoted ->
  exists first later,
    in_walk_order ((next :: others) ++ behind) = first :: later /\
    In first (next :: others) /\ untried first = true.
Proof.
  intros H I K D. apply W.the_handed_list_is_the_untried in H. destruct H as [_ Named].
  set (ready := filter (S.CandidateOrder.selected demotion S.Not_demoted)
                  (filter known (next :: others))).
  assert (R : In r ready).
  { apply filter_In. split; [now apply filter_In|].
    unfold S.CandidateOrder.selected. now rewrite D. }
  assert (Leads : exists tail, in_walk_order ((next :: others) ++ behind) = ready ++ tail).
  { unfold in_walk_order. rewrite S.CandidateOrder.stable_classes, !filter_app.
    fold ready. rewrite <- !app_assoc. eexists. reflexivity. }
  destruct Leads as [tail ->]. destruct ready as [|first more] eqn:Ready; [destruct R|].
  assert (L : In first (next :: others)).
  { assert (F : In first ready) by (rewrite Ready; now left).
    apply filter_In in F. destruct F as [F _]. now apply filter_In in F. }
  exists first, (more ++ tail). split; [reflexivity|]. split; [exact L|].
  rewrite Named in L. now apply filter_In in L.
Qed.

End Lane.

(** When a turn takes a handed list up. *)
Section Next_turn.
Context {call reaction : Type} (same : call -> call -> bool).
Hypothesis same_name : forall a b, same a b = true <-> a = b.

(** The heartbeat takes the list for unfinished input only when nothing of the
    attempt could happen twice. Otherwise the list says with whom a turn starts,
    and not that one starts. [due]: the periodic clock is due. *)
Definition wake_of (left : W.effect_reading) (due : bool) : C.wake :=
  if W.nothing_to_repeat left then C.Deferred due
  else if due then C.Periodic else C.Attention.

(** [head_rests]: the runtime that a turn would start with now rests. *)
Definition route_of (left : W.effect_reading) (head_rests : bool) : C.Cadence.route :=
  if head_rests then C.Cadence.Waiting
  else if W.nothing_to_repeat left then C.Cadence.Resume else C.Cadence.Ordinary.

(** With no other reason for a turn, the list opens one exactly when the attempt
    left nothing that could happen twice. *)
Theorem a_handed_list_opens_a_turn_exactly_when (s : C.inputs) rs :
  C.source s = wake_of (W.read same rs) false ->
  C.paused s = false -> C.requested s = false ->
  (C.runs (C.decide s (@nil reaction)) = true <-> W.nothing_left rs).
Proof.
  intros Src P Q. rewrite C.runs_iff, P. unfold C.authorized. rewrite Q, Src.
  rewrite <- (W.nothing_observed_exactly_when same same_name).
  unfold wake_of. destruct (W.read same rs); simpl; intuition congruence.
Qed.

(** After a possible effect the list changes nothing about whether a turn runs: it
    needs a reaction, a schedule or the periodic clock, as it does without one. *)
Theorem after_a_possible_effect_a_turn_has_its_own_reason
    (s : C.inputs) (reactions : list reaction) left due :
  left <> W.No_effect_observed -> C.source s = wake_of left due ->
  C.runs (C.decide s reactions) = true ->
  reactions <> [] \/ C.requested s = true \/ due = true.
Proof.
  intros E Src Run. apply C.runs_iff in Run. destruct Run as [_ [[Some_ _]|Auth]];
    [now left|]. right. unfold C.authorized in Auth. rewrite Src in Auth.
  unfold wake_of in Auth. destruct (C.requested s); [now left|]. right.
  destruct left; [now contradiction E| |]; destruct due; simpl in Auth;
    try reflexivity; discriminate Auth.
Qed.

(** The next cycle starts without a pause exactly when nothing could happen twice
    and the runtime that a turn would start with does not rest. *)
Theorem the_next_cycle_starts_at_once_exactly_when rs head_rests acked :
  C.Cadence.next_cycle (route_of (W.read same rs) head_rests) false acked =
    C.Cadence.Immediately <->
  head_rests = false /\ W.nothing_left rs.
Proof.
  rewrite C.Cadence.next_cycle_immediate_iff.
  rewrite <- (W.nothing_observed_exactly_when same same_name).
  unfold route_of. destruct head_rests, (W.read same rs); simpl; intuition congruence.
Qed.

End Next_turn.

Module Examples.
Import W.Examples.

(** A Keeper with nothing to do but what [w] says. *)
Definition idle w :=
  {| C.source := w; C.paused := false; C.reactive_enabled := true;
     C.proactive_enabled := true; C.queued_schedule := false;
     C.observed_schedule := false; C.carried := false |}.
Definition starts w := C.runs (C.decide (idle w) (@nil bool)).

Example an_unfinished_input_opens_the_next_turn :
  starts (wake_of W.No_effect_observed false) = true /\
  C.Cadence.next_cycle (route_of W.No_effect_observed false) false false =
    C.Cadence.Immediately.
Proof. split; reflexivity. Qed.

Example after_an_effect_an_idle_keeper_waits_for_its_clock :
  starts (wake_of W.Effect_attempted false) = false /\
  starts (wake_of W.Effect_attempted true) = true.
Proof. split; reflexivity. Qed.

(** A heartbeat that takes every list for unfinished input breaks
    [a_handed_list_opens_a_turn_exactly_when]: the input of a turn that reached
    outside goes out again with nobody asking for it. *)
Example such_a_heartbeat_repeats_the_input :
  starts (C.Deferred false) = true /\ ~ W.nothing_left [@W.Reached_outside bool].
Proof. split; [reflexivity|]. intros [N _]. apply N. now left. Qed.

(** [Second] and [Third] rest, and [First] left no mark when it failed. Without one
    ready runtime on the list, [First] leads again. A cycle that started at once
    would send it the input that it had just failed on. *)
Definition only_first_is_ready r :=
  match r with First => S.Not_demoted | Second | Third => S.Told_to_rest end.

Example a_resting_list_leaves_the_failed_runtime_first :
  W.next_step (fun r => match r with First => false | Second | Third => true end)
    (failed W.Effect_attempted) [Second] [Third] = W.Hand_over Second [Third] /\
  in_walk_order only_first_is_ready (fun _ => true) [Second; Third; First] =
    [First; Second; Third] /\
  C.Cadence.next_cycle (route_of W.Effect_attempted false) false false = C.Cadence.Sleep.
Proof. repeat split. Qed.
End Examples.
