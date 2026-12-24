(** The payout of a Goal, from the person who confirms the Goal to the model
    slots that judge it.

    [Confirmed_goal] follows what is stored of one Goal: its phase and its
    confirmed run in the Goal's files, and its rows in the Candle ledger.
    [Judged_question] follows one question of a payout through the lane that
    answers it. *)

From Stdlib Require Import List Bool.
From Stdlib Require Permutation PeanoNat.
From MascGoalPhase Require GoalPhaseLaws.
From MascRuntimeStanding Require RuntimeStandingLaws.
From MascCandlePayout Require CandlePayoutLaws.
Import ListNotations.
Module P := CandlePayoutLaws.

(** A Goal owes one payout at a time. A run that a person confirms while the
    payout of an earlier one is open gets no row at that moment, and the
    confirmation is over. So the payout worker asks for it again once the
    earlier payout was given up. Candle is on throughout. *)
Module Confirmed_goal.
Module G := GoalPhaseLaws.

Section One_goal.
Context {owed name reason : Type}.
Variable name_of : owed -> name.
Variable same : name -> name -> bool.
(** Whether the ledger holds the Snapshot of a run. *)
Variable snapshot : owed -> bool.
Local Abbreviation rows := (list (P.row owed name reason)).

(** [run]: the run that a person confirmed, as the Goal's proof record keeps
    it. A reopen clears it before it stores the phase. *)
Record goal := { phase : G.phase; run : option owed; ledger : rows }.

(** [Candle_payout.owed_pass], and the row that follows from its answer. *)
Definition ask (there : rows) (it : owed) : rows :=
  if (P.may_owe name_of same there (name_of it) && snapshot it)%bool then there ++ [P.Owed it] else there.

(** The run that completed the Goal. A Goal that was reopened, dropped or
    edited since is not completed by any. *)
Definition completed_by (g : goal) : option owed :=
  match phase g with
  | G.Completed => run g
  | G.Executing | G.Verifying | G.Awaiting_confirmation | G.Dropped | G.Paused _ | G.Blocked _ => None
  end.

(** How a pass of the worker begins ([Candle_payout_owed.record_later_runs]). *)
Definition pass (g : goal) : goal :=
  match P.stands name_of same (ledger g), completed_by g with
  | P.Failed _ _, Some it => {| phase := phase g; run := run g; ledger := ask (ledger g) it |}
  | P.Failed _ _, None | (P.No_obligation | P.Waiting _ | P.Settled), _ => g
  end.

(** What can happen to a Goal. [Confirmed]: the confirmation is stored, its
    step asks for the payout, the phase is stored. [Confirmed_again]: the same
    confirmation comes once more. [Cut_off]: the row or the phase could not be
    stored, so the Goal still waits for its confirmation. [Moved]: any other
    transition, whatever it does to the stored run. [Reopen_cut_off]: the run
    was cleared, and the phase could not be stored. [Edited]: the success
    criterion changed. The rest is the worker's: a payout ends or is given up,
    and a pass begins. *)
Inductive step : goal -> goal -> Prop :=
  | Confirmed : forall g it next,
      G.decide_transition (phase g) G.Confirm_completion = Some (G.Move_to next) ->
      step g {| phase := next; run := Some it; ledger := ask (ledger g) it |}
  | Confirmed_again : forall g it next,
      G.decide_transition (phase g) G.Confirm_completion = Some (G.Already next) -> run g = Some it ->
      step g {| phase := next; run := Some it; ledger := ask (ledger g) it |}
  | Cut_off : forall g it next there,
      G.decide_transition (phase g) G.Confirm_completion = Some (G.Move_to next) ->
      there = ledger g \/ there = ask (ledger g) it ->
      step g {| phase := phase g; run := Some it; ledger := there |}
  | Moved : forall g action next stored,
      action <> G.Confirm_completion ->
      G.decide_transition (phase g) action = Some (G.Move_to next) ->
      step g {| phase := next; run := stored; ledger := ledger g |}
  | Reopen_cut_off : forall g, step g {| phase := phase g; run := None; ledger := ledger g |}
  | Edited : forall g,
      step g {| phase := G.criterion_changed (phase g); run := run g; ledger := ledger g |}
  | Payout_ends : forall g which it,
      P.closes name_of same (ledger g) which = Some it ->
      step g {| phase := phase g; run := run g; ledger := ledger g ++ [P.Ended which] |}
  | Payout_is_given_up : forall g which why it,
      P.closes name_of same (ledger g) which = Some it ->
      step g {| phase := phase g; run := run g; ledger := ledger g ++ [P.Given_up which why] |}
  | A_pass_begins : forall g, step g (pass g).

Inductive reached : goal -> Prop :=
  | New : reached {| phase := G.Executing; run := None; ledger := [] |}
  | And_then : forall g next, reached g -> step g next -> reached next.

Lemma asking_keeps_the_ledger_written :
  forall there it, P.written name_of same there -> P.written name_of same (ask there it).
Proof.
  intros there it W. unfold ask. destruct (P.may_owe name_of same there (name_of it)) eqn:May; [|exact W].
  destruct (snapshot it); [|exact W]. cbn [andb]. exact (P.One_owed _ _ there it W May).
Qed.

Lemma a_pass_keeps_what_is_not_the_ledgers : forall g, phase (pass g) = phase g /\ run (pass g) = run g.
Proof.
  intros g. unfold pass.
  destruct (P.stands name_of same (ledger g)); destruct (completed_by g); split; reflexivity.
Qed.

Lemma the_ledger_after_a_pass :
  forall g, ledger (pass g) = ledger g \/ exists it, ledger (pass g) = ask (ledger g) it.
Proof.
  intros g. unfold pass.
  destruct (P.stands name_of same (ledger g)) as [|open|earlier why|]; destruct (completed_by g) as [it|];
    try (left; reflexivity). right. exists it. reflexivity.
Qed.

Lemma every_reached_ledger_is_written : forall g, reached g -> P.written name_of same (ledger g).
Proof.
  intros g R. induction R as [|g next _ IH S]; [apply P.Nothing_yet|].
  destruct S as [g it next _|g it next _ _|g it next there _ Kept|g action next stored _ _|g|g
    |g which it Closes|g which why it Closes|g]; cbn [ledger].
  - apply asking_keeps_the_ledger_written. exact IH.
  - apply asking_keeps_the_ledger_written. exact IH.
  - destruct Kept as [-> | ->]; [exact IH | apply asking_keeps_the_ledger_written; exact IH].
  - exact IH.
  - exact IH.
  - exact IH.
  - exact (P.One_ended _ _ _ which it IH Closes).
  - exact (P.One_given_up _ _ _ which why it IH Closes).
  - destruct (the_ledger_after_a_pass g) as [-> | [it ->]];
      [exact IH | apply asking_keeps_the_ledger_written; exact IH].
Qed.

(** The worker's own asking leaves the rule as it was: after one payout of the
    Goal ended, nothing is owed or paid any more. *)
Theorem a_goal_is_still_paid_once :
  forall g before which after, reached g -> ledger g = before ++ P.Ended which :: after -> after = [].
Proof.
  intros g before which after R Rows.
  apply (P.nothing_is_owed_or_paid_after_a_payout_ended name_of same before which after).
  rewrite <- Rows. exact (every_reached_ledger_is_written g R).
Qed.

(** Why a confirmed run has no row of its own: the Goal owes or paid another
    one, or this very run was given up. *)
Definition answered_for (there : rows) (it : owed) : Prop :=
  P.stands name_of same there <> P.No_obligation \/ P.failure same (name_of it) there <> None.

Lemma asking_answers :
  forall there it, snapshot it = true -> answered_for (ask there it) it.
Proof.
  intros there it Kept. unfold ask. rewrite Kept, andb_true_r.
  destruct (P.may_owe name_of same there (name_of it)) eqn:May.
  - left. rewrite (P.an_obligation_opens name_of same there it May). discriminate.
  - unfold P.may_owe in May. unfold answered_for.
    destruct (P.stands name_of same there); try (left; discriminate); right;
      destruct (P.failure same (name_of it) there); try discriminate.
Qed.

Lemma one_more_row_answers_as_well :
  forall there one it, answered_for there it ->
    P.written name_of same (there ++ [one]) -> answered_for (there ++ [one]) it.
Proof.
  intros there one it [Stands | Failed] W.
  - left. apply P.the_next_row in W. destruct one as [other|which|which why].
    + rewrite (P.an_obligation_opens name_of same there other W). discriminate.
    + rewrite (P.an_ending_settles name_of same there which). discriminate.
    + destruct W as [open Closes]. unfold P.closes in Closes.
      destruct (P.stands name_of same there) as [|still| |] eqn:Open; try discriminate Closes.
      unfold P.stands in Open |- *. rewrite P.settled_app, P.last_owed_one_more.
      destruct (P.settled there); [discriminate Open|]. cbn [P.settled orb].
      destruct (P.last_owed there); [|discriminate Open].
      destruct (P.failure same (name_of o) (there ++ [P.Given_up which why])); discriminate.
  - right. rewrite P.failure_app. destruct (P.failure same (name_of it) there); [discriminate | congruence].
Qed.

Lemma asking_for_another_answers_as_well :
  forall there one it, answered_for there it -> P.written name_of same there -> answered_for (ask there one) it.
Proof.
  intros there one it Answered W. pose proof (asking_keeps_the_ledger_written there one W) as Next.
  unfold ask in Next |- *. destruct (P.may_owe name_of same there (name_of one) && snapshot one)%bool;
    [apply one_more_row_answers_as_well; assumption | exact Answered].
Qed.

Lemma only_a_completed_goal_has_its_run :
  forall g it, completed_by g = Some it <-> phase g = G.Completed /\ run g = Some it.
Proof.
  intros g it. unfold completed_by. split.
  - intros E. destruct (phase g); try discriminate E. split; [reflexivity | exact E].
  - intros [E Run]. rewrite E. exact Run.
Qed.

(** Only the confirmation of a person completes a Goal, and its step asks. *)
Lemma every_run_that_completed_a_goal_was_asked_about :
  forall g it, reached g -> completed_by g = Some it -> snapshot it = true -> answered_for (ledger g) it.
Proof.
  intros g it R. revert it. induction R as [|g next R IH S]; intros it' By Kept; [discriminate By|].
  pose proof (every_reached_ledger_is_written g R) as W.
  apply only_a_completed_goal_has_its_run in By. destruct By as [Now Run].
  assert (Before : phase g = G.Completed -> run g = Some it' -> answered_for (ledger g) it').
  { intros Phase Stored. apply IH; [|exact Kept]. apply only_a_completed_goal_has_its_run. split; assumption. }
  destruct S as [g it next _|g it next _ _|g it next there Moves _|g action next stored Other Moves|g|g
    |g which it Closes|g which why it Closes|g]; cbn [phase run ledger] in *.
  - injection Run as ->. apply asking_answers. exact Kept.
  - injection Run as ->. apply asking_answers. exact Kept.
  - rewrite Now in Moves. discriminate Moves.
  - exfalso. apply Other. subst next. exact (proj2 (proj1 (G.completed_entry_unique _ _) Moves)).
  - discriminate Run.
  - destruct (phase g) as [| | | | |held|held]; discriminate Now.
  - apply one_more_row_answers_as_well; [exact (Before Now Run) | exact (P.One_ended _ _ _ which it W Closes)].
  - apply one_more_row_answers_as_well; [exact (Before Now Run) | exact (P.One_given_up _ _ _ which why it W Closes)].
  - destruct (a_pass_keeps_what_is_not_the_ledgers g) as [Phase Stored]. rewrite Phase in Now. rewrite Stored in Run.
    destruct (the_ledger_after_a_pass g) as [-> | [one ->]];
      [exact (Before Now Run) | apply asking_for_another_answers_as_well; [exact (Before Now Run) | exact W]].
Qed.

(** No confirmed Goal is left without its payout. Once a pass has begun, the
    payout of a completed Goal has ended, or one is open, or the ledger says
    why the very run that completed the Goal is not paid. That an earlier run
    was given up is no such reason. A Goal whose reopening was cut off has no
    such run any more, though its phase still says Completed. *)
Theorem a_completed_goal_has_its_payout :
  forall g it, reached g -> completed_by g = Some it -> snapshot it = true ->
    let there := ledger (pass g) in
    P.stands name_of same there = P.Settled
    \/ (exists open, P.stands name_of same there = P.Waiting open)
    \/ (exists why, P.failure same (name_of it) there = Some why).
Proof.
  intros g it R By Kept there.
  pose proof (every_run_that_completed_a_goal_was_asked_about g it R By Kept) as Answered. subst there.
  unfold pass. rewrite By. destruct (P.stands name_of same (ledger g)) as [|open|earlier why|] eqn:Stands.
  - right. right. destruct Answered as [Never | Failed]; [now rewrite Stands in Never|].
    destruct (P.failure same (name_of it) (ledger g)) as [why|]; [exists why; reflexivity | congruence].
  - right. left. exists open. exact Stands.
  - cbn [ledger]. unfold ask. rewrite Kept, andb_true_r.
    destruct (P.may_owe name_of same (ledger g) (name_of it)) eqn:May.
    + right. left. exists it. exact (P.an_obligation_opens name_of same (ledger g) it May).
    + right. right. unfold P.may_owe in May. rewrite Stands in May.
      destruct (P.failure same (name_of it) (ledger g)) as [why'|]; [exists why'; reflexivity | discriminate May].
  - left. exact Stands.
Qed.

(** A run is named by its two IDs, and [same] compares both
    ([Candle_payout.same_run]). *)
Hypothesis Names : forall a b, same a b = true <-> a = b.

(** The run that a person confirmed last owes one as soon as the earlier one
    was given up, and the next pass begins. *)
Theorem the_run_confirmed_last_is_owed_when_the_earlier_one_is_given_up :
  forall g it which why earlier,
    completed_by g = Some it -> snapshot it = true ->
    P.closes name_of same (ledger g) which = Some earlier ->
    name_of it <> which -> P.failure same (name_of it) (ledger g) = None ->
    P.stands name_of same
      (ledger (pass {| phase := phase g; run := run g; ledger := ledger g ++ [P.Given_up which why] |}))
    = P.Waiting it.
Proof.
  intros g it which why earlier By Kept Closes Other Fresh.
  destruct (P.what_a_row_closes name_of same Names _ _ _ Closes) as [Open Named].
  assert (Stands : P.stands name_of same (ledger g ++ [P.Given_up which why]) = P.Failed earlier why)
    by (rewrite <- Named; exact (P.a_payout_that_is_given_up_fails_with_its_reason name_of same Names _ _ why Open)).
  assert (May : P.may_owe name_of same (ledger g ++ [P.Given_up which why]) (name_of it) = true).
  { unfold P.may_owe. rewrite Stands, P.failure_app, Fresh. cbn [P.failure].
    destruct (same which (name_of it)) eqn:Same; [|reflexivity].
    exfalso. apply Other. symmetry. apply Names. exact Same. }
  unfold pass, completed_by in *. cbn [phase run ledger] in *. rewrite Stands, By. cbn [ledger].
  unfold ask. rewrite May, Kept. exact (P.an_obligation_opens name_of same _ it May).
Qed.
End One_goal.

(** Run 1 is confirmed and its payout stays open. The Goal is reopened, run 2
    passes and is confirmed, and then every model slot refuses run 1. *)
Example the_second_run_is_owed_after_the_first_was_refused :
  let at_ phase run ledger := {| phase := phase; run := run; ledger := ledger |} in
  let every_run (_ : nat) := true in
  let refused := at_ G.Completed (Some 2) [P.Owed 1; P.Given_up 1 7] in
  let named (it : nat) := it in
  reached named Nat.eqb every_run refused
  /\ P.stands named Nat.eqb (ledger refused) = P.Failed 1 7
  /\ ledger (pass named Nat.eqb every_run refused) = [P.Owed 1; P.Given_up 1 7; P.Owed 2].
Proof.
  cbv zeta. split; [|split; reflexivity].
  pose proof (New (reason := nat) (fun it : nat => it) Nat.eqb (fun _ => true)) as R.
  eapply And_then in R; [|eapply Moved with (action := G.Request_complete) (stored := None); [discriminate|reflexivity]].
  eapply And_then in R; [|eapply Moved with (action := G.Record_proof_proven) (stored := None); [discriminate|reflexivity]].
  eapply And_then in R; [|eapply Confirmed with (it := 1); reflexivity].
  eapply And_then in R; [|eapply Moved with (action := G.Reopen) (stored := None); [discriminate|reflexivity]].
  eapply And_then in R; [|eapply Moved with (action := G.Request_complete) (stored := None); [discriminate|reflexivity]].
  eapply And_then in R; [|eapply Moved with (action := G.Record_proof_proven) (stored := None); [discriminate|reflexivity]].
  eapply And_then in R; [|eapply Confirmed with (it := 2); reflexivity].
  eapply And_then in R; [|eapply Payout_is_given_up with (which := 1) (why := 7); reflexivity].
  exact R.
Qed.
End Confirmed_goal.

(** A question goes to the model slots of a lane one after another. The host
    makes one ending of what they left behind ([Server_lane_addon_exact.ending]),
    and the appraiser reads the walk's receipt when that ending says that the
    input was refused ([Server_candle_appraiser.look_at]). *)
Module Judged_question.
Module W := RuntimeStandingLaws.Walk.

Section Lane.
Context {Slot T Value Failure Reason Said answer refusal loss delay : Type}.
Variable same : Slot -> Slot -> bool.
(** What a slot leaves behind that was not called, and what a failed one does.
    [later]: the same input may still pass there. [refused]: the slot refused
    the input itself. *)
Variable uncalled : Said.
Variable said : Failure -> list Said.
Variables later refused : Said -> bool.
(** The same failure as the receipt tells it ([step_input_answer], then
    [slot_ending]). *)
Variable told : Failure -> P.slot.

Local Abbreviation entry := (W.entry (Slot := Slot) (T := T) (Failure := Failure)).

Definition told_of (e : entry) : P.slot :=
  match e with
  | W.Held _ _ | W.Seats_full _ => P.Failed_otherwise
  | W.Failed _ failure => told failure
  end.

(** How the question stands after an exhausted walk. *)
Definition question_after (passed : list entry)
    (waits : delay) (why : refusal) (how useless : loss) : P.kept answer refusal loss delay :=
  let left_behind := flat_map (W.leaves uncalled said) passed in
  if W.stays_open later left_behind then P.Unanswered waits
  else if existsb refused left_behind then P.without_an_answer (map told_of passed) why how
  else P.Lost useless.

(** A question is closed as refused, and its payout given up, only after the
    walk came to every slot of the lane and each of them refused the input.
    None of them was held, busy, or failed in a way that may pass. *)
Theorem a_question_is_closed_only_when_every_slot_refused_it :
  forall slots passed waits why how useless reason,
    W.told_apart same slots -> W.walk (Value := Value) (Reason := Reason) same slots [] (W.Exhausted passed) ->
    later uncalled = true ->
    question_after passed waits why how useless = P.Refused reason ->
    forall s, In s slots ->
      exists failure, In (W.Failed s failure) passed /\ told failure = P.Refused_it
        /\ forall one, In one (said failure) -> later one = false.
Proof.
  intros slots passed waits why how useless reason Apart Walked Waits Closed s There.
  unfold question_after in Closed.
  destruct (W.stays_open later (flat_map (W.leaves uncalled said) passed)) eqn:Ends; [discriminate Closed|].
  destruct (W.ended_request_leaves_no_slot_to_wait_for same uncalled said later slots passed s
    Apart Walked Waits Ends There) as [failure [Called Over]].
  exists failure. split; [exact Called|]. split; [|exact Over].
  destruct (existsb refused (flat_map (W.leaves uncalled said) passed)); [|discriminate Closed].
  unfold P.without_an_answer in Closed. destruct (forallb _ (map told_of passed)) eqn:Every; [|discriminate Closed].
  rewrite forallb_forall in Every. specialize (Every (told failure) (in_map told_of passed (W.Failed s failure) Called)).
  destruct (told failure); [reflexivity | discriminate Every].
Qed.

(** One slot that was not called is enough to keep the question open, whatever
    the others did with it. *)
Theorem a_slot_that_was_not_called_keeps_the_question_open :
  forall passed waits why how useless s until,
    later uncalled = true -> In (W.Held s until) passed \/ In (W.Seats_full s) passed ->
    question_after passed waits why how useless = P.Unanswered waits.
Proof.
  intros passed waits why how useless s until Waits Uncalled. unfold question_after.
  assert (Left : In uncalled (flat_map (W.leaves uncalled said) passed))
    by (apply in_flat_map; destruct Uncalled as [Held | Full]; eexists; (split; [eassumption | left; reflexivity])).
  assert (Open : W.stays_open later (flat_map (W.leaves uncalled said) passed) = true).
  { unfold W.stays_open. destruct (flat_map (W.leaves uncalled said) passed) as [|one more]; [destruct Left|].
    apply existsb_exists. exists uncalled. split; assumption. }
  rewrite Open. reflexivity.
Qed.
End Lane.

(** Slots 0 and 1 refuse the input, so the question is closed. When the
    provider of slot 1 holds it, the question stays open. An ending made of the
    called slots alone would close that question too. *)
Example a_held_slot_is_waited_for :
  let after := question_after (Slot := nat) (T := nat) (answer := nat) (refusal := nat) (loss := nat) (delay := nat)
    true (fun may_pass : bool => [may_pass]) (fun may_pass => may_pass) negb
    (fun may_pass => if may_pass then P.Failed_otherwise else P.Refused_it) in
  let refuses slot := W.Failed slot false in
  W.told_apart Nat.eqb [0; 1]
  /\ W.walk (Value := nat) (Reason := nat) Nat.eqb [0; 1] [] (W.Exhausted [refuses 0; refuses 1])
  /\ after [refuses 0; refuses 1] 5 6 7 8 = P.Refused 6
  /\ after [refuses 0; W.Held 1 9] 5 6 7 8 = P.Unanswered 5
  /\ after [refuses 0] 5 6 7 8 = P.Refused 6.
Proof.
  cbv zeta. split; [|split; [|repeat split]].
  - split; [repeat constructor; simpl; intuition discriminate|]. intros a b _ _. apply PeanoNat.Nat.eqb_eq.
  - eapply (W.walk_goes_on Nat.eqb [0; 1] [] [0; 1] [] [] 0 [] (W.Advance false));
      [apply Permutation.Permutation_refl | exists [], [1]; auto | reflexivity |].
    eapply (W.walk_goes_on Nat.eqb [1] _ [1] [] [] 1 [] (W.Advance false));
      [apply Permutation.Permutation_refl | exists [], []; auto | reflexivity |].
    exact (W.walk_exhausted Nat.eqb [] [W.Failed 0 false; W.Failed 1 false] [] [] [] (Permutation.Permutation_refl _) eq_refl).
Qed.
End Judged_question.
