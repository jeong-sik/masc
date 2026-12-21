(** The runtime readiness challenge has two consumers. The producer observes
    the model's reply and whether the actual tool result was returned. The
    reader has the public checks and a verdict, with no challenge text.
    A provider error can follow a tool call. It carries no model reply. *)

From Stdlib Require Import Bool.

Inductive answer :=
| Passed
| Empty
| Unidentified
| No_call
| Unconsumed.

Inductive claim :=
| Answered (result : answer)
| Interrupted
| Before_call.

Definition judge (response identified called consumed : bool) : answer :=
  if response then
    if identified then
      if called then
        if consumed then Passed else Unconsumed
      else No_call
    else Unidentified
  else Empty.

Definition returned (result : answer) : bool :=
  match result with
  | Passed => true
  | Empty | Unidentified | No_call | Unconsumed => false
  end.

Definition same_answer (left right : answer) :=
  match left, right with
  | Passed, Passed | Empty, Empty | Unidentified, Unidentified
  | No_call, No_call | Unconsumed, Unconsumed => true
  | _, _ => false
  end.

(** A valid receipt projects the same answer when the raw challenge match
    is replaced by the published roundtrip bit. *)
Definition agrees (verdict : claim) (response identified called roundtrip : bool) :=
  match verdict with
  | Answered result =>
    Bool.eqb roundtrip (returned result) &&
    same_answer result (judge response identified called roundtrip)
  | Interrupted => negb (response || identified || roundtrip)
  | Before_call => negb (response || identified || called || roundtrip)
  end.

Theorem passed_iff response identified called consumed :
  judge response identified called consumed = Passed <->
  response = true /\ identified = true /\ called = true /\ consumed = true.
Proof. destruct response, identified, called, consumed; simpl; intuition discriminate. Qed.

Theorem projection_agrees response identified called consumed :
  let result := judge response identified called consumed in
  agrees (Answered result) response identified called (returned result) = true.
Proof. destruct response, identified, called, consumed; reflexivity. Qed.

Theorem admitted_answer_iff result response identified called roundtrip :
  agrees (Answered result) response identified called roundtrip = true <->
  exists consumed, judge response identified called consumed = result /\
                   returned result = roundtrip.
Proof.
  split.
  - intro H. exists roundtrip.
    destruct result, response, identified, called, roundtrip; simpl in *;
      try discriminate; auto.
  - intros [consumed [<- <-]]. apply projection_agrees.
Qed.

Theorem accepted_pass_iff response identified called roundtrip :
  agrees (Answered Passed) response identified called roundtrip = true <->
  response = true /\ identified = true /\ called = true /\ roundtrip = true.
Proof. destruct response, identified, called, roundtrip; simpl; intuition discriminate. Qed.

Theorem interrupted_iff response identified called roundtrip :
  agrees Interrupted response identified called roundtrip = true <->
  response = false /\ identified = false /\ roundtrip = false.
Proof. destruct response, identified, roundtrip; simpl; intuition discriminate. Qed.

Theorem before_call_iff response identified called roundtrip :
  agrees Before_call response identified called roundtrip = true <->
  response = false /\ identified = false /\ called = false /\ roundtrip = false.
Proof. destruct response, identified, called, roundtrip; simpl; intuition discriminate. Qed.

Theorem no_roundtrip_without_a_pass verdict response identified called :
  agrees verdict response identified called true = true ->
  verdict = Answered Passed.
Proof. destruct verdict as [[]| |], response, identified, called; simpl; congruence. Qed.

Theorem unconsumed_requires_a_call response identified called roundtrip :
  agrees (Answered Unconsumed) response identified called roundtrip = true ->
  called = true /\ response = true /\ identified = true /\ roundtrip = false.
Proof. destruct response, identified, called, roundtrip; simpl; intuition discriminate. Qed.

(** Distinct answer failures cannot describe the same returned evidence.
    An empty response and an interrupted call can have identical checks,
    so the producer's origin is needed for that distinction. *)
Theorem answer_unique first second response identified called roundtrip :
  agrees (Answered first) response identified called roundtrip = true ->
  agrees (Answered second) response identified called roundtrip = true ->
  first = second.
Proof.
  unfold agrees. intros H G. apply andb_true_iff in H as [_ H].
  apply andb_true_iff in G as [_ G].
  destruct first, second, (judge response identified called roundtrip);
    simpl in *; congruence.
Qed.
