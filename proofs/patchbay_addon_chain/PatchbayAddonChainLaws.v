(** The ledger the patchbay keeps for one add-on action it sent.

    One ledger file belongs to one request, fixed to the worker lifetime it
    was first sent to. This module is the table of the ledger's steps.

    [lib/patchbay_addon/patchbay_addon_chain.ml] calls the extracted table
    for each step: [acquire_dispatch], [settle_from_worker_state],
    [abort_before_worker], [mark_emitted], [owed_step], and [read_worker] with
    what [lib/patchbay_addon/patchbay_addon_driver.ml] read from the Lane's
    store.

    Design: docs/rfc/RFC-an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did.md
    §3.1 gives the two tables, §3.2 the rules. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** What a pass does with a request it brings. The source of an event hands it
    over again until a whole pass went well, and the same event names the same
    request, so a pass often brings a request that has its ledger already. *)
Section Claim.
  (** [A] is a ledger: what it asks for, and how far it got. *)
  Variable A : Type.
  (** Both ask for the same: the patch, the cable, the add-on, the action,
      the subject and the input. *)
  Variable same_action : A -> A -> bool.

  (** - [Opens]: there is no ledger. The pass writes the one it brings and
        sends the action.
      - [Goes_on held]: the ledger is there. The pass sends nothing and does
        what [held] still owes ([owed_step]).
      - [Names_another]: the ledger there asks for something else. The pass
        is refused, sends nothing and opens nothing. The host still moves the
        ledger it found on, for the action that ledger names. *)
  Inductive claim :=
    | Opens
    | Goes_on (held : A)
    | Names_another.

  Definition claim_of (ledger : option A) (brought : A) : claim :=
    match ledger with
    | None => Opens
    | Some held =>
      if same_action held brought then Goes_on held else Names_another
    end.

  Theorem only_a_request_without_a_ledger_is_sent ledger brought :
    claim_of ledger brought = Opens <-> ledger = None.
  Proof.
    unfold claim_of. destruct ledger as [held |];
      [destruct (same_action held brought) |];
      split; intros H; try reflexivity; discriminate H.
  Qed.

  Theorem a_pass_goes_on_with_the_ledger_it_found ledger brought held :
    claim_of ledger brought = Goes_on held ->
    ledger = Some held /\ same_action held brought = true.
  Proof.
    unfold claim_of. destruct ledger as [found |]; [| intros H; discriminate H].
    destruct (same_action found brought) eqn:Same; intros H; [| discriminate H].
    injection H as E. subst found. split; [reflexivity | exact Same].
  Qed.
End Claim.
Arguments Opens {A}.
Arguments Goes_on {A} _.
Arguments Names_another {A}.
Arguments claim_of {A} _ _ _.

Section Ledger.
  (** [D] names a confirmed result: its revision digest. [R] says why a
      request closed without one. *)
  Variable D : Type.
  Variable R : Type.
  Variable d_eqb : D -> D -> bool.
  Variable r_eqb : R -> R -> bool.

  Inductive outcome :=
    | Action_confirmed (digest : D)
    | Action_aborted (reason : R).

  Inductive phase :=
    | Preparing_dispatch
    | Dispatched_to_worker
    | Settled_pending_emit (o : outcome)
    | Emitted (o : outcome).

  (** The Lane's receipt as the ledger reads it. *)
  Inductive worker_state :=
    | Worker_queued
    | Worker_running
    | Worker_confirmed (digest : D)
    | Worker_failed_before_effect (reason : R)
    | Worker_outcome_unknown (reason : R).

  Inductive step :=
    | Stays
    | Moves (after : phase)
    | Conflict.

  (** What the Lane's store shows for the request under the instance the
      ledger is fixed to.

      - [Holds s]: its receipt.
      - [Holds_none]: no receipt, and the instance's own record is on disk.
      - [Records_gone]: no receipt, and no record of the instance.

      The Lane removes an instance's receipts only after its record, or when
      a save of a scheduled action failed and nothing was queued. So the
      first absence is an instance that never took the request. The second
      cannot tell a request the instance never took from one whose receipt
      was removed. *)
  Inductive reading :=
    | Holds (s : worker_state)
    | Holds_none
    | Records_gone.

  (** What a restart owes one ledger file. *)
  Inductive owed :=
    | Reconcile_preparing
    | Poll_worker_status
    | Publish_completed (digest : D)
    | Finalize_aborted
    | Nothing_owed.

  Definition outcome_eqb (a b : outcome) : bool :=
    match a with
    | Action_confirmed x =>
      match b with
      | Action_confirmed y => d_eqb x y
      | Action_aborted _ => false
      end
    | Action_aborted x =>
      match b with
      | Action_confirmed _ => false
      | Action_aborted y => r_eqb x y
      end
    end.

  Definition outcome_of_worker (w : worker_state) : option outcome :=
    match w with
    | Worker_queued => None
    | Worker_running => None
    | Worker_confirmed digest => Some (Action_confirmed digest)
    | Worker_failed_before_effect reason => Some (Action_aborted reason)
    | Worker_outcome_unknown reason => Some (Action_aborted reason)
    end.

  Definition settle (p : phase) (w : worker_state) : step :=
    match p with
    | Preparing_dispatch =>
      match outcome_of_worker w with
      | None => Moves Dispatched_to_worker
      | Some o => Moves (Settled_pending_emit o)
      end
    | Dispatched_to_worker =>
      match outcome_of_worker w with
      | None => Stays
      | Some o => Moves (Settled_pending_emit o)
      end
    | Settled_pending_emit previous =>
      match outcome_of_worker w with
      | None => Conflict
      | Some o => if outcome_eqb previous o then Stays else Conflict
      end
    | Emitted _ => Conflict
    end.

  Definition abort_before_worker (p : phase) (reason : R) : step :=
    match p with
    | Preparing_dispatch => Moves (Settled_pending_emit (Action_aborted reason))
    | Dispatched_to_worker => Conflict
    | Settled_pending_emit previous =>
      if outcome_eqb previous (Action_aborted reason) then Stays else Conflict
    | Emitted _ => Conflict
    end.

  Definition mark_emitted (p : phase) : step :=
    match p with
    | Preparing_dispatch => Conflict
    | Dispatched_to_worker => Conflict
    | Settled_pending_emit o => Moves (Emitted o)
    | Emitted _ => Stays
    end.

  Definition owed_step (p : phase) : owed :=
    match p with
    | Preparing_dispatch => Reconcile_preparing
    | Dispatched_to_worker => Poll_worker_status
    | Settled_pending_emit o =>
      match o with
      | Action_confirmed digest => Publish_completed digest
      | Action_aborted _ => Finalize_aborted
      end
    | Emitted _ => Nothing_owed
    end.

  (** [Patchbay_addon_chain.read_worker]: a ledger that still waits on the
      Lane reads what its store shows. The three reasons are the ones the
      host writes for a store that shows no receipt. A ledger that had not
      read the Lane closes as [never_reached] when the instance's record is
      on disk and as [records_removed] when it is not. A ledger that had read
      a receipt closes as [no_longer_held]. Only [never_reached] says the
      worker did not run. *)
  Definition read (never_reached no_longer_held records_removed : R)
      (p : phase) (l : reading) : step :=
    match owed_step p with
    | Reconcile_preparing =>
      match l with
      | Holds s => settle p s
      | Holds_none => abort_before_worker p never_reached
      | Records_gone => settle p (Worker_outcome_unknown records_removed)
      end
    | Poll_worker_status =>
      match l with
      | Holds s => settle p s
      | Holds_none => settle p (Worker_outcome_unknown no_longer_held)
      | Records_gone => settle p (Worker_outcome_unknown no_longer_held)
      end
    | Publish_completed _ => Stays
    | Finalize_aborted => Stays
    | Nothing_owed => Stays
    end.

  (** * What holds *)

  Definition recorded (p : phase) : option outcome :=
    match p with
    | Preparing_dispatch => None
    | Dispatched_to_worker => None
    | Settled_pending_emit o => Some o
    | Emitted o => Some o
    end.

  Definition rank (p : phase) : nat :=
    match p with
    | Preparing_dispatch => 0
    | Dispatched_to_worker => 1
    | Settled_pending_emit _ => 2
    | Emitted _ => 3
    end.

  Theorem settling_moves_forward p w after :
    settle p w = Moves after -> rank p < rank after.
  Proof.
    destruct p as [| | previous | o]; simpl;
      destruct (outcome_of_worker w) as [o' |]; intros H;
      try discriminate; try (inversion H; subst; simpl; lia).
    destruct (outcome_eqb previous o'); discriminate.
  Qed.

  Theorem aborting_moves_forward p reason after :
    abort_before_worker p reason = Moves after -> rank p < rank after.
  Proof.
    destruct p as [| | previous | o]; simpl; intros H;
      try discriminate; try (inversion H; subst; simpl; lia).
    destruct (outcome_eqb previous (Action_aborted reason)); discriminate.
  Qed.

  Theorem emitting_moves_forward p after :
    mark_emitted p = Moves after -> rank p < rank after.
  Proof.
    destruct p as [| | o | o]; simpl; intros H;
      try discriminate; inversion H; subst; simpl; lia.
  Qed.

  Theorem a_recorded_outcome_is_kept p o :
    recorded p = Some o ->
    (forall w after, settle p w = Moves after -> recorded after = Some o) /\
    (forall reason after,
       abort_before_worker p reason = Moves after -> recorded after = Some o) /\
    (forall after, mark_emitted p = Moves after -> recorded after = Some o).
  Proof.
    destruct p as [| | previous | previous]; simpl; intros H;
      try discriminate; inversion H; subst; repeat split.
    - intros w after K. destruct (outcome_of_worker w) as [o' |];
        [destruct (outcome_eqb o o') |]; discriminate.
    - intros reason after K.
      destruct (outcome_eqb o (Action_aborted reason)); discriminate.
    - intros after K. inversion K; subst. reflexivity.
    - intros w after K. discriminate.
    - intros reason after K. discriminate.
    - intros after K. discriminate.
  Qed.

  (** A ledger that holds an outcome refuses a result that differs from it,
      whichever way the result arrives and whether or not the ledger is
      closed. *)
  Theorem a_different_result_is_refused p previous :
    recorded p = Some previous ->
    (forall w o,
       outcome_of_worker w = Some o ->
       outcome_eqb previous o = false ->
       settle p w = Conflict) /\
    (forall reason,
       outcome_eqb previous (Action_aborted reason) = false ->
       abort_before_worker p reason = Conflict).
  Proof.
    destruct p as [| | held | held]; simpl; intros H;
      try discriminate; inversion H; subst; split.
    - intros w o W E. rewrite W, E. reflexivity.
    - intros reason E. rewrite E. reflexivity.
    - intros w o W E. reflexivity.
    - intros reason E. reflexivity.
  Qed.

  Theorem a_confirmed_outcome_comes_from_a_confirmed_worker p w after digest :
    recorded p = None ->
    settle p w = Moves after ->
    recorded after = Some (Action_confirmed digest) ->
    w = Worker_confirmed digest.
  Proof.
    destruct p as [| | previous | previous]; simpl; intros P H K;
      try discriminate;
      destruct w as [| | x | reason | reason]; simpl in H;
      inversion H; subst; simpl in K; try discriminate;
      inversion K; subst; reflexivity.
  Qed.

  Theorem an_abort_before_the_worker_never_confirms p reason after digest :
    recorded p = None ->
    abort_before_worker p reason = Moves after ->
    recorded after <> Some (Action_confirmed digest).
  Proof.
    destruct p as [| | previous | previous]; simpl; intros P H K;
      try discriminate; inversion H; subst; simpl in K; discriminate.
  Qed.

  Theorem only_a_confirmed_result_owes_a_signal p digest :
    owed_step p = Publish_completed digest <->
    p = Settled_pending_emit (Action_confirmed digest).
  Proof.
    split.
    - destruct p as [| | o | o]; simpl; intros H; try discriminate.
      destruct o as [x | reason]; inversion H; subst; reflexivity.
    - intros H. subst p. reflexivity.
  Qed.

  Theorem an_emitted_ledger_owes_nothing o : owed_step (Emitted o) = Nothing_owed.
  Proof. reflexivity. Qed.

  Theorem reading_moves_forward
      never_reached no_longer_held records_removed p l after :
    read never_reached no_longer_held records_removed p l = Moves after ->
    rank p < rank after.
  Proof.
    destruct p as [| | o | o].
    - destruct l as [s | |]; intros H.
      + exact (settling_moves_forward Preparing_dispatch s after H).
      + exact (aborting_moves_forward Preparing_dispatch never_reached after H).
      + exact (settling_moves_forward Preparing_dispatch
                 (Worker_outcome_unknown records_removed) after H).
    - destruct l as [s | |]; intros H.
      + exact (settling_moves_forward Dispatched_to_worker s after H).
      + exact (settling_moves_forward Dispatched_to_worker
                 (Worker_outcome_unknown no_longer_held) after H).
      + exact (settling_moves_forward Dispatched_to_worker
                 (Worker_outcome_unknown no_longer_held) after H).
    - destruct o as [x | reason]; intros H; cbv in H; discriminate H.
    - intros H; cbv in H; discriminate H.
  Qed.

  Theorem reading_keeps_a_recorded_outcome
      never_reached no_longer_held records_removed p l o :
    recorded p = Some o ->
    read never_reached no_longer_held records_removed p l = Stays.
  Proof.
    destruct p as [| | [x | reason] | previous]; simpl; intros H;
      try discriminate H; reflexivity.
  Qed.

  (** An instance whose record is on disk and that holds no receipt never
      gives a confirmed result. A ledger that had not read the Lane closes as
      never reached, and one that had closes as no longer held. *)
  Theorem an_instance_that_holds_none_closes_without_a_result
      never_reached no_longer_held records_removed p after :
    read never_reached no_longer_held records_removed p Holds_none
    = Moves after ->
    (p = Preparing_dispatch /\
     after = Settled_pending_emit (Action_aborted never_reached)) \/
    (p = Dispatched_to_worker /\
     after = Settled_pending_emit (Action_aborted no_longer_held)).
  Proof.
    destruct p as [| | [x | reason] | previous]; intros H; cbv in H;
      try discriminate H; inversion H; subst; [left | right];
      split; reflexivity.
  Qed.

  (** A store that holds neither a receipt nor the instance's record never
      gives a confirmed result either, and it never closes a ledger with the
      reason that says the worker did not run. *)
  Theorem gone_records_close_without_saying_never_reached
      never_reached no_longer_held records_removed p after :
    read never_reached no_longer_held records_removed p Records_gone
    = Moves after ->
    (p = Preparing_dispatch /\
     after = Settled_pending_emit (Action_aborted records_removed)) \/
    (p = Dispatched_to_worker /\
     after = Settled_pending_emit (Action_aborted no_longer_held)).
  Proof.
    destruct p as [| | [x | reason] | previous]; intros H; cbv in H;
      try discriminate H; inversion H; subst; [left | right];
      split; reflexivity.
  Qed.
End Ledger.

Arguments Action_confirmed {D R} digest.
Arguments Action_aborted {D R} reason.
Arguments Preparing_dispatch {D R}.
Arguments Dispatched_to_worker {D R}.
Arguments Settled_pending_emit {D R} o.
Arguments Emitted {D R} o.
Arguments Worker_queued {D R}.
Arguments Worker_running {D R}.
Arguments Worker_confirmed {D R} digest.
Arguments Worker_failed_before_effect {D R} reason.
Arguments Worker_outcome_unknown {D R} reason.
Arguments Holds {D R} s.
Arguments Holds_none {D R}.
Arguments Records_gone {D R}.
Arguments Stays {D R}.
Arguments Moves {D R} after.
Arguments Conflict {D R}.
Arguments Reconcile_preparing {D}.
Arguments Poll_worker_status {D}.
Arguments Publish_completed {D} digest.
Arguments Finalize_aborted {D}.
Arguments Nothing_owed {D}.
Arguments outcome_eqb {D R} d_eqb r_eqb a b.
Arguments outcome_of_worker {D R} w.
Arguments settle {D R} d_eqb r_eqb p w.
Arguments abort_before_worker {D R} d_eqb r_eqb p reason.
Arguments mark_emitted {D R} p.
Arguments owed_step {D R} p.
Arguments read {D R}
  d_eqb r_eqb never_reached no_longer_held records_removed p l.
Arguments recorded {D R} p.
Arguments rank {D R} p.
