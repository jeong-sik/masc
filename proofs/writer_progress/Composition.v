(** Cross-suite composition, weak-fairness drain liveness, operator-act
    ticket coupling, counterexamples, and reachable executions. *)
From Stdlib Require Import List Bool Arith Lia.
From MascWriterQuestion Require WriterQuestionLaws.
From MascWriterRegistry Require WriterRegistryLaws.
From MascLibrarianBottom Require LibrarianBottomLaws.
From MascWriterObservation Require WriterObservationLaws Composition.
From MascLibrarianWidth Require LibrarianWidthLaws.
From MascTurnDelivery Require TurnDeliveryLaws.
From MascWriterRecovery Require WriterRecoveryLaws.
From MascWriterProgress Require WriterProgressLaws.
Import ListNotations.
Set Implicit Arguments.

Module Q  := WriterQuestionLaws.
Module W  := WriterRegistryLaws.
Module B  := LibrarianBottomLaws.
Module O  := WriterObservationLaws.
Module LW := LibrarianWidthLaws.
Module D  := TurnDeliveryLaws.
Module R  := WriterRecoveryLaws.
Module P  := WriterProgressLaws.

(** =====================================================================
    1. ReadsAllOnceRunning under weak fairness
    =====================================================================
    A weak-fairness trace theorem over the Running Writer cycle:
    - Idle / Asking / Resting (plus Non_running before Running stabilizes)
    - Finite turn arrivals, including lost hints recovered via Pulse.changed
    - Backpressure Hold / Unhold and Pulse_resting
    - Finite width refusals, transient rests, and recoverable worker
      exceptions routed through Completion.resolve / Completion.step
    - Arbitrary direct writes during Running
    ===================================================================== *)
Module Drain.

Inductive reply :=
  | Commit (take : nat)
  | Width_refuse
  | Transient_rest
  | Empty_read.

Definition is_reserved (b : bool) := b.
Definition failed_reply (_ : unit) := Transient_rest.

Local Abbreviation c_state := (@P.Completion.state reply).
Local Abbreviation c_outcome := (P.Completion.outcome reply bool).
Local Abbreviation c_resolve := (@P.Completion.resolve reply bool is_reserved failed_reply).
Local Abbreviation c_step := (@P.Completion.step reply bool is_reserved failed_reply).

Inductive phase :=
  | Non_running
  | Idle (seen : option nat)
  | Asking (ticket : c_state)
  | Resting.

Record state := State {
  mode     : phase;
  unread   : nat;
  file_ver : nat;
  hint     : bool;
  held     : bool;
  rev      : nat
}.

Definition is_running s :=
  match mode s with Non_running => false | _ => true end.

Definition is_idle s :=
  match mode s with Idle _ => true | _ => false end.

Definition start_running u fv h hl rv :=
  State (if 0 <? u then Asking P.Completion.Worker else Idle (Some fv)) u fv h hl rv.

Definition with_mode s m :=
  State m (unread s) (file_ver s) (hint s) (held s) (rev s).

Inductive event :=
  | Stutter
  | Enter_running (u fv : nat) (hl : bool) (rv : nat)
  | Leave_running
  | Turn_closed (added : nat) (deliver_hint : bool)
  | Handle_hint
  | Pulse_idle
  | Hold
  | Unhold
  | Pulse_resting
  | Worker_complete (outcome : c_outcome) (ahead : nat)
  | Service_earlier
  | Handle_ask
  | Direct_write.

Definition reply_valid u (ans : reply) :=
  match ans with
  | Commit k => 1 <= k <= u
  | Width_refuse => 0 < u
  | Transient_rest => True
  | Empty_read => u = 0
  end.

Inductive step : event -> state -> state -> Prop :=
  | S_stutter s :
      step Stutter s s
  | S_enter s u fv hl rv :
      mode s = Non_running ->
      step (Enter_running u fv hl rv) s (start_running u fv false hl rv)
  | S_leave s :
      step Leave_running s (State Non_running (unread s) (file_ver s) false (held s) (rev s))
  | S_turn s added deliver_hint :
      0 < added ->
      step (Turn_closed added deliver_hint) s
        (State (mode s) (unread s + added) (S (file_ver s))
          (if is_running s then hint s || deliver_hint else false) (held s) (rev s))
  | S_hint s :
      is_running s = true -> hint s = true ->
      step Handle_hint s
        (match mode s with
         | Idle _ => start_running (unread s) (file_ver s) false (held s) (rev s)
         | m => State m (unread s) (file_ver s) false (held s) (rev s)
         end)
  | S_pulse_idle s seen :
      mode s = Idle seen ->
      P.Pulse.changed Nat.eqb seen (Some (file_ver s)) = true ->
      step Pulse_idle s (start_running (unread s) (file_ver s) (hint s) (held s) (rev s))
  | S_hold s :
      held s = false ->
      step Hold s (State (mode s) (unread s) (file_ver s) (hint s) true (rev s))
  | S_unhold s :
      held s = true ->
      step Unhold s (State (mode s) (unread s) (file_ver s) (hint s) false (rev s))
  | S_pulse_resting s :
      mode s = Resting -> held s = false ->
      step Pulse_resting s (start_running (unread s) (file_ver s) (hint s) false (rev s))
  | S_worker s out ahead ans :
      mode s = Asking P.Completion.Worker ->
      c_step (P.Completion.Callback out ahead) P.Completion.Worker (P.Completion.Mailbox ans ahead) ->
      reply_valid (unread s) ans ->
      step (Worker_complete out ahead) s (with_mode s (Asking (P.Completion.Mailbox ans ahead)))
  | S_service_earlier s ans ahead :
      mode s = Asking (P.Completion.Mailbox ans (S ahead)) ->
      c_step P.Completion.Service (P.Completion.Mailbox ans (S ahead)) (P.Completion.Mailbox ans ahead) ->
      step Service_earlier s (with_mode s (Asking (P.Completion.Mailbox ans ahead)))
  | S_handle_ask s ans :
      mode s = Asking (P.Completion.Mailbox ans 0) ->
      c_step P.Completion.Service (P.Completion.Mailbox ans 0) P.Completion.Finished ->
      step Handle_ask s
        (match ans with
         | Commit k => start_running (unread s - k) (file_ver s) (hint s) (held s) (S (rev s))
         | Width_refuse => start_running (unread s) (file_ver s) (hint s) (held s) (rev s)
         | Transient_rest => with_mode s Resting
         | Empty_read => start_running (unread s) (file_ver s) (hint s) (held s) (rev s)
         end)
  | S_write s :
      is_running s = true ->
      step Direct_write s (State (mode s) (unread s) (file_ver s) (hint s) (held s) (S (rev s))).

Definition valid s :=
  (forall v, mode s = Idle (Some v) ->
     v <= file_ver s /\ (0 < unread s -> v < file_ver s)) /\
  (forall k n, mode s = Asking (P.Completion.Mailbox (Commit k) n) ->
     1 <= k <= unread s) /\
  mode s <> Asking P.Completion.Finished.

Lemma start_running_valid u fv h hl rv : valid (start_running u fv h hl rv).
Proof.
  unfold valid, start_running. destruct u as [|u]; cbn.
  - split; [intros v E; injection E as <-; split; lia|split; [intros; discriminate|discriminate]].
  - split; [intros; discriminate|split; [intros; discriminate|discriminate]].
Qed.

Theorem valid_preserved e s t : valid s -> step e s t -> valid t.
Proof.
  intros [Hi [Hc Hf]] S. destruct S; cbn in *.
  - exact (conj Hi (conj Hc Hf)).
  - apply start_running_valid.
  - unfold valid; cbn. split; [intros; discriminate|split; [intros; discriminate|discriminate]].
  - unfold valid; cbn. split; [|split; [|exact Hf]].
    + intros v E. destruct (Hi v E) as [L _]. split; [lia|intro; lia].
    + intros k n E. destruct (Hc k n E). lia.
  - destruct (mode s) eqn:M; try apply start_running_valid;
      unfold valid; cbn; exact (conj Hi (conj Hc Hf)).
  - apply start_running_valid.
  - exact (conj Hi (conj Hc Hf)).
  - exact (conj Hi (conj Hc Hf)).
  - apply start_running_valid.
  - unfold valid; cbn. split; [intros; discriminate|split; [|discriminate]].
    intros k n E. injection E as E1 E2. subst. exact H1.
  - unfold valid; cbn. split; [intros; discriminate|split; [|discriminate]].
    intros k n E. injection E as E1 E2. subst. exact (Hc k (S n) H).
  - destruct ans; try apply start_running_valid.
    unfold valid; cbn. split; [intros; discriminate|split; [intros; discriminate|discriminate]].
  - exact (conj Hi (conj Hc Hf)).
Qed.

Lemma idle_unread_changed s seen :
  valid s -> mode s = Idle seen -> 0 < unread s ->
  P.Pulse.changed Nat.eqb seen (Some (file_ver s)) = true.
Proof.
  intros [Hi _] M U. destruct seen as [v|]; [|reflexivity].
  destruct (Hi v M) as [_ Lt]. specialize (Lt U).
  cbn. rewrite negb_true_iff, Nat.eqb_neq. lia.
Qed.

(** Standard weak fairness: WF(A) == []<> (~ENABLED A \/ A). *)
Definition wf (run : nat -> state) (ev : nat -> event)
    (enabled : state -> Prop) (fired : event -> Prop) :=
  forall i, exists j, i <= j /\ (~ enabled (run j) \/ fired (ev j)).

Definition en_unhold s := held s = true.
Definition en_pulse_resting s := mode s = Resting /\ held s = false.
Definition en_pulse_idle s :=
  exists seen, mode s = Idle seen /\
    P.Pulse.changed Nat.eqb seen (Some (file_ver s)) = true.
Definition en_worker s := mode s = Asking P.Completion.Worker.
Definition en_service s :=
  exists ans n, mode s = Asking (P.Completion.Mailbox ans n).

Section FairTrace.
Variables (run : nat -> state) (ev : nat -> event).
Hypothesis Init_valid : valid (run 0).
Hypothesis Legal : forall i, step (ev i) (run i) (run (S i)).

(** <>[] Running *)
Variable t_run : nat.
Hypothesis Stay_running : forall i, t_run <= i -> is_running (run i) = true.

(** Finite arrivals, holds, width refusals, and transient rests/exceptions. *)
Variable t_quiet : nat.
Hypothesis No_arrivals :
  forall i a h, t_quiet <= i -> ev i <> Turn_closed a h.
Hypothesis No_holds :
  forall i, t_quiet <= i -> ev i <> Hold.
Hypothesis No_refusals_or_rests :
  forall i out n, t_quiet <= i -> ev i = Worker_complete out n ->
    c_resolve out <> P.Completion.Send Width_refuse /\
    c_resolve out <> P.Completion.Send Transient_rest.

(** Weak fairness of the five Running Writer progress actions. *)
Hypothesis WF_unhold :
  wf run ev en_unhold (fun e => e = Unhold).
Hypothesis WF_pulse_resting :
  wf run ev en_pulse_resting (fun e => e = Pulse_resting).
Hypothesis WF_pulse_idle :
  wf run ev en_pulse_idle (fun e => e = Pulse_idle).
Hypothesis WF_worker :
  wf run ev en_worker (fun e => exists out n, e = Worker_complete out n).
Hypothesis WF_service :
  wf run ev en_service (fun e => e = Service_earlier \/ e = Handle_ask).

Definition t0 := Nat.max t_run t_quiet.

Lemma valid_at i : valid (run i).
Proof.
  induction i as [|i IH]; [exact Init_valid|].
  exact (valid_preserved IH (Legal i)).
Qed.

Lemma running_at i : t0 <= i -> is_running (run i) = true.
Proof. intro H. apply Stay_running. unfold t0 in H. lia. Qed.

Lemma not_leave i : ev i = Leave_running -> t0 <= i -> False.
Proof.
  intros E H. pose proof (Legal i) as Hs. rewrite E in Hs.
  inversion Hs; subst.
  pose proof (running_at (i := S i) ltac:(lia)) as R.
  match goal with Hr : _ = run (S i) |- _ => rewrite <- Hr in R end.
  discriminate.
Qed.

Lemma not_enter i u fv hl rv : ev i = Enter_running u fv hl rv -> t0 <= i -> False.
Proof.
  intros E H. pose proof (Legal i) as Hs. rewrite E in Hs.
  inversion Hs; subst.
  pose proof (running_at H) as R. unfold is_running in R.
  match goal with Hm : mode (run i) = Non_running |- _ => rewrite Hm in R end.
  discriminate.
Qed.

Lemma not_turn i a h : ev i = Turn_closed a h -> t0 <= i -> False.
Proof. intros E H. exact (No_arrivals (i := i) (a := a) (h := h) ltac:(unfold t0 in H; lia) E). Qed.

Lemma not_hold i : ev i = Hold -> t0 <= i -> False.
Proof. intros E H. exact (No_holds (i := i) ltac:(unfold t0 in H; lia) E). Qed.

Lemma unread_nonincreasing i : t0 <= i -> unread (run (S i)) <= unread (run i).
Proof.
  intro H. pose proof (Legal i) as Hs.
  inversion Hs; subst; cbn; try lia.
  - exfalso. eapply not_enter; [eauto|lia].
  - exfalso. eapply not_turn; [eauto|lia].
  - destruct (mode (run i)); cbn; lia.
  - destruct ans; cbn; lia.
Qed.

Lemma unread_mono i j : t0 <= i -> i <= j -> unread (run j) <= unread (run i).
Proof.
  intros H L. induction L as [|m L IH]; [lia|].
  pose proof (unread_nonincreasing (i := m) ltac:(lia)). lia.
Qed.

Lemma held_false_stays i j :
  t0 <= i -> i <= j -> held (run i) = false -> held (run j) = false.
Proof.
  intros H L F. induction L as [|m L IH]; [exact F|].
  pose proof (Legal m) as Hs.
  inversion Hs; subst; cbn in *; try exact IH; try reflexivity.
  - exfalso. eapply not_enter; [eauto|lia].
  - destruct (mode (run m)); cbn; exact IH.
  - exfalso. eapply not_hold; [eauto|lia].
  - destruct ans; cbn; exact IH.
Qed.

Lemma eventually_unheld i :
  t0 <= i -> exists j, i <= j /\ forall k, j <= k -> held (run k) = false.
Proof.
  intro H. destruct (WF_unhold i) as [j [L [N|F]]].
  - destruct (held (run j)) eqn:E; [exfalso; apply N; exact E|].
    exists j. split; [exact L|]. intros k K.
    exact (held_false_stays (i := j) ltac:(lia) K E).
  - pose proof (Legal j) as Hs. rewrite F in Hs. inversion Hs; subst.
    exists (S j). split; [lia|]. intros k K.
    apply (held_false_stays (i := S j) ltac:(lia) K).
    match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr; reflexivity end.
Qed.

Ltac rule_out_t0 :=
  first [ exfalso; eapply not_enter; [symmetry; eassumption|lia]
        | exfalso; eapply not_leave; [symmetry; eassumption|lia]
        | exfalso; eapply not_turn; [symmetry; eassumption|lia]
        | exfalso; eapply not_hold; [symmetry; eassumption|lia]
        | exfalso; eapply not_enter; [eassumption|lia]
        | exfalso; eapply not_leave; [eassumption|lia]
        | exfalso; eapply not_turn; [eassumption|lia]
        | exfalso; eapply not_hold; [eassumption|lia] ].

Ltac step_next q :=
  let Hs := fresh "Hs" in
  pose proof (Legal q) as Hs;
  inversion Hs; subst;
  try match goal with Hr : _ = run (S q) |- _ => rewrite <- Hr end;
  cbn in *.

Lemma mailbox_drains i ans ahead :
  t0 <= i -> mode (run i) = Asking (P.Completion.Mailbox ans ahead) ->
  exists j, i <= j /\
    mode (run j) = Asking (P.Completion.Mailbox ans 0) /\
    unread (run j) = unread (run i) /\
    ev j = Handle_ask.
Proof.
  revert i. induction ahead as [|n IH]; intros i H M.
  - assert (Stay : forall k, i <= k ->
        (mode (run k) = Asking (P.Completion.Mailbox ans 0) /\ unread (run k) = unread (run i)) \/
        exists m, i <= m /\ m < k /\
          mode (run m) = Asking (P.Completion.Mailbox ans 0) /\
          unread (run m) = unread (run i) /\ ev m = Handle_ask).
    { intros k K. induction K as [|q Q IHq]; [left; auto|].
      destruct IHq as [[Mq Uq]|Ex];
        [|right; destruct Ex as [m ?]; exists m; intuition lia].
      step_next q; try (left; split; [exact Mq|exact Uq]);
        try congruence; try rule_out_t0.
      - rewrite Mq. left. split; [reflexivity|exact Uq].
      - right. exists q. repeat split; try lia; auto. }
    destruct (WF_service i) as [j [L [N|A]]].
    + destruct (Stay j L) as [[Mj _]|[m ?]].
      * exfalso. apply N. exists ans, 0. exact Mj.
      * exists m. intuition lia.
    + destruct (Stay j L) as [[Mj Uj]|[m ?]].
      * destruct A as [Se|Ha].
        -- pose proof (Legal j) as Hs. rewrite Se in Hs. inversion Hs; congruence.
        -- exists j. repeat split; auto.
      * exists m. intuition lia.
  - assert (StepDown : exists k, i <= k /\
        mode (run (S k)) = Asking (P.Completion.Mailbox ans n) /\
        unread (run (S k)) = unread (run i)).
    { assert (Stay : forall k, i <= k ->
          (mode (run k) = Asking (P.Completion.Mailbox ans (S n)) /\ unread (run k) = unread (run i)) \/
          exists m, i <= m /\ m < k /\
            mode (run (S m)) = Asking (P.Completion.Mailbox ans n) /\
            unread (run (S m)) = unread (run i)).
      { intros k K. induction K as [|q Q IHq]; [left; auto|].
        destruct IHq as [[Mq Uq]|Ex];
          [|right; destruct Ex as [m ?]; exists m; intuition lia].
        step_next q; try (left; split; [exact Mq|exact Uq]);
          try congruence; try rule_out_t0.
        - rewrite Mq. left. split; [reflexivity|exact Uq].
        - right. exists q.
          match goal with Hm : mode (run q) = Asking (P.Completion.Mailbox _ (S _)) |- _ =>
            rewrite Mq in Hm; injection Hm as <- <- end.
          match goal with Hr : _ = run (S q) |- _ => rewrite <- Hr end.
          repeat split; try lia; cbn; auto. }
      destruct (WF_service i) as [j [L [N|A]]].
      - destruct (Stay j L) as [[Mj _]|[m ?]].
        + exfalso. apply N. exists ans, (S n). exact Mj.
        + exists m. intuition lia.
      - destruct (Stay j L) as [[Mj Uj]|[m ?]].
        + destruct A as [Se|Ha].
          * pose proof (Legal j) as Hs. rewrite Se in Hs. inversion Hs; subst.
            match goal with Hm : mode (run j) = Asking (P.Completion.Mailbox _ (S _)) |- _ =>
              rewrite Mj in Hm; injection Hm as <- <- end.
            exists j.
            match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
            repeat split; try lia; cbn; auto.
          * pose proof (Legal j) as Hs. rewrite Ha in Hs. inversion Hs; congruence.
        + exists m. intuition lia. }
    destruct StepDown as [k [Lk [Mk Uk]]].
    destruct (IH (S k) ltac:(lia) Mk) as [j [Lj [Mj [Uj Ej]]]].
    exists j. repeat split; [lia|exact Mj|congruence|exact Ej].
Qed.

Lemma worker_completes i :
  t0 <= i -> mode (run i) = Asking P.Completion.Worker ->
  exists j ans ahead, i <= j /\
    mode (run (S j)) = Asking (P.Completion.Mailbox ans ahead) /\
    unread (run (S j)) = unread (run i) /\
    reply_valid (unread (run i)) ans /\
    ans <> Width_refuse /\ ans <> Transient_rest.
Proof.
  intros H M.
  assert (Stay : forall k, i <= k ->
      (mode (run k) = Asking P.Completion.Worker /\ unread (run k) = unread (run i)) \/
      exists m out ahead ans, i <= m /\ m < k /\
        ev m = Worker_complete out ahead /\
        mode (run (S m)) = Asking (P.Completion.Mailbox ans ahead) /\
        unread (run (S m)) = unread (run i) /\
        reply_valid (unread (run i)) ans /\
        c_resolve out = P.Completion.Send ans).
  { intros k K. induction K as [|q Q IHq]; [left; auto|].
    destruct IHq as [[Mq Uq]|Ex];
      [|right; destruct Ex as [m [out [ah [ans ?]]]]; exists m, out, ah, ans; intuition lia].
    step_next q; try (left; split; [exact Mq|exact Uq]);
      try congruence; try rule_out_t0.
    - rewrite Mq. left. split; [reflexivity|exact Uq].
    - right. exists q, out, ahead, ans.
      match goal with Hr : _ = run (S q) |- _ => rewrite <- Hr end.
      repeat split; try lia; cbn; auto.
      + now rewrite <- Uq.
      + match goal with Hc : c_step _ _ _ |- _ => inversion Hc; auto end. }
  destruct (WF_worker i) as [j [L [N|[out [ahead W]]]]].
  - destruct (Stay j L) as [[Mj _]|[m [out [ahead [ans [Im [Mj [Em [Mm [Um [Rm Cm]]]]]]]]]]].
    + exfalso. apply N. exact Mj.
    + destruct (No_refusals_or_rests (i := m) ltac:(unfold t0 in H; lia) Em) as [Nr Nt].
      exists m, ans, ahead. repeat split; try assumption; intro E; subst; congruence.
  - destruct (Stay j L) as [[Mj Uj]|[m [out' [ahead' [ans [Im [Mj [Em [Mm [Um [Rm Cm]]]]]]]]]]].
    + pose proof (Legal j) as Hs. rewrite W in Hs. inversion Hs; subst.
      assert (Cm : c_resolve out = P.Completion.Send ans)
        by (match goal with Hc : c_step _ _ _ |- _ => inversion Hc; auto end).
      destruct (No_refusals_or_rests (i := j) ltac:(unfold t0 in H; lia) W) as [Nr Nt].
      exists j, ans, ahead.
      match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
      repeat split; try lia; cbn; auto;
        try (now rewrite <- Uj); intro E; subst; congruence.
    + destruct (No_refusals_or_rests (i := m) ltac:(unfold t0 in H; lia) Em) as [Nr Nt].
      exists m, ans, ahead'. repeat split; try assumption; intro E; subst; congruence.
Qed.

Lemma worker_decreases_unread i :
  t0 <= i -> mode (run i) = Asking P.Completion.Worker -> 0 < unread (run i) ->
  exists j, i <= j /\ unread (run j) < unread (run i).
Proof.
  intros H M U.
  destruct (worker_completes H M) as [j [ans [ahead [Lj [Mj [Uj [Rv [Nr Nt]]]]]]]].
  destruct ans as [take| | |]; try contradiction.
  - destruct (mailbox_drains (i := S j) ltac:(lia) Mj) as [m [Lm [Mm [Um Em]]]].
    pose proof (Legal m) as Hs. rewrite Em in Hs. inversion Hs; subst.
    match goal with Hm : mode (run m) = Asking (P.Completion.Mailbox _ 0) |- _ =>
      rewrite Mm in Hm; injection Hm as <- end.
    exists (S m). split; [lia|].
    match goal with Hr : _ = run (S m) |- _ => rewrite <- Hr end.
    unfold start_running; cbn in *. lia.
  - cbn in Rv. lia.
Qed.

Lemma resting_restarts i :
  t0 <= i -> mode (run i) = Resting ->
  exists j, i <= j /\
    unread (run j) = unread (run i) /\
    ((0 < unread (run i) /\ mode (run j) = Asking P.Completion.Worker) \/
     (unread (run i) = 0 /\ is_idle (run j) = true)).
Proof.
  intros H M.
  assert (Stay : forall k, i <= k ->
      (mode (run k) = Resting /\ unread (run k) = unread (run i)) \/
      exists m, i <= m /\ m < k /\
        unread (run (S m)) = unread (run i) /\
        ((0 < unread (run i) /\ mode (run (S m)) = Asking P.Completion.Worker) \/
         (unread (run i) = 0 /\ is_idle (run (S m)) = true))).
  { intros k K. induction K as [|q Q IHq]; [left; auto|].
    destruct IHq as [[Mq Uq]|Ex];
      [|right; destruct Ex as [m ?]; exists m; intuition lia].
    step_next q; try (left; split; [exact Mq|exact Uq]);
      try congruence; try rule_out_t0.
    - rewrite Mq. left. split; [reflexivity|exact Uq].
    - right. exists q.
      match goal with Hr : _ = run (S q) |- _ => rewrite <- Hr end.
      repeat split; try lia; cbn; try exact Uq.
      unfold start_running, is_idle.
      destruct (unread (run q)) eqn:E; cbn.
      + right. split; [lia|reflexivity].
      + left. split; [lia|reflexivity]. }
  destruct (eventually_unheld H) as [u [Lu Hu]].
  destruct (WF_pulse_resting u) as [j [Lj [N|P]]].
  - destruct (Stay j ltac:(lia)) as [[Mj _]|[m [Im [Mj [Um R]]]]].
    + exfalso. apply N. split; [exact Mj|apply Hu; exact Lj].
    + exists (S m). split; [lia|auto].
  - destruct (Stay j ltac:(lia)) as [[Mj Uj]|[m [Im [Mj [Um R]]]]].
    + pose proof (Legal j) as Hs. rewrite P in Hs. inversion Hs; subst.
      exists (S j). repeat split; try lia.
      * match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr; exact Uj end.
      * match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
        unfold start_running, is_idle.
        destruct (unread (run j)) eqn:E; cbn.
        -- right. split; [lia|reflexivity].
        -- left. split; [lia|reflexivity].
    + exists (S m). split; [lia|auto].
Qed.

Lemma idle_unread_wakes i seen :
  t0 <= i -> mode (run i) = Idle seen -> 0 < unread (run i) ->
  exists j, i <= j /\ unread (run j) = unread (run i) /\
    mode (run j) = Asking P.Completion.Worker.
Proof.
  intros H M U.
  assert (Stay : forall k, i <= k ->
      (exists s0, mode (run k) = Idle s0 /\ unread (run k) = unread (run i)) \/
      exists m, i <= m /\ m < k /\
        unread (run (S m)) = unread (run i) /\
        mode (run (S m)) = Asking P.Completion.Worker).
  { intros k K. induction K as [|q Q IHq]; [left; eauto|].
    destruct IHq as [[s0 [Mq Uq]]|Ex];
      [|right; destruct Ex as [m ?]; exists m; intuition lia].
    step_next q; try (left; exists s0; split; [exact Mq|exact Uq]);
      try congruence; try rule_out_t0.
    - rewrite Mq. right. exists q.
      match goal with Hr : _ = run (S q) |- _ => rewrite <- Hr end.
      rewrite Mq. repeat split; try lia; cbn; try exact Uq.
      unfold start_running. destruct (unread (run q)) eqn:Eu; [lia|reflexivity].
    - right. exists q.
      match goal with Hr : _ = run (S q) |- _ => rewrite <- Hr end.
      repeat split; try lia; cbn; try exact Uq.
      unfold start_running. destruct (unread (run q)) eqn:Eu; [lia|reflexivity]. }
  destruct (WF_pulse_idle i) as [j [Lj [N|P]]].
  - destruct (Stay j Lj) as [[s0 [Mj Uj]]|[m [Im [Mj [Um Wm]]]]].
    + exfalso. apply N. exists s0. split; [exact Mj|].
      apply idle_unread_changed; [apply valid_at|exact Mj|lia].
    + exists (S m). repeat split; [lia|exact Um|exact Wm].
  - destruct (Stay j Lj) as [[s0 [Mj Uj]]|[m [Im [Mj [Um Wm]]]]].
    + pose proof (Legal j) as Hs. rewrite P in Hs. inversion Hs; subst.
      exists (S j). repeat split; try lia.
      * match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr; exact Uj end.
      * match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
        unfold start_running. destruct (unread (run j)) eqn:Eu; [lia|reflexivity].
    + exists (S m). repeat split; [lia|exact Um|exact Wm].
Qed.

Lemma unread_drops i :
  t0 <= i -> 0 < unread (run i) ->
  exists j, i <= j /\ unread (run j) < unread (run i).
Proof.
  intros H U. pose proof (running_at H) as R.
  pose proof (proj2 (proj2 (valid_at i))) as Nf.
  destruct (mode (run i)) as [|seen|[|ans ahead|]|] eqn:M.
  - unfold is_running in R. rewrite M in R. discriminate.
  - destruct (idle_unread_wakes H M U) as [j [Lj [Uj Wj]]].
    destruct (worker_decreases_unread (i := j) ltac:(lia) Wj ltac:(lia)) as [k [Lk Dk]].
    exists k. split; [lia|lia].
  - exact (worker_decreases_unread H M U).
  - destruct (mailbox_drains H M) as [j [Lj [Mj [Uj Ej]]]].
    pose proof (Legal j) as Hs. rewrite Ej in Hs. inversion Hs; subst.
    match goal with Hm : mode (run j) = Asking (P.Completion.Mailbox _ 0) |- _ =>
      rewrite Mj in Hm; injection Hm as <- end.
    destruct ans as [take| | |].
    + pose proof (proj1 (proj2 (valid_at j)) take 0 Mj) as [T1 _].
      exists (S j). split; [lia|].
      match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
      unfold start_running; cbn in *. lia.
    + assert (Wj : mode (run (S j)) = Asking P.Completion.Worker).
      { match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
        unfold start_running. destruct (unread (run j)) eqn:Eu; [lia|reflexivity]. }
      assert (Uj' : unread (run (S j)) = unread (run i)).
      { match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end. cbn. exact Uj. }
      destruct (worker_decreases_unread (i := S j) ltac:(lia) Wj ltac:(lia)) as [k [Lk Dk]].
      exists k. split; [lia|lia].
    + assert (Rj : mode (run (S j)) = Resting)
        by (match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr; reflexivity end).
      assert (Uj' : unread (run (S j)) = unread (run i))
        by (match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr; exact Uj end).
      destruct (resting_restarts (i := S j) ltac:(lia) Rj) as [k [Lk [Uk [[_ Wk]|[Z _]]]]];
        [|lia].
      destruct (worker_decreases_unread (i := k) ltac:(lia) Wk ltac:(lia)) as [p [Lp Dp]].
      exists p. split; [lia|lia].
    + assert (Wj : mode (run (S j)) = Asking P.Completion.Worker).
      { match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
        unfold start_running. destruct (unread (run j)) eqn:Eu; [lia|reflexivity]. }
      assert (Uj' : unread (run (S j)) = unread (run i)).
      { match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end. cbn. exact Uj. }
      destruct (worker_decreases_unread (i := S j) ltac:(lia) Wj ltac:(lia)) as [k [Lk Dk]].
      exists k. split; [lia|lia].
  - contradiction.
  - destruct (resting_restarts H M) as [j [Lj [Uj [[_ Wj]|[Z _]]]]]; [|lia].
    destruct (worker_decreases_unread (i := j) ltac:(lia) Wj ltac:(lia)) as [k [Lk Dk]].
    exists k. split; [lia|lia].
Qed.

Lemma eventually_zero_unread :
  exists k, t0 <= k /\ unread (run k) = 0.
Proof.
  assert (G : forall n i, t0 <= i -> unread (run i) = n ->
      exists k, t0 <= k /\ unread (run k) = 0).
  { intro n. induction n as [n IH] using lt_wf_ind. intros i Hi En.
    destruct n as [|m]; [exists i; auto|].
    destruct (unread_drops Hi ltac:(lia)) as [j [Lj Dj]].
    exact (IH (unread (run j)) ltac:(lia) j ltac:(lia) eq_refl). }
  exact (G (unread (run t0)) t0 (Nat.le_refl _) eq_refl).
Qed.

Lemma worker_zero_to_idle i :
  t0 <= i -> mode (run i) = Asking P.Completion.Worker -> unread (run i) = 0 ->
  exists j, i <= j /\ is_idle (run j) = true /\ unread (run j) = 0.
Proof.
  intros H M U.
  destruct (worker_completes H M) as [j [ans [ahead [Lj [Mj [Uj [Rv [Nr Nt]]]]]]]].
  destruct ans as [take| | |]; try contradiction.
  - cbn in Rv. lia.
  - destruct (mailbox_drains (i := S j) ltac:(lia) Mj) as [m [Lm [Mm [Um Em]]]].
    pose proof (Legal m) as Hs. rewrite Em in Hs. inversion Hs; subst.
    match goal with Hm : mode (run m) = Asking (P.Completion.Mailbox _ 0) |- _ =>
      rewrite Mm in Hm; injection Hm as <- end.
    exists (S m).
    match goal with Hr : _ = run (S m) |- _ => rewrite <- Hr end.
    unfold start_running, is_idle. cbn.
    replace (unread (run m)) with 0 by lia. repeat split; try lia.
Qed.

Lemma zero_reaches_idle i :
  t0 <= i -> unread (run i) = 0 ->
  exists j, i <= j /\ is_idle (run j) = true /\ unread (run j) = 0.
Proof.
  intros H U. pose proof (running_at H) as R.
  pose proof (proj2 (proj2 (valid_at i))) as Nf.
  destruct (mode (run i)) as [|seen|[|ans ahead|]|] eqn:M.
  - unfold is_running in R. rewrite M in R. discriminate.
  - exists i. repeat split; [lia|unfold is_idle; now rewrite M|exact U].
  - exact (worker_zero_to_idle H M U).
  - destruct (mailbox_drains H M) as [j [Lj [Mj [Uj Ej]]]].
    pose proof (Legal j) as Hs. rewrite Ej in Hs. inversion Hs; subst.
    match goal with Hm : mode (run j) = Asking (P.Completion.Mailbox _ 0) |- _ =>
      rewrite Mj in Hm; injection Hm as <- end.
    destruct ans as [take| | |].
    + pose proof (proj1 (proj2 (valid_at j)) take 0 Mj) as [T1 T2]. lia.
    + exists (S j).
      match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
      unfold start_running, is_idle. cbn.
      replace (unread (run j)) with 0 by lia. repeat split; try lia.
    + assert (Rj : mode (run (S j)) = Resting)
        by (match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr; reflexivity end).
      assert (Uj' : unread (run (S j)) = 0)
        by (match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr; cbn; lia end).
      destruct (resting_restarts (i := S j) ltac:(lia) Rj) as [k [Lk [Uk [[Lt _]|[_ Ik]]]]];
        [lia|].
      exists k. repeat split; [lia|exact Ik|lia].
    + exists (S j).
      match goal with Hr : _ = run (S j) |- _ => rewrite <- Hr end.
      unfold start_running, is_idle. cbn.
      replace (unread (run j)) with 0 by lia. repeat split; try lia.
  - contradiction.
  - destruct (resting_restarts H M) as [j [Lj [Uj [[Lt _]|[_ Ij]]]]]; [lia|].
    exists j. repeat split; [lia|exact Ij|lia].
Qed.

Lemma idle_zero_stays i j :
  t0 <= i -> i <= j -> is_idle (run i) = true -> unread (run i) = 0 ->
  is_idle (run j) = true /\ unread (run j) = 0.
Proof.
  intros H L I U. induction L as [|m L IH]; [auto|].
  destruct IH as [Im Um].
  unfold is_idle in Im. destruct (mode (run m)) as [|seen| |] eqn:Mm; try discriminate.
  step_next m;
    try (split; [unfold is_idle; now rewrite Mm|exact Um]);
    try congruence; try rule_out_t0.
  - rewrite Mm. unfold start_running, is_idle. cbn. rewrite Um. cbn. auto.
  - unfold start_running, is_idle. cbn. rewrite Um. cbn. auto.
Qed.

(** Main liveness theorem: <>[]Running => <>[](Idle /\ unread = 0). *)
Theorem reads_all_once_running :
  exists k, forall j, k <= j -> is_idle (run j) = true /\ unread (run j) = 0.
Proof.
  destruct eventually_zero_unread as [z [Hz Uz]].
  destruct (zero_reaches_idle Hz Uz) as [k [Hk [Ik Uk]]].
  exists k. intros j Hj.
  exact (idle_zero_stays (i := k) ltac:(lia) Hj Ik Uk).
Qed.

End FairTrace.

(** Concrete non-vacuity witness: exercises boot into Running, a lost
    Turn_closed hint recovered via Pulse.changed, a recoverable worker
    exception via Completion.resolve, Hold/Unhold + Pulse_resting,
    Width_refuse, Direct_write, queued mailbox service, and multi-step
    commits draining to Idle /\ unread = 0. *)
Definition ex_run (i : nat) : state :=
  match i with
  | 0  => State Non_running 0 0 false false 0
  | 1  => State (Idle (Some 0)) 0 0 false false 0
  | 2  => State (Idle (Some 0)) 2 1 false false 0
  | 3  => State (Asking P.Completion.Worker) 2 1 false false 0
  | 4  => State (Asking (P.Completion.Mailbox Transient_rest 0)) 2 1 false false 0
  | 5  => State Resting 2 1 false false 0
  | 6  => State Resting 2 1 false true 0
  | 7  => State Resting 2 1 false false 0
  | 8  => State (Asking P.Completion.Worker) 2 1 false false 0
  | 9  => State (Asking (P.Completion.Mailbox Width_refuse 0)) 2 1 false false 0
  | 10 => State (Asking P.Completion.Worker) 2 1 false false 0
  | 11 => State (Asking P.Completion.Worker) 2 1 false false 1
  | 12 => State (Asking (P.Completion.Mailbox (Commit 1) 1)) 2 1 false false 1
  | 13 => State (Asking (P.Completion.Mailbox (Commit 1) 0)) 2 1 false false 1
  | 14 => State (Asking P.Completion.Worker) 1 1 false false 2
  | 15 => State (Asking (P.Completion.Mailbox (Commit 1) 0)) 1 1 false false 2
  | _  => State (Idle (Some 1)) 0 1 false false 3
  end.

Definition ex_ev (i : nat) : event :=
  match i with
  | 0  => Enter_running 0 0 false 0
  | 1  => Turn_closed 2 false
  | 2  => Pulse_idle
  | 3  => Worker_complete (P.Completion.Threw false) 0
  | 4  => Handle_ask
  | 5  => Hold
  | 6  => Unhold
  | 7  => Pulse_resting
  | 8  => Worker_complete (P.Completion.Returned Width_refuse) 0
  | 9  => Handle_ask
  | 10 => Direct_write
  | 11 => Worker_complete (P.Completion.Returned (Commit 1)) 1
  | 12 => Service_earlier
  | 13 => Handle_ask
  | 14 => Worker_complete (P.Completion.Returned (Commit 1)) 0
  | 15 => Handle_ask
  | _  => Stutter
  end.

Lemma ex_run_tail i : 16 <= i -> ex_run i = State (Idle (Some 1)) 0 1 false false 3.
Proof.
  intro H. do 16 (destruct i as [|i]; [lia|]). reflexivity.
Qed.

Theorem drain_trace_nonvacuous :
  valid (ex_run 0) /\
  (forall i, step (ex_ev i) (ex_run i) (ex_run (S i))) /\
  (forall i, 1 <= i -> is_running (ex_run i) = true) /\
  (forall i a h, 10 <= i -> ex_ev i <> Turn_closed a h) /\
  (forall i, 10 <= i -> ex_ev i <> Hold) /\
  (forall i out n, 10 <= i -> ex_ev i = Worker_complete out n ->
     c_resolve out <> P.Completion.Send Width_refuse /\
     c_resolve out <> P.Completion.Send Transient_rest) /\
  wf ex_run ex_ev en_unhold (fun e => e = Unhold) /\
  wf ex_run ex_ev en_pulse_resting (fun e => e = Pulse_resting) /\
  wf ex_run ex_ev en_pulse_idle (fun e => e = Pulse_idle) /\
  wf ex_run ex_ev en_worker (fun e => exists out n, e = Worker_complete out n) /\
  wf ex_run ex_ev en_service (fun e => e = Service_earlier \/ e = Handle_ask) /\
  (forall j, 16 <= j -> is_idle (ex_run j) = true /\ unread (ex_run j) = 0).
Proof.
  split; [split; [intros; discriminate|split; [intros; discriminate|discriminate]]|].
  split.
  - intro i. do 16 (destruct i as [|i]; [cbn; first [
      apply S_stutter |
      apply S_enter; reflexivity |
      apply S_turn; lia |
      apply S_pulse_idle with (seen := Some 0); reflexivity |
      apply S_worker with (ans := Transient_rest); [reflexivity|apply P.Completion.Post; reflexivity|exact I] |
      apply S_worker with (ans := Width_refuse); [reflexivity|apply P.Completion.Post; reflexivity|cbn; lia] |
      apply S_worker with (ans := Commit 1); [reflexivity|apply P.Completion.Post; reflexivity|cbn; lia] |
      apply S_service_earlier with (ans := Commit 1) (ahead := 0); [reflexivity|apply P.Completion.Earlier] |
      apply S_handle_ask with (ans := Transient_rest); [reflexivity|apply P.Completion.Consume] |
      apply S_handle_ask with (ans := Width_refuse); [reflexivity|apply P.Completion.Consume] |
      apply S_handle_ask with (ans := Commit 1); [reflexivity|apply P.Completion.Consume] |
      apply S_hold; reflexivity |
      apply S_unhold; reflexivity |
      apply S_pulse_resting; reflexivity |
      apply S_write; reflexivity ]|]).
    apply S_stutter.
  - split; [intros i H; do 16 (destruct i as [|i]; [try lia; reflexivity|]); reflexivity|].
    split; [intros i a h H; do 16 (destruct i as [|i]; [try lia; discriminate|]); discriminate|].
    split; [intros i H; do 16 (destruct i as [|i]; [try lia; discriminate|]); discriminate|].
    split.
    + intros i out n H E.
      do 16 (destruct i as [|i]; [try lia; try discriminate; cbn in E; injection E as <- <-; split; discriminate|]).
      discriminate.
    + split; [intro i; exists (Nat.max i 16); split; [lia|]; left; rewrite ex_run_tail by lia; unfold en_unhold; discriminate|].
      split; [intro i; exists (Nat.max i 16); split; [lia|]; left; rewrite ex_run_tail by lia; unfold en_pulse_resting; cbn; intros [D _]; discriminate|].
      split; [intro i; exists (Nat.max i 16); split; [lia|]; left; rewrite ex_run_tail by lia; unfold en_pulse_idle; cbn; intros [seen [E C]]; injection E as <-; discriminate|].
      split; [intro i; exists (Nat.max i 16); split; [lia|]; left; rewrite ex_run_tail by lia; unfold en_worker; discriminate|].
      split; [intro i; exists (Nat.max i 16); split; [lia|]; left; rewrite ex_run_tail by lia; unfold en_service; intros [ans [n E]]; discriminate|].
      intros j Hj. rewrite ex_run_tail by lia. split; reflexivity.
Qed.

(** Negative liveness control: if Pulse_idle fairness is dropped (matching
    Bug = "idle_no_stat"), a single lost Turn_closed hint strands the writer
    in Idle with unread = 1 forever even though all other four fair actions
    and all finite-disruption bounds hold. *)
Definition stuck_run (i : nat) : state :=
  match i with
  | 0 => State (Idle (Some 0)) 0 0 false false 0
  | _ => State (Idle (Some 0)) 1 1 false false 0
  end.

Definition stuck_ev (i : nat) : event :=
  match i with
  | 0 => Turn_closed 1 false
  | _ => Stutter
  end.

Theorem lost_hint_without_pulse_starves :
  valid (stuck_run 0) /\
  (forall i, step (stuck_ev i) (stuck_run i) (stuck_run (S i))) /\
  (forall i, is_running (stuck_run i) = true) /\
  (forall i a h, 1 <= i -> stuck_ev i <> Turn_closed a h) /\
  (forall i, 1 <= i -> stuck_ev i <> Hold) /\
  wf stuck_run stuck_ev en_unhold (fun e => e = Unhold) /\
  wf stuck_run stuck_ev en_pulse_resting (fun e => e = Pulse_resting) /\
  wf stuck_run stuck_ev en_worker (fun e => exists out n, e = Worker_complete out n) /\
  wf stuck_run stuck_ev en_service (fun e => e = Service_earlier \/ e = Handle_ask) /\
  (forall j, 1 <= j -> en_pulse_idle (stuck_run j) /\ unread (stuck_run j) = 1) /\
  ~ (exists k, forall j, k <= j -> is_idle (stuck_run j) = true /\ unread (stuck_run j) = 0).
Proof.
  split; [unfold valid; cbn; split; [intros v E; injection E as <-; split; [lia|intro; lia]|split; [intros; discriminate|discriminate]]|].
  split; [intro i; destruct i as [|i]; [apply S_turn; lia|apply S_stutter]|].
  split; [intro i; destruct i; reflexivity|].
  split; [intros i a h H; destruct i; [lia|discriminate]|].
  split; [intros i H; destruct i; [lia|discriminate]|].
  split; [intro i; exists (S i); split; [lia|]; left; unfold en_unhold; discriminate|].
  split; [intro i; exists (S i); split; [lia|]; left; unfold en_pulse_resting; cbn; intros [D _]; discriminate|].
  split; [intro i; exists (S i); split; [lia|]; left; unfold en_worker; discriminate|].
  split; [intro i; exists (S i); split; [lia|]; left; unfold en_service; intros [ans [n D]]; discriminate|].
  split; [intros j Hj; destruct j; [lia|]; split; [exists (Some 0); split; reflexivity|reflexivity]|].
  intros [k Hk]. destruct (Hk (S k) ltac:(lia)) as [_ Z]. discriminate.
Qed.

End Drain.

(** =====================================================================
    2. Operator-act / ticket coupling
    =====================================================================
    Couples WriterQuestionLaws.Session + WriterQuestionLaws.follow +
    TurnDeliveryLaws.move + WriterProgressLaws.Head across refused and
    accepted Skip_item / Skip_line / Restart_reading transitions.
    ===================================================================== *)
Module OperatorAct.

Record state := WState {
  session : Q.Session.state;
  cursor  : @D.position nat nat unit unit;
  head    : @P.Head.stamp nat;
  fiber   : option nat
}.

Definition asking_has_an_ask s :=
  Q.Session.active (session s) = fiber s.

Definition well_formed s :=
  Q.Session.valid (session s) /\
  asking_has_an_ask s /\
  P.Head.current (head s) /\
  P.Head.position (head s) = D.offset (cursor s).

Inductive act :=
  | Skip_item (line next mark : nat) (ending : D.boundary) (range : D.conversation)
  | Skip_line (line next mark : nat)
  | Restart_reading (file first : nat).

Definition act_movement a : @D.movement nat nat unit unit :=
  match a with
  | Skip_item line next mark ending range => D.Move line tt next mark ending range None
  (* A line that cannot be read may have been a history clear. *)
  | Skip_line line next mark => D.Move line tt next mark D.Complete D.Ended None
  | Restart_reading file first => D.Restart file first
  end.

Definition follow_ticket before after :=
  Q.follow Nat.eqb before after.

Definition apply_act (limit : nat) (accepted has_more : bool) (a : act) (s : state)
    : option state :=
  if negb accepted then Some s
  else
    match D.move (cursor s) (act_movement a) with
    | None => None
    | Some next_cursor =>
      let ev := if has_more then Q.Session.Begin else Q.Session.Withdraw in
      let next_session := Q.Session.advance limit (session s) ev in
      let next_head := P.Head.advance (Report := unit) (head s)
        (P.Head.Move (D.offset next_cursor) P.Head.Reset) in
      let ch := follow_ticket (Q.Session.active (session s)) (Q.Session.active next_session) in
      let next_fiber := Q.run (fun x : nat => x) (fiber s) ch in
      Some (WState next_session next_cursor next_head next_fiber)
    end.

Theorem refused_act_keeps_ticket limit has_more a s :
  well_formed s ->
  apply_act limit false has_more a s = Some s /\
  follow_ticket (Q.Session.active (session s)) (Q.Session.active (session s)) = Q.Keep /\
  asking_has_an_ask s.
Proof.
  intros [_ [Ha _]]. split; [reflexivity|]. split; [|exact Ha].
  unfold follow_ticket.
  change (Q.follow (Q.by_ticket (fun x : nat => x) Nat.eqb)
            (Q.Session.active (session s)) (Q.Session.active (session s)) = Q.Keep).
  apply (Q.unchanged_fiber (fun x : nat => x) Nat.eqb Nat.eqb_eq). reflexivity.
Qed.

Theorem accepted_act_rotates_and_advances limit has_more a s s' :
  well_formed s ->
  apply_act limit true has_more a s = Some s' ->
  well_formed s' /\
  (forall t, Q.Session.active (session s) = Some t ->
     follow_ticket (Some t) (Q.Session.active (session s')) =
       (if has_more then Q.Replace (S (Q.Session.issued (session s))) else Q.Cancel) /\
     Q.Session.accepts (session s') t = false /\
     Q.Session.advance limit (session s') (Q.Session.Finish t true) = session s') /\
  (forall e4 m l mode room d u b al,
     ~ In P.E3 (P.Head.row e4 (head s') m l mode room d u b al) /\
     ~ In P.E4 (P.Head.row e4 (head s') m l mode room d u b al)) /\
  (forall m l, P.Head.verdict (head s') m l = P.Fresh) /\
  match a with
  | Skip_item line next _ ending _ =>
      D.progression (D.offset (cursor s)) line next ending = true /\
      D.offset (cursor s') = next /\ D.offset (cursor s) <= D.offset (cursor s')
  | Skip_line line next _ =>
      D.progression (D.offset (cursor s)) line next D.Complete = true /\
      D.offset (cursor s') = next /\ D.offset (cursor s) < D.offset (cursor s')
  | Restart_reading file _ =>
      D.identity (cursor s') = file /\ D.offset (cursor s') = 0
  end.
Proof.
  intros [Vs [Ha [Hc Hp]]] E. cbn [apply_act negb] in E.
  destruct (D.move (cursor s) (act_movement a)) as [nc|] eqn:Dm; [|discriminate].
  injection E as <-.
  set (ev := if has_more then Q.Session.Begin else Q.Session.Withdraw).
  set (ns := Q.Session.advance limit (session s) ev).
  set (nh := P.Head.advance (Report := unit) (head s) (P.Head.Move (D.offset nc) P.Head.Reset)).
  assert (Hfib : Q.run (fun x : nat => x) (fiber s)
            (follow_ticket (Q.Session.active (session s)) (Q.Session.active ns)) =
            Q.Session.active ns).
  { rewrite <- Ha. unfold follow_ticket.
    pose proof (Q.follows_owner (fun x : nat => x) Nat.eqb Nat.eqb_eq
      (Q.Session.active (session s)) (Q.Session.active ns)) as Fo.
    destruct (Q.Session.active (session s)), (Q.Session.active ns); exact Fo. }
  split; [|split; [|split; [|split]]].
  - unfold well_formed, asking_has_an_ask. cbn.
    split; [exact (Q.Session.preserves limit ev Vs)|].
    split; [symmetry; exact Hfib|].
    split; [exact I|].
    reflexivity.
  - intros t At.
    destruct Vs as [_ [_ Open]]. destruct (Open t At) as [Eiss _].
    unfold ns, ev, follow_ticket. destruct has_more.
    + assert (Neq : S (Q.Session.issued (session s)) <> t) by lia.
      assert (Neqb : (t =? S (Q.Session.issued (session s))) = false)
        by (apply Nat.eqb_neq; lia).
      assert (Neqb' : (S (Q.Session.issued (session s)) =? t) = false)
        by (apply Nat.eqb_neq; lia).
      split; [cbn; unfold Q.current; now rewrite Neqb|].
      split; [unfold Q.Session.accepts, Q.current; cbn; exact Neqb'|].
      apply Q.Session.late_dropped. cbn. congruence.
    + split; [reflexivity|]. split; [reflexivity|].
      apply Q.Session.late_dropped. cbn. discriminate.
  - intros e4 m l mode room d u b al.
    exact (P.Head.no_stale_head (Report := unit) e4 (head s) (D.offset nc) P.Head.Reset m l mode room d u b al).
  - intros m l. exact (P.Head.explicit_reset (Report := unit) (head s) (D.offset nc) m l).
  - destruct a as [line next mark ending range|line next mark|file first]; cbn [act_movement] in Dm.
    + apply D.read_exact in Dm as [Pr ->]. cbn.
      split; [exact Pr|split; [reflexivity|exact (D.no_backwards _ _ _ _ Pr)]].
    + apply D.read_exact in Dm as [Pr ->]. cbn.
      split; [exact Pr|split; [reflexivity|apply D.whole_progress in Pr; lia]].
    + rewrite D.on_restart in Dm. injection Dm as <-. cbn. split; reflexivity.
Qed.

(** Cancelling a ticket on refusal breaks the ownership invariant.
    A refused operator act that overwrites active with a cancelled sentinel (0)
    while the live fiber holds ticket 1 violates AskingHasAnAsk. *)
Definition active_sample : state :=
  WState (Q.Session.execute 10 [Q.Session.Begin])
         (D.Cursor 1 0 None 0 None)
         (P.Head.initial 0)
         (Some 1).

Definition buggy_refused_act (s : state) : state :=
  let bad_session := Q.Session.State (Q.Session.issued (session s))
    (Q.Session.display (session s)) (Some 0) (Q.Session.committed (session s)) in
  WState bad_session (cursor s) (head s) (fiber s).

Theorem refused_act_cancels_mutant :
  well_formed active_sample /\
  asking_has_an_ask active_sample /\
  apply_act 10 false true (Skip_item 1 2 1 D.Complete D.Goes_on) active_sample = Some active_sample /\
  follow_ticket (Q.Session.active (session active_sample))
                (Q.Session.active (session active_sample)) = Q.Keep /\
  ~ asking_has_an_ask (buggy_refused_act active_sample).
Proof.
  split; [unfold well_formed, asking_has_an_ask; split; [apply Q.Session.invariant|split; [reflexivity|split; [exact I|reflexivity]]]|].
  split; [reflexivity|].
  split; [reflexivity|].
  split; [reflexivity|].
  intro H. unfold asking_has_an_ask in H. cbn in H. discriminate.
Qed.

(** Keeping a ticket after a skip allows an obsolete answer.
    An accepted Skip_item advancing offset 0 -> 2 that leaves ticket 1 active
    still accepts ticket 1's pre-skip answer (line=1, next=2), which then
    violates PositionMoves (D.progression 2 1 2 Complete = false). *)
Definition buggy_skip_keeps_ask (s : state) (next_cursor : @D.position nat nat unit unit) : state :=
  WState (session s) next_cursor
    (P.Head.advance (Report := unit) (head s) (P.Head.Move (D.offset next_cursor) P.Head.Reset))
    (fiber s).

Theorem skip_keeps_ask_mutant :
  let skipped_cursor := D.Cursor 1 2 (Some (1, tt)) 1 None in
  let pre_skip_move := D.Move 1 tt 2 1 D.Complete D.Goes_on None in
  well_formed active_sample /\
  D.move (cursor active_sample) pre_skip_move = Some skipped_cursor /\
  (exists s_good,
     apply_act 10 true true (Skip_item 1 2 1 D.Complete D.Goes_on) active_sample = Some s_good /\
     Q.Session.accepts (session s_good) 1 = false) /\
  let s_bad := buggy_skip_keeps_ask active_sample skipped_cursor in
  Q.Session.accepts (session s_bad) 1 = true /\
  D.progression (D.offset (cursor s_bad)) 1 2 D.Complete = false /\
  D.move (cursor s_bad) pre_skip_move = None.
Proof.
  cbn zeta.
  split; [unfold well_formed, asking_has_an_ask; split; [apply Q.Session.invariant|split; [reflexivity|split; [exact I|reflexivity]]]|].
  split; [reflexivity|].
  split.
  - exists (WState (Q.Session.advance 10 (session active_sample) Q.Session.Begin)
              (D.Cursor 1 2 (Some (1, tt)) 1 None)
              (P.Head.advance (Report := unit) (head active_sample) (P.Head.Move 2 P.Head.Reset))
              (Some 2)).
    split; reflexivity.
  - split; [reflexivity|split; reflexivity].
Qed.

End OperatorAct.

(** =====================================================================
    3. Joint Cross-Suite Invariants
    =====================================================================
    - Window + Ledger: BootingReadFlagged, UnmarkedReadIsChecked
    - Ledger + Coverage: PassedAccounted across Started / AdoptStart
    - Table + Mailbox: WriteByANewWriter
    - ImmediateChain: Combined NoAskLoop bound across all 5 suites
    ===================================================================== *)
Module JointInvariants.

(** 3a. Window + Ledger: BootingReadFlagged and UnmarkedReadIsChecked. *)
Section WindowLedger.
Context {P_cur : Type} (at_start : P_cur -> Prop) (maximum : nat).

Definition window_matches_ledger (w : O.Window.state) (l : @R.Ledger.state nat P_cur) :=
  match R.Ledger.owner l with
  | R.Ledger.Ready h =>
      (O.Window.mode w = O.Window.Quiet (R.Ledger.target h) /\ R.Ledger.disk l = R.Ledger.target h) \/
      O.Window.mode w = O.Window.Hidden O.Busy
  | R.Ledger.Booting =>
      O.Window.mode w = O.Window.Hidden O.Booting
  | R.Ledger.Publishing _ =>
      O.Window.mode w = O.Window.Hidden O.Busy
  | R.Ledger.Stopped _ =>
      exists tag, O.Window.mode w = O.Window.Hidden (O.Stopped tag)
  | R.Ledger.Gone =>
      O.Window.mode w = O.Window.Hidden O.Offline \/
      O.Window.mode w = O.Window.Hidden O.Retired
  end.

Theorem booting_read_flagged_joint w_first w_last l r seen :
  R.Ledger.reachable Nat.eqb at_start maximum l ->
  R.Ledger.trusted l = true ->
  R.Ledger.head l = Some r ->
  R.Ledger.owner l = R.Ledger.Booting ->
  window_matches_ledger w_last l ->
  O.warning (O.Window.inspect w_first w_last seen) <> None /\
  O.incomplete (O.Window.inspect w_first w_last seen) = true /\
  (R.Ledger.disk l = R.Ledger.target r \/
   (R.Ledger.prior r = Some (snd (R.Ledger.disk l)) /\
    fst (R.Ledger.target r) = S (fst (R.Ledger.disk l)) /\
    snd (R.Ledger.target r) <> snd (R.Ledger.disk l))).
Proof.
  intros Hr Ht Hh Ho Hm. unfold window_matches_ledger in Hm. rewrite Ho in Hm.
  split.
  - unfold O.Window.inspect, O.Window.sample. rewrite Hm.
    exact (proj1 (O.marked_at_boot _ _ _)).
  - split.
    + unfold O.Window.inspect, O.Window.sample. rewrite Hm.
      exact (proj2 (O.marked_at_boot _ _ _)).
    + exact (R.Ledger.snapshot_lag Nat.eqb_eq Hr Ht Hh).
Qed.

Theorem unmarked_read_is_checked_joint w_first w_read w_last l seen :
  O.Window.path w_first w_read ->
  O.Window.path w_read w_last ->
  O.warning (O.Window.inspect w_first w_last seen) = None ->
  window_matches_ledger w_read l ->
  R.Ledger.reachable Nat.eqb at_start maximum l ->
  R.Ledger.trusted l = true ->
  w_first = w_read /\ w_read = w_last /\
  exists h,
    R.Ledger.owner l = R.Ledger.Ready h /\
    R.Ledger.head l = Some h /\
    R.Ledger.disk l = R.Ledger.target h /\
    seen = Some (R.Ledger.target h).
Proof.
  intros P1 P2 Hu Hm Hr Ht.
  destruct (O.Window.unmarked_read_is_checked seen P1 P2 Hu) as [E1 [E2 [line [Mq Es]]]].
  split; [exact E1|]. split; [exact E2|].
  unfold window_matches_ledger in Hm.
  destruct (R.Ledger.owner l) as [|h| | | ] eqn:Ho.
  - rewrite Mq in Hm. discriminate.
  - destruct Hm as [[Eq _]|Bad]; [|rewrite Mq in Bad; discriminate].
    rewrite Mq in Eq. injection Eq as Eline. subst line.
    destruct (proj2 (R.Ledger.running_has_line Nat.eqb_eq Hr Ho) Ht) as [Hh Hd].
    exists h. repeat split; assumption.
  - rewrite Mq in Hm. discriminate.
  - destruct Hm as [tag Bad]. rewrite Mq in Bad. discriminate.
  - destruct Hm as [Bad|Bad]; rewrite Mq in Bad; discriminate.
Qed.

End WindowLedger.

(** 3b. Ledger + Coverage: PassedAccounted across Started and AdoptStart. *)
Section LedgerCoverage.
Variable maximum : nat.

Definition start_zero (p : nat) := p = 0.

Inductive ledger_coverage : @R.Ledger.state nat nat -> D.Coverage.state -> Prop :=
  | LC_init value :
      ledger_coverage (R.Ledger.State [] value R.Ledger.Booting true)
                      (D.Coverage.start 0 maximum)
  | LC_arrive l c more :
      ledger_coverage l c ->
      D.Coverage.file c = D.Coverage.Current ->
      ledger_coverage l (D.Coverage.arrive c more)
  | LC_first_boot l c :
      ledger_coverage l c ->
      R.Ledger.owner l = R.Ledger.Booting ->
      R.Ledger.damage l = None ->
      R.Ledger.history l = [] ->
      D.Coverage.history c = [] ->
      let row := R.Ledger.Line R.Ledger.Started 0 None (R.Ledger.disk l) 0 in
      ledger_coverage (R.Ledger.receive Nat.eqb l row R.Ledger.Synced) c
  | LC_read l c h how more notes rest :
      ledger_coverage l c ->
      R.Ledger.owner l = R.Ledger.Ready h ->
      R.Ledger.serial h < maximum ->
      R.Ledger.damage l = None ->
      R.Ledger.history l <> [] ->
      R.Ledger.disk l = R.Ledger.target h ->
      D.Coverage.room c ->
      D.Coverage.file c = D.Coverage.Current ->
      D.Coverage.batch (D.Coverage.unread c) (how :: more) = Some (notes, rest) ->
      let row := R.Ledger.next h R.Ledger.Read (R.Ledger.target h)
                   (R.Ledger.cursor h + length (D.Coverage.covered_by notes)) in
      ledger_coverage (R.Ledger.receive Nat.eqb l row R.Ledger.Synced)
                      (D.Coverage.write c notes rest)
  | LC_skip_gap l c h i b a rest :
      ledger_coverage l c ->
      R.Ledger.owner l = R.Ledger.Ready h ->
      R.Ledger.serial h < maximum ->
      R.Ledger.damage l = None ->
      R.Ledger.history l <> [] ->
      R.Ledger.disk l = R.Ledger.target h ->
      D.Coverage.room c ->
      D.Coverage.file c = D.Coverage.Current ->
      D.Coverage.unread c = D.Coverage.Gap i b a :: rest ->
      let row := R.Ledger.next h R.Ledger.Skip (R.Ledger.target h) (S (R.Ledger.cursor h)) in
      ledger_coverage (R.Ledger.receive Nat.eqb l row R.Ledger.Synced)
                      (D.Coverage.write c [D.Coverage.Recorded_gap i b a] rest)
  | LC_direct l c h digest :
      ledger_coverage l c ->
      R.Ledger.owner l = R.Ledger.Ready h ->
      R.Ledger.serial h < maximum ->
      R.Ledger.damage l = None ->
      R.Ledger.history l <> [] ->
      R.Ledger.disk l = R.Ledger.target h ->
      fst (R.Ledger.target h) < maximum ->
      digest <> snd (R.Ledger.target h) ->
      let row := R.Ledger.next h R.Ledger.Direct (S (fst (R.Ledger.target h)), digest)
                   (R.Ledger.cursor h) in
      ledger_coverage
        (R.Ledger.publish (R.Ledger.receive Nat.eqb l row R.Ledger.Synced) row R.Ledger.Installed) c
  | LC_corrupt l c mark :
      ledger_coverage l c ->
      R.Ledger.between l ->
      ledger_coverage (R.Ledger.corrupt l mark) c
  | LC_stop_lost l c :
      ledger_coverage l c ->
      R.Ledger.inspecting l ->
      R.Ledger.damage l <> None ->
      ledger_coverage (R.Ledger.switch l (R.Ledger.Stopped R.Opening.Lost)) c
  | LC_adopt_from_start l c reason prev :
      ledger_coverage l c ->
      R.Ledger.owner l = R.Ledger.Stopped reason ->
      R.Opening.permitted reason = true ->
      R.Opening.adopt (R.Ledger.observed l) = R.Opening.From_start prev ->
      let row := R.Ledger.Line R.Ledger.AdoptStart 0 None (R.Ledger.disk l) 0 in
      let fresh_cov := D.Coverage.arrive (D.Coverage.start 0 maximum) (D.Coverage.source c) in
      ledger_coverage (R.Ledger.receive Nat.eqb l row R.Ledger.Synced) fresh_cov.

Lemma receive_same_disk_ready (l : @R.Ledger.state nat nat) row :
  R.Ledger.target row = R.Ledger.disk l ->
  R.Ledger.owner (R.Ledger.receive Nat.eqb l row R.Ledger.Synced) = R.Ledger.Ready row.
Proof.
  intro E. unfold R.Ledger.receive. rewrite E.
  rewrite (proj2 (R.matches_iff Nat.eqb Nat.eqb_eq _ _) eq_refl). reflexivity.
Qed.

Theorem passed_accounted_joint l c :
  ledger_coverage l c ->
  R.Ledger.reachable Nat.eqb start_zero maximum l /\
  D.Coverage.accounted c /\
  (forall h, R.Ledger.head l = Some h ->
     R.Ledger.cursor h = length (D.Coverage.covered_by (D.Coverage.history c))).
Proof.
  induction 1 as
    [value
    |l c more H [Hr [Ha Hc]] Hf
    |l c H [Hr [Ha Hc]] Ho Hd Hhist Hch
    |l c h how more notes rest H [Hr [Ha Hc]] Ho Hs Hd Hne Hdisk Hroom Hf Hb
    |l c h i b a rest H [Hr [Ha Hc]] Ho Hs Hd Hne Hdisk Hroom Hf Hu
    |l c h digest H [Hr [Ha Hc]] Ho Hs Hd Hne Hdisk Hrev Hdig
    |l c mark H [Hr [Ha Hc]] Hb
    |l c H [Hr [Ha Hc]] Hi Hd
    |l c reason prev H [Hr [Ha Hc]] Ho Hp Had].
  - split; [apply R.Ledger.Init|]. split; [reflexivity|].
    intros h Eh. discriminate.
  - split; [exact Hr|]. split.
    + exact (D.Coverage.one_step (D.Coverage.Append c more Hf) Ha).
    + exact Hc.
  - split.
    + eapply R.Ledger.Take; [exact Hr|]. apply R.Ledger.Store.
      apply R.Ledger.Begin; auto; reflexivity.
    + split; [exact Ha|].
      intros h Eh. cbn in Eh. injection Eh as <-. cbn. rewrite Hch. reflexivity.
  - assert (Hi : R.Ledger.issue start_zero maximum l
        (R.Ledger.next h R.Ledger.Read (R.Ledger.target h)
          (R.Ledger.cursor h + length (D.Coverage.covered_by notes)))).
    { apply R.Ledger.Write with (h := h); auto.
      apply R.Ledger.Touch; [auto|discriminate]. }
    split; [eapply R.Ledger.Take; [exact Hr|apply R.Ledger.Store; exact Hi]|].
    split.
    + eapply D.Coverage.one_step; [eapply D.Coverage.Read; eauto|exact Ha].
    + intros h' Eh'. cbn in Eh'. injection Eh' as <-. cbn.
      rewrite D.Coverage.covers_app, length_app.
      pose proof (proj1 (R.Ledger.running_has_line Nat.eqb_eq Hr Ho) Hne) as Hhead.
      rewrite (Hc h Hhead). lia.
  - assert (Hi : R.Ledger.issue start_zero maximum l
        (R.Ledger.next h R.Ledger.Skip (R.Ledger.target h) (S (R.Ledger.cursor h)))).
    { apply R.Ledger.Write with (h := h); auto.
      apply R.Ledger.Touch; [auto|discriminate]. }
    split; [eapply R.Ledger.Take; [exact Hr|apply R.Ledger.Store; exact Hi]|].
    split.
    + eapply D.Coverage.one_step; [eapply D.Coverage.Note_gap; eauto|exact Ha].
    + intros h' Eh'. cbn in Eh'. injection Eh' as <-. cbn.
      rewrite D.Coverage.covers_app, length_app.
      pose proof (proj1 (R.Ledger.running_has_line Nat.eqb_eq Hr Ho) Hne) as Hhead.
      rewrite (Hc h Hhead). cbn. lia.
  - assert (Hi : R.Ledger.issue start_zero maximum l row).
    { apply R.Ledger.Write with (h := h); auto.
      apply R.Ledger.Rewrite; auto. }
    assert (Hp : R.Ledger.owner (R.Ledger.receive Nat.eqb l row R.Ledger.Synced) = R.Ledger.Publishing row).
    { unfold R.Ledger.receive. cbn. rewrite Hdisk.
      destruct (R.matches Nat.eqb (S (fst (R.Ledger.target h)), digest) (R.Ledger.target h)) eqn:Em; [|reflexivity].
      apply (R.matches_iff Nat.eqb Nat.eqb_eq) in Em.
      apply (f_equal (@fst nat nat)) in Em. cbn in Em. lia. }
    split.
    + eapply R.Ledger.Take; [eapply R.Ledger.Take; [exact Hr|apply R.Ledger.Store; exact Hi]|].
      apply R.Ledger.Finish. exact Hp.
    + split; [exact Ha|].
      intros h' Eh'. cbn in Eh'. injection Eh' as <-. cbn.
      pose proof (proj1 (R.Ledger.running_has_line Nat.eqb_eq Hr Ho) Hne) as Hhead.
      exact (Hc h Hhead).
  - split; [eapply R.Ledger.Take; [exact Hr|apply R.Ledger.Change_tail; exact Hb]|].
    split; [exact Ha|exact Hc].
  - split; [eapply R.Ledger.Take; [exact Hr|apply R.Ledger.Broken_tip; assumption]|].
    split; [exact Ha|exact Hc].
  - split.
    + eapply R.Ledger.Take; [exact Hr|apply R.Ledger.Store].
      eapply R.Ledger.StartOver; eauto. reflexivity.
    + split; [unfold D.Coverage.accounted; reflexivity|].
      intros h Eh. cbn in Eh. injection Eh as <-. reflexivity.
Qed.

End LedgerCoverage.

(** 3c. Table + Mailbox: new writer taking over after retirement/re-registration. *)
Theorem table_new_writer_commits (id1 id2 : nat) :
  id1 <> id2 ->
  let t1 := W.Table.State true false (Some (id1, W.Table.Launched)) [id1] in
  let t2 := W.Table.membership t1 false in
  let t3 := W.Table.replace t2 (Some (id1, W.Table.Retiring)) [id1] in
  let t4 := W.Table.replace t3 (Some (id1, W.Table.Retired)) [] in
  let t5 := W.Table.membership t4 true in
  let t6 := W.Table.change t5 id2 in
  let t7 := W.Table.replace t6 (Some (id2, W.Table.Launched)) [id2] in
  W.Table.reachable t1 /\
  W.Table.reachable t4 /\
  W.Table.reachable t7 /\
  W.route false (W.Table.live (W.Table.entry t5)) W.Table.on = W.Reserve /\
  W.Table.owners t7 = [id2] /\
  W.Table.owners t7 = W.Table.holds (W.Table.entry t7) /\
  W.Mailbox.trace (W.Mailbox.Done W.Mailbox.Committed) 1 1.
Proof.
  intros Neq t1 t2 t3 t4 t5 t6 t7.
  assert (R1 : W.Table.reachable t1).
  { set (s0 := W.Table.membership W.Table.blank true).
    set (s1 := W.Table.change s0 id1).
    eapply W.Table.Next with (s := s1).
    - eapply W.Table.Next with (s := s0).
      + eapply W.Table.Next with (s := W.Table.blank); [apply W.Table.Init|apply W.Table.Register].
      + eapply W.Table.Claim with (observed := None) (first := W.Table.on); reflexivity.
    - exact (@W.Table.Launch s1 id1 eq_refl eq_refl). }
  assert (R2 : W.Table.reachable t2) by (eapply W.Table.Next; [exact R1|apply W.Table.Register]).
  assert (R3 : W.Table.reachable t3) by (eapply W.Table.Next; [exact R2|exact (@W.Table.Decide_retire t2 id1 eq_refl (or_introl eq_refl))]).
  assert (R4 : W.Table.reachable t4).
  { eapply W.Table.Next; [exact R3|].
    pose proof (@W.Table.Release_after_lock t3 id1 eq_refl) as Hr.
    cbn in Hr. destruct (Nat.eq_dec id1 id1); [exact Hr|congruence]. }
  assert (R5 : W.Table.reachable t5) by (eapply W.Table.Next; [exact R4|apply W.Table.Register]).
  assert (R6 : W.Table.reachable t6).
  { eapply W.Table.Next; [exact R5|].
    eapply W.Table.Claim with (observed := Some (id1, W.Table.Retired)) (first := W.Table.on); reflexivity. }
  assert (R7 : W.Table.reachable t7) by (eapply W.Table.Next; [exact R6|exact (@W.Table.Launch t6 id2 eq_refl eq_refl)]).
  repeat split; try assumption.
  exact (proj1 (proj2 W.Mailbox.boot_witnesses)).
Qed.

(** 3d. Combined NoAskLoop bound across immediate ask-to-ask transitions.
    Composes LibrarianWidthLaws.strictly_shorter, LibrarianBottomLaws.choose,
    WriterProgressLaws.Advance.probe/no_empty_loop/take,
    WriterProgressLaws.LaneChange.advance/preserved, and
    WriterQuestionLaws.Refusal.room/no_second_split. *)
Module ImmediateChain.

Record state := CState {
  w_snap      : LW.snapshot;
  w_ref_left  : nat;
  which_q     : B.which;
  empty_att   : option (P.Advance.attempt nat);
  file_ver    : nat;
  ver_left    : nat;
  lane_acc    : @P.LaneChange.account nat;
  decl_left   : nat;
  room_whole  : bool;
  room_todo   : list nat;
  writes_left : nat
}.

Definition which_pot (w : B.which) :=
  match w with B.With_memory => 1 | B.Alone => 0 end.

Definition empty_pot (a : option (P.Advance.attempt nat)) :=
  match a with
  | None => 2
  | Some P.Advance.Initial => 1
  | Some (P.Advance.Checking _) => 0
  end.

Definition potential s :=
  w_ref_left s +
  ver_left s +
  (P.LaneChange.changes (lane_acc s) - P.LaneChange.redirects (lane_acc s)) +
  decl_left s +
  writes_left s +
  length (room_todo s) +
  which_pot (which_q s) +
  empty_pot (empty_att s) +
  (if room_whole s then 1 else 0).

Definition valid s :=
  LW.safe 0 (w_snap s) /\
  P.LaneChange.balanced Nat.eqb (lane_acc s) /\
  empty_att s <> Some (P.Advance.Checking None) /\
  (forall v, empty_att s = Some (P.Advance.Checking (Some v)) -> v = file_ver s).

Inductive step : bool -> state -> state -> Prop :=
  (** Width refusal: strictly narrows the offered width (LibrarianWidthLaws). *)
  | C_width_refuse s r :
      w_ref_left s = S r ->
      LW.pending (w_snap s) <> [] ->
      LW.wider (LW.question (w_snap s)) = true ->
      step true s
        (CState (LW.reject 0 (w_snap s)) r (which_q s) (empty_att s)
                (file_ver s) (ver_left s) (lane_acc s) (decl_left s)
                (room_whole s) (room_todo s) (writes_left s))
  (** One-item Input_too_large: With_memory -> Alone (LibrarianBottomLaws). *)
  | C_start_alone s :
      B.choose (which_q s) true false B.All_inputs = B.Start_alone ->
      step true s
        (CState (w_snap s) (w_ref_left s) B.Alone (empty_att s)
                (file_ver s) (ver_left s) (lane_acc s) (decl_left s)
                (room_whole s) (room_todo s) (writes_left s))
  (** Nothing_to_ask retry on unchanged version (Advance.probe). *)
  | C_empty_retry s next_att :
      P.Advance.probe Nat.eqb (empty_att s) (Some (file_ver s)) true = P.Advance.Ask next_att ->
      step true s
        (CState (w_snap s) (w_ref_left s) (which_q s) (Some next_att)
                (file_ver s) (ver_left s) (lane_acc s) (decl_left s)
                (room_whole s) (room_todo s) (writes_left s))
  (** Nothing_to_ask retry after a new file version / cut. *)
  | C_empty_after_cut s v' old next_att :
      ver_left s = S v' ->
      empty_att s = Some (P.Advance.Checking old) ->
      P.Advance.no_new_version Nat.eqb old (Some (S (file_ver s))) = false ->
      P.Advance.probe Nat.eqb (empty_att s) (Some (S (file_ver s))) true = P.Advance.Ask next_att ->
      step true s
        (CState (w_snap s) (w_ref_left s) (which_q s) (Some next_att)
                (S (file_ver s)) v' (lane_acc s) (decl_left s)
                (room_whole s) (room_todo s) (writes_left s))
  (** Foreign-lane redirect (LaneChange.advance on Refusal true). *)
  | C_foreign_lane s issued :
      P.LaneChange.owner (lane_acc s) = Some issued ->
      P.LaneChange.moved Nat.eqb issued (P.LaneChange.declared (lane_acc s)) = true ->
      step true s
        (CState (w_snap s) (w_ref_left s) (which_q s) (empty_att s)
                (file_ver s) (ver_left s)
                (P.LaneChange.advance Nat.eqb (lane_acc s) (P.LaneChange.Refusal true))
                (decl_left s) (room_whole s) (room_todo s) (writes_left s))
  (** Make_room fits_none split (WriterQuestionLaws.Refusal.room, at most once). *)
  | C_room_split s (l : nat) :
      snd (Q.Refusal.room (fun _ : nat => true) l (Some l) (room_whole s) true) = Some l ->
      step true s
        (CState (w_snap s) (w_ref_left s) (which_q s) (empty_att s)
                (file_ver s) (ver_left s) (lane_acc s) (decl_left s)
                false (room_todo s) (writes_left s))
  (** Per-category room chunk (WriterProgressLaws.Advance.take). *)
  | C_room_chunk s ready c tail :
      P.Advance.take ready (room_todo s) = Some (c, tail) ->
      step true s
        (CState (w_snap s) (w_ref_left s) (which_q s) (empty_att s)
                (file_ver s) (ver_left s) (lane_acc s) (decl_left s)
                (room_whole s) tail (writes_left s))
  (** Stale-basis retry caused by a direct write. *)
  | C_stale_basis s w' :
      writes_left s = S w' ->
      step true s
        (CState (w_snap s) (w_ref_left s) (which_q s) (empty_att s)
                (file_ver s) (ver_left s) (lane_acc s) (decl_left s)
                (room_whole s) (room_todo s) w')
  (** External declaration change (not itself an immediate ask, charges decl_left). *)
  | C_declare s d' new_lane :
      decl_left s = S d' ->
      P.LaneChange.same_lane Nat.eqb (P.LaneChange.declared (lane_acc s)) new_lane = false ->
      step false s
        (CState (w_snap s) (w_ref_left s) (which_q s) (empty_att s)
                (file_ver s) (ver_left s)
                (P.LaneChange.advance Nat.eqb (lane_acc s) (P.LaneChange.Published new_lane))
                d' (room_whole s) (room_todo s) (writes_left s))
  (** Issuing an ask on the current lane (records owner without adding an extra ask). *)
  | C_issue_lane s :
      step false s
        (CState (w_snap s) (w_ref_left s) (which_q s) (empty_att s)
                (file_ver s) (ver_left s)
                (P.LaneChange.advance Nat.eqb (lane_acc s) P.LaneChange.Issued)
                (decl_left s) (room_whole s) (room_todo s) (writes_left s)).

Lemma step_preserves_valid ask s t : valid s -> step ask s t -> valid t.
Proof.
  intros [Hw [Hl [Hn Hv]]] St. destruct St; unfold valid in *;
    cbn [w_snap w_ref_left which_q empty_att file_ver ver_left lane_acc decl_left room_whole room_todo writes_left] in *.
  - split; [eapply LW.safe_step; [exact Hw|apply LW.Refuse; assumption]|].
    split; [exact Hl|split; assumption].
  - split; [exact Hw|split; [exact Hl|split; assumption]].
  - split; [exact Hw|split; [exact Hl|split]].
    + destruct (empty_att s) as [[|old]|] eqn:Ea; cbn in H.
      * injection H as <-. discriminate.
      * destruct old as [v|]; [|contradiction].
        rewrite (Hv v eq_refl) in H. cbn in H. rewrite Nat.eqb_refl in H. discriminate.
      * injection H as <-. discriminate.
    + destruct (empty_att s) as [[|old]|] eqn:Ea; cbn in H.
      * injection H as <-. intros v E. injection E as <-. reflexivity.
      * destruct old as [v|]; [|contradiction].
        rewrite (Hv v eq_refl) in H. cbn in H. rewrite Nat.eqb_refl in H. discriminate.
      * injection H as <-. intros; discriminate.
  - rewrite H0 in H2. cbn in H2. rewrite H1 in H2. injection H2 as <-.
    split; [exact Hw|split; [exact Hl|split; [discriminate|]]].
    intros v E. injection E as <-. reflexivity.
  - split; [exact Hw|split; [apply P.LaneChange.preserved; [apply Nat.eqb_refl|exact Hl]|split; assumption]].
  - split; [exact Hw|split; [exact Hl|split; assumption]].
  - split; [exact Hw|split; [exact Hl|split; assumption]].
  - split; [exact Hw|split; [exact Hl|split; assumption]].
  - split; [exact Hw|split; [apply P.LaneChange.preserved; [apply Nat.eqb_refl|exact Hl]|split; assumption]].
  - split; [exact Hw|split; [apply P.LaneChange.preserved; [apply Nat.eqb_refl|exact Hl]|split; assumption]].
Qed.

Lemma step_potential ask s t :
  valid s -> step ask s t ->
  if ask then potential t < potential s else potential t <= potential s.
Proof.
  intros [Hw [Hl [Hn Hv]]] St. destruct St; unfold potential in *;
    cbn [w_snap w_ref_left which_q empty_att file_ver ver_left lane_acc decl_left room_whole room_todo writes_left].
  - lia.
  - apply B.alone_requires_range in H as [-> _]. cbn. lia.
  - destruct (empty_att s) as [[|old]|] eqn:Ea; cbn in H.
    + injection H as <-. cbn. lia.
    + destruct old as [v|]; [|contradiction].
      rewrite (Hv v eq_refl) in H. cbn in H. rewrite Nat.eqb_refl in H. discriminate.
    + injection H as <-. cbn. lia.
  - rewrite H0 in H2. cbn in H2. rewrite H1 in H2.
    injection H2 as <-. cbn. lia.
  - destruct Hl as [U R]. specialize (R issued H H0).
    cbn [P.LaneChange.advance P.LaneChange.changes P.LaneChange.redirects].
    rewrite H. unfold P.LaneChange.replaced. rewrite H0.
    cbn [andb P.LaneChange.changes P.LaneChange.redirects]. lia.
  - apply Q.Refusal.chunks_now in H as [_ [Rw _]]. rewrite Rw. lia.
  - pose proof (P.Advance.strictly_fewer _ _ H). lia.
  - lia.
  - cbn [P.LaneChange.advance P.LaneChange.changes P.LaneChange.redirects].
    rewrite H0. cbn [P.LaneChange.changes P.LaneChange.redirects]. destruct Hl as [U _]. lia.
  - cbn [P.LaneChange.advance P.LaneChange.changes P.LaneChange.redirects]. lia.
Qed.

Inductive chain : nat -> state -> state -> Prop :=
  | Ch_nil s : chain 0 s s
  | Ch_step n ask s t u :
      step ask s t -> chain n t u ->
      chain (if ask then S n else n) s u.

Theorem no_ask_loop_combined n s t :
  valid s -> chain n s t -> n <= potential s.
Proof.
  intros V C. induction C as [s|n ask s t u St C IH]; [lia|].
  pose proof (step_potential V St) as P.
  pose proof (IH (step_preserves_valid V St)) as B.
  destruct ask; lia.
Qed.

Theorem no_ask_loop_initial_bound n w_s R V D W C l0 t :
  LW.safe 0 w_s ->
  let s0 := CState w_s R B.With_memory None 0 V
                   (P.LaneChange.Account l0 None 0 0) D true (repeat 0 C) W in
  chain n s0 t ->
  n <= R + V + D + W + C + 4.
Proof.
  intros Hw s0 Ch.
  assert (Vs : valid s0).
  { split; [exact Hw|split; [split; [cbn; lia|intros; discriminate]|split; [discriminate|intros; discriminate]]]. }
  pose proof (no_ask_loop_combined Vs Ch) as B.
  unfold potential, s0 in B.
  cbn [w_ref_left ver_left lane_acc decl_left writes_left room_todo which_q empty_att room_whole which_pot empty_pot P.LaneChange.changes P.LaneChange.redirects] in B.
  rewrite repeat_length in B. lia.
Qed.

End ImmediateChain.

End JointInvariants.

(** =====================================================================
    4. Negative Controls & Constructive Reachability Witnesses
    ===================================================================== *)
Module Controls.

(** 4.1 Adopting at the end loses coverage of passed rows. *)
Definition buggy_adopt_at_end (src : list D.Coverage.duty) (limit : nat) : D.Coverage.state :=
  (* Adopts at the end of the turn log: drops unread duties without recording them. *)
  D.Coverage.State src [] [] D.Coverage.Current 1 limit.

Theorem adopt_at_end_control :
  let src := [D.Coverage.Item 1] in
  let good_cov := D.Coverage.arrive (D.Coverage.start 0 8) src in
  let bad_cov := buggy_adopt_at_end src 8 in
  R.Opening.adopt (@R.Opening.Damaged nat nat 99) = R.Opening.From_start (Some 99) /\
  D.Coverage.accounted good_cov /\
  ~ D.Coverage.accounted bad_cov.
Proof.
  cbn zeta. repeat split.
  intro H. unfold D.Coverage.accounted, buggy_adopt_at_end in H. cbn in H. discriminate.
Qed.

(** 4.2 Accepting a stale answer breaks AnswerOnlyWhenCurrent. *)
Definition buggy_apply_stale (s : Q.Session.state) (id : nat) : Q.Session.state :=
  Q.Session.State (Q.Session.issued s) (Q.Session.display s)
    (Q.Session.active s) (id :: Q.Session.committed s).

Theorem apply_stale_answer_control :
  let s := Q.Session.execute 10 [Q.Session.Begin; Q.Session.Begin] in
  Q.Session.active s = Some 2 /\
  Q.Session.advance 10 s (Q.Session.Finish 1 true) = s /\
  Q.Session.committed (buggy_apply_stale s 1) = [1] /\
  Q.Session.active s <> Some 1.
Proof.
  repeat split; discriminate.
Qed.

(** 4.3 The end of one item cannot justify E4 during an ask. *)
Definition e4_stateless_lit (w : P.writer) (a : P.alarm) : bool :=
  match w, a with
  | P.Live (P.Seen s P.Lane _ _ true _ _), P.E4 =>
      match s with P.Bottom => false | _ => true end
  | _, _ => P.lit B.e4 w a
  end.

Theorem e4_reads_any_one_item_end_control :
  let alone_asking := P.Live (P.Seen P.Asking P.Lane None true true false false) in
  ~ In P.E4 (P.alarms B.e4 alone_asking) /\
  e4_stateless_lit alone_asking P.E4 = true /\
  B.Controls.executes B.Controls.first_alone /\
  B.position B.Controls.first_alone = B.Asking B.Alone B.Controls.Only 1 0.
Proof.
  split; [apply P.alone_after_input|].
  split; [reflexivity|].
  destruct B.Controls.reaches_alone as [He [Hp _]]. auto.
Qed.

(** 4.4 A missing lane cannot justify E4. *)
Definition e4_ignores_lane (u m _ : bool) := u && m.

Theorem e4_reads_no_lane_control :
  let moved_lane := P.Live (P.Seen P.Resting (P.Refused true false) None true true false false) in
  ~ In P.E4 (P.alarms B.e4 moved_lane) /\
  In P.E4 (P.alarms e4_ignores_lane moved_lane) /\
  B.Controls.signal (B.Controls.set_lane B.Controls.bare B.Controls.Pair) = false.
Proof.
  split.
  - rewrite P.e4_only_on_current; [intros [D _]; discriminate|].
    intros u m l; reflexivity.
  - split; [rewrite P.displayed; reflexivity|reflexivity].
Qed.

(** 4.5 E4 must refer to the current head line. *)
Theorem e4_reads_end_of_skipped_item_control :
  let before := P.Head.Stamp 0 (P.Head.Refused_at 0) in
  let after := P.Head.advance before (P.Head.Move 1 (P.Head.Skipped_large tt)) in
  let skipped_obs := P.Live (P.Seen P.Idle (P.Head.verdict after true true) None true true false false) in
  P.Head.current after /\
  ~ In P.E4 (P.alarms B.e4 skipped_obs) /\
  e4_stateless_lit skipped_obs P.E4 = true /\
  P.Head.position before <> P.Head.position after /\
  B.Controls.executes B.Controls.skipped /\
  B.position B.Controls.skipped = B.Passed B.Size_skip.
Proof.
  split; [exact I|].
  split; [rewrite P.displayed; discriminate|].
  split; [reflexivity|].
  split; [discriminate|].
  destruct B.Controls.reaches_size_skip as [He [Hp _]]. auto.
Qed.

(** 4.6 A pulse preserves E4. *)
Definition e4_narrow_lit (w : P.writer) (a : P.alarm) : bool :=
  match w, a with
  | P.Live (P.Seen P.Resting (P.Refused true true) _ _ true _ _), P.E4 => true
  | P.Live (P.Seen _ (P.Refused _ _) _ _ _ _ _), P.E4 => false
  | _, _ => P.lit B.e4 w a
  end.

Theorem e4_reads_the_state_control :
  let resting := P.Live (P.Seen P.Resting (P.Refused true true) None true true false false) in
  let pulsing := P.Live (P.Seen P.Asking (P.Refused true true) None true true false false) in
  (In P.E4 (P.alarms B.e4 resting) <-> In P.E4 (P.alarms B.e4 pulsing)) /\
  e4_narrow_lit resting P.E4 = true /\
  e4_narrow_lit pulsing P.E4 = false.
Proof.
  split; [apply P.pulse_keeps_e4|split; reflexivity].
Qed.

(** 4.7 Launch alone cannot guarantee a registered writer. *)
Definition launcher_route {Writer : Type} (closed : bool) (live : option Writer) : W.route_to Writer :=
  if closed then W.Unavailable
  else match live with Some w => W.Use w | None => W.Unavailable end.

Theorem launcher_makes_writer_control :
  W.route false (@None nat) W.Table.on = W.Reserve /\
  W.route false (@None nat) W.Table.on <> W.Unavailable /\
  launcher_route false (@None nat) = W.Unavailable.
Proof.
  repeat split; discriminate.
Qed.

(** 4.8 Launcher ownership permits a fair trace with no running writer.
    Under [launcher_step], Claim checks [launcher_route] instead of [W.route],
    so Install and Boot are permanently disabled on [launcher_stuck_state];
    the stuttering trace is therefore genuinely weakly fair for every buggy
    action while violating [W.Pulse.served], whereas the good [W.Table.step]
    enables Install on the exact same state. *)
Inductive launcher_step : W.Table.action -> W.Table.state -> W.Table.state -> Prop :=
  | L_register s b : launcher_step W.Table.Registry s (W.Table.membership s b)
  | L_claim s observed candidate :
      launcher_route false (W.Table.live observed) = W.Reserve ->
      W.Table.entry s = observed ->
      launcher_step W.Table.Install s (W.Table.change s candidate)
  | L_launch s id :
      W.Table.entry s = Some (id, W.Table.Pending) ->
      W.start (W.Table.closed s) (fun _ => W.Table.registered s) = true ->
      launcher_step W.Table.Boot s
        (W.Table.replace s (Some (id, W.Table.Launched)) (id :: W.Table.owners s))
  | L_stay s : launcher_step W.Table.Observe s s.

Definition launcher_stuck_state : W.Table.state :=
  W.Table.State true false None [].

Theorem launcher_makes_writer_live_control :
  let s := fun (_ : nat) => launcher_stuck_state in
  let a := fun (_ : nat) => W.Table.Observe in
  W.Table.reachable (s 0) /\
  (forall i, launcher_step (a i) (s i) (s (S i))) /\
  (forall i t, ~ launcher_step W.Table.Install (s i) t) /\
  (forall i t, ~ launcher_step W.Table.Boot (s i) t) /\
  (exists t, W.Table.step W.Table.Install (s 0) t) /\
  (forall i, W.Pulse.needs_writer (s i)) /\
  ~ (exists j, W.Pulse.served (s j)).
Proof.
  cbn zeta. repeat split.
  - eapply W.Table.Next; [apply W.Table.Init|apply W.Table.Register].
  - intro i. apply L_stay.
  - intros i t H. inversion H; subst; discriminate.
  - intros i t H. inversion H; subst. discriminate.
  - exists (W.Table.change launcher_stuck_state 1).
    eapply W.Table.Claim with (observed := None) (first := W.Table.on); reflexivity.
  - intros [j [F|[id E]]]; discriminate.
Qed.

(** 4.9 Advancing position before writing loses PositionHasLine.
    Models a [position_first] mutant that persists the new cursor [pf_dpos]
    before the journal append fails via [R.Ledger.LostWrite], then crashes,
    restarts, and reuses the surviving [Started] tip: the good recovered
    ledger still has [cursor = 0] ([R.Ledger.running_has_line]), whereas the
    mutant wakes with [pf_dpos = 1 <> R.Ledger.cursor start]. *)
Record pos_first_state := PFState {
  pf_ledger : @R.Ledger.state nat nat;
  pf_dpos   : nat
}.

Inductive pos_first_step : pos_first_state -> pos_first_state -> Prop :=
  | PF_good s l' :
      R.Ledger.step Nat.eqb (fun p => p = 0) 8 (pf_ledger s) l' ->
      pos_first_step s (PFState l' (pf_dpos s))
  | PF_buggy_write_then_lose s r :
      R.Ledger.issue (fun p => p = 0) 8 (pf_ledger s) r ->
      pos_first_step s
        (PFState (R.Ledger.switch (pf_ledger s) (R.Ledger.Stopped R.Opening.Unwritable))
                 (R.Ledger.cursor r)).

Theorem position_first_control :
  let l0 := @R.Ledger.State nat nat [] (0, 10) R.Ledger.Booting true in
  let start := R.Ledger.Line R.Ledger.Started 0 None (0, 10) 0 in
  let l1 := R.Ledger.receive Nat.eqb l0 start R.Ledger.Synced in
  let read_row := R.Ledger.next start R.Ledger.Read (0, 10) 1 in
  let l2 := R.Ledger.switch l1 (R.Ledger.Stopped R.Opening.Unwritable) in
  let l3 := R.Ledger.switch l2 R.Ledger.Gone in
  let l4 := R.Ledger.switch l3 R.Ledger.Booting in
  let l5 := R.Ledger.State (R.Ledger.history l4) (R.Ledger.disk l4) (R.Ledger.Ready start) true in
  let s0 := PFState l0 0 in
  let s1 := PFState l1 0 in
  let s2 := PFState l2 (R.Ledger.cursor read_row) in
  let s3 := PFState l3 (R.Ledger.cursor read_row) in
  let s4 := PFState l4 (R.Ledger.cursor read_row) in
  let s5 := PFState l5 (R.Ledger.cursor read_row) in
  pos_first_step s0 s1 /\
  pos_first_step s1 s2 /\
  pos_first_step s2 s3 /\
  pos_first_step s3 s4 /\
  pos_first_step s4 s5 /\
  R.Ledger.reachable Nat.eqb (fun p => p = 0) 8 l5 /\
  R.Ledger.owner l5 = R.Ledger.Ready start /\
  R.Ledger.head l5 = Some start /\
  R.Ledger.cursor start = 0 /\
  pf_dpos s5 = 1 /\
  pf_dpos s5 <> R.Ledger.cursor start.
Proof.
  cbn zeta.
  set (l0 := @R.Ledger.State nat nat [] (0, 10) R.Ledger.Booting true).
  set (start := R.Ledger.Line R.Ledger.Started 0 None (0, 10) 0).
  set (l1 := R.Ledger.receive Nat.eqb l0 start R.Ledger.Synced).
  set (read_row := R.Ledger.next start R.Ledger.Read (0, 10) 1).
  set (l2 := R.Ledger.switch l1 (R.Ledger.Stopped R.Opening.Unwritable)).
  set (l3 := R.Ledger.switch l2 R.Ledger.Gone).
  set (l4 := R.Ledger.switch l3 R.Ledger.Booting).
  set (l5 := R.Ledger.State (R.Ledger.history l4) (R.Ledger.disk l4) (R.Ledger.Ready start) true).
  assert (I0 : R.Ledger.issue (fun p => p = 0) 8 l0 start)
    by (apply R.Ledger.Begin; reflexivity).
  assert (St01 : R.Ledger.step Nat.eqb (fun p => p = 0) 8 l0 l1)
    by (apply R.Ledger.Store; exact I0).
  assert (I1 : R.Ledger.issue (fun p => p = 0) 8 l1 read_row).
  { apply R.Ledger.Write with (h := start); cbn; try discriminate; try lia; try reflexivity.
    apply R.Ledger.Touch; [left; reflexivity|discriminate]. }
  assert (St12 : R.Ledger.step Nat.eqb (fun p => p = 0) 8 l1 l2)
    by (apply R.Ledger.LostWrite with (r := read_row); exact I1).
  assert (St23 : R.Ledger.step Nat.eqb (fun p => p = 0) 8 l2 l3) by apply R.Ledger.Crash.
  assert (St34 : R.Ledger.step Nat.eqb (fun p => p = 0) 8 l3 l4) by apply R.Ledger.Restart.
  assert (St45 : R.Ledger.step Nat.eqb (fun p => p = 0) 8 l4 l5)
    by (apply R.Ledger.Reuse_tip; reflexivity).
  assert (R5 : R.Ledger.reachable Nat.eqb (fun p => p = 0) 8 l5).
  { eapply R.Ledger.Take; [|exact St45].
    eapply R.Ledger.Take; [|exact St34].
    eapply R.Ledger.Take; [|exact St23].
    eapply R.Ledger.Take; [|exact St12].
    eapply R.Ledger.Take; [apply R.Ledger.Init|exact St01]. }
  repeat split; try assumption; try reflexivity; try discriminate.
  - apply PF_good. exact St01.
  - apply PF_buggy_write_then_lose. exact I1.
  - apply PF_good. exact St23.
  - apply PF_good. exact St34.
  - apply PF_good. exact St45.
Qed.

(** 4.10 Marking only Booting misses an offline writer with a lagging disk. *)
Definition mark_booting_only {P_cur : Type} (l : @R.Ledger.state nat P_cur) : bool :=
  match R.Ledger.owner l with R.Ledger.Booting => true | _ => false end.

Theorem read_unmarked_without_writer_control :
  let start := R.Ledger.Line R.Ledger.Started 0 None (0, 10) 0 in
  let commit := R.Ledger.next start R.Ledger.Direct (1, 20) 0 in
  let lagging_gone := R.Ledger.State [commit; start] (0, 10) R.Ledger.Gone true in
  let win_gone := O.Window.State 1 (O.Window.Hidden O.Offline) in
  R.Ledger.reachable Nat.eqb (fun p => p = 0) 8 lagging_gone /\
  R.Ledger.trusted lagging_gone = true /\
  R.Ledger.head lagging_gone = Some commit /\
  R.Ledger.disk lagging_gone <> R.Ledger.target commit /\
  O.warning (O.Window.inspect win_gone win_gone (Some (0, 10))) = Some O.Offline /\
  mark_booting_only lagging_gone = false.
Proof.
  cbn zeta.
  set (start := R.Ledger.Line R.Ledger.Started 0 None (0, 10) 0).
  set (commit := R.Ledger.next start R.Ledger.Direct (1, 20) 0).
  set (s1 := R.Ledger.State [start] (0, 10) (R.Ledger.Ready start) true).
  assert (R1 : R.Ledger.reachable Nat.eqb (fun p => p = 0) 8 s1).
  { replace s1 with (R.Ledger.receive Nat.eqb (R.Ledger.State [] (0, 10) R.Ledger.Booting true)
                       start R.Ledger.Synced) by reflexivity.
    eapply R.Ledger.Take; [apply R.Ledger.Init|apply R.Ledger.Store; apply R.Ledger.Begin; reflexivity]. }
  assert (W1 : R.Ledger.issue (fun p => p = 0) 8 s1 commit).
  { apply R.Ledger.Write with (h := start); cbn; try discriminate; try lia; try reflexivity.
    apply R.Ledger.Rewrite; cbn; try lia; try discriminate; auto. }
  assert (R2 : R.Ledger.reachable Nat.eqb (fun p => p = 0) 8 (R.Ledger.receive Nat.eqb s1 commit R.Ledger.Unknown))
    by (eapply R.Ledger.Take; [exact R1|apply R.Ledger.Store; exact W1]).
  assert (R3 : R.Ledger.reachable Nat.eqb (fun p => p = 0) 8
      (R.Ledger.switch (R.Ledger.receive Nat.eqb s1 commit R.Ledger.Unknown) R.Ledger.Gone))
    by (eapply R.Ledger.Take; [exact R2|apply R.Ledger.Crash]).
  repeat split; try exact R3; discriminate.
Qed.

(** 4.11 Retiring a registered writer can discard a queued write.
    Models a [buggy_retire_step] relation on [W.Mailbox.phase] that drops the
    [registered = false] guard on [Gone] and [Missing], allowing a queued Write
    for a registered Keeper to transition [Waiting Running [Retire] -> Looking ->
    Done Refused], whereas [W.Mailbox.step true] forbids both transitions. *)
Inductive buggy_retire_step (registered : bool) :
    W.Mailbox.event -> W.Mailbox.phase -> W.Mailbox.phase -> Prop :=
  | BR_good a s t :
      W.Mailbox.step registered a s t ->
      buggy_retire_step registered a s t
  | BR_gone_always m ahead :
      m <> W.Mailbox.Booting ->
      buggy_retire_step registered (W.Mailbox.Depart W.Mailbox.Retirement)
        (W.Mailbox.Waiting m (W.Mailbox.Retire :: ahead)) W.Mailbox.Looking
  | BR_missing_always :
      buggy_retire_step registered W.Mailbox.Unregistered
        W.Mailbox.Looking (W.Mailbox.Done W.Mailbox.Refused).

Theorem retire_ignores_registry_control :
  W.removal true (Some 1) = W.Protected /\
  (forall t, W.Mailbox.step true W.Mailbox.Handle
      (W.Mailbox.Waiting W.Mailbox.Running [W.Mailbox.Retire]) t ->
      t = W.Mailbox.Waiting W.Mailbox.Running [] \/
      t = W.Mailbox.Waiting W.Mailbox.Stopped []) /\
  (forall t, ~ W.Mailbox.step true (W.Mailbox.Depart W.Mailbox.Retirement)
      (W.Mailbox.Waiting W.Mailbox.Running [W.Mailbox.Retire]) t) /\
  (forall s t, ~ W.Mailbox.step true W.Mailbox.Unregistered s t) /\
  buggy_retire_step true (W.Mailbox.Depart W.Mailbox.Retirement)
    (W.Mailbox.Waiting W.Mailbox.Running [W.Mailbox.Retire]) W.Mailbox.Looking /\
  buggy_retire_step true W.Mailbox.Unregistered
    W.Mailbox.Looking (W.Mailbox.Done W.Mailbox.Refused).
Proof.
  repeat split.
  - intros t H. exact (W.Mailbox.registered_rejects_retire H).
  - intros t H. inversion H; discriminate.
  - intros s t H. exact (W.Mailbox.stable_member H).
  - apply BR_gone_always. discriminate.
  - apply BR_missing_always.
Qed.

(** 4.12 Splitting at a turn boundary can lose a pending duty. *)
Definition buggy_boot_turnline (has_turn_line : bool) (src : list D.Coverage.duty) (limit : nat)
    : D.Coverage.state :=
  (* Treats existing turn lines without a journal as a lost journal and adopts at the end. *)
  if has_turn_line then D.Coverage.State src [] [] D.Coverage.Current 1 limit
  else D.Coverage.arrive (D.Coverage.start 0 limit) src.

Theorem split_by_turn_lines_control :
  let src := [D.Coverage.Item 1] in
  let good_boot := D.Coverage.arrive (D.Coverage.start 0 8) src in
  R.Opening.boot (@R.Opening.Absent nat nat) = R.Opening.Start /\
  D.Coverage.accounted good_boot /\
  D.Coverage.accounted (buggy_boot_turnline false src 8) /\
  ~ D.Coverage.accounted (buggy_boot_turnline true src 8).
Proof.
  cbn zeta. repeat split.
  intro H. unfold D.Coverage.accounted, buggy_boot_turnline in H. cbn in H. discriminate.
Qed.

(** 4.13 A second read after adoption is reachable.
    full joined Ledger + Coverage trace Read -> Corrupt -> Lost -> AdoptStart(0) -> Read. *)
Theorem second_reading_after_adopt_witness :
  exists l_final c_final h1 ha h2,
    JointInvariants.ledger_coverage 8 l_final c_final /\
    R.Ledger.history l_final = [h2; ha; h1; R.Ledger.Line R.Ledger.Started 0 None (0, 10) 0] /\
    R.Ledger.why h1 = R.Ledger.Read /\ R.Ledger.cursor h1 = 1 /\
    R.Ledger.why ha = R.Ledger.AdoptStart /\ R.Ledger.cursor ha = 0 /\
    R.Ledger.why h2 = R.Ledger.Read /\ R.Ledger.cursor h2 = 1 /\
    D.Coverage.deliveries 7 (D.Coverage.history c_final) = 1 /\
    D.Coverage.occurrences 7 (D.Coverage.source c_final) = 1 /\
    R.Ledger.reachable Nat.eqb (fun p => p = 0) 8 l_final /\
    D.Coverage.accounted c_final.
Proof.
  set (l0 := @R.Ledger.State nat nat [] (0, 10) R.Ledger.Booting true).
  set (c0 := D.Coverage.start 0 8).
  assert (H0 : JointInvariants.ledger_coverage 8 l0 c0) by apply JointInvariants.LC_init.
  set (c1 := D.Coverage.arrive c0 [D.Coverage.Item 7]).
  assert (H1 : JointInvariants.ledger_coverage 8 l0 c1)
    by (apply JointInvariants.LC_arrive; [exact H0|reflexivity]).
  set (st := R.Ledger.Line R.Ledger.Started 0 None (0, 10) 0).
  set (l1 := R.Ledger.receive Nat.eqb l0 st R.Ledger.Synced).
  assert (H2 : JointInvariants.ledger_coverage 8 l1 c1)
    by (apply JointInvariants.LC_first_boot; [exact H1|reflexivity..]).
  set (h1 := R.Ledger.next st R.Ledger.Read (0, 10) 1).
  set (l2 := R.Ledger.receive Nat.eqb l1 h1 R.Ledger.Synced).
  set (c2 := D.Coverage.write c1 [D.Coverage.Passed 7 D.Coverage.Delivered] []).
  assert (H3 : JointInvariants.ledger_coverage 8 l2 c2).
  { apply (@JointInvariants.LC_read 8 l1 c1 st D.Coverage.Delivered []
             [D.Coverage.Passed 7 D.Coverage.Delivered] [] H2);
      try reflexivity; try discriminate; try (cbn; lia);
      try (apply D.Coverage.room_exact; cbn; lia). }
  set (l3 := R.Ledger.corrupt l2 (Some 99)).
  assert (H4 : JointInvariants.ledger_coverage 8 l3 c2).
  { apply JointInvariants.LC_corrupt; [exact H3|unfold R.Ledger.between; cbn; discriminate]. }
  set (l4 := R.Ledger.switch l3 (R.Ledger.Stopped R.Opening.Lost)).
  assert (H5 : JointInvariants.ledger_coverage 8 l4 c2).
  { apply JointInvariants.LC_stop_lost; [exact H4|right; exists h1; reflexivity|discriminate]. }
  set (ha := R.Ledger.Line R.Ledger.AdoptStart 0 None (0, 10) 0).
  set (l5 := R.Ledger.receive Nat.eqb l4 ha R.Ledger.Synced).
  set (c5 := D.Coverage.arrive (D.Coverage.start 0 8) (D.Coverage.source c2)).
  assert (H6 : JointInvariants.ledger_coverage 8 l5 c5).
  { apply (@JointInvariants.LC_adopt_from_start 8 l4 c2 R.Opening.Lost (Some 99) H5);
      reflexivity. }
  set (h2 := R.Ledger.next ha R.Ledger.Read (0, 10) 1).
  set (l6 := R.Ledger.receive Nat.eqb l5 h2 R.Ledger.Synced).
  set (c6 := D.Coverage.write c5 [D.Coverage.Passed 7 D.Coverage.Delivered] []).
  assert (H7 : JointInvariants.ledger_coverage 8 l6 c6).
  { apply (@JointInvariants.LC_read 8 l5 c5 ha D.Coverage.Delivered []
             [D.Coverage.Passed 7 D.Coverage.Delivered] [] H6);
      try reflexivity; try discriminate; try (cbn; lia);
      try (apply D.Coverage.room_exact; cbn; lia). }
  destruct (JointInvariants.passed_accounted_joint H7) as [Hr [Ha _]].
  exists l6, c6, h1, ha, h2. repeat split; assumption.
Qed.

(** 4.14 A replacement writer can write.
    joined Table + Mailbox witness where writer 1 retires, the Keeper re-registers,
    writer 2 reserves & boots, and commits the write. *)
Theorem write_by_a_new_writer_witness :
  let t1 := W.Table.State true false (Some (1, W.Table.Launched)) [1] in
  let t4 := W.Table.State false false (Some (1, W.Table.Retired)) [] in
  let t7 := W.Table.State true false (Some (2, W.Table.Launched)) [2] in
  W.Table.reachable t1 /\
  W.Table.reachable t4 /\
  W.Table.reachable t7 /\
  W.Table.owners t7 = [2] /\
  W.Mailbox.trace (W.Mailbox.Done W.Mailbox.Committed) 1 1.
Proof.
  pose proof (JointInvariants.table_new_writer_commits (id1 := 1) (id2 := 2) ltac:(discriminate)) as H.
  cbn zeta. cbn in H. tauto.
Qed.

End Controls.

(** The table and the coalescing mailbox share a linearization point.
    The owner signals Retired by sealing its slot after switch cleanup.
    A reservation inherits that exact sealed payload before its first
    lane observation. Losing reservations do not consume the payload. *)
Module Takeover.
Module T := W.Table.
Module H := P.Handoff.
Module M := P.Molt.

Definition delivered slot :=
  snd (H.take (fst (H.seed (H.carry slot)))).

Theorem rejoin_transfers old fresh q pending incoming next wake :
  H.send (H.Receiving q) incoming = Some (next, wake) ->
  let closing := T.State true false (Some (old,T.Retiring)) [old] in
  let gone := T.State true false (Some (old,T.Retired)) [] in
  let candidate := T.change gone fresh in
  let running := T.State true false (Some (fresh,T.Launched)) [fresh] in
  let packet := delivered (H.seal pending next) in
  (forall other, ~ T.step T.Install closing other) /\
  T.step T.Ended closing gone /\
  T.step T.Install gone candidate /\
  T.step T.Boot candidate running /\
  M.includes packet pending /\ M.includes packet incoming.
Proof.
  intro A. cbn zeta.
  pose proof (T.register_during_retirement old)
    as [_ [_ [_ [blocked [_ [ended _]]]]]].
  split; [exact blocked|]. split; [exact ended|].
  split; [eapply T.Claim with (observed := Some (old,T.Retired)) (first := T.on);
          reflexivity|].
  split.
  - exact (@T.Launch (T.State true false (Some (fresh,T.Pending)) []) fresh eq_refl eq_refl).
  - exact (H.accepted_survives (H.Receiving q) incoming pending A).
Qed.

Theorem failed_confirmation candidate successor pending :
  let s := T.State true false (Some (candidate,T.Pending)) [] in
  let stopped := T.State true false (Some (candidate,T.Retired)) [] in
  T.step T.Drop s stopped /\
  T.step T.Install stopped (T.change stopped successor) /\
  delivered (H.seal M.bottom (fst (H.seed pending))) = pending.
Proof.
  cbn zeta. split.
  - exact (@T.Abort (T.State true false (Some (candidate,T.Pending)) []) candidate eq_refl).
  - split.
    + eapply T.Claim with (observed := Some (candidate,T.Retired)) (first := T.on);
        reflexivity.
    + apply H.aborted_successor.
Qed.
End Takeover.

(** Settlement and dispatch are different transitions. A failed Start
    cannot turn an already published receipt into permission to retry.
    The primary label of a new full molt may hide a concurrent growth
    reason. The new ticket carries the entire pre-dispatch batch. *)
Module Confirmed.
Module M := P.Molt.
Module F := P.Dispatch.

Definition staged {A} (batch : A -> M.held) (change : Q.change A) :=
  match change with
  | Q.Start a | Q.Replace a => batch a
  | Q.Keep | Q.Cancel => M.bottom
  end.

Definition restore {A} (batch : A -> M.held) same before after phase prior taken published :=
  F.pending phase prior
    (M.join taken (staged batch (Q.follow same before after))) published.

Theorem receipt_before_follow {A R} (batch : A -> M.held) same before after
    prior taken published (answer : R) won peek :
  peek tt = Some answer -> (won = None \/ won = Some answer) ->
  W.first_answer won peek = Some answer /\
  M.includes (restore batch same before after F.Before_follow prior taken published)
    (staged batch (Q.follow same before after)) /\
  restore batch same before after F.Followed prior taken published = published.
Proof.
  intros B C. split; [eapply W.reply_wins; eauto|]. split; [|reflexivity].
  set (extra := staged batch (Q.follow same before after)).
  unfold restore. fold extra.
  destruct (M.recovers_pending prior (M.join taken extra) published) as [_ [I _]].
  eapply M.inherits; [exact I|apply (proj2 (M.unite taken extra))].
Qed.

Theorem same_ask_is_spent {A} (batch : A -> M.held) same a :
  same a a = true ->
  restore batch same (Some a) (Some a) F.Before_follow M.bottom M.bottom M.bottom = M.bottom.
Proof. unfold restore, Q.follow, Q.current. intros E. now rewrite E. Qed.

Theorem hidden_growth_preserved epoch growth :
  let earlier := M.Held (Some epoch) None in
  let batch := M.Held (Some epoch) (Some growth) in
  let launch := restore (fun _ : nat => batch) Nat.eqb (Some 1) (Some 2) in
  P.Schedule.primary batch = Some (P.Schedule.Epoch epoch) /\
  M.growth (launch F.Before_follow earlier M.bottom M.bottom) = Some growth /\
  launch F.Followed earlier M.bottom M.bottom = M.bottom.
Proof. repeat split; reflexivity. Qed.

Theorem primary_only_mutant epoch growth :
  let label := M.Held (Some epoch) None in
  let batch := M.Held (Some epoch) (Some growth) in
  P.Schedule.primary label = P.Schedule.primary batch /\
  ~ M.includes label batch.
Proof. split; [reflexivity|]. unfold M.includes. cbn. discriminate. Qed.
End Confirmed.

(** No-answer, on the one-item branch of Librarian_machine. The work
    issued, the declaration that judges the reply and the declaration
    held by Librarian_level when reading the stored refusal can differ. *)
Module BottomAlarm.
Section Reading.
Context {Key Fact Observation Lane Basis : Type}.
Variable key : Key -> Key -> bool.
Variable same : Lane -> Lane -> bool.
Variable equal : Basis -> Basis -> bool.
Hypothesis key_ok : forall k s, key k s = true <-> k = s.
Hypothesis same_ok : forall l r, same l r = true <-> l = r.
Hypothesis equal_ok : forall x y, equal x y = true <-> x = y.
Variable classify : Observation -> B.vote Fact.
Variable input : Fact -> bool.
Variable keys : Lane -> list Key.
Variable unadmitted : Lane -> bool.
Variables issued declared : Lane.
Variable slots : list (Key * Observation).

Definition retained := B.select key (keys issued) slots.
Definition current := B.select key (keys declared) retained.
Definition report := B.to_votes classify retained.
Definition replaced := P.LaneChange.replaced same issued (Some declared)
  (match current with [] => true | _ => false end).
Definition decide which basis tail :=
  B.decision key input which (equal basis tail) replaced
    (unadmitted declared) (keys declared) report.

Lemma source k :
  In k (keys declared) -> B.read_vote key k report <> B.Quiet ->
  In k (keys issued) /\ current <> [].
Proof.
  intros D N.
  pose proof (proj1 (B.reported_once key key_ok k report N) eq_refl) as One.
  assert (I : In (k, B.read_vote key k report) (B.matches key k report))
    by (rewrite One; now left).
  apply (B.matches_in key key_ok) in I as [I _].
  unfold report, B.to_votes in I. apply in_map_iff in I as [[s v] [E I]].
  cbn in E. inversion E; subst s.
  split.
  - apply (B.select_exact key key_ok) in I. tauto.
  - assert (H : In (k,v) current)
      by (apply (B.select_exact key key_ok); auto).
    intro Empty. rewrite Empty in H. contradiction.
Qed.

Definition complete :=
  unadmitted declared = false /\
  (forall k, In k (keys declared) -> B.read_vote key k report <> B.Quiet) /\
  (exists k, In k (keys declared) /\ B.read_vote key k report = B.Bare).

Theorem stored which basis tail :
  decide which basis tail = B.Rest_unsized <-> basis = tail /\ complete.
Proof.
  assert (Shape : forall w c b j,
    B.choose w c b j = B.Rest_unsized <-> c = true /\ b = false /\ j = B.Bare_left)
    by (destruct w,c,b,j; intuition discriminate).
  unfold decide, B.decision, complete.
  rewrite Shape, equal_ok, (B.bare_exact key key_ok). split; [tauto|].
  intros [E [A [N [k [D H]]]]]. destruct (source k D (N k D)) as [_ Cur].
  assert (R : replaced = false).
  { unfold replaced, P.LaneChange.replaced. destruct current; [contradiction|reflexivity]. }
  assert (K : keys declared <> []) by (intro K; rewrite K in D; contradiction).
  firstorder.
Qed.

Definition holds {A : Type} (eqb : A -> A -> bool) (x : A) seen :=
  match seen with None => false | Some y => eqb x y end.

Lemma holds_iff {A : Type} (eqb : A -> A -> bool)
    (ok : forall x y, eqb x y = true <-> x = y) x seen :
  holds eqb x seen = true <-> seen = Some x.
Proof.
  destruct seen as [y|]; cbn; [rewrite ok; intuition congruence|intuition discriminate].
Qed.

(** Only Rest_unsized produces this last-read record. Keep the other
    alarms and the writer phase arbitrary. Subsequent completions require
    a fresh record and the display compares the two values again. *)
Definition row basis memory lane mode room unread behind alone :=
  P.alarms B.e4
    (P.Live (P.Seen mode (P.Refused (holds equal basis memory) (holds same declared lane))
       room (match lane with Some _ => true | None => false end) unread behind alone)).

Theorem visible_iff which basis tail memory lane mode room unread behind alone :
  decide which basis tail = B.Rest_unsized /\
  In P.E4 (row basis memory lane mode room unread behind alone) <->
  basis = tail /\ complete /\ memory = Some basis /\
  lane = Some declared /\ unread = true.
Proof.
  unfold row. rewrite stored, (P.e4_only_on_current B.e4 (fun _ _ _ => eq_refl)).
  rewrite <- (holds_iff equal equal_ok), <- (holds_iff same same_ok).
  split; [intros [[E C] [R U]]; injection R; tauto|].
  intros [E [C [M [L U]]]]. rewrite M,L. auto.
Qed.

Theorem visible_sources which basis tail memory lane mode room unread behind alone :
  decide which basis tail = B.Rest_unsized ->
  In P.E4 (row basis memory lane mode room unread behind alone) ->
  (forall k, In k (keys declared) -> In k (keys issued) /\
    exists v, v <> B.Quiet /\ B.matches key k report = [(k,v)]) /\
  P.level (row basis memory lane mode room unread behind alone) = P.Error.
Proof.
  intros D V. apply stored in D as [_ [_ [All _]]]. split.
  - intros k K. pose proof (All k K) as H. split.
    + exact (proj1 (source k K H)).
    + exists (B.read_vote key k report). split; [assumption|].
      apply (B.reported_once key key_ok _ _ H). reflexivity.
  - apply P.error_exact. exists P.E4. now split.
Qed.
(** Cached size facts contribute measured votes. In a filled walk the
    bare vote responsible for the refusal must come from an uncached
    visit, even if every other vote was replayed. *)
Theorem uncached_visit known replay not_called visit which basis tail :
  (forall f, classify (replay f) = B.Measured f) ->
  classify not_called = B.Quiet ->
  slots = map (B.fill key replay not_called known visit) (keys issued) ->
  decide which basis tail = B.Rest_unsized ->
  exists k v, In k (keys declared) /\
    In k (B.call_list key known (keys issued)) /\
    visit k = Some v /\ classify v = B.Bare.
Proof.
  intros Replay Silent Filled Decision.
  apply stored in Decision as [_ [_ [_ [k [Declared Bare]]]]].
  apply (B.reported_once key key_ok) in Bare; [|discriminate].
  assert (I : In (k, B.Bare) (B.matches key k report))
    by (rewrite Bare; now left).
  apply (B.matches_in key key_ok) in I as [I _].
  unfold report, B.to_votes in I. apply in_map_iff in I as [[s v] [E I]].
  cbn in E. inversion E; subst s.
  unfold retained in I. apply (B.select_exact key key_ok) in I as [I Issued].
  rewrite Filled in I. apply in_map_iff in I as [j [Entry _]].
  unfold B.fill in Entry. inversion Entry; subst j.
  destruct (B.find_fact key k known) as [f|] eqn:F in *.
  - specialize (Replay f). congruence.
  - destruct (visit k) as [answer|] eqn:Seen in *; [|congruence].
    exists k, answer. rewrite B.call_exact. intuition congruence.
Qed.
End Reading.

Theorem replay_with_one_call :
  let known := [(0, false)] in
  let visit k : option (B.vote bool) := if Nat.eqb k 1 then Some B.Bare else None in
  let slots := map (B.fill Nat.eqb (@B.Measured bool) B.Quiet known visit) [0;1] in
  B.call_list Nat.eqb known [0;1] = [1] /\
  decide Nat.eqb Bool.eqb Bool.eqb (fun x => x) (fun x => x)
    (fun _ => [0;1]) (fun _ => false) true true slots B.With_memory true true =
    B.Rest_unsized /\
  In P.E4 (row Bool.eqb Bool.eqb true true (Some true) (Some true)
    P.Resting None true false false).
Proof. cbn; auto. Qed.
End BottomAlarm.

(** Adopting a snapshot while stopped. There are two independent
    identities. The operator names the snapshot digest. Reusing any
    prior judgement also needs the end offset and digest of the last
    journal row. We project readable rows to those two fields only. *)
Module AdoptedRead.
Module Opening := R.Opening.
Record sample (Hash : Type) := Sample
  { reason : Opening.stop
  ; wanted : Hash; actual : Hash; decoded : bool
  ; synced : bool; checked : option Hash
  ; journal : Opening.evidence (R.image Hash) (R.image Hash)
  ; appended : bool }.
Arguments Sample {Hash} _ _ _ _ _ _ _ _.

Section Open.
Context {Hash : Type}.
Variable same : Hash -> Hash -> bool.
Hypothesis exact : forall x y, same x y = true <-> x = y.

Definition sealed (s : sample Hash) :=
  match Opening.inspect same (wanted s) (actual s)
      (fun _ => if decoded s then Some tt else None) with
  | Opening.Checked _ =>
    R.Snapshot.confirm same (wanted s) (synced s) (checked s)
  | _ => false
  end.

(** [appended] includes preparation and the compare-and-append
    result. A damaged row can authorise a fresh start but does not
    supply a decodable predecessor. *)
Definition keep (s : sample Hash) stopped :=
  match Opening.attempt (Some (reason s)) (sealed s) (journal s) with
  | Opening.No_write => None
  | Opening.From_start _ => if appended s then Some false else None
  | Opening.Continue previous =>
    if appended s then Some (P.Head.retain (R.matches same) stopped (Some previous))
    else None
  end.

Definition confirmed (s : sample Hash) :=
  (reason s = Opening.Diverged \/ reason s = Opening.Lost) /\
  actual s = wanted s /\ decoded s = true /\ synced s = true /\
  checked s = Some (wanted s) /\ appended s = true.

Lemma sealed_iff s :
  sealed s = true <->
  actual s = wanted s /\ decoded s = true /\ synced s = true /\
  checked s = Some (wanted s).
Proof.
  unfold sealed, Opening.inspect.
  rewrite <- (exact (actual s) (wanted s)).
  pose proof (R.Snapshot.current_only same exact (wanted s) (synced s) (checked s)).
  destruct (same _ _), (decoded s); cbn; intuition congruence.
Qed.

Theorem keep_iff s stopped :
  keep s stopped = Some true <->
  confirmed s /\
  exists tip, stopped = Some tip /\ journal s = Opening.Readable tip.
Proof.
  unfold keep, confirmed, Opening.attempt.
  rewrite <- (Opening.only_two_stops (reason s)).
  pose proof (sealed_iff s) as F.
  destruct (Opening.permitted (reason s)), (sealed s);
    cbn; try (split; [discriminate|intuition congruence]).
  destruct (journal s) as [|bad|last|]; cbn [Opening.adopt]; destruct (appended s);
    try (split; [discriminate|intros [_ [? [_ J]]]; discriminate]);
    try (split; [discriminate|intuition congruence]).
  assert (I : forall b, Some b = Some true <-> b = true) by (intros; intuition congruence).
  rewrite I, (P.Head.retains_exactly (R.matches same) (R.matches_iff same exact)).
  split.
  - intros [tip [T U]]. inversion U; subst. split; [tauto|eauto].
  - intros [_ [tip [T U]]]. inversion U; subst. eauto.
Qed.

Section Reading.
Context {Ticket Question Key Fact : Type}.
Variable ticket : Ticket -> Ticket -> bool.
Variable question : Question -> Question -> bool.
Variable key : Key -> Key -> bool.
Hypothesis key_ok : forall k k', key k k' = true <-> k = k'.
Variable cache : @B.memory Key Fact Question.

(** When next_ask selects a read, the asking record carries the
    post-adoption cache. The stopped writer has no live ticket.
    This is the read projection. [None] includes the cases where
    the scheduler chooses a room request or no question.
    A Start is the requested action, not a worker completion. *)
Definition dispatch s stopped (next : option Ticket) :=
  let request :=
    match keep s stopped, next with
    | Some reuse, Some id => Some (id, if reuse then cache else B.empty)
    | _, _ => None
    end in
  Q.follow (fun a b => ticket (fst a) (fst b)) None request.

Definition calls s stopped next q keys :=
  match dispatch s stopped next with
  | Q.Start (id, memory) =>
    Some (id, B.call_list key (B.known question memory B.With_memory q) keys)
  | _ => None
  end.

Theorem withheld_iff s stopped next q keys k :
  In k keys ->
  (exists id walk, calls s stopped next q keys = Some (id,walk) /\ ~ In k walk) <->
  (exists id, next = Some id) /\ confirmed s /\
  (exists tip, stopped = Some tip /\ journal s = Opening.Readable tip) /\
  exists f, In (k,f) (B.known question cache B.With_memory q).
Proof.
  intros K.
  assert (M : forall facts : @B.facts Key Fact,
    ~ In k (B.call_list key facts keys) <-> exists f, In (k,f) facts).
  { intros facts. rewrite B.call_exact.
    destruct (B.find_fact key k facts) as [f|] eqn:F.
    - split; [intros _; exists f; now apply (B.find_fact_source key key_ok)|intros _ [_ H]; discriminate].
    - rewrite (B.absent_iff key key_ok) in F. firstorder congruence. }
  assert (bridge : (confirmed s /\
      (exists tip, stopped = Some tip /\ journal s = Opening.Readable tip) /\
      exists f, In (k,f) (B.known question cache B.With_memory q)) <->
    keep s stopped = Some true /\
      exists f, In (k,f) (B.known question cache B.With_memory q)).
  { rewrite keep_iff. tauto. }
  rewrite bridge.
  unfold calls, dispatch. destruct (keep s stopped) as [[|]|], next as [id|];
    cbn [Q.follow]; try (split; [intros [? [? [E _]]]; discriminate|
      intros [[? E] [H _]]; discriminate]).
  - split.
    + intros [i [walk [E N]]]. inversion E; subst. apply M in N. eauto.
    + intros [_ [_ F]]. eexists; eexists. split; [reflexivity|]. now apply M.
  - split; [|intuition congruence].
    intros [i [walk [E N]]]. inversion E; subst. apply M in N.
    rewrite B.cleared in N. destruct N as [? []].
Qed.

Theorem withheld_identity s stopped next q keys k :
  (forall a b, question a b = true <-> a = b) -> In k keys ->
  (exists id walk, calls s stopped next q keys = Some (id,walk) /\ ~ In k walk) <->
  (exists id, next = Some id) /\ confirmed s /\
  (exists tip, stopped = Some tip /\ journal s = Opening.Readable tip) /\
  exists facts f, B.with_memory cache = Some (q,facts) /\ In (k,f) facts.
Proof.
  intros same_question member. rewrite (withheld_iff _ _ _ _ _ _ member).
  assert (C : (exists f, In (k,f) (B.known question cache B.With_memory q)) <->
    exists facts f, B.with_memory cache = Some (q,facts) /\ In (k,f) facts).
  { unfold B.known. cbn [B.held].
    destruct (B.with_memory cache) as [[other facts]|].
    - destruct (question other q) eqn:E.
      + apply same_question in E. subst. split.
        * intros [f F]. eauto.
        * intros [fs [f [H F]]]. inversion H; subst. eauto.
      + split; [intros [? []]|]. intros [? [? [H _]]]. inversion H; subst.
        rewrite (proj2 (same_question _ _) eq_refl) in E. discriminate.
    - split; [intros [? []]|intros [? [? [H _]]]; discriminate]. }
  now rewrite C.
Qed.

Theorem previous_answer_late s stopped next q keys id walk old valid :
  (forall a b, ticket a b = true <-> a = b) ->
  calls s stopped next q keys = Some (id,walk) ->
  next <> Some old -> Q.Envelope.route ticket id old valid = Q.Envelope.Late.
Proof.
  intros eq_ticket H N. rewrite (Q.Envelope.ignore_old ticket eq_ticket).
  unfold calls, dispatch in H.
  destruct (keep s stopped) as [retain|], next; cbn [Q.follow] in H;
    try discriminate. congruence.
Qed.
End Reading.
End Open.

Definition sample_at (j : Opening.evidence (R.image nat) (R.image nat)) :=
  Sample Opening.Diverged 9 9 true true (Some 9) j true.

Theorem same_length_other_row :
  let cache := B.put B.empty B.With_memory (Some (3,[(5,true)])) in
  let read j := calls Nat.eqb Nat.eqb Nat.eqb Nat.eqb cache
    (sample_at j) (Some (10,7)) (Some 2) 3 [5;6] in
  read (Opening.Readable (10,7)) = Some (2,[6]) /\
  read (Opening.Readable (10,8)) = Some (2,[5;6]) /\
  read (Opening.Damaged (10,7)) = Some (2,[5;6]) /\
  read Opening.Unconfirmed = None.
Proof. repeat split. Qed.
End AdoptedRead.

(** One ask of the writer and the window a reader samples. The worker
    fiber hands its outcome to [Completion.resolve] inside a race with
    the ask's cancel ([Librarian_writer.start]). A sent result that
    wins the race waits in the mailbox until the loop takes it, and the
    loop clears the published interval before it runs the event it
    took. An [Interrupt] puts nothing in the mailbox. The writer
    cancels an ask alone or to start another. A cancel that wins the
    race is [Detach]: the worker then gets an [Interrupt] from the
    cancellation it was sent, and the race absorbs it. The ticket
    closes no window for either. Any other reserved exception fails
    the writer's switch. The writer then ends and stores its
    retirement, which a reader sees as a mark. *)
Module AskReturn.
Module C := P.Completion.
Module V := O.Window.
Module Seen := MascWriterObservation.Composition.Served.

Section Ticket.
Context {A X : Type} (reserved : X -> bool) (failed : unit -> A).
Local Abbreviation state := (@C.state A).
Local Abbreviation event := (@C.event A X).
Local Abbreviation outcome := (C.outcome A X).
Local Abbreviation resolve := (@C.resolve A X reserved failed).
Local Abbreviation step := (@C.step A X reserved failed).

(** The one event of the ticket that reaches the writer's state: the
    loop takes the posted result. *)
Definition taken (e : event) (s : state) : option A :=
  match e, s with
  | C.Service, C.Mailbox a 0 => Some a
  | _, _ => None
  end.

(** The outcome the worker handed to [resolve], once it has. *)
Definition heard (e : event) (s : state) (called : option outcome) :=
  match e, s with
  | C.Callback answer _, C.Worker => Some answer
  | _, _ => called
  end.

(** The take closes the window. Every other event of the ticket leaves
    the window to the rest of the writer's work. *)
Definition moves (e : event) (s : state) (w v : V.state) :=
  match taken e s with
  | Some _ => V.path w v /\ Seen.hidden v
  | None => V.path w v
  end.

(** A loop that left the window alone at every event. *)
Definition free (e : event) (s : state) (w v : V.state) := V.path w v.

(** The reader's first sample. At some point at or after it the worker
    is still out, or its result already waits in the mailbox. *)
Variable first : V.state.

Inductive run_with (rule : event -> state -> V.state -> V.state -> Prop)
  : state -> option outcome -> option A -> V.state -> Prop :=
| Out w : V.path first w -> run_with rule C.Worker None None w
| Posted answer a n w :
    resolve answer = C.Send a -> V.path first w ->
    run_with rule (C.Mailbox a n) (Some answer) None w
| Later s called done w e t v :
    run_with rule s called done w -> step e s t -> rule e s w v ->
    run_with rule t (heard e s called)
      (match taken e s with Some a => Some a | None => done end) v.
Arguments Out {rule w} _.
Arguments Posted {rule answer a n w} _ _.
Arguments Later {rule s called done w e t v} _ _ _.
Local Abbreviation run := (run_with moves).

Lemma position s called done w :
  run s called done w ->
  V.path first w /\
  (forall a n, s = C.Mailbox a n ->
     exists answer, called = Some answer /\ resolve answer = C.Send a) /\
  (forall a, done = Some a ->
     s = C.Finished /\
     (exists answer, called = Some answer /\ resolve answer = C.Send a) /\
     (Seen.hidden w \/ V.issued first < V.issued w)).
Proof.
  induction 1 as [w P|answer a n w Sent P|s called done w e t v R [P [Mb Dn]] T Mv].
  - split; [exact P|]. split; discriminate.
  - split; [exact P|]. split; [|discriminate].
    intros a' n' E. inversion E; subst. eauto.
  - assert (Pv : V.path w v).
    { unfold moves in Mv. destruct (taken e s); [exact (proj1 Mv)|exact Mv]. }
    split; [exact (Seen.joined P Pv)|]. split.
    + inversion T; subst; intros a' n' E; try discriminate.
      * exact (Mb _ _ E).
      * inversion E; subst. eexists. split; [reflexivity|eassumption].
      * inversion E; subst. exact (Mb _ _ eq_refl).
    + intros a' E. destruct (taken e s) as [a0|] eqn:Tk.
      * inversion E; subst a0. unfold moves in Mv. rewrite Tk in Mv.
        destruct Mv as [_ Hv].
        destruct e as [| |answer k|]; destruct s as [|a n|]; cbn in Tk;
          try discriminate.
        destruct n; [|discriminate]. inversion Tk; subst a.
        inversion T; subst. split; [reflexivity|].
        split; [exact (Mb _ _ eq_refl)|]. left. exact Hv.
      * unfold moves in Mv. rewrite Tk in Mv.
        destruct (Dn a' E) as [-> [Ans Win]]. split; [exact (C.final T)|].
        split.
        -- destruct e; exact Ans.
        -- destruct Win as [H|H].
           ++ destruct (Seen.reopened Mv H) as [H'|H']; [left; exact H'|right].
              pose proof (V.monotone P). lia.
           ++ right. pose proof (V.monotone Mv). lia.
Qed.

(** An unmarked read holds no take. The loop has not taken this ask's
    result inside it. *)
Theorem unmarked_read_holds_no_result s called done last seen :
  run s called done last ->
  O.warning (V.inspect first last seen) = None ->
  done = None.
Proof.
  intros R U. destruct (position R) as [_ [_ Dn]].
  destruct done as [a|]; [|reflexivity]. exfalso.
  destruct (Dn a eq_refl) as [_ [_ Win]].
  unfold V.inspect in U. apply O.unmarked_iff in U.
  destruct U as (x & y & Sa & Sb & E & _).
  unfold V.sample in Sa, Sb.
  destruct (V.mode first) eqn:Mf; [discriminate|].
  destruct (V.mode last) eqn:Ml; [discriminate|].
  inversion Sa; inversion Sb; subst. cbn in E. apply Nat.eqb_eq in E.
  destruct Win as [H|H]; [|lia].
  unfold Seen.hidden in H. rewrite Ml in H. exact H.
Qed.

(** What the loop takes is what [resolve] sent for the outcome this
    worker handed it, and the read around the take is marked. *)
Theorem taken_result_is_resolved_and_marked s called a last seen :
  run s called (Some a) last ->
  s = C.Finished /\
  (exists answer, called = Some answer /\ resolve answer = C.Send a) /\
  O.warning (V.inspect first last seen) <> None.
Proof.
  intro R. destruct (position R) as [_ [_ Dn]].
  destruct (Dn a eq_refl) as [F [Ans _]]. split; [exact F|]. split; [exact Ans|].
  intro U. pose proof (unmarked_read_holds_no_result seen R U). discriminate.
Qed.

(** An [Interrupt] puts nothing in the mailbox, so the loop never takes
    a result of that ask. *)
Theorem interrupt_is_never_taken s answer done last x :
  run s (Some answer) done last ->
  resolve answer = C.Interrupt x ->
  done = None.
Proof.
  intros R Int. destruct done as [a|]; [|reflexivity]. exfalso.
  destruct (position R) as [_ [_ Dn]].
  destruct (Dn a eq_refl) as [_ [[answer' [E Sent]] _]].
  inversion E; subst. congruence.
Qed.
End Ticket.
Arguments Out {A X reserved failed first rule w} _.
Arguments Posted {A X reserved failed first rule answer a n w} _ _.
Arguments Later {A X reserved failed first rule s called done w e t v} _ _ _.

(** A reserved exception ends the ticket with nothing taken, and the
    ticket marks no read for it. The worker of a cancelled ask ends
    this way while the writer goes on. *)
Theorem interrupt_alone_marks_nothing {A X} (reserved : X -> bool)
    (failed : unit -> A) (x : X) line :
  reserved x = true ->
  let quiet := V.State 0 (V.Quiet line) in
  run_with reserved failed quiet moves C.Finished (Some (C.Threw x)) None quiet /\
  O.warning (V.inspect quiet quiet (Some line)) = None.
Proof.
  intros Res quiet. split.
  - assert (R0 : run_with reserved failed quiet moves C.Worker None None quiet)
      by (apply Out; apply V.Here).
    refine (Later R0 (e:=C.Callback (C.Threw x) 0) _ _).
    + eapply C.Abort. cbn. rewrite Res. reflexivity.
    + exact (V.Here quiet).
  - destruct line as [revision digest]. cbn. now rewrite !Nat.eqb_refl.
Qed.

(** A loop that did not close the window at the take would run a
    posted result inside a read that nothing marks. *)
Theorem consume_must_close {A X} (reserved : X -> bool)
    (failed : unit -> A) (a : A) line :
  let quiet := V.State 0 (V.Quiet line) in
  run_with reserved failed quiet free C.Finished
    (Some (C.Returned a)) (Some a) quiet /\
  O.warning (V.inspect quiet quiet (Some line)) = None.
Proof.
  intro quiet. split.
  - assert (R0 : run_with reserved failed quiet free (C.Mailbox a 0)
        (Some (C.Returned a)) None quiet).
    { refine (Posted (answer:=C.Returned a) _ _); [reflexivity|apply V.Here]. }
    refine (Later R0 (e:=C.Service) _ _).
    + apply C.Consume.
    + exact (V.Here quiet).
  - destruct line as [revision digest]. cbn. now rewrite !Nat.eqb_refl.
Qed.

(** A returned answer posted behind one earlier event. The loop runs
    that event and publishes, takes the answer and publishes again. A
    reader who sampled before the worker returned reads a changed
    interval, whatever bytes it went on to see. *)
Theorem returned_behind_an_event {A X} (reserved : X -> bool)
    (failed : unit -> A) (a : A) line last seen :
  let quiet := V.State 0 (V.Quiet line) in
  let settled := V.State 2 (V.Quiet last) in
  run_with reserved failed quiet moves C.Finished
    (Some (C.Returned a)) (Some a) settled /\
  V.inspect quiet settled seen = O.warn O.Changed.
Proof.
  intros quiet settled. split; [|reflexivity].
  set (after := V.State 1 (V.Quiet line)).
  set (busy := V.State 1 (V.Hidden O.Busy)).
  assert (R0 : run_with reserved failed quiet moves C.Worker None None quiet)
    by (apply Out; apply V.Here).
  assert (R1 : run_with reserved failed quiet moves (C.Mailbox a 1)
      (Some (C.Returned a)) None quiet).
  { refine (Later R0 (e:=C.Callback (C.Returned a) 1) _ _).
    - apply C.Post. reflexivity.
    - exact (V.Here quiet). }
  assert (R2 : run_with reserved failed quiet moves (C.Mailbox a 0)
      (Some (C.Returned a)) None after).
  { refine (Later R1 (e:=C.Service) _ _).
    - apply C.Earlier.
    - eapply V.Then; [apply V.Begin with (e:=O.Busy)|].
      eapply V.Then; [apply V.Publish|apply V.Here]. }
  assert (R3 : run_with reserved failed quiet moves C.Finished
      (Some (C.Returned a)) (Some a) busy).
  { refine (Later R2 (e:=C.Service) _ _).
    - apply C.Consume.
    - split; [|exact I]. eapply V.Then; [apply V.Begin|apply V.Here]. }
  refine (Later R3 (e:=C.Other) _ _).
  - apply C.Pause.
  - eapply V.Then; [apply V.Publish|apply V.Here].
Qed.

(** A result that already waited in the mailbox at the reader's first
    sample. The loop takes it inside the read, and the read is marked
    whatever bytes the reader went on to see. *)
Theorem taken_from_an_earlier_post {A X} (reserved : X -> bool)
    (failed : unit -> A) (a : A) line seen :
  let quiet := V.State 0 (V.Quiet line) in
  let busy := V.State 0 (V.Hidden O.Busy) in
  run_with reserved failed quiet moves C.Finished
    (Some (C.Returned a)) (Some a) busy /\
  O.warning (V.inspect quiet busy seen) <> None.
Proof.
  intros quiet busy.
  assert (R0 : run_with reserved failed quiet moves (C.Mailbox a 0)
      (Some (C.Returned a)) None quiet).
  { refine (Posted (answer:=C.Returned a) _ _); [reflexivity|apply V.Here]. }
  assert (R1 : run_with reserved failed quiet moves C.Finished
      (Some (C.Returned a)) (Some a) busy).
  { refine (Later R0 (e:=C.Service) _ _).
    - apply C.Consume.
    - split; [|exact I]. eapply V.Then; [apply V.Begin|apply V.Here]. }
  split; [exact R1|].
  exact (proj2 (proj2 (taken_result_is_resolved_and_marked seen R1))).
Qed.
End AskReturn.
