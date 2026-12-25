(** An approval from the turn that takes it to the queue row that brought it,
    and to the chat request that waited for it.

    A turn visits the approvals that it carries in order, before the model is
    asked ([Keeper_gate_replay.replay_resolution_inputs]). It stops at the
    first visit that the store did not answer, and then the whole turn ends
    there ([Gate_replay_repair_required]). When a turn that went on ends, it
    records the approvals that no later turn has to look at, and the intake
    retires the row of a recorded one ([Grant] of [keeper_fork]).

    What the product has to keep:
    - [settled_continuation_readiness] in
      [lib/keeper/keeper_approval_queue_delivery.ml] asks [after_the_turn],
      spends an approval that it says to close, and records the ones that are
      done after that.
    - A turn that stopped at a visit reaches no provider, so nothing is
      recorded for it.
    - A turn of the Keeper's own keeps an unused approval when it stopped at a
      checkpoint. When the turn ended, it keeps the unused ones if it used
      another, and all but the first if it used none
      ([Keeper_heartbeat_loop.settle_hitl_continuations] asks [keeps_unused]). A chat
      request keeps it as [end_of_run] says
      ([Keeper_direct_gate_continuation.finish_run]). *)

From Stdlib Require Import List Bool.
From MascKeeperScheduling Require KeeperSchedulingLaws.
From MascKeeperCycle Require KeeperCycleLaws.
From MascKeeperFork Require Composition.
From MascApprovedEffect Require Import ApprovedEffectLaws.
Import ListNotations.
Module Row := MascKeeperFork.Composition.Grant.
Module Rows := MascKeeperCycle.KeeperCycleLaws.Receipt.
Module Cadence := MascKeeperCycle.KeeperCycleLaws.Cadence.
Module Line := MascKeeperScheduling.KeeperSchedulingLaws.Decision_line.

Section Turn.
Context {Meta Route Approval ending call reason : Type}.
Variable no_result : reason.
Variable who : Approval -> maker (stored call reason).

(** What happened to each approval before this turn, and how its visit
    goes. *)
Variable history : Approval -> list (event (ending := ending) (reason := reason)).
Variable found : Approval -> option ending.
Variable goes : Approval -> way (ending := ending) (reason := reason).

Definition before (a : Approval) : state := run (who a) no_result approved (history a).
Hypothesis at_rest : forall a, now_at (before a) = At_rest.

Definition goes_on (x : Row.E.outcome Meta Route) : bool :=
  match x with
  | Row.E.Checkpointed => true
  | _ => false
  end.

(** Whether two approvals are the same one. *)
Variable same : Approval -> Approval -> bool.
Hypothesis same_is : forall a b, same a b = true <-> a = b.

(** The approval as it is after its visit and the calls of the turn, before
    the end of the turn closes any. *)
Definition used (a : Approval) : bool :=
  match saved (after_a_turn (who a) no_result (before a) (found a) (goes a) true) with
  | Spent _ => true
  | Unspent => false
  end.

Definition told_first (carried : list Approval) (a : Approval) : bool :=
  match carried with
  | first :: _ => same a first
  | [] => false
  end.

Definition keeps x carried (a : Approval) : bool :=
  keeps_unused (goes_on x) (existsb used carried) (told_first carried a).

Definition left_by_the_turn x carried (a : Approval) : state :=
  after_a_turn (who a) no_result (before a) (found a) (goes a) (keeps x carried a).

Definition nothing_left x carried (a : Approval) : bool :=
  match after_the_turn (saved (left_by_the_turn x carried a)) (who a) (keeps x carried a) with
  | Done => true
  | Close | Wait => false
  end.

(** The approvals that a turn visits: up to the first visit that does not
    end. The turn goes on when all of them ended. *)
Fixpoint visited (ends : Approval -> bool) (carried : list Approval) : list Approval :=
  match carried with
  | [] => []
  | a :: rest => a :: (if ends a then visited ends rest else [])
  end.

Theorem every_approval_is_visited ends carried :
  forallb ends carried = true -> visited ends carried = carried.
Proof.
  induction carried as [| a rest IH]; simpl; [reflexivity |].
  intros H. apply andb_true_iff in H. destruct H as [-> Rest]. rewrite IH by exact Rest. reflexivity.
Qed.

Lemma recorded_when_it_ends (answered : Route -> bool) (x : Row.E.outcome Meta Route)
    settled (carried : list Approval) :
  Row.settles answered x -> Row.recorded settled answered x carried = filter settled carried.
Proof.
  intros Ends. unfold Row.recorded.
  destruct Ends as [[m ->] | [-> | [r [-> Heard]]]]; simpl; try rewrite Heard; reflexivity.
Qed.

Lemma a_row_that_is_not_kept_is_taken x carried a :
  keeps x carried a = false -> nothing_left x carried a = true.
Proof.
  intros Not_kept. unfold nothing_left, left_by_the_turn, before. rewrite Not_kept.
  rewrite (one_turn_is_enough no_result (who a) (history a) (found a) (goes a) (at_rest a)).
  reflexivity.
Qed.

Lemma a_used_row_is_taken x carried a : used a = true -> nothing_left x carried a = true.
Proof.
  intros Used. destruct (keeps x carried a) eqn:Keep;
    [| exact (a_row_that_is_not_kept_is_taken _ _ _ Keep)].
  unfold nothing_left, left_by_the_turn. rewrite Keep. unfold used, before in *.
  pose proof (only_an_unused_approval_is_kept no_result
    (who a) (history a) (found a) (goes a) (at_rest a)) as Keeps. simpl in Keeps.
  destruct (saved (after_a_turn _ _ _ _ _ true)) as [| written] eqn:Saved; [discriminate |].
  destruct (after_the_turn (Spent written) (who a) true) eqn:Fate; [reflexivity | contradiction Keeps |].
  destruct Keeps as [Own _]. rewrite Own in Fate. discriminate Fate.
Qed.

(** A turn that ended with its work takes the row of an approval that it used,
    and when it used none, the row of the first. So every such turn leaves fewer
    rows than it carried, and the approvals of a list of calls cannot come back
    for ever. *)
Theorem a_turn_that_ends_leaves_fewer_rows
    (answered : Route -> bool) (x : Row.E.outcome Meta Route) carried :
  Row.settles answered x -> goes_on x = false -> carried <> [] ->
  exists a, In a carried /\ In a (Row.recorded (nothing_left x carried) answered x carried).
Proof.
  intros Ends Over Some_row. rewrite (recorded_when_it_ends _ _ _ _ Ends).
  destruct (existsb used carried) eqn:Any.
  - apply existsb_exists in Any. destruct Any as [a [Carried Used]].
    exists a. split; [exact Carried |]. apply filter_In.
    split; [exact Carried | exact (a_used_row_is_taken _ _ _ Used)].
  - destruct carried as [| first rest]; [contradiction |].
    exists first. split; [now left |]. apply filter_In. split; [now left |].
    apply a_row_that_is_not_kept_is_taken. unfold keeps. rewrite Over, Any.
    simpl. rewrite (proj2 (same_is first first) eq_refl). reflexivity.
Qed.

(** What the queue is told of a row that the turn carried
    ([Keeper_heartbeat_loop.settle_turn_batch]). *)
Definition end_of_row x carried (a : Approval) : Rows.terminal :=
  if nothing_left x carried a then Rows.Confirmed else Rows.Left_for_next.

(** The turn that ends with its work looks at the queue at once, so an approval
    that it left does not wait for the periodic tick. Every row was written. *)
Theorem the_next_turn_does_not_wait
    (answered : Route -> bool) (x : Row.E.outcome Meta Route) carried :
  Row.settles answered x -> goes_on x = false -> carried <> [] ->
  Cadence.next_cycle Cadence.Ordinary false
    (Rows.settled (Rows.summarize (map (end_of_row x carried) carried))) =
  Cadence.Inspect_pending.
Proof.
  intros Ends Over Some_row. apply Cadence.consult_queue_iff. split; [| right; split; reflexivity].
  apply Rows.settled_iff. split.
  - rewrite in_map_iff. intros [a [Kept _]]. unfold end_of_row in Kept.
    destruct (nothing_left x carried a); discriminate.
  - destruct (a_turn_that_ends_leaves_fewer_rows answered x carried Ends Over Some_row)
      as [a [Carried Taken]].
    rewrite (recorded_when_it_ends _ _ _ _ Ends) in Taken. apply filter_In in Taken.
    destruct Taken as [_ Taken]. exists Rows.Confirmed. split; [| reflexivity].
    apply in_map_iff. exists a. unfold end_of_row. rewrite Taken. split; [reflexivity | exact Carried].
Qed.

(** A turn that carried one approval and ended with its work takes its row. *)
Theorem a_turn_takes_the_only_row_it_carried
    (answered : Route -> bool) (x : Row.E.outcome Meta Route) a :
  Row.settles answered x -> goes_on x = false ->
  Row.recorded (nothing_left x [a]) answered x [a] = [a].
Proof.
  intros Ends Over.
  destruct (a_turn_that_ends_leaves_fewer_rows answered x [a] Ends Over) as [b [[<- | []] Taken]];
    [discriminate |].
  rewrite (recorded_when_it_ends _ _ _ _ Ends) in *. apply filter_In in Taken.
  destruct Taken as [_ Taken]. simpl. rewrite Taken. reflexivity.
Qed.

(** An approval ends with a turn that did not use it only when the turn used
    none at all, and then only the first one does. *)
Theorem a_turn_lets_only_the_first_go x carried a :
  used a = false -> who a = Keeper_makes -> nothing_left x carried a = true ->
  goes_on x = false /\ existsb used carried = false /\ told_first carried a = true.
Proof.
  intros Unused Own Taken. apply only_the_first_of_none_used_is_let_go.
  fold (keeps x carried a). destruct (keeps x carried a) eqn:Keep; [| reflexivity].
  unfold nothing_left, left_by_the_turn in Taken. rewrite Keep, Own in Taken.
  unfold used in Unused. rewrite Own in Unused.
  destruct (saved (after_a_turn _ _ _ _ _ true)); discriminate.
Qed.

(** A row that a turn leaves although it heard of the approval is still good
    for the call: the Keeper did not make it, and a later turn makes it with the
    same approval. *)
Theorem a_row_that_stays_is_good_for_its_call
    (answered : Route -> bool) (x : Row.E.outcome Meta Route) carried a :
  Row.settles answered x -> In a carried ->
  In a (Row.recorded (nothing_left x carried) answered x carried) \/
  keeps x carried a = true /\ who a = Keeper_makes /\
  forall later how,
    starts (run (who a) no_result (left_by_the_turn x carried a)
      (whole_visit (who a) no_result (left_by_the_turn x carried a) later (Went how))) = 1.
Proof.
  intros Ends Carried. rewrite (recorded_when_it_ends _ _ _ _ Ends), filter_In.
  destruct (keeps x carried a) eqn:Keep.
  - pose proof (only_an_unused_approval_is_kept no_result
      (who a) (history a) (found a) (goes a) (at_rest a)) as Keeps.
    simpl in Keeps. unfold nothing_left, left_by_the_turn, before. rewrite Keep.
    destruct (after_the_turn _ (who a) true).
    + left. split; [exact Carried | reflexivity].
    + contradiction Keeps.
    + right. split; [reflexivity | exact Keeps].
  - left. split; [exact Carried | exact (a_row_that_is_not_kept_is_taken _ _ _ Keep)].
Qed.

(** The rule before this one ended the visit of a call that could not be read
    without a result. Such an approval at the front kept the turn from
    everything behind it, and no turn recorded any of them. *)
Definition ended_before (a : Approval) : bool :=
  match who a with
  | Host_makes (Unreadable _) => match saved (before a) with Spent _ => true | Unspent => false end
  | Host_makes (Readable _) | Keeper_makes => true
  end.

Theorem an_unread_call_kept_every_row_behind_it a rest why
    (answered : Route -> bool) (route : Route) (nothing_left : Approval -> bool) :
  who a = Host_makes (Unreadable why) -> saved (before a) = Unspent -> answered route = false ->
  visited ended_before (a :: rest) = [a] /\
  Row.recorded nothing_left answered (Row.E.Failed (Meta := Meta) route) (a :: rest) = [].
Proof.
  intros W U Silent. unfold Row.recorded. simpl. rewrite Silent.
  unfold ended_before. rewrite W, U. split; reflexivity.
Qed.
End Turn.

(** * A chat request that waited for the approval *)

(** What the end of a run does for the request, once the decision is in the
    history that the run read. [heard]: a model answered. [on]: the run left
    something to go on from, and the request waits for no other approval. *)
Definition end_of_run {result call : Type} (saved : progress result) (who : maker call)
    (heard on : bool) : list Line.event :=
  match after_the_turn saved who (on || negb heard) with
  | Done | Close => [Line.It_settles_the_slot; Line.It_stops_naming]
  | Wait => if on then [Line.It_waits_again] else [Line.It_is_over false]
  end.

(** The approval of a call that the Keeper makes goes where the work goes. A
    request that goes on still names an unused one: no turn takes it, and the
    next run has it. A request that ended before a model read it leaves it to
    the Keeper's next turn. The request is past a used one, and past one that
    a model read and let go. *)
Theorem an_approval_goes_with_its_work {result call : Type} (saved : progress result) heard on evs :
  let s := Line.run_all Line.whose true Line.fresh evs in
  Line.stands s = Line.Goes_on -> Line.received s = None -> Line.came s = true ->
  let ended := Line.run_all Line.whose true s
    (end_of_run (call := call) saved Keeper_makes heard on) in
  match saved with
  | Spent _ => Line.received ended = Some Line.The_request
  | Unspent =>
    if on then
      Line.whose (Some (Line.shown (Line.stands ended))) = Line.Not_yet /\
      Line.stands (Line.step Line.whose true ended Line.It_takes_the_decision) = Line.Goes_on
    else if heard then Line.received ended = Some Line.The_request
    else Line.turn_took
      (Line.run_all Line.whose true ended [Line.An_intake_reads; Line.The_intake_acts]) = true
  end.
Proof.
  intros s Goes None_yet Came.
  pose proof (Line.no_decision_is_lost evs) as Kept. cbv zeta in Kept.
  change (Line.run_all Line.whose true Line.fresh evs) with s in Kept.
  specialize (Kept Came None_yet). rewrite Goes in Kept. clearbody s.
  destruct s as [stands row came received seen turn_took]. simpl in Goes, None_yet, Came, Kept.
  subst. destruct saved, on, heard; try reflexivity; split; reflexivity.
Qed.
