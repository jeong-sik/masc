(** Owned-job readiness releases a receipt wait only through the existing
    receipt state machine. Ready is readable evidence, not job success. *)
From Stdlib Require Import List Bool.
From MascToolAsync Require ToolAsyncLaws.
From MascReceiptWaitState Require ReceiptWaitStateLaws.
Import ListNotations.
Module A := ToolAsyncLaws.
Module R := ReceiptWaitStateLaws.

Definition guarded_resolve (ready : bool) (task : R.task_state) : R.step_outcome :=
  if ready then R.step task R.Ev_resolve else R.Out_stays.

Theorem unready_job_does_not_resolve :
  forall H E current result,
    @A.result_ready H E current result = false ->
    guarded_resolve (@A.result_ready H E current result) R.Tk_waiting = R.Out_stays.
Proof. intros H E current result Hready. unfold guarded_resolve. rewrite Hready. reflexivity. Qed.

Theorem ready_job_resolves_once :
  forall H E current result,
    @A.result_ready H E current result = true ->
    guarded_resolve (@A.result_ready H E current result) R.Tk_waiting = R.Out_moves_to R.Tk_ready /\
    guarded_resolve (@A.result_ready H E current result) R.Tk_ready = R.Out_stays.
Proof.
  intros H E current result Hready.
  unfold guarded_resolve. rewrite Hready. split; reflexivity.
Qed.

Theorem terminal_receipt_cannot_reclaim :
  forall H E current result,
    @A.result_ready H E current result = true ->
    R.step R.Tk_succeeded R.Ev_claim = R.Out_rejected /\
    R.step R.Tk_failed R.Ev_claim = R.Out_rejected /\
    R.step R.Tk_cancelled R.Ev_claim = R.Out_rejected.
Proof. intros. repeat split; reflexivity. Qed.
