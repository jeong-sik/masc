(** A turn that waits for background commands goes on.

    [ReceiptWaitStateLaws] says from a turn's obligations whether it may go on.
    [BackgroundRunLaws] says when the receipt of one run is written. The value
    they share is the Keeper's outbox: the receipt the run wrote there is the
    one the Owner is told about, and only that ends the obligation.

    [ReceiptWaitStateLaws.Episode] assumes that a worker that is gone is
    recovered some day. For a background command that is proved here from the
    maintenance pulse alone. *)

From Stdlib Require Import List Arith Lia.
From MascReceiptWaitState Require ReceiptWaitStateLaws.
From MascBackgroundRun Require BackgroundRunLaws.
Import ListNotations.
Module W := ReceiptWaitStateLaws.
Module B := BackgroundRunLaws.

Section Waiting.
Variables request answer : Type.

(** Each run has its own history. A stop of the server stands in all of them. *)
Variable events : request -> nat -> B.event answer.
Definition run (r : request) (n : nat) : B.run answer := B.upto answer (events r) n.

(** The Owner has been told that the receipt of [r] is in the outbox. *)
Variable heard : request -> nat -> bool.

Definition obligation (r : request) (n : nat) : W.obligation_state :=
  if heard r n then W.Obs_in_outbox else W.Obs_pending.

Definition turn (batch : list request) (n : nat) : W.task_state :=
  W.derive_task W.Op_queued
    (W.derive_awaiting (map (fun r => obligation r n) batch)).

(** [Keeper_receipt_wait_resolution.arrived] tells the Owner of a receipt it
    found in the outbox, and the Owner keeps that in its store. *)
Hypothesis only_a_written_receipt_is_heard_of :
  forall r n, heard r n = true -> B.told answer (run r n) <> [].
Hypothesis what_was_heard_stays :
  forall r n m, n <= m -> heard r n = true -> heard r m = true.

(** A turn never goes on without the receipt of every run it waits for. *)
Theorem a_turn_goes_on_only_with_every_receipt batch n :
  turn batch n = W.Tk_ready ->
  forall r, In r batch -> B.told answer (run r n) <> [].
Proof.
  intros T r I. apply only_a_written_receipt_is_heard_of.
  destruct (heard r n) eqn:H; [reflexivity|]. exfalso.
  assert (P : W.derive_awaiting (map (fun q => obligation q n) batch)
              = W.Aw_receipt_pending).
  { apply W.derive_awaiting_characterization_iff. apply in_map_iff.
    exists r. split; [unfold obligation; rewrite H; reflexivity|exact I]. }
  unfold turn in T. rewrite P in T. discriminate.
Qed.

(** What the world has to do: every command ends or loses its server, the
    pulse gets through at some time after any time, and the Owner hears of a
    written receipt. *)
Hypothesis every_worker_ends :
  forall r, exists n, B.holds answer (run r n) <> B.Working.
Hypothesis a_pass_gets_through :
  forall r n, exists m, n <= m /\ events r m = B.Settles answer B.Kept true true.
Hypothesis the_owner_hears_of_it :
  forall r n, B.told answer (run r n) <> [] -> exists m, n <= m /\ heard r m = true.

Lemma each_receipt_is_heard_of r : exists n, heard r n = true.
Proof.
  destruct (every_worker_ends r) as (n & W).
  destruct (B.a_run_whose_worker_is_gone_is_told answer (events r) n (a_pass_gets_through r) W)
    as (m & _ & _ & T).
  destruct (the_owner_hears_of_it r m T) as (k & _ & H). exists k. exact H.
Qed.

Lemma all_are_heard_of batch :
  exists n, forall m r, n <= m -> In r batch -> heard r m = true.
Proof.
  induction batch as [|r rest (n & IH)].
  - exists 0. intros m r _ I. contradiction.
  - destruct (each_receipt_is_heard_of r) as (k & H).
    exists (Nat.max n k). intros m q L [<- | I].
    + apply (what_was_heard_stays r k m); [lia|exact H].
    + apply IH; [lia|exact I].
Qed.

Theorem a_waiting_turn_goes_on batch :
  batch <> [] -> exists n, forall m, n <= m -> turn batch m = W.Tk_ready.
Proof.
  intros N. destruct (all_are_heard_of batch) as (n & H). exists n. intros m L.
  assert (A : W.derive_awaiting (map (fun r => obligation r m) batch)
              = W.Aw_receipts_arrived).
  { apply W.derive_awaiting_characterization_iff. split.
    - destruct batch; [contradiction|discriminate].
    - intros P. apply in_map_iff in P. destruct P as (r & O & I).
      unfold obligation in O. rewrite (H m r L I) in O. discriminate. }
  unfold turn. rewrite A. reflexivity.
Qed.
End Waiting.
