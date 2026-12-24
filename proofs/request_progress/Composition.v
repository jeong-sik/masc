(** A judgment and the Task it is about.

    [a_change_is_made_at_most_once] asks three things of whatever a judgment
    changes. [TaskLifecycleLaws] says which changes a Task takes, and that is
    enough to show all three: a verdict is taken only by the submission that
    it names, it ends that submission, and only a new submission, with an id
    of its own, makes a Task wait for a verdict again.

    What the product has to keep:
    - [Workspace.commit_verdict_r] decides under the backlog lock, on the Task
      that it read there, with [decide_verdict].
    - A submission gets a verification id that no other one had. *)

From Stdlib Require Import List Bool.
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascRequestProgress Require Import RequestProgressLaws.
Import ListNotations.
Module T := TaskLifecycleLaws.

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

(** Everything else that changes a Task: what its worker does, what the
    operator cancels, and what a person decides about any submission. *)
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

Lemma nobody_else_leads_back s s' :
  somebody_else s s' -> waits_for_this_verdict s' -> waits_for_this_verdict s.
Proof.
  intros H Hw. exfalso. destruct H as [fresh same_agent who tid act now reason s d Hf H | who now reason s d H | named v tid any now notes s out H].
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
  - intros d d' H. destruct H as [named v tid now notes s0 out H].
    exact (proj1 (a_verdict_ends_its_submission _ _ _ _ _ _ _ _ H)).
  - intros d d' H. destruct H as [named v tid now notes s0 out H].
    exact (proj2 (a_verdict_ends_its_submission _ _ _ _ _ _ _ _ H)).
  - exact nobody_else_leads_back.
Qed.
End Task.
