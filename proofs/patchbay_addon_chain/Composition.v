(** The Lane's receipt and the patchbay's ledger for one request, together.

    The ledger opens when the patchbay sends the action. The Lane writes its
    receipt before it queues the request, and the host later reads that
    receipt and moves the ledger. The two files are written by different
    modules under different locks, so what they say together is a property
    of the histories, not of either table.

    The theorems are about the histories in which three things hold:
    - the action is sent once, when the ledger opens ([act_open]);
    - the host reads the Lane only after that send returned ([Read_worker]);
    - a Lane receipt is not removed while its ledger is open.

    None of the three follows from the tables: the product has to keep
    them. Today the driver sends only when it opens the ledger.
    [ledger_mutex] keeps the second for a send made in the Lane's owner
    domain, and a send cancelled from another domain is unchecked. No code
    was found that keeps the third. [Read_during_act] and [Receipt_removed]
    are the moves that break the last two, and the last three theorems show
    what each one costs.

    Design: docs/rfc/RFC-an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did.md
    §3.1 gives the seven moves, §3.2 and §3.3 the theorems, §3.5 the
    premises the product has to keep. *)

From Stdlib Require Import List Bool Arith Lia.
From MascLaneAction Require LaneActionLaws.
From MascPatchbayAddonChain Require PatchbayAddonChainLaws.
Import ListNotations.
Module L := LaneActionLaws.
Module C := PatchbayAddonChainLaws.

(** Why the host closes a request without a confirmed result.

    - [Never_reached]: the ledger was preparing and the Lane holds no receipt.
    - [No_longer_held]: the Lane held the request and holds no receipt now.
    - [Lane_failed], [Lane_unknown]: what the Lane's receipt says. *)
Inductive reason :=
  | Never_reached
  | No_longer_held
  | Lane_failed
  | Lane_unknown.

Definition reason_eqb (a b : reason) : bool :=
  match a, b with
  | Never_reached, Never_reached => true
  | No_longer_held, No_longer_held => true
  | Lane_failed, Lane_failed => true
  | Lane_unknown, Lane_unknown => true
  | _, _ => false
  end.

Section Joined.
  Variable D : Type.
  Variable d_eqb : D -> D -> bool.
  (** The digest of the result the Lane keeps when it confirms. *)
  Variable digest : D.

  Definition phase := C.phase D reason.

  Definition view (s : L.state) : C.worker_state D reason :=
    match s with
    | L.Queued => C.Worker_queued
    | L.Running => C.Worker_running
    | L.Confirmed => C.Worker_confirmed digest
    | L.Failed_before_effect => C.Worker_failed_before_effect Lane_failed
    | L.Outcome_unknown => C.Worker_outcome_unknown Lane_unknown
    end.

  Record world := World
    { ledger : phase
    ; lane : option L.state
    ; act_open : bool
    ; calls : nat
    }.

  Definition start : world := World C.Preparing_dispatch None true 0.

  Inductive move :=
    | Lane_takes
    | Act_returns
    | Lane_event (e : L.event)
    | Read_worker
    | Mark_emitted
    | Read_during_act
    | Receipt_removed.

  Definition normal (m : move) : bool :=
    match m with
    | Lane_takes => true
    | Act_returns => true
    | Lane_event _ => true
    | Read_worker => true
    | Mark_emitted => true
    | Read_during_act => false
    | Receipt_removed => false
    end.

  Definition apply (s : C.step D reason) (p : phase) : phase :=
    match s with
    | C.Stays => p
    | C.Moves after => after
    | C.Conflict => p
    end.

  (** [Patchbay_addon_driver.advance], by the ledger's own [read]: what the
      ledger owes decides whether the Lane is asked at all, and the table says
      what an absent receipt comes to. *)
  Definition read (p : phase) (l : option L.state) : phase :=
    apply
      (C.read d_eqb reason_eqb Never_reached No_longer_held p
         (option_map view l))
      p.

  Definition step (w : world) (m : move) : world :=
    match m with
    | Lane_takes =>
      match act_open w, lane w with
      | true, None => World (ledger w) (Some L.Queued) true (calls w)
      | _, _ => w
      end
    | Act_returns => World (ledger w) (lane w) false (calls w)
    | Lane_event e =>
      match lane w with
      | None => w
      | Some s =>
        World (ledger w) (Some (L.step s e)) (act_open w)
          (calls w + (if L.calls_worker s e then 1 else 0))
      end
    | Read_worker =>
      if act_open w
      then w
      else World (read (ledger w) (lane w)) (lane w) false (calls w)
    | Mark_emitted =>
      World (apply (C.mark_emitted (ledger w)) (ledger w)) (lane w)
        (act_open w) (calls w)
    | Read_during_act =>
      World (read (ledger w) (lane w)) (lane w) (act_open w) (calls w)
    | Receipt_removed => World (ledger w) None (act_open w) (calls w)
    end.

  Fixpoint run (w : world) (ms : list move) : world :=
    match ms with
    | [] => w
    | m :: rest => run (step w m) rest
    end.

  (** * What the two files say together *)

  Definition count_agrees (l : option L.state) (n : nat) : Prop :=
    match l with
    | None => n = 0
    | Some L.Queued => n = 0
    | Some L.Running => n = 1
    | Some L.Confirmed => n = 1
    | Some L.Failed_before_effect => n <= 1
    | Some L.Outcome_unknown => n <= 1
    end.

  Definition outcome_agrees
      (o : C.outcome D reason) (l : option L.state) (open : bool) : Prop :=
    match o with
    | C.Action_confirmed x => x = digest /\ l = Some L.Confirmed
    | C.Action_aborted Never_reached => l = None /\ open = false
    | C.Action_aborted No_longer_held => False
    | C.Action_aborted Lane_failed => l = Some L.Failed_before_effect
    | C.Action_aborted Lane_unknown => l = Some L.Outcome_unknown
    end.

  Definition ledger_agrees (p : phase) (l : option L.state) (open : bool) : Prop :=
    match p with
    | C.Preparing_dispatch => True
    | C.Dispatched_to_worker => l <> None
    | C.Settled_pending_emit o => outcome_agrees o l open
    | C.Emitted o => outcome_agrees o l open
    end.

  Definition agrees (w : world) : Prop :=
    count_agrees (lane w) (calls w) /\
    ledger_agrees (ledger w) (lane w) (act_open w).

  Lemma start_agrees : agrees start.
  Proof. split; simpl; [reflexivity | exact I]. Qed.

  Lemma step_keeps_agreement w m :
    normal m = true -> agrees w -> agrees (step w m).
  Proof.
    destruct w as [p l a n]; unfold agrees; simpl; intros N [Hc Hl].
    destruct m as [| | e | | | |]; simpl in *; try discriminate.
    - destruct a; destruct l as [s |]; simpl; try (split; assumption).
      split; [exact Hc |].
      destruct p as [| | [x | []] | [x | []]]; simpl in *;
        intuition (try discriminate).
    - split; [exact Hc |].
      destruct p as [| | [x | []] | [x | []]]; simpl in *; intuition.
    - destruct l as [s |]; simpl; [| split; assumption].
      split.
      + destruct s; destruct e as [| | status | | |]; try destruct status;
          simpl in *; unfold L.step; simpl; lia.
      + destruct p as [| | [x | []] | [x | []]]; simpl in *;
          try exact I; try discriminate; try contradiction;
          try (match goal with J : _ /\ _ |- _ => destruct J as [E K] end;
               try discriminate; inversion K; subst; split; reflexivity);
          try (inversion Hl; subst; reflexivity).
    - destruct a; simpl; [split; assumption |].
      split; [exact Hc |].
      destruct p as [| | [x | []] | [x | []]];
        destruct l as [[| | | |] |];
        unfold read, apply, C.read; simpl in *;
        intuition (try discriminate; try congruence).
    - split; [exact Hc |].
      destruct p as [| | [x | []] | [x | []]]; simpl in *; assumption.
  Qed.

  Lemma run_keeps_agreement : forall ms w,
    forallb normal ms = true -> agrees w -> agrees (run w ms).
  Proof.
    induction ms as [| m rest IH]; intros w N A; simpl; [exact A |].
    simpl in N. apply andb_true_iff in N. destruct N as [Nm Nrest].
    apply IH; [exact Nrest | apply step_keeps_agreement; assumption].
  Qed.

  Theorem the_worker_runs_a_request_at_most_once ms :
    forallb normal ms = true -> calls (run start ms) <= 1.
  Proof.
    intros N. destruct (run_keeps_agreement ms start N start_agrees) as [Hc _].
    destruct (lane (run start ms)) as [[| | | |] |]; simpl in Hc; lia.
  Qed.

  Theorem a_published_completion_ran_once_and_confirmed ms x :
    forallb normal ms = true ->
    C.recorded (ledger (run start ms)) = Some (C.Action_confirmed x) ->
    x = digest /\
    lane (run start ms) = Some L.Confirmed /\
    calls (run start ms) = 1.
  Proof.
    intros N H.
    destruct (run_keeps_agreement ms start N start_agrees) as [Hc Hl].
    destruct (ledger (run start ms)) as [| | o | o]; simpl in H;
      try discriminate; inversion H; subst; simpl in Hl;
      destruct Hl as [E K]; rewrite K in Hc; simpl in Hc; auto.
  Qed.

  (** The theorem above is not empty. In this history the Act returns a
      queued receipt, the host reads it, the worker confirms, and the host
      reads again and closes the ledger. *)
  Theorem a_confirmed_run_reaches_a_published_completion :
    let ms :=
      [Lane_takes; Act_returns; Read_worker; Lane_event L.Dispatch_recorded;
       Lane_event (L.Package_answered L.Package_confirmed);
       Read_worker; Mark_emitted] in
    forallb normal ms = true /\
    ledger (run start ms) = C.Emitted (C.Action_confirmed digest) /\
    lane (run start ms) = Some L.Confirmed /\
    calls (run start ms) = 1.
  Proof. split; [| split; [| split]]; reflexivity. Qed.

  Theorem a_never_reached_ledger_means_no_receipt_and_no_run ms :
    forallb normal ms = true ->
    C.recorded (ledger (run start ms)) = Some (C.Action_aborted Never_reached) ->
    lane (run start ms) = None /\ calls (run start ms) = 0.
  Proof.
    intros N H.
    destruct (run_keeps_agreement ms start N start_agrees) as [Hc Hl].
    destruct (ledger (run start ms)) as [| | o | o]; simpl in H;
      try discriminate; inversion H; subst; simpl in Hl;
      destruct Hl as [K _]; rewrite K in Hc; simpl in Hc; auto.
  Qed.

  Lemma reading_keeps_an_outcome p l o :
    C.recorded p = Some o -> C.recorded (read p l) = Some o.
  Proof.
    destruct p as [| | [x | r] | [x | r]]; simpl; intros H;
      try discriminate; exact H.
  Qed.

  Lemma emitting_keeps_an_outcome (p : phase) o :
    C.recorded p = Some o ->
    C.recorded (apply (C.mark_emitted p) p) = Some o.
  Proof.
    destruct p as [| | previous | previous]; simpl; intros H;
      try discriminate; exact H.
  Qed.

  (** This one holds for every move, the two forbidden ones included. *)
  Theorem the_ledger_keeps_its_outcome : forall ms w o,
    C.recorded (ledger w) = Some o ->
    C.recorded (ledger (run w ms)) = Some o.
  Proof.
    induction ms as [| m rest IH]; intros w o H; simpl; [exact H |].
    apply IH. destruct w as [p l a n]. simpl in H.
    destruct m as [| | e | | | |]; simpl.
    - destruct a; destruct l as [s |]; simpl; exact H.
    - exact H.
    - destruct l as [s |]; simpl; exact H.
    - destruct a; simpl; [exact H | apply reading_keeps_an_outcome; exact H].
    - apply emitting_keeps_an_outcome. exact H.
    - apply reading_keeps_an_outcome. exact H.
    - exact H.
  Qed.

  (** A restart ends every worker lifetime. One read and one closing step
      then leave no ledger open. *)
  Theorem a_restart_closes_every_open_ledger w :
    act_open w = false ->
    exists o,
      ledger (run w [Lane_event L.Owner_gone; Read_worker; Mark_emitted])
      = C.Emitted o.
  Proof.
    destruct w as [p l a n]; simpl; intros A; subst a.
    destruct p as [| | [x | r] | [x | r]]; destruct l as [[| | | |] |];
      simpl; eexists; reflexivity.
  Qed.

  (** * What the two premises are worth *)

  Theorem reading_during_the_act_lets_an_aborted_request_run :
    let w :=
      run start
        [Read_during_act; Lane_takes; Act_returns;
         Lane_event L.Dispatch_recorded] in
    C.recorded (ledger w) = Some (C.Action_aborted Never_reached) /\
    calls w = 1.
  Proof. split; reflexivity. Qed.

  (** The ledger had not read the Lane yet: it closes as never reached. *)
  Theorem removing_a_receipt_hides_a_confirmed_run :
    let w :=
      run start
        [Lane_takes; Act_returns; Lane_event L.Dispatch_recorded;
         Lane_event (L.Package_answered L.Package_confirmed);
         Receipt_removed; Read_worker] in
    C.recorded (ledger w) = Some (C.Action_aborted Never_reached) /\
    calls w = 1.
  Proof. split; reflexivity. Qed.

  (** The ledger had read the Lane once: it closes as unknown, and the
      confirmed result is never published. *)
  Theorem removing_a_receipt_loses_a_confirmed_result :
    let w :=
      run start
        [Lane_takes; Act_returns; Read_worker; Lane_event L.Dispatch_recorded;
         Lane_event (L.Package_answered L.Package_confirmed);
         Receipt_removed; Read_worker] in
    C.recorded (ledger w) = Some (C.Action_aborted No_longer_held) /\
    calls w = 1.
  Proof. split; reflexivity. Qed.
End Joined.
