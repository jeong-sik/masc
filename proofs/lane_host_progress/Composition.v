(** A request whose Queued receipt is already at the front of the owner's
    queue. In [lane_addon_runtime.ml] the host loop consumes one decision
    before yielding. [perform_action] saves Running before calling the
    worker. [finalize_actions] closes work still in the queue on owner loss.

    Consider the loop up to its next dispatch opportunity. Assume decisions
    are serviced and the walk ends. A finishing publication can yield while
    the queue is still owned. Requests can arrive but no second walk can
    begin during that read. Retirement is handled separately. No bound on
    scheduling time or guarantee of a successful disk write is assumed. *)

From Stdlib Require Import List Lia.
From MascLaneHostProgress Require LaneHostProgressLaws.
From MascLaneAction Require LaneActionLaws.
Import ListNotations.
Module H := LaneHostProgressLaws.
Module A := LaneActionLaws.

(** The input [saved] is the outcome of writing Running, used only in the
    branch that dequeues this request. Other decisions owe no receipt step. *)
Definition dispatch h (saved : bool) : list A.event :=
  match H.take h true with
  | H.Act => [if saved then A.Dispatch_recorded else A.Dispatch_record_failed]
  | H.Wait | H.Start | H.Publish _ => []
  end.

Theorem dispatch_guard h saved :
  A.calls A.Queued (dispatch h saved) = 1 <->
  saved = true /\ (h = H.Quiet \/ h = H.Requested).
Proof.
  pose proof (H.actions_wait_for_the_walk h true) as guard.
  unfold dispatch. destruct (H.take h true), saved; cbn; intuition discriminate.
Qed.

(** An intermediate result may wake readers. Any number of these
    publications leaves the front receipt queued. *)
Definition busy h :=
  match h with
  | H.Walking _ _ | H.Batching _ | H.Finishing _ => True
  | H.Quiet | H.Requested | H.Retired => False
  end.

Theorem interim_publications_leave_queued decisions saved :
  Forall busy decisions ->
  A.run A.Queued (flat_map (fun h => dispatch h saved) decisions) = A.Queued /\
  A.calls A.Queued (flat_map (fun h => dispatch h saved) decisions) = 0.
Proof.
  intros Busy. induction Busy as [|h hs Active _ IH].
  - split; reflexivity.
  - assert (No : dispatch h saved = []).
    { destruct h as [| |a d|a|a|]; try contradiction; try destruct d; reflexivity. }
    cbn [flat_map]. rewrite No. exact IH.
Qed.

Definition during_read (e : H.event) :=
  e = H.Request \/ e = H.Accepted \/ e = H.Walk_ended.

(** Until the next turn of the loop a request may coalesce with earlier
    requests. Capture the installed successor, just as [set_host_progress]
    does before it starts a read. *)
Definition after_read h events := fold_left H.advance events h.

Lemma ready_stays_ready events h :
  Forall during_read events ->
  h = H.Quiet \/ h = H.Requested ->
  H.take (after_read h events) true = H.Act.
Proof.
  intros Allowed. revert h. induction Allowed as [|e es Event Tail IH].
  - intros h [-> | ->]; reflexivity.
  - intros h Ready. apply IH.
    destruct Ready as [-> | ->]; destruct Event as [-> | [-> | ->]]; cbn; auto.
Qed.

Definition resume_walk running events saved :=
  let h := H.advance running H.Walk_ended in
  match H.take h true with
  | H.Publish next => dispatch (after_read next events) saved
  | H.Act | H.Start | H.Wait => dispatch h saved
  end.

(** The host does not start the requested next walk ahead of this action.
    An ordinary walk tries its final publication first. A sampling walk has
    no such read between its end and this decision. *)
Theorem first_queued_dispatch running events saved later :
  (exists again dirty, running = H.Walking again dirty \/ running = H.Batching again) ->
  Forall during_read events ->
  A.run A.Queued (resume_walk running events saved) =
    (if saved then A.Running else A.Failed_before_effect) /\
  A.calls A.Queued (resume_walk running events saved ++ later) =
    (if saved then 1 else 0).
Proof.
  intros [again [dirty Cases]] Allowed.
  assert (D : resume_walk running events saved =
              [if saved then A.Dispatch_recorded else A.Dispatch_record_failed]).
  { destruct Cases as [-> | ->].
    - unfold resume_walk, dispatch. cbn [H.advance H.take].
      rewrite (ready_stays_ready events _ Allowed) by (destruct again; auto).
      reflexivity.
    - destruct again; reflexivity. }
  rewrite D. destruct saved; split; try reflexivity.
  - pose proof (A.calls_within_budget later A.Running). cbn in *. lia.
  - pose proof (A.calls_within_budget later A.Failed_before_effect). cbn in *. lia.
Qed.

Theorem retired_before_dequeue h events saved later :
  A.run A.Queued (dispatch (after_read (H.advance h H.Retire) events) saved ++
                  [A.Owner_gone]) = A.Failed_before_effect /\
  A.calls A.Queued (dispatch (after_read (H.advance h H.Retire) events) saved ++
                    A.Owner_gone :: later) = 0.
Proof.
  unfold after_read, dispatch. rewrite H.retirement_absorbs_every_event.
  split; [reflexivity|exact (A.a_lost_owner_is_never_called_again A.Queued later)].
Qed.
