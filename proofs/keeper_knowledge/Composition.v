(** The source of a Keeper's knowledge is read at recall time. These
    handoffs assume the host read the named Task or Goal successfully
    and uses its committed state. An absent row and a failed read are
    distinct cases outside these transitions. *)
From Stdlib Require Import Bool List Arith.
From MascGoalPhase Require GoalPhaseLaws.
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascKeeperKnowledge Require KeeperKnowledgeLaws.
Module G := GoalPhaseLaws.
Module T := TaskLifecycleLaws.
Module K := KeeperKnowledgeLaws.

Section Read.
Variable rest : nat -> K.source_state.
Variable source : nat.

Definition at_source (state : K.source_state) (key : nat) :=
  if Nat.eqb key source then state else rest key.

Lemma reads_source state : at_source state source = state.
Proof. unfold at_source. now rewrite Nat.eqb_refl. Qed.

(** The Goal phase that accepts another Task is exactly the one that
    keeps bound knowledge in effect, including while paused or blocked. *)
Definition goal p := at_source (if G.accepts_task p then K.Open else K.Ended).

Theorem goal_in_effect p item :
  K.kbind item = K.Until_ends source ->
  K.in_effect (goal p) item = (K.is_active item && G.accepts_task p).
Proof.
  intro bound. unfold K.in_effect, K.source_live, goal.
  rewrite bound, reads_source. now destruct (G.accepts_task p).
Qed.

Theorem goal_reopened before after c s ranked room item :
  G.accepts_task before = false ->
  G.decide_transition before G.Reopen = Some (G.Move_to after) ->
  In item (K.items s) -> K.is_active item = true ->
  K.kbind item = K.Until_ends source ->
  In source (K.works c) -> K.admits c (K.kscope item) = true ->
  K.bytes (filter (fun y => K.other_item (goal after) c y && K.bound_here c y)
             (K.items s)) <= room ->
  ~ In item (K.recall (goal before) c s ranked room) /\
    In item (K.recall (goal after) c s ranked room).
Proof.
  intros closed move present active bound here audience enough.
  eapply K.reopen_restores with (o := source); try eassumption.
  - unfold goal. rewrite reads_source, closed. reflexivity.
  - unfold goal. rewrite reads_source.
    destruct before; try discriminate closed; inversion move; reflexivity.
Qed.

(** Apply [writes_open] across an entire answer. An operation can
    retract or supersede existing knowledge of a closed source. No later
    operation in that answer can introduce a fresh active item about it. *)
Definition no_new_active (read : nat -> K.source_state) : Prop :=
  forall cap q s ops item,
    K.inv s -> K.kbind item = K.Until_ends source -> K.is_active item = true ->
    ~ In item (K.items s) ->
    ~ In item (K.items (fst (K.commit_answer cap read q s ops))).

Lemma sequence_keeps_out cap read q s ops final item :
  K.applies_all K.strict cap read q s ops final ->
  K.source_open read (K.kbind item) = false ->
  K.is_active item = true ->
  K.inv s -> ~ In item (K.items s) -> ~ In item (K.items final).
Proof.
  intros applied closed active.
  induction applied as [s|s op s1 tail last step _ IH]; intros valid absent.
  - exact absent.
  - apply IH; [exact (K.apply_preserves cap read q s op s1 valid step)|].
    intro present.
    pose proof (K.writes_open cap read q s op s1 item valid step present absent active) as H.
    congruence.
Qed.

Theorem closed_answer read :
  read source <> K.Open -> no_new_active read.
Proof.
  intros closed cap q s ops item valid bound active absent.
  unfold K.commit_answer.
  destruct (K.run K.strict cap read q 0 s ops) as [final refusals] eqn:H.
  destruct refusals; [|exact absent].
  pose proof (K.run_no_refusal K.strict cap read q ops 0 s) as A.
  rewrite H in A. specialize (A eq_refl).
  eapply (sequence_keeps_out cap read q s ops final item A); try eassumption.
  unfold K.source_open. rewrite bound. destruct (read source); congruence.
Qed.

Theorem goal_answer p :
  G.accepts_task p = false -> no_new_active (goal p).
Proof.
  intro closed. apply closed_answer. unfold goal.
  rewrite reads_source, closed. discriminate.
Qed.

Section Task.
Context {actor task_id timestamp verification text : Type}.
Local Abbreviation status := (T.status actor timestamp verification text).

Definition task_state (st : status) :=
  match st with
  | T.Todo | T.Claimed _ _ | T.InProgress _ _ | T.AwaitingVerification _ _ _ _ => K.Open
  | T.Done _ _ _ | T.Cancelled _ _ _ => K.Ended
  end.

Lemma task_ended_iff st :
  task_state st = K.Ended <-> @T.terminal actor timestamp verification text st.
Proof. destruct st; simpl; intuition discriminate. Qed.

(** An approved verdict withdraws the item even when search returns its
    ID. A valid rejection sends the Task back for revision. It does not
    expire or reactivate the item. *)
Theorem task_verdict authority eqb verdict id expected st now notes result item c s ranked room :
  @T.decide_verdict actor task_id timestamp verification text
    authority eqb verdict id expected st now notes = T.Ok_out result ->
  K.kbind item = K.Until_ends source ->
  let read := at_source (task_state (T.new_status (T.vd_decision result))) in
  match verdict with
  | T.Verdict_approved => ~ In item (K.recall read c s ranked room)
  | T.Verdict_rejected _ => K.in_effect read item = K.is_active item
  end.
Proof.
  intros decision bound.
  destruct st as [|a t|a t|a start sub actual|a t n|a t r]; cbn in decision; try discriminate.
  destruct (eqb expected actual); [|discriminate].
  destruct verdict as [|reason].
  - destruct authority; [|discriminate]. inversion decision; subst result.
    eapply K.recall_skips_ended; [exact bound|apply reads_source].
  - destruct reason, authority; try discriminate.
    inversion decision; subst result.
    unfold K.in_effect, K.source_live. rewrite bound, reads_source.
    apply andb_true_r.
Qed.

Theorem operator_cancel who st now reason decision item c s ranked room :
  @T.decide_operator_cancel actor task_id timestamp verification text
    who st now reason = T.Ok_out decision ->
  K.kbind item = K.Until_ends source ->
  ~ In item (K.recall (at_source (task_state (T.new_status decision))) c s ranked room).
Proof.
  intros accepted bound. eapply K.recall_skips_ended; [exact bound|].
  rewrite reads_source. apply task_ended_iff.
  destruct st; cbn in accepted; inversion accepted; exact I.
Qed.

Theorem approved_answer authority eqb id expected st now notes result :
  @T.decide_verdict actor task_id timestamp verification text
    authority eqb T.Verdict_approved id expected st now notes = T.Ok_out result ->
  no_new_active (at_source (task_state (T.new_status (T.vd_decision result)))).
Proof.
  intro H. apply closed_answer. rewrite reads_source.
  destruct st as [|a t|a t|a start sub actual|a t n|a t r]; cbn in H; try discriminate.
  destruct (eqb expected actual), authority; inversion H; discriminate.
Qed.

Theorem cancelled_answer who st now reason decision :
  @T.decide_operator_cancel actor task_id timestamp verification text
    who st now reason = T.Ok_out decision ->
  no_new_active (at_source (task_state (T.new_status decision))).
Proof.
  intro H. apply closed_answer. rewrite reads_source.
  destruct st; cbn in H; inversion H; discriminate.
Qed.

(** The ordinary cancellation path has an ownership check separate from
    the operator decision. The conclusion requires an accepted cancellation. *)
Theorem agent_cancel fresh same who id st now reason decision item c s ranked room :
  @T.decide actor task_id timestamp verification text
    fresh same who id st T.Cancel now reason = T.Ok_out decision ->
  K.kbind item = K.Until_ends source ->
  let read := at_source (task_state (T.new_status decision)) in
  ~ In item (K.recall read c s ranked room) /\ no_new_active read.
Proof.
  intros accepted bound.
  assert (ended : task_state (T.new_status decision) = K.Ended).
  { destruct st as [|a t|a t|a start sub actual|a t n|a t r];
      cbn in accepted; try destruct (same a); inversion accepted; reflexivity. }
  rewrite ended. split.
  - eapply K.recall_skips_ended; [exact bound | apply reads_source].
  - apply closed_answer. rewrite reads_source. discriminate.
Qed.

End Task.
End Read.
