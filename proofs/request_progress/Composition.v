(** A judgment, and the Task or the Goal it is about.

    [RequestProgressLaws] follows one record. Here the Task and the Goal stand
    beside it, with everybody else who changes them.

    - One judgment changes its Task or its Goal at most once.
    - A look closes the judgment or leaves it owed ([shown]). A judgment that
      is closed too early is lost: its Task waits, and nobody brings the
      verdict. A Task or a Goal never waits again for a judgment that a look
      closed.
    - A verdict that was taken is seen as made, until somebody changes the
      Task or the Goal after it.

    A Task or a Goal that is deleted is outside, because nobody looks at it,
    and so is a store that is put back from an older file.

    What the product has to keep for a Task:
    - [Workspace.commit_verdict_r] decides under the backlog lock, on the Task
      that it read there, with [decide_verdict]. The same write says which
      submission a rejection is about.
    - A submission gets a verification id that no other one had.
    - [Completion_authority_agent.observe_original_change] answers with the
      kept start exactly when the Task has the whole status that was reviewed.
      A new title or priority is no change here.

    What it has to keep for a Goal:
    - [Goal_store.transact_goal] holds the Goal from its look to its writes. The
      proof is written before the phase, and a stop can come between the two.
    - A request gets an id that no other one had, and so does an edited
      criterion, also when its words are the earlier ones again.
    - Reopening a Goal forgets the request.
    - [Goal_verifier_host.commit_proof] answers with the kept start when the
      Goal waits for this proof, suspended or not. It keeps the start at the
      first call. A Goal that had left the review by then is at no start, and
      does not wait. *)

From Stdlib Require Import List Bool.
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascGoalPhase Require GoalPhaseLaws.
From MascRequestProgress Require Import RequestProgressLaws.
Import ListNotations.
Module T := TaskLifecycleLaws.
Module G := GoalPhaseLaws.

(** ---- The answer of a look ---- *)

Inductive finding (J : Type) :=
  | At_the_start
  | At_the_end
  | Elsewhere (v : J).
Arguments At_the_start {J}. Arguments At_the_end {J}. Arguments Elsewhere {J}.

Definition told {J} (c : edit J) (f : finding J) : J :=
  match f with
  | At_the_start => c.(before)
  | At_the_end => c.(after)
  | Elsewhere v => v
  end.

(** The host's three answers have different fields, so no two of them are the
    same JSON. *)
Definition told_apart {J} (same : J -> J -> bool) (c : edit J) (f : finding J) : Prop :=
  same c.(before) c.(before) = true /\ same c.(after) c.(after) = true /\
  same c.(before) c.(after) = false /\
  match f with
  | At_the_start | At_the_end => True
  | Elsewhere v => same v c.(before) = false /\ same v c.(after) = false
  end.

Lemma a_look_says_what_it_found {J} (same : J -> J -> bool) c f :
  told_apart same c f ->
  shown same c (told c f) =
  match f with
  | At_the_start => Still_before c.(before)
  | At_the_end => Over (Made c.(after))
  | Elsewhere v => Over (Overtaken v)
  end.
Proof.
  unfold shown. destruct f as [| | v]; simpl; intros (B & A & D & E).
  - rewrite D, B. reflexivity.
  - rewrite A. reflexivity.
  - destruct E as [Eb Ea]. rewrite Ea, Eb. reflexivity.
Qed.

(** ---- The Task ---- *)

Section Task.
Context {actor task_id stamp verification text : Type}.
Variable same_id : verification -> verification -> bool.
Hypothesis same_id_is_equality : forall a b, same_id a b = true -> a = b.

(** The submission that the judgment is about. *)
Variable mine : verification.

Local Abbreviation state := (T.status actor stamp verification text).

Definition waits_for_this_verdict (s : state) : Prop :=
  exists who since submitted, s = T.AwaitingVerification who since submitted mine.

(** The host's call. *)
Inductive our_verdict : state -> state -> Prop :=
  | Our_verdict named v (tid : task_id) now notes s out :
    T.decide_verdict actor task_id stamp verification text named same_id v tid mine s now notes = T.Ok_out out ->
    our_verdict s (T.new_status (T.vd_decision out)).

(** Everything else that changes a Task: what its worker does, or the host for
    a worker that is gone, what the operator cancels, and what a person decides
    about any submission. *)
Inductive somebody_else : state -> state -> Prop :=
  | A_worker fresh same_agent who (tid : task_id) act now reason s d :
    fresh tt <> mine ->
    T.decide actor task_id stamp verification text fresh same_agent who tid s act now reason = T.Ok_out d ->
    somebody_else s (T.new_status d)
  | The_operator who now reason s (d : T.decision actor task_id stamp verification text) :
    T.decide_operator_cancel actor task_id stamp verification text who s now reason = T.Ok_out d ->
    somebody_else s (T.new_status d)
  | A_person named v (tid : task_id) any now notes s out :
    T.decide_verdict actor task_id stamp verification text named same_id v tid any s now notes = T.Ok_out out ->
    somebody_else s (T.new_status (T.vd_decision out)).

Lemma a_verdict_ends_its_submission named v (tid : task_id) any s now notes out :
  T.decide_verdict actor task_id stamp verification text named same_id v tid any s now notes = T.Ok_out out ->
  (exists who since submitted, s = T.AwaitingVerification who since submitted any) /\
  ~ waits_for_this_verdict (T.new_status (T.vd_decision out)).
Proof.
  intros H. destruct s as [| a t | a t | a t sub id | a t n | a t r]; simpl in H; try discriminate H.
  destruct (same_id any id) eqn:E; [| discriminate H]. apply same_id_is_equality in E. subst id.
  split; [exists a, t, sub; reflexivity |].
  destruct v as [| said]; [| destruct said; [| discriminate H]];
    destruct named; try discriminate H; injection H as <-; simpl;
    intros (who & since & submitted & Q); discriminate Q.
Qed.

Lemma our_verdict_ends_the_wait s s' :
  our_verdict s s' -> waits_for_this_verdict s /\ ~ waits_for_this_verdict s'.
Proof.
  intros H. destruct H as [named v tid now notes s out H].
  exact (a_verdict_ends_its_submission _ _ _ _ _ _ _ _ H).
Qed.

Lemma nobody_else_makes_it_wait s s' : somebody_else s s' -> ~ waits_for_this_verdict s'.
Proof.
  intros H Hw.
  destruct H as [fresh same_agent who tid act now reason s d Hf H
                | who now reason s d H | named v tid any now notes s out H].
  - destruct Hw as (a & t & sub & Q).
    destruct act, s; simpl in H; try discriminate H;
      repeat match type of H with
      | context [if ?b then _ else _] => destruct b; try discriminate H
      end;
      injection H as <-; simpl in Q; try discriminate Q;
      injection Q as _ _ _ Q; exact (Hf Q).
  - destruct Hw as (a & t & sub & Q).
    destruct s; simpl in H; try discriminate H; injection H as <-; simpl in Q; discriminate Q.
  - exact (proj2 (a_verdict_ends_its_submission _ _ _ _ _ _ _ _ H) Hw).
Qed.

(** One judgment changes its Task at most once, whatever stops the host
    between the call and the record, and whoever else changes the Task. *)
Theorem a_task_takes_a_judgment_at_most_once s n s' :
  life state our_verdict somebody_else s n s' -> n <= 1.
Proof.
  apply (a_change_is_made_at_most_once state waits_for_this_verdict our_verdict somebody_else).
  - intros d d' H. exact (proj1 (our_verdict_ends_the_wait _ _ H)).
  - intros d d' H. exact (proj2 (our_verdict_ends_the_wait _ _ H)).
  - intros d d' H Hw. destruct (nobody_else_makes_it_wait _ _ H Hw).
Qed.

Lemma a_waiting_task_was_not_touched s n s' :
  life state our_verdict somebody_else s n s' -> waits_for_this_verdict s' -> s' = s.
Proof.
  induction 1 as [d | d d1 n d2 Ho _ IH | d d1 n d2 Ht _ IH]; intros Hw; [reflexivity | |];
    specialize (IH Hw); subst d2; exfalso.
  - exact (proj2 (our_verdict_ends_the_wait _ _ Ho) Hw).
  - exact (nobody_else_makes_it_wait _ _ Ht Hw).
Qed.

(** What the review saw, and what the judgment says. *)
Variables (worker : actor) (since submitted : stamp) (said : T.verdict_input) (notes : option text).
Definition reviewed : state := T.AwaitingVerification worker since submitted mine.

Variable is_reviewed : state -> bool.
Hypothesis is_reviewed_exactly : forall s, is_reviewed s = true <-> s = reviewed.

Variable same_actor : actor -> actor -> bool.
Variable same_stamp : stamp -> stamp -> bool.
Variable same_notes : option text -> option text -> bool.
Hypothesis an_actor_is_itself : forall a, same_actor a a = true.
Hypothesis a_stamp_is_itself : forall t, same_stamp t t = true.
Hypothesis notes_are_themselves : forall n, same_notes n n = true.

(** Whether the Task stands where the judgment leads. [linked]: the rejection
    that the backlog holds for the Task is the one of this submission. *)
Definition as_judged (linked : bool) (s : state) : bool :=
  match said, s with
  | T.Verdict_approved, T.Done who _ its => same_actor who worker && same_notes its notes
  | T.Verdict_rejected _, T.InProgress who at_time =>
    same_actor who worker && same_stamp at_time since && linked
  | T.Verdict_approved, (T.Todo | T.Claimed _ _ | T.InProgress _ _ | T.AwaitingVerification _ _ _ _ | T.Cancelled _ _ _)
  | T.Verdict_rejected _, (T.Todo | T.Claimed _ _ | T.AwaitingVerification _ _ _ _ | T.Done _ _ _ | T.Cancelled _ _ _) => false
  end.

Context {J : Type}.
Variable same : J -> J -> bool.
Variable c : edit J.
Variable what_it_is : state -> J.

Definition task_found (linked : bool) (s : state) : finding J :=
  if is_reviewed s then At_the_start
  else if as_judged linked s then At_the_end
  else Elsewhere (what_it_is s).
Hypothesis answers_differ : forall linked s, told_apart same c (task_found linked s).

(** What a look closes is not waited for: neither now nor after anything that
    can still happen to the Task. *)
Theorem a_closed_judgment_is_not_awaited_by_its_task n s linked o m s' :
  life state our_verdict somebody_else reviewed n s ->
  shown same c (told c (task_found linked s)) = Over o ->
  life state our_verdict somebody_else s m s' ->
  ~ waits_for_this_verdict s'.
Proof.
  intros Before Closed After Hw.
  pose proof (a_waiting_task_was_not_touched _ _ _ After Hw) as E. subst s'.
  pose proof (a_waiting_task_was_not_touched _ _ _ Before Hw) as E.
  rewrite (a_look_says_what_it_found same c _ (answers_differ linked s)) in Closed.
  unfold task_found in Closed. rewrite (proj2 (is_reviewed_exactly s) E) in Closed.
  discriminate Closed.
Qed.

(** A verdict that the Task took is seen as made, until somebody changes the
    Task after it. *)
Theorem a_taken_verdict_is_seen_at_its_task n s named (tid : task_id) now out :
  life state our_verdict somebody_else reviewed n s ->
  T.decide_verdict actor task_id stamp verification text named same_id said tid mine s now notes = T.Ok_out out ->
  shown same c (told c (task_found true (T.new_status (T.vd_decision out)))) = Over (Made c.(after)).
Proof.
  intros Before H.
  rewrite (a_look_says_what_it_found same c _ (answers_differ true _)).
  destruct (a_verdict_ends_its_submission _ _ _ _ _ _ _ _ H) as [Hw Hn].
  pose proof (a_waiting_task_was_not_touched _ _ _ Before Hw) as E. subst s.
  unfold task_found. destruct (is_reviewed (T.new_status (T.vd_decision out))) eqn:R.
  - exfalso. apply Hn. apply is_reviewed_exactly in R. rewrite R.
    exists worker, since, submitted. reflexivity.
  - unfold reviewed in H. simpl in H. destruct (same_id mine mine); [| discriminate H].
    unfold as_judged. destruct said as [| reason]; [| destruct reason; [| discriminate H]];
      destruct named; try discriminate H; injection H as <-; simpl.
    + rewrite an_actor_is_itself, notes_are_themselves. reflexivity.
    + rewrite an_actor_is_itself, a_stamp_is_itself. reflexivity.
Qed.
End Task.

(** ---- The Goal ---- *)

Section Goal.
Context {request revision verdict : Type}.

(** What is kept beside the Goal. [Answered] also stands for a proof that a
    person confirmed. *)
Inductive proof :=
  | Nothing_asked
  | Asked (which : request) (about : revision)
  | Answered (what : verdict).

Record goal := A_goal { its_phase : G.phase; criterion : revision; its_proof : proof }.

(** The request that was reviewed and the criterion that it is about. *)
Variables (mine : request) (about : revision).

(** A Goal that is paused or blocked under review waits for the same proof. *)
Definition under_review (p : G.phase) : bool :=
  match p with
  | G.Verifying | G.Paused G.Resume_verifying | G.Blocked G.Resume_verifying => true
  | G.Executing | G.Awaiting_confirmation | G.Completed | G.Dropped
  | G.Paused (G.Resume_executing | G.Resume_awaiting_confirmation)
  | G.Blocked (G.Resume_executing | G.Resume_awaiting_confirmation) => false
  end.

Definition waits_for_this_proof (g : goal) : Prop :=
  under_review g.(its_phase) = true /\ g.(criterion) = about /\ g.(its_proof) = Asked mine about.

(** The judgment, and whether it proves the Goal. *)
Variables (said : verdict) (proven : bool).
Definition recording : G.action := if proven then G.Record_proof_proven else G.Record_proof_refuted.

(** The host's call. A stop between its two writes leaves the phase, and so
    does a Goal that is suspended. *)
Inductive our_proof : goal -> goal -> Prop :=
  | Taken_under_review g p q :
    g.(criterion) = about -> g.(its_proof) = Asked mine about ->
    G.decide_transition g.(its_phase) recording = Some (G.Move_to p) ->
    q = p \/ q = g.(its_phase) ->
    our_proof g (A_goal q g.(criterion) (Answered said))
  | Taken_while_suspended g :
    g.(criterion) = about -> g.(its_proof) = Asked mine about ->
    g.(its_phase) = G.Paused G.Resume_verifying \/ g.(its_phase) = G.Blocked G.Resume_verifying ->
    our_proof g (A_goal g.(its_phase) g.(criterion) (Answered said)).

(** The actions that write the phase and leave the proof. A proof that was
    recorded and did not move its Goal yet moves it later. *)
Definition leaves_the_proof (a : G.action) (kept_proof : proof) : bool :=
  match a with
  | G.Drop | G.Pause | G.Resume | G.Block | G.Unblock | G.Confirm_completion => true
  | G.Record_proof_proven | G.Record_proof_refuted =>
    match kept_proof with Answered _ => true | Nothing_asked | Asked _ _ => false end
  | G.Request_complete | G.Reopen => false
  end.

(** Everything else that changes a Goal that stays, or its proof. *)
Inductive others_change : goal -> goal -> Prop :=
  | Moved g a p :
    leaves_the_proof a g.(its_proof) = true ->
    G.decide_transition g.(its_phase) a = Some (G.Move_to p) ->
    others_change g (A_goal p g.(criterion) g.(its_proof))
  | Reopened g p q :
    G.decide_transition g.(its_phase) G.Reopen = Some (G.Move_to p) ->
    q = p \/ q = g.(its_phase) ->
    others_change g (A_goal q g.(criterion) Nothing_asked)
  | Asked_anew g which p q :
    which <> mine ->
    G.decide_transition g.(its_phase) G.Request_complete = Some (G.Move_to p) ->
    q = p \/ q = g.(its_phase) ->
    others_change g (A_goal q g.(criterion) (Asked which g.(criterion)))
  | Asked_the_same g which p :
    g.(its_proof) = Asked which g.(criterion) ->
    G.decide_transition g.(its_phase) G.Request_complete = Some (G.Move_to p) ->
    others_change g (A_goal p g.(criterion) g.(its_proof))
  | Edited g now :
    now <> about ->
    others_change g (A_goal (G.criterion_changed g.(its_phase)) now g.(its_proof))
  | Answered_by_another g what p :
    others_change g (A_goal p g.(criterion) (Answered what)).

(** A Goal that left the review: it was dropped, its criterion was edited, or
    its proof is no longer this open request. Only a reopening leaves
    [Dropped], and that forgets the request. *)
Definition left_the_review (g : goal) : Prop :=
  g.(its_phase) = G.Dropped \/ g.(criterion) <> about \/ g.(its_proof) <> Asked mine about.

Lemma what_left_does_not_wait g : left_the_review g -> ~ waits_for_this_proof g.
Proof.
  intros L (U & C & P). destruct L as [D | [D | D]].
  - rewrite D in U. discriminate U.
  - exact (D C).
  - exact (D P).
Qed.

Lemma what_left_stays_away g g' : left_the_review g -> others_change g g' -> left_the_review g'.
Proof.
  intros L H. destruct H as [g a p K D | g p q D Q | g which p q Hm D Q | g which p K D | g now N | g what p];
    unfold left_the_review; simpl.
  - destruct L as [E | L]; [| right; exact L]. rewrite E in D. destruct a; discriminate.
  - right. right. discriminate.
  - right. right. intros E. injection E as E _. exact (Hm E).
  - destruct L as [E | L]; [rewrite E in D; discriminate D | right; exact L].
  - right. left. exact N.
  - right. right. discriminate.
Qed.

Lemma a_review_goes_on_or_is_left g g' :
  waits_for_this_proof g -> others_change g g' -> waits_for_this_proof g' \/ left_the_review g'.
Proof.
  intros (U & C & P) H.
  destruct H as [g a p K D | g p q D Q | g which p q Hm D Q | g which p K D | g now N | g what p];
    unfold waits_for_this_proof, left_the_review; simpl.
  - rewrite P in K.
    destruct (its_phase g) as [| | | | | r | r]; try discriminate U; try (destruct r; try discriminate U);
      destruct a; simpl in K, D; try discriminate K; try discriminate D; injection D as <-;
      solve [left; repeat split; assumption | right; left; reflexivity].
  - right. right. right. discriminate.
  - right. right. right. intros E. injection E as E _. exact (Hm E).
  - exfalso. destruct (its_phase g) as [| | | | | r | r]; try discriminate U; discriminate D.
  - right. right. left. exact N.
  - right. right. right. discriminate.
Qed.

Lemma our_proof_ends_the_wait g g' :
  our_proof g g' -> waits_for_this_proof g /\ left_the_review g'.
Proof.
  intros H. destruct H as [g p q C P D Q | g C P S].
  - split; [| right; right; discriminate]. split; [| split; assumption].
    unfold recording in D. destruct (its_phase g) as [| | | | | r | r], proven; simpl in D;
      discriminate D || reflexivity.
  - split; [| right; right; discriminate]. split; [| split; assumption].
    destruct S as [S | S]; rewrite S; reflexivity.
Qed.

Lemma what_left_never_returns g n g' :
  life goal our_proof others_change g n g' -> left_the_review g -> n = 0 /\ left_the_review g'.
Proof.
  induction 1 as [d | d d1 n d2 H _ IH | d d1 n d2 H _ IH]; intros L.
  - split; [reflexivity | exact L].
  - destruct (what_left_does_not_wait _ L (proj1 (our_proof_ends_the_wait _ _ H))).
  - exact (IH (what_left_stays_away _ _ L H)).
Qed.

Lemma a_review_ends_once g n g' :
  life goal our_proof others_change g n g' -> waits_for_this_proof g ->
  n <= 1 /\ (waits_for_this_proof g' \/ left_the_review g').
Proof.
  induction 1 as [d | d d1 n d2 H After IH | d d1 n d2 H After IH]; intros W.
  - split; [exact (le_S _ _ (le_n 0)) | left; exact W].
  - destruct (what_left_never_returns _ _ _ After (proj2 (our_proof_ends_the_wait _ _ H))) as [-> L].
    split; [exact (le_n 1) | right; exact L].
  - destruct (a_review_goes_on_or_is_left _ _ W H) as [W1 | L]; [exact (IH W1) |].
    destruct (what_left_never_returns _ _ _ After L) as [-> L2].
    split; [exact (le_S _ _ (le_n 0)) | right; exact L2].
Qed.

(** One judgment changes its Goal at most once. *)
Theorem a_goal_takes_a_judgment_at_most_once g n g' :
  waits_for_this_proof g -> life goal our_proof others_change g n g' -> n <= 1.
Proof. intros W H. exact (proj1 (a_review_ends_once _ _ _ H W)). Qed.

(** The phases in which the look takes a proof for told. One that is stored
    beside a Goal that still says [Verifying] moves that Goal first. *)
Definition shows_the_proof (p : G.phase) : bool :=
  match p with
  | G.Verifying | G.Paused G.Resume_verifying | G.Blocked G.Resume_verifying => true
  | G.Awaiting_confirmation | G.Completed
  | G.Paused G.Resume_awaiting_confirmation | G.Blocked G.Resume_awaiting_confirmation => proven
  | G.Executing | G.Paused G.Resume_executing | G.Blocked G.Resume_executing => negb proven
  | G.Dropped => false
  end.

Variables is_answered is_waiting : goal -> bool.
Hypothesis is_answered_exactly :
  forall g, is_answered g = true <-> g.(criterion) = about /\ g.(its_proof) = Answered said.

Context {J : Type}.
Variable same : J -> J -> bool.
Variable c : edit J.
Variable what_it_is : goal -> J.

Definition goal_found (g : goal) : finding J :=
  if is_answered g then if shows_the_proof g.(its_phase) then At_the_end else Elsewhere (what_it_is g)
  else if is_waiting g then At_the_start
  else Elsewhere (what_it_is g).
Hypothesis answers_differ : forall g, told_apart same c (goal_found g).

(** What a look closes is not waited for: neither now nor after anything that
    can still happen to the Goal. *)
Theorem a_closed_judgment_is_not_awaited_by_its_goal g0 n g o m g' :
  waits_for_this_proof g0 -> life goal our_proof others_change g0 n g ->
  (waits_for_this_proof g -> is_waiting g = true) ->
  shown same c (told c (goal_found g)) = Over o ->
  life goal our_proof others_change g m g' ->
  ~ waits_for_this_proof g'.
Proof.
  intros W Before Known Closed After.
  apply what_left_does_not_wait. refine (proj2 (what_left_never_returns _ _ _ After _)).
  destruct (proj2 (a_review_ends_once _ _ _ Before W)) as [Wg | L]; [exfalso | exact L].
  rewrite (a_look_says_what_it_found same c _ (answers_differ g)) in Closed.
  unfold goal_found in Closed. destruct (is_answered g) eqn:E.
  - apply is_answered_exactly in E. destruct E as [_ E]. destruct Wg as (_ & _ & P). congruence.
  - rewrite (Known Wg) in Closed. discriminate Closed.
Qed.

(** A proof that the Goal took is seen as made, until somebody changes the Goal
    after it. *)
Theorem a_taken_proof_is_seen_at_its_goal g g' :
  our_proof g g' -> shown same c (told c (goal_found g')) = Over (Made c.(after)).
Proof.
  intros H. rewrite (a_look_says_what_it_found same c _ (answers_differ g')).
  assert (A : is_answered g' = true).
  { apply is_answered_exactly. destruct H as [g p q C _ _ _ | g C _ _];
      (split; [exact C | reflexivity]). }
  unfold goal_found, shows_the_proof. rewrite A.
  destruct H as [g p q C P D Q | g C P S]; simpl.
  - unfold recording in D. destruct Q as [-> | ->];
      destruct (its_phase g) as [| | | | | r | r], proven; simpl in D;
      try discriminate D; try (injection D as <-); reflexivity.
  - destruct S as [S | S]; rewrite S; reflexivity.
Qed.
End Goal.

(** A look that knows only [Verifying] would close the judgment of a paused
    Goal, and the resumed Goal waits for that judgment again. *)
Example a_goal_leaves_the_review_and_comes_back :
  let reviewed := A_goal (verdict := unit) G.Verifying 7 (Asked 1 7) in
  let paused := A_goal (verdict := unit) (G.Paused G.Resume_verifying) 7 (Asked 1 7) in
  others_change 1 7 reviewed paused /\ waits_for_this_proof 1 7 paused /\ others_change 1 7 paused reviewed.
Proof.
  split; [| split].
  - apply (Moved 1 7 (A_goal G.Verifying 7 (Asked 1 7)) G.Pause); reflexivity.
  - repeat split.
  - apply (Moved 1 7 (A_goal (G.Paused G.Resume_verifying) 7 (Asked 1 7)) G.Resume); reflexivity.
Qed.
