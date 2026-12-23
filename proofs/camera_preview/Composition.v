(** The receipt of a camera request, and what the request did to the preview.

    The camera worker answers the Lane host with two facts: how far its
    transfer got, and a result if it has one. The result is the state that the
    request left, which only a request that was taken has ([taken]). The host
    stores the status that [worker_status] makes of the two facts.

    An action that the worker cannot read is answered before [ask] runs, so it
    is outside these theorems. A confirmed receipt alone does not mean that the
    camera is on. Only a click on the page opens it, and the state in the
    result is [Held Live] only after the page has reported that the video
    plays. *)

From Stdlib Require Import List.
From MascLaneAction Require LaneActionLaws.
From MascCameraPreview Require CameraPreviewLaws.
Import ListNotations.
Module C := CameraPreviewLaws.
Module L := LaneActionLaws.

(** The worker sends a result exactly for a request that was taken. *)
Definition has_result (a : C.asked) : bool :=
  match C.taken a with
  | Some _ => true
  | None => false
  end.

(** Whatever transfer the worker names, a settled receipt is true of the
    preview. A confirmed request was carried out once and left the state that
    the result shows. A request that failed before any effect never reached
    the worker, or changed only what the clock changes. *)
Theorem a_receipt_is_true_of_the_camera :
  forall transfer now wait w seen p p' a es,
    C.ask now wait w seen p = (p', a) ->
    (forall status, In (L.Package_answered status) es ->
       status = L.worker_status transfer (has_result a)) ->
    (L.run L.Queued es = L.Confirmed ->
       L.calls L.Queued es = 1 /\ p' = C.grant now wait w (C.settle now p) /\
       C.taken a = Some (C.shown p')) /\
    (L.run L.Queued es = L.Failed_before_effect ->
       L.calls L.Queued es = 0 \/ p' = C.settle now p).
Proof.
  intros transfer now wait w seen p p' a es Hask Hanswer.
  unfold C.ask in Hask. cbv zeta in Hask.
  destruct (C.up_to_date seen (C.settle now p));
    injection Hask as <- <-; cbn in Hanswer; split; intros Hrun.
  - destruct (L.a_confirmed_receipt_had_one_call_and_its_answer es Hrun) as [Hcalls _].
    split; [exact Hcalls | split; reflexivity].
  - destruct (L.no_effect_means_no_call_or_the_package_said_so es Hrun) as [Hcalls | Hin];
      [left; exact Hcalls | exfalso].
    destruct (proj1 (L.no_effect_requires_no_transfer transfer true) (eq_sym (Hanswer _ Hin)))
      as [_ Hresult].
    discriminate Hresult.
  - exfalso.
    destruct (L.a_confirmed_receipt_had_one_call_and_its_answer es Hrun) as [_ Hin].
    destruct (proj1 (L.confirmed_requires_answer_and_finished_io transfer false)
                (eq_sym (Hanswer _ Hin))) as [Hresult _].
    discriminate Hresult.
  - right. reflexivity.
Qed.

(** What [lib/camera_worker/camera_worker.ml] answers: a complete transfer for
    a request that was taken, and none for one that was not. *)
Definition receipt (a : C.asked) : L.package_status :=
  L.worker_status (if has_result a then L.Completed else L.Not_attempted) (has_result a).

(** Such an answer always settles the receipt, and the row that asked decides
    how. *)
Theorem the_row_decides_the_receipt :
  forall now wait w seen p,
    L.next L.Running (L.Package_answered (receipt (snd (C.ask now wait w seen p)))) =
    Some (if C.up_to_date seen (C.settle now p) then L.Confirmed else L.Failed_before_effect).
Proof.
  intros now wait w seen p. unfold C.ask. cbv zeta.
  destruct (C.up_to_date seen (C.settle now p)); reflexivity.
Qed.

(** A row drawn before a request asks to disconnect. The request still waits,
    and the receipt says that nothing happened. A worker that sent a result for
    that row would have stored a confirmed disconnect. *)
Example an_old_row_does_not_disconnect :
  let waiting := fst (C.ask 0 10 C.Request_preview None C.fresh) in
  let '(after, a) := C.ask 5 10 C.Disconnect (Some 0) waiting in
  after = waiting /\
  L.run L.Queued [L.Dispatch_recorded; L.Package_answered (receipt a)] = L.Failed_before_effect /\
  L.run L.Queued [L.Dispatch_recorded; L.Package_answered (L.worker_status L.Completed true)] =
    L.Confirmed.
Proof. cbn. repeat split. Qed.

(** The row that shows the waiting request disconnects it. *)
Example the_present_row_disconnects :
  let waiting := fst (C.ask 0 10 C.Request_preview None C.fresh) in
  let '(after, a) := C.ask 5 10 C.Disconnect (Some 1) waiting in
  C.taken a = Some (C.Free C.Cancelled) /\ C.shown after = C.Free C.Cancelled /\
  L.run L.Queued [L.Dispatch_recorded; L.Package_answered (receipt a)] = L.Confirmed.
Proof. cbn. repeat split. Qed.
