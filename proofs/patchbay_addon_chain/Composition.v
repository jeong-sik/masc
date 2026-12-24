(** The Lane's receipt and the patchbay's ledger for one request, together.

    The ledger opens when the patchbay sends the action. The Lane writes its
    receipt before it queues the request, and the host later reads the Lane's
    store and moves the ledger. The two files are written by different
    modules under different locks, so what they say together is a property
    of the histories, not of either table.

    The Lane also keeps one record of the instance itself, its binding, and
    removes an instance's records once a newer instance replaced it. A read
    that finds no receipt looks for that record next ([seen]).

    The theorems are about the histories in which six things hold:
    - the pass that opens the ledger hands the action to the Lane at most once
      ([act_open], [taken]);
    - a send the host closes without reading the Lane left no receipt there
      ([Act_not_taken]);
    - the host reads the Lane only after that send returned ([Read_worker]);
    - an instance's receipts are removed only after its record
      ([Receipts_removed]);
    - a record that was removed is not written again;
    - once its receipts are removed, the request makes no further step in
      the Lane.

    None of the six follows from the tables: the product has to keep them.
    The driver calls the Lane in one place, for the pass that opened the
    ledger, and its tests hold it to that. Which pass opens the ledger is the
    ledger's own table ([Passes] at the end of this file). The Lane stores
    the first receipt of a request in one place. A send that got that far is
    answered as taken or as a failed write, never as refused or as having no
    worker. A refusal that meets a receipt is for another requester or
    input, and that receipt takes an earlier send. This keeps the second.
    [ledger_mutex] keeps the third for a send made in the Lane's owner
    domain; no send from another domain was found, and the search did not
    follow every call. [remove_superseded] keeps the fourth: it leaves the
    folders of an instance whose record it could not remove. With the server
    stopped, a person removes them: for a receipt file it cannot read, the
    deployment preflight names the instance's record to delete and then that
    file.
    [remove_superseded] removes the records of no instance that is live,
    which keeps the sixth for the worker's loop. Two writes are outside it.
    When saving a terminal receipt failed, the Lane keeps that receipt in
    memory and the next read writes it, also after the receipts were
    removed. A read that settles a receipt no worker owns writes it after it
    loaded the file, and the removal can come in between. Such a receipt is
    failed-before-effect or outcome-unknown, never confirmed, and a ledger
    that is still open then closes as that receipt says. [persist] keeps
    the fifth for the writes an instance makes of its own record: it writes
    none for an instance the Lane no longer holds, and [release_detached]
    lets an instance go only after a write that began earlier has landed.
    A recovery writes the record of an instance it is cleaning up
    ([historical_detach], [publish_cleanup]); no such write after a removal
    was found.
    [Read_during_act], [Receipts_removed_first] and [Record_rewritten] are
    the moves that break the third, fourth and fifth, and the last three
    theorems show what each one costs.

    Design: docs/rfc/RFC-an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did.md
    §3.1 gives the moves, §3.2 and §3.3 the theorems, §3.5 the premises the
    product has to keep. *)

From Stdlib Require Import List Bool Arith Lia.
From MascLaneAction Require LaneActionLaws.
From MascPatchbayAddonChain Require PatchbayAddonChainLaws.
Import ListNotations.
Module L := LaneActionLaws.
Module C := PatchbayAddonChainLaws.

(** Why the host closes a request without a confirmed result.

    - [Never_reached]: the ledger was preparing, and the instance's record is
      on disk with no receipt for the request.
    - [Records_removed]: the ledger was preparing, and neither a receipt nor
      the instance's record is on disk.
    - [No_longer_held]: the ledger had read a receipt, and none is on disk
      now.
    - [Lane_failed], [Lane_unknown]: what the Lane's receipt says. *)
Inductive reason :=
  | Never_reached
  | Records_removed
  | No_longer_held
  | Lane_failed
  | Lane_unknown.

Definition reason_eqb (a b : reason) : bool :=
  match a, b with
  | Never_reached, Never_reached => true
  | Records_removed, Records_removed => true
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

  (** [lane] is the receipt, [bound] whether the instance's record is on
      disk, and [taken] whether the send handed the request to the Lane. *)
  Record world := World
    { ledger : phase
    ; lane : option L.state
    ; bound : bool
    ; taken : bool
    ; act_open : bool
    ; calls : nat
    }.

  (** The driver picks an instance that is live, and the Lane writes an
      instance's record before it lists the instance as live. *)
  Definition start : world :=
    World C.Preparing_dispatch None true false true 0.

  (** - [Act_not_taken]: the send comes back without the Lane having taken
        the request, and the host closes the ledger as never reached without
        reading the Lane. [Patchbay_addon_driver.send] does so when it could
        not build the request, when the Lane has no worker for it, and when
        the Lane refused it.
      - [Record_removed]: the instance's record leaves the disk.
      - [Receipts_removed]: its receipts leave, which the Lane does only
        after the record left.
      - [Receipts_removed_first]: its receipts leave while the record stays.
      - [Record_rewritten]: a record is written for the instance again. *)
  Inductive move :=
    | Lane_takes
    | Act_returns
    | Act_not_taken
    | Lane_event (e : L.event)
    | Read_worker
    | Mark_emitted
    | Record_removed
    | Receipts_removed
    | Read_during_act
    | Receipts_removed_first
    | Record_rewritten.

  Definition normal (m : move) : bool :=
    match m with
    | Lane_takes => true
    | Act_returns => true
    | Act_not_taken => true
    | Lane_event _ => true
    | Read_worker => true
    | Mark_emitted => true
    | Record_removed => true
    | Receipts_removed => true
    | Read_during_act => false
    | Receipts_removed_first => false
    | Record_rewritten => false
    end.

  Definition apply (s : C.step D reason) (p : phase) : phase :=
    match s with
    | C.Stays => p
    | C.Moves after => after
    | C.Conflict => p
    end.

  (** [Lane_addon_action_dispatch.retained_action]: the receipt first, and the
      instance's record only when there is none. *)
  Definition seen (w : world) : C.reading D reason :=
    match lane w with
    | Some s => C.Holds (view s)
    | None => if bound w then C.Holds_none else C.Records_gone
    end.

  (** [Patchbay_addon_driver.advance], by the ledger's own [read]: what the
      ledger owes decides whether the Lane is asked at all, and the table says
      what a store without a receipt comes to. *)
  Definition read (p : phase) (l : C.reading D reason) : phase :=
    apply
      (C.read d_eqb reason_eqb Never_reached No_longer_held Records_removed
         p l)
      p.

  Definition step (w : world) (m : move) : world :=
    match m with
    | Lane_takes =>
      match act_open w, taken w with
      | true, false =>
        World (ledger w) (Some L.Queued) (bound w) true true (calls w)
      | _, _ => w
      end
    | Act_returns =>
      World (ledger w) (lane w) (bound w) (taken w) false (calls w)
    | Act_not_taken =>
      match act_open w, taken w with
      | true, false =>
        World
          (apply
             (C.abort_before_worker d_eqb reason_eqb (ledger w) Never_reached)
             (ledger w))
          (lane w) (bound w) false false (calls w)
      | _, _ => w
      end
    | Lane_event e =>
      match lane w with
      | None => w
      | Some s =>
        World (ledger w) (Some (L.step s e)) (bound w) (taken w) (act_open w)
          (calls w + (if L.calls_worker s e then 1 else 0))
      end
    | Read_worker =>
      if act_open w
      then w
      else
        World (read (ledger w) (seen w)) (lane w) (bound w) (taken w) false
          (calls w)
    | Mark_emitted =>
      World (apply (C.mark_emitted (ledger w)) (ledger w)) (lane w) (bound w)
        (taken w) (act_open w) (calls w)
    | Record_removed =>
      World (ledger w) (lane w) false (taken w) (act_open w) (calls w)
    | Receipts_removed =>
      if bound w
      then w
      else World (ledger w) None false (taken w) (act_open w) (calls w)
    | Read_during_act =>
      World (read (ledger w) (seen w)) (lane w) (bound w) (taken w)
        (act_open w) (calls w)
    | Receipts_removed_first =>
      World (ledger w) None (bound w) (taken w) (act_open w) (calls w)
    | Record_rewritten =>
      World (ledger w) (lane w) true (taken w) (act_open w) (calls w)
    end.

  Fixpoint run (w : world) (ms : list move) : world :=
    match ms with
    | [] => w
    | m :: rest => run (step w m) rest
    end.

  (** * What the two files say together *)

  Definition count_agrees (l : option L.state) (t : bool) (n : nat) : Prop :=
    match l with
    | None => if t then n <= 1 else n = 0
    | Some L.Queued => n = 0
    | Some L.Running => n = 1
    | Some L.Confirmed => n = 1
    | Some L.Failed_before_effect => n <= 1
    | Some L.Outcome_unknown => n <= 1
    end.

  (** A confirmed result stays tied to the one run after its receipt is
      removed. A never-reached ledger stays tied to a request the Lane never
      took. The other reasons say only that the result is not known. *)
  Definition outcome_agrees (o : C.outcome D reason) (w : world) : Prop :=
    match o with
    | C.Action_confirmed x =>
      x = digest /\ taken w = true /\ calls w = 1 /\
      (lane w = Some L.Confirmed \/ lane w = None)
    | C.Action_aborted Never_reached => taken w = false /\ act_open w = false
    | C.Action_aborted Records_removed => True
    | C.Action_aborted No_longer_held => True
    | C.Action_aborted Lane_failed => True
    | C.Action_aborted Lane_unknown => True
    end.

  Definition ledger_agrees (w : world) : Prop :=
    match C.recorded (ledger w) with
    | None => True
    | Some o => outcome_agrees o w
    end.

  (** The third part is where the order of the two removals is used: a
      request the Lane took has no receipt only after its record left. *)
  Definition agrees (w : world) : Prop :=
    count_agrees (lane w) (taken w) (calls w) /\
    (taken w = false -> lane w = None) /\
    (taken w = true -> lane w = None -> bound w = false) /\
    ledger_agrees w.

  Lemma start_agrees : agrees start.
  Proof.
    unfold agrees, start, ledger_agrees; simpl.
    split; [reflexivity |].
    split; [intros _; reflexivity |].
    split; [intros K; discriminate K | exact I].
  Qed.

  Ltac split_all := repeat match goal with |- _ /\ _ => split end.

  Lemma step_keeps_agreement w m :
    normal m = true -> agrees w -> agrees (step w m).
  Proof.
    destruct w as [p l b t a n]; unfold agrees, ledger_agrees; simpl.
    intros N [Hc [Ht [Hb Hl]]].
    destruct m as [| | | e | | | | | | |]; simpl in *; try discriminate N.
    - (* Lane_takes: the request is taken once, while the send is open. *)
      destruct a, t; simpl; try (split_all; assumption).
      pose proof (Ht eq_refl) as E. subst l. simpl in Hc.
      split_all.
      + exact Hc.
      + intros K. discriminate K.
      + intros _ K. discriminate K.
      + destruct p as [| | [x | []] | [x | []]]; simpl in *; try exact I;
          first
            [ destruct Hl as [_ [K _]]; discriminate K
            | destruct Hl as [_ K]; discriminate K ].
    - (* Act_returns *)
      split_all; try assumption.
      destruct p as [| | [x | []] | [x | []]]; simpl in *; try exact I;
        try exact Hl.
      + destruct Hl as [K _]. split; [exact K | reflexivity].
      + destruct Hl as [K _]. split; [exact K | reflexivity].
    - (* Act_not_taken: the send is over and the Lane holds nothing. *)
      destruct a, t; simpl; try (split_all; assumption).
      pose proof (Ht eq_refl) as E. subst l. simpl in Hc.
      split_all.
      + exact Hc.
      + intros _. reflexivity.
      + intros K. discriminate K.
      + destruct p as [| | [x | r] | [x | r]]; unfold apply; simpl in *;
          repeat match goal with
                 | |- context [if ?c then _ else _] => destruct c
                 end;
          simpl;
          first
            [ exact I
            | split; reflexivity
            | destruct Hl as [_ [K _]]; discriminate K
            | destruct r; simpl; first [exact I | split; reflexivity] ].
    - (* Lane_event *)
      destruct l as [s |]; simpl; [| split_all; assumption].
      split_all.
      + destruct s; destruct e as [| | status | | | |]; try destruct status;
          simpl in *; unfold L.step; simpl; lia.
      + intros K. discriminate (Ht K).
      + intros _ K. discriminate K.
      + destruct p as [| | [x | []] | [x | []]]; simpl in *; try exact I;
          first
            [ destruct Hl as [K _]; discriminate (Ht K)
            | destruct Hl as [E [T [K [S | S]]]]; [| discriminate S];
              injection S as S'; subst s;
              destruct e as [| | status | | | |]; try destruct status;
              simpl; unfold L.step; simpl;
              (split_all; [exact E | exact T | lia | left; reflexivity]) ].
    - (* Read_worker: the send returned. *)
      destruct a; simpl; [split_all; assumption |].
      split_all; try assumption.
      destruct p as [| | [x | r] | [x | r]];
        destruct l as [[| | | |] |]; destruct b;
        unfold read, apply, seen; simpl in *;
        first
          [ exact I
          | exact Hl
          | destruct t; [| discriminate (Ht eq_refl)];
            split_all; [reflexivity | reflexivity | exact Hc | left; reflexivity]
          | destruct t;
            [discriminate (Hb eq_refl eq_refl) | split; reflexivity] ].
    - (* Mark_emitted *)
      split_all; try assumption.
      destruct p as [| | o | o]; simpl in *; try exact I; exact Hl.
    - (* Record_removed *)
      split_all; try assumption.
      intros _ _. reflexivity.
    - (* Receipts_removed: only after the record left. *)
      destruct b; simpl; [split_all; assumption |].
      split_all.
      + destruct l as [[| | | |] |]; destruct t; simpl in *;
          first [lia | discriminate (Ht eq_refl)].
      + intros _. reflexivity.
      + intros _ _. reflexivity.
      + destruct p as [| | [x | r] | [x | r]]; simpl in *; try exact I;
          first
            [ exact Hl
            | destruct Hl as [E [T [K _]]];
              split_all; [exact E | exact T | exact K | right; reflexivity] ].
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
    destruct (lane (run start ms)) as [[| | | |] |];
      destruct (taken (run start ms)); simpl in Hc; lia.
  Qed.

  (** The receipt says so for as long as the Lane keeps it. Once it is gone,
      the instance's record is gone too. *)
  Theorem a_published_completion_ran_once_and_confirmed ms x :
    forallb normal ms = true ->
    C.recorded (ledger (run start ms)) = Some (C.Action_confirmed x) ->
    x = digest /\
    calls (run start ms) = 1 /\
    (lane (run start ms) = Some L.Confirmed \/
     (lane (run start ms) = None /\ bound (run start ms) = false)).
  Proof.
    intros N H.
    destruct (run_keeps_agreement ms start N start_agrees) as [_ [_ [Hb Hl]]].
    unfold ledger_agrees in Hl. rewrite H in Hl. simpl in Hl.
    destruct Hl as [E [T [K S]]].
    split; [exact E | split; [exact K |]].
    destruct S as [S | S].
    - left. exact S.
    - right. split; [exact S | exact (Hb T S)].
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

  (** The removals are among the moves: a ledger closes as never reached
      only for a request the Lane never took. *)
  Theorem a_never_reached_ledger_means_no_receipt_and_no_run ms :
    forallb normal ms = true ->
    C.recorded (ledger (run start ms)) = Some (C.Action_aborted Never_reached) ->
    taken (run start ms) = false /\
    lane (run start ms) = None /\
    calls (run start ms) = 0.
  Proof.
    intros N H.
    destruct (run_keeps_agreement ms start N start_agrees)
      as [Hc [Ht [_ Hl]]].
    unfold ledger_agrees in Hl. rewrite H in Hl. simpl in Hl.
    destruct Hl as [K _]. specialize (Ht K).
    rewrite Ht, K in Hc. simpl in Hc.
    split; [exact K | split; [exact Ht | exact Hc]].
  Qed.

  (** A request the worker ran and whose records the Lane then removed, read
      by a ledger that had not read the Lane yet: the ledger closes as
      records removed, not as never reached. *)
  Theorem removed_records_close_a_preparing_ledger_as_unknown :
    let ms :=
      [Lane_takes; Act_returns; Lane_event L.Dispatch_recorded;
       Lane_event (L.Package_answered L.Package_confirmed);
       Record_removed; Receipts_removed; Read_worker] in
    forallb normal ms = true /\
    C.recorded (ledger (run start ms))
    = Some (C.Action_aborted Records_removed) /\
    calls (run start ms) = 1.
  Proof. split; [| split]; reflexivity. Qed.

  (** The same removal after the ledger had read the Lane once: it closes as
      no longer held. In both histories the confirmed result is never
      published. *)
  Theorem removed_records_lose_a_confirmed_result :
    let ms :=
      [Lane_takes; Act_returns; Read_worker; Lane_event L.Dispatch_recorded;
       Lane_event (L.Package_answered L.Package_confirmed);
       Record_removed; Receipts_removed; Read_worker] in
    forallb normal ms = true /\
    C.recorded (ledger (run start ms))
    = Some (C.Action_aborted No_longer_held) /\
    calls (run start ms) = 1.
  Proof. split; [| split]; reflexivity. Qed.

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

  Lemma aborting_keeps_an_outcome (p : phase) r o :
    C.recorded p = Some o ->
    C.recorded (apply (C.abort_before_worker d_eqb reason_eqb p r) p) = Some o.
  Proof.
    destruct p as [| | previous | previous]; simpl; intros H;
      try discriminate; try exact H.
    destruct (C.outcome_eqb d_eqb reason_eqb previous (C.Action_aborted r));
      exact H.
  Qed.

  (** This one holds for every move, the three forbidden ones included. *)
  Theorem the_ledger_keeps_its_outcome : forall ms w o,
    C.recorded (ledger w) = Some o ->
    C.recorded (ledger (run w ms)) = Some o.
  Proof.
    induction ms as [| m rest IH]; intros w o H; simpl; [exact H |].
    apply IH. destruct w as [p l b t a n]. simpl in H.
    destruct m as [| | | e | | | | | | |]; simpl.
    - destruct a, t; simpl; exact H.
    - exact H.
    - destruct a, t; simpl; try exact H.
      apply aborting_keeps_an_outcome. exact H.
    - destruct l as [s |]; simpl; exact H.
    - destruct a; simpl; [exact H | apply reading_keeps_an_outcome; exact H].
    - apply emitting_keeps_an_outcome. exact H.
    - exact H.
    - destruct b; simpl; exact H.
    - apply reading_keeps_an_outcome. exact H.
    - exact H.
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
    destruct w as [p l b t a n]; simpl; intros A; subst a.
    destruct p as [| | [x | r] | [x | r]]; destruct l as [[| | | |] |];
      destruct b; simpl; eexists; reflexivity.
  Qed.

  (** * What the premises are worth *)

  Theorem reading_during_the_act_lets_an_aborted_request_run :
    let w :=
      run start
        [Read_during_act; Lane_takes; Act_returns;
         Lane_event L.Dispatch_recorded] in
    C.recorded (ledger w) = Some (C.Action_aborted Never_reached) /\
    calls w = 1.
  Proof. split; reflexivity. Qed.

  (** The receipts left while the instance's record stayed: the ledger reads
      an instance that holds none and closes as never reached. *)
  Theorem removing_receipts_before_the_record_hides_a_confirmed_run :
    let w :=
      run start
        [Lane_takes; Act_returns; Lane_event L.Dispatch_recorded;
         Lane_event (L.Package_answered L.Package_confirmed);
         Receipts_removed_first; Read_worker] in
    C.recorded (ledger w) = Some (C.Action_aborted Never_reached) /\
    calls w = 1.
  Proof. split; reflexivity. Qed.

  (** Both left in order, and a record was written for the instance again. *)
  Theorem a_rewritten_record_hides_a_confirmed_run :
    let w :=
      run start
        [Lane_takes; Act_returns; Lane_event L.Dispatch_recorded;
         Lane_event (L.Package_answered L.Package_confirmed);
         Record_removed; Receipts_removed; Record_rewritten; Read_worker] in
    C.recorded (ledger w) = Some (C.Action_aborted Never_reached) /\
    calls w = 1.
  Proof. split; reflexivity. Qed.
End Joined.

(** * One event, however often it is handed over

    The engine names a request by the patch, the cable, the subject and the
    event ([Patchbay_engine.addon_act_request_id]), and the request names its
    ledger file. A pass that brings a request reads that file and asks
    [claim_of] ([Patchbay_addon_chain.acquire_dispatch]). The host does both
    under [ledger_mutex] and holds it until the send returned, so a pass
    finds the ledger as the one before it left it. No code removes a ledger
    file.

    A second event with the same name would find the first one's ledger and
    not be sent. The name is a hash of the four parts with their lengths, and
    that two events never share one is an assumption about the hash. Nothing
    below needs it. *)
Section Passes.
  Variable D : Type.
  Variable d_eqb : D -> D -> bool.
  Variable digest : D.
  (** [Action] is what a request asks for: the patch, the cable, the add-on,
      the action, the subject and the input. *)
  Variables Request Action : Type.
  Variable same : Request -> Request -> bool.
  Variable same_action : Action -> Action -> bool.

  Definition file := (Action * world D)%type.
  Definition files := Request -> option file.
  Definition none : files := fun _ => None.

  Definition claimed (f : option file) (a : Action) : C.claim file :=
    C.claim_of (fun held brought => same_action (fst held) (fst brought))
      f (a, start D).

  (** - [Brought r a]: a pass brings the request [r] for [a].
      - [Within r m]: a move in the history of [r]. *)
  Inductive happening :=
    | Brought (r : Request) (a : Action)
    | Within (r : Request) (m : move).

  Definition normal_happening (h : happening) : bool :=
    match h with
    | Brought _ _ => true
    | Within _ m => normal m
    end.

  (** A pass that goes on reads the Lane when the ledger still waits on it.
      [Read_worker] leaves a ledger with an outcome as it is. *)
  Definition after (f : option file) (h : happening) : option file :=
    match h with
    | Brought _ a =>
      match claimed f a with
      | C.Opens => Some (a, start D)
      | C.Goes_on held =>
        Some (fst held, step D d_eqb digest (snd held) Read_worker)
      | C.Names_another => f
      end
    | Within _ m =>
      option_map (fun held => (fst held, step D d_eqb digest (snd held) m)) f
    end.

  Definition about (h : happening) : Request :=
    match h with
    | Brought r _ => r
    | Within r _ => r
    end.

  Definition happens (fs : files) (h : happening) : files :=
    fun r => if same r (about h) then after (fs r) h else fs r.

  Fixpoint all (fs : files) (hs : list happening) : files :=
    match hs with
    | [] => fs
    | h :: rest => all (happens fs h) rest
    end.

  Definition room (f : option file) : nat :=
    match f with
    | None => 1
    | Some _ => 0
    end.

  (** How many of the passes send the action of [r]: the ones that open its
      ledger. The driver sends for such a pass, and its [match] sends for no
      other. *)
  Definition sends_now (fs : files) (h : happening) (r : Request) : nat :=
    match h with
    | Brought q a =>
      if same r q
      then
        match claimed (fs r) a with
        | C.Opens => 1
        | C.Goes_on _ => 0
        | C.Names_another => 0
        end
      else 0
    | Within _ _ => 0
    end.

  Fixpoint sends (fs : files) (hs : list happening) (r : Request) : nat :=
    match hs with
    | [] => 0
    | h :: rest => sends_now fs h r + sends (happens fs h) rest r
    end.

  Lemma a_send_takes_the_room fs h r :
    sends_now fs h r + room (happens fs h r) <= room (fs r).
  Proof.
    unfold sends_now, happens, claimed, C.claim_of.
    destruct h as [q a | q m]; simpl; destruct (same r q);
      destruct (fs r) as [[held w] |]; simpl;
      try destruct (same_action held a); simpl; lia.
  Qed.

  (** Whatever happens in between, one pass sends the action of a request,
      and none does when the ledger was there before. *)
  Theorem a_request_is_sent_by_one_pass : forall hs fs r,
    sends fs hs r + room (all fs hs r) <= room (fs r).
  Proof.
    induction hs as [| h rest IH]; intros fs r; simpl; [lia |].
    specialize (IH (happens fs h) r).
    pose proof (a_send_takes_the_room fs h r). lia.
  Qed.

  Lemma one_more_move : forall ms w m,
    run D d_eqb digest w (ms ++ [m])
    = step D d_eqb digest (run D d_eqb digest w ms) m.
  Proof.
    induction ms as [| x rest IH]; intros w m; simpl;
      [reflexivity | apply IH].
  Qed.

  (** The ledger asks for what the pass that opened it asked for, and its
      history is one of those above. *)
  Definition one_history (r : Request) (hs : list happening) (f : option file) :
      Prop :=
    match f with
    | None => True
    | Some (a, w) =>
      In (Brought r a) hs /\
      exists ms,
        forallb normal ms = true /\ w = run D d_eqb digest (start D) ms
    end.

  Hypothesis same_exact : forall a b, same a b = true -> a = b.

  Lemma happening_keeps_one_history fs h before r :
    normal_happening h = true ->
    one_history r before (fs r) ->
    one_history r (before ++ [h]) (happens fs h r).
  Proof.
    intros N One.
    assert (Later : forall a, In (Brought r a) before ->
                              In (Brought r a) (before ++ [h])).
    { intros a Ha. apply in_or_app. left. exact Ha. }
    unfold happens. destruct (same r (about h)) eqn:Same.
    - apply same_exact in Same. subst r.
      unfold after, claimed, C.claim_of.
      destruct h as [q a | q m]; simpl in N;
        cbn [about] in *;
        destruct (fs q) as [[held w] |]; cbn [option_map fst snd].
      + destruct One as [Opened [ms [Nms E]]].
        destruct (same_action held a); split; try (apply Later; exact Opened).
        * exists (ms ++ [Read_worker]).
          rewrite forallb_app, Nms, one_more_move, E. split; reflexivity.
        * exists ms. split; assumption.
      + split.
        * apply in_or_app. right. left. reflexivity.
        * exists []. split; reflexivity.
      + destruct One as [Opened [ms [Nms E]]].
        split; [apply Later; exact Opened |].
        exists (ms ++ [m]). rewrite forallb_app, Nms, one_more_move, E.
        simpl. rewrite N. split; reflexivity.
      + exact I.
    - destruct (fs r) as [[held w] |]; [| exact I].
      destruct One as [Opened Rest].
      split; [apply Later; exact Opened | exact Rest].
  Qed.

  Lemma all_keep_one_history : forall hs fs before r,
    forallb normal_happening hs = true ->
    one_history r before (fs r) ->
    one_history r (before ++ hs) (all fs hs r).
  Proof.
    induction hs as [| h rest IH]; intros fs before r N One; simpl.
    - rewrite app_nil_r. exact One.
    - simpl in N. apply andb_true_iff in N. destruct N as [Nh Nrest].
      specialize (IH (happens fs h) (before ++ [h]) r Nrest
                    (happening_keeps_one_history fs h before r Nh One)).
      rewrite <- app_assoc in IH. exact IH.
  Qed.

  (** What the host knows of a request is one history of the kind above, from
      the pass that opened its ledger on. So every theorem about [run start]
      holds however often the event was handed over. *)
  Theorem every_ledger_is_one_history hs r a w :
    forallb normal_happening hs = true ->
    all none hs r = Some (a, w) ->
    In (Brought r a) hs /\
    exists ms,
      forallb normal ms = true /\ w = run D d_eqb digest (start D) ms.
  Proof.
    intros N F. pose proof (all_keep_one_history hs none [] r N I) as One.
    rewrite F in One. exact One.
  Qed.

  Theorem an_event_reaches_the_worker_at_most_once hs r a w :
    forallb normal_happening hs = true ->
    all none hs r = Some (a, w) ->
    calls D w <= 1.
  Proof.
    intros N F.
    destruct (every_ledger_is_one_history hs r a w N F) as [_ [ms [Nms E]]].
    subst w. apply the_worker_runs_a_request_at_most_once. exact Nms.
  Qed.

  (** A completion wakes whoever listens to it. However often the event that
      started the action was handed over, the worker ran once, and some pass
      asked for what the ledger names. *)
  Theorem a_completion_of_an_event_ran_once hs r a w x :
    forallb normal_happening hs = true ->
    all none hs r = Some (a, w) ->
    C.recorded (ledger D w) = Some (C.Action_confirmed x) ->
    x = digest /\ calls D w = 1 /\ In (Brought r a) hs.
  Proof.
    intros N F H.
    destruct (every_ledger_is_one_history hs r a w N F)
      as [Opened [ms [Nms E]]].
    subst w.
    destruct (a_published_completion_ran_once_and_confirmed
                D d_eqb digest ms x Nms H) as [X [K _]].
    repeat split; assumption.
  Qed.
End Passes.

(** One event is handed over four times: first, while the worker runs, after
    it confirmed, and after the ledger closed. The first pass sends, the
    worker runs once, and the ledger closes with its result. A pass that names
    the same request for another action opens nothing and sends nothing. *)
Theorem an_event_handed_over_four_times_runs_once :
  let brought := Brought nat nat 4 7 in
  let within := Within nat nat 4 in
  let hs :=
    [brought; within Lane_takes; within Act_returns;
     within (Lane_event L.Dispatch_recorded); brought; Brought nat nat 4 8;
     within (Lane_event (L.Package_answered L.Package_confirmed));
     brought; within Mark_emitted; brought] in
  forallb (normal_happening nat nat) hs = true /\
  sends nat Nat.eqb 9 nat nat Nat.eqb Nat.eqb (none nat nat nat) hs 4 = 1 /\
  option_map (fun f => (fst f, ledger nat (snd f), calls nat (snd f)))
    (all nat Nat.eqb 9 nat nat Nat.eqb Nat.eqb (none nat nat nat) hs 4)
  = Some (7, C.Emitted (C.Action_confirmed 9), 1).
Proof. repeat split. Qed.
