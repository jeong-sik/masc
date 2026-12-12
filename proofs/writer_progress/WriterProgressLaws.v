(** The operator's row is a function of one Writer observation. It
    never gates an operation. Read coverage and request coverage are
    measured independently. *)
From Coq Require Import List Arith Bool Lia.
Import ListNotations.
Set Implicit Arguments.

Inductive alarm := E1 | E2 | E3 | E4 | E5 | W1 | W2 | W3.
Inductive severity := Ok | Warn | Error.
Inductive phase := Idle | Asking | Resting | Bottom | Stopped.
Inductive last_read :=
  | Fresh | Committed | Fault | Lane
  | Refused (same_memory same_lane : bool).
Record observation := Seen {
  mode : phase;
  previous : last_read;
  room_result : option (bool * bool);
  has_lane : bool;
  pending : bool;
  gap : bool;
  read_alone : bool
}.
Inductive writer := Booting | Retired | Live (sample : observation).
Notation "'Running' s last room d u b a" :=
  (Live (Seen s last room d u b a)) (at level 10, s at next level, last at next level,
    room at next level, d at next level, u at next level, b at next level, a at next level).

Definition waiting state last declared :=
  negb declared ||
  match last with
  | Fresh | Lane | Refused _ _ => true
  | Committed => match state with Resting => true | _ => false end
  | Fault => false
  end.

Definition lit (e4 : bool -> bool -> bool -> bool) w a :=
  match w with
  | Retired => false
  | Booting => match a with W1 => true | _ => false end
  | Running state last room declared unread behind alone =>
    match a with
    | E1 => match state with Stopped => true | _ => false end
    | E2 => match state with Bottom => true | _ => false end
    | E3 => match last with Fault => unread | _ => false end
    | E4 => match last with Refused m l => e4 unread m l | _ => false end
    | E5 => match room with Some (m,l) => m && l | None => false end
    | W1 => unread && waiting state last declared
    | W2 => behind
    | W3 => alone
    end
  end.

Definition order := [E1;E2;E3;E4;E5;W1;W2;W3].
Definition alarms e4 w := filter (lit e4 w) order.
Definition serious a :=
  match a with E1 | E2 | E3 | E4 | E5 => true | _ => false end.
Definition level row :=
  match row with
  | [] => Ok
  | _ :: _ => if existsb serious row then Error else Warn
  end.

Theorem displayed e4 w a : In a (alarms e4 w) <-> lit e4 w a = true.
Proof.
  unfold alarms. rewrite filter_In. split; [tauto|].
  intro H. split; auto. destruct a; cbn; tauto.
Qed.

Theorem once e4 w : NoDup (alarms e4 w).
Proof.
  apply NoDup_filter. unfold order. repeat constructor; cbn; intuition discriminate.
Qed.

Theorem error_exact row :
  level row = Error <-> exists a, In a row /\ serious a = true.
Proof.
  rewrite <- existsb_exists. destruct row as [|a row].
  - cbn. intuition discriminate.
  - unfold level. destruct (existsb serious (a :: row)); intuition discriminate.
Qed.

Theorem warning_exact row :
  level row = Warn <-> row <> [] /\ forall a, In a row -> serious a = false.
Proof.
  destruct row as [|a row]; [cbn; intuition discriminate|].
  unfold level. destruct (existsb serious (a :: row)) eqn:E.
  - split; [discriminate|]. apply existsb_exists in E as [x [I S]].
    intros [_ W]. specialize (W x I). congruence.
  - split; [|reflexivity]. intro. split; [discriminate|].
    intros x I. destruct (serious x) eqn:S; [|reflexivity].
    assert (existsb serious (a::row) = true) by (apply existsb_exists; eauto).
    congruence.
Qed.

Theorem quiet_exact row : level row = Ok <-> row = [].
Proof.
  destruct row as [|a row]; [cbn; tauto|].
  unfold level. destruct (existsb serious (a::row)); intuition discriminate.
Qed.

Section Verdicts.
Variable e4 : bool -> bool -> bool -> bool.
Hypothesis e4_rule : forall u m l, e4 u m l = u && m && l.

Theorem before_start : alarms e4 Booting = [W1] /\ alarms e4 Retired = [].
Proof. split; reflexivity. Qed.

Theorem stop_and_bottom s last room d u b a :
  let row := alarms e4 (Running s last room d u b a) in
  (In E1 row <-> s = Stopped) /\ (In E2 row <-> s = Bottom).
Proof. cbn zeta. rewrite !displayed. destruct s; cbn; intuition discriminate. Qed.

Theorem fault_visible s last room d u b a :
  In E3 (alarms e4 (Running s last room d u b a)) <-> last = Fault /\ u = true.
Proof. rewrite displayed. destruct last; cbn; intuition discriminate. Qed.

Theorem e4_only_on_current s last room d u b a :
  In E4 (alarms e4 (Running s last room d u b a)) <->
  last = Refused true true /\ u = true.
Proof.
  rewrite displayed. destruct last; cbn; try (intuition discriminate).
  rewrite e4_rule. destruct u, same_memory, same_lane; cbn; intuition discriminate.
Qed.

Theorem pulse_keeps_e4 before after last room d u b a :
  In E4 (alarms e4 (Running before last room d u b a)) <->
  In E4 (alarms e4 (Running after last room d u b a)).
Proof. now rewrite !displayed. Qed.

Theorem alone_after_input s room d u b a :
  ~ In E4 (alarms e4 (Running s Lane room d u b a)).
Proof. rewrite displayed. discriminate. Qed.

Theorem e5_only_on_current s last room d u b a :
  In E5 (alarms e4 (Running s last room d u b a)) <->
  room = Some (true,true).
Proof. rewrite displayed. destruct room as [[[] []]|]; cbn; intuition discriminate. Qed.

Theorem request_and_alone s last room d u b a :
  let row := alarms e4 (Running s last room d u b a) in
  (In W2 row <-> b = true) /\ (In W3 row <-> a = true).
Proof. cbn zeta. now rewrite !displayed. Qed.

Theorem lane_warning s room d u b a :
  In W1 (alarms e4 (Running s Lane room d u b a)) <-> u = true.
Proof. rewrite displayed. now destruct d,u. Qed.

(** An unread idle head with a lane is in flight until its hint or
    changed observation is processed. [idle_observed] below proves this
    alternative for an unchanged input. No assumption about a resting
    writer's last result is necessary, even after a codec refusal. *)
Definition indicates_problem row :=
  exists a, In a row /\ In a [E1;E2;E3;E4;E5;W1].

Theorem no_silent_park s last room d b a :
  s <> Asking -> (s = Idle -> d = false) ->
  indicates_problem (alarms e4 (Running s last room d true b a)).
Proof.
  intros F I. unfold indicates_problem.
  destruct s.
  - rewrite (I eq_refl). exists W1. rewrite displayed. cbn. tauto.
  - contradiction.
  - destruct last; try (exists W1; rewrite displayed; destruct d; cbn; tauto).
    exists E3. rewrite displayed. cbn. tauto.
  - exists E2. rewrite displayed. cbn. tauto.
  - exists E1. rewrite displayed. cbn. tauto.
Qed.

Theorem parked_level s last room d b a :
  s <> Asking -> (s = Idle -> d = false) ->
  level (alarms e4 (Running s last room d true b a)) <> Ok.
Proof.
  intros H I O. apply quiet_exact in O.
  destruct (@no_silent_park s last room d b a H I) as [k [K _]]. rewrite O in K. inversion K.
Qed.

Theorem refused_after_progress :
  alarms e4 (Running Resting Committed None true true false false) = [W1] /\
  alarms e4 (Running Idle Committed None true true false false) = [] /\
  alarms e4 (Running Resting Committed None true false false false) = [].
Proof. repeat split; reflexivity. Qed.
End Verdicts.

(** File versions are hints. Any doubt takes the checked reader path.
    The version is sampled before the scan, including when no lane is
    declared. A hint can be lost and an append can race the scan. *)
Module Pulse.
Section Observation.
Context {V : Type} (same : V -> V -> bool).
Definition changed (seen now : option V) :=
  match seen, now with
  | Some a, Some b => negb (same a b)
  | _, _ => true
  end.

Theorem unknown_seen now : changed None now = true.
Proof. reflexivity. Qed.

Theorem unknown_now seen : changed seen None = true.
Proof. now destruct seen. Qed.

Theorem quiet_version seen now :
  changed seen now = false <->
  exists a b, seen = Some a /\ now = Some b /\ same a b = true.
Proof.
  destruct seen as [a|], now as [b|]; cbn;
    try (split; [discriminate|intros [? [? [? [? ?]]]]; discriminate]).
  rewrite negb_false_iff. split.
  - intro H. exists a,b. auto.
  - intros [x [y [E [F G]]]]. now injection E as ->; injection F as ->.
Qed.

Context {Byte : Type} (unread : list Byte -> bool).
Record sample := Observe {
  version : option V;
  generation : nat;
  contents : list Byte
}.

(** A matching version identifies a file incarnation and size. Within a
    single incarnation, bytes can only be appended on the path modeled
    here. A detected cut, replacement or timestamp change needs no such
    assumption: its pulse goes to the authoritative reader. *)
Definition interval before scanned now :=
  forall a b, version before = Some a -> version now = Some b ->
    same a b = true ->
    generation before = generation now /\
    length (contents before) = length (contents now) /\
    exists during after, scanned = contents before ++ during /\ contents now = scanned ++ after.

Theorem stable_bytes before scanned now :
  interval before scanned now ->
  changed (version before) (version now) = false ->
  scanned = contents now.
Proof.
  intros I C. apply quiet_version in C as [a [b [A [B S]]]].
  destruct (I a b A B S) as [_ [L [during [after [E F]]]]].
  rewrite F, E, !length_app in L.
  assert (after = []) by (apply length_zero_iff_nil; lia).
  now rewrite F, H, app_nil_r.
Qed.

Theorem idle_observed before scanned now declared :
  interval before scanned now ->
  (declared = true -> unread scanned = false) ->
  unread (contents now) = true ->
  changed (version before) (version now) = false ->
  declared = false.
Proof.
  intros I D U C. rewrite <- (stable_bytes I C) in U.
  destruct declared; [specialize (D eq_refl); congruence|reflexivity].
Qed.

Theorem idle_no_silent_park e4 before scanned now last room declared behind alone :
  interval before scanned now ->
  (declared = true -> unread scanned = false) ->
  unread (contents now) = true ->
  changed (version before) (version now) = true \/
  indicates_problem (alarms e4 (Running Idle last room declared true behind alone)).
Proof.
  intros I D U. destruct (changed _ _) eqn:C; [now left|right].
  apply no_silent_park; [discriminate|]. intro.
  exact (idle_observed I D U C).
Qed.

Theorem replacement_wakes before scanned now :
  interval before scanned now -> generation before <> generation now ->
  changed (version before) (version now) = true.
Proof.
  intros I N. destruct (changed _ _) eqn:E; auto.
  apply quiet_version in E as [a [b [A [B S]]]]. now destruct (I a b A B S).
Qed.

Theorem missed_hint before scanned now :
  interval before scanned now ->
  unread scanned = false -> unread (contents now) = true ->
  changed (version before) (version now) = true.
Proof.
  intros I N U. destruct (changed _ _) eqn:E; auto.
  now rewrite (stable_bytes I E) in N; rewrite N in U.
Qed.
End Observation.

Theorem sampling_too_late :
  let before := Some 31 in
  let after := Some 68 in
  changed Nat.eqb before after = true /\ changed Nat.eqb after after = false.
Proof. split; reflexivity. Qed.

Theorem length_alone_is_insufficient :
  let old := (10, 42) in let new := (11, 42) in
  let by_size := fun a b => Nat.eqb (snd a) (snd b) in
  let by_version := fun a b => Nat.eqb (fst a) (fst b) && by_size a b in
  changed by_size (Some old) (Some new) = false /\
  changed by_version (Some old) (Some new) = true.
Proof. split; reflexivity. Qed.
End Pulse.

(** The result of one invocation, inside the cancellation race.
    Reserved exceptions leave the switch with their original backtrace.
    Every other synchronous exception becomes a typed unsuccessful answer. *)
Module Completion.
Inductive outcome (A X : Type) := Returned (response : A) | Threw (error : X).
Arguments Returned {A X} _.
Arguments Threw {A X} _.
Inductive decision (A X : Type) := Send (response : A) | Interrupt (error : X).
Arguments Send {A X} _.
Arguments Interrupt {A X} _.
Section One.
Context {A X : Type} (reserved : X -> bool) (failed : unit -> A).
Definition resolve result :=
  match result with
  | Returned answer => Send answer
  | Threw x => if reserved x then Interrupt x else Send (failed tt)
  end.

Theorem worker_result a : resolve (Returned a) = Send a.
Proof. reflexivity. Qed.

Theorem recoverable x :
  resolve (Threw x) = Send (failed tt) <-> reserved x = false.
Proof. cbn. destruct (reserved x); intuition discriminate. Qed.

Theorem cancellation result x :
  resolve result = Interrupt x <-> result = Threw x /\ reserved x = true.
Proof.
  destruct result as [a|y]; cbn; [intuition discriminate|].
  destruct (reserved y) eqn:E; intuition congruence.
Qed.

(** Project the owner of a single ticket. It is in a worker before the
    callback wins the race. Afterwards the mailbox has a finite prefix
    of earlier events. Later arrivals are irrelevant to this projection.
    Detach covers cancellation, replacement and writer shutdown. *)
Inductive state :=
  | Worker
  | Mailbox (response : A) (ahead : nat)
  | Finished.
Inductive event :=
  | Other
  | Detach
  | Callback (answer : outcome A X) (ahead : nat)
  | Service.

Inductive step : event -> state -> state -> Prop :=
| Pause s : step Other s s
| Leave s : step Detach s Finished
| Post answer n result :
    resolve answer = Send result ->
    step (Callback answer n) Worker (Mailbox result n)
| Abort answer n x :
    resolve answer = Interrupt x ->
    step (Callback answer n) Worker Finished
| Earlier a n : step Service (Mailbox a (S n)) (Mailbox a n)
| Consume a : step Service (Mailbox a 0) Finished.

Theorem returned_at_back n a s :
  step (Callback (Returned a) n) Worker s -> s = Mailbox a n.
Proof. inversion 1; subst; cbn in *; congruence. Qed.

Theorem raised_at_back n x s :
  reserved x = false -> step (Callback (Threw x) n) Worker s ->
  s = Mailbox (failed tt) n.
Proof. intro E. inversion 1; subst; cbn in *; rewrite E in *; congruence. Qed.

Theorem no_duplicate a n event s :
  step event (Mailbox a n) s ->
  (forall b k, event <> Callback b k) /\
  (s = Finished \/ exists m, s = Mailbox a m /\ m <= n).
Proof.
  inversion 1; subst; split; try discriminate; auto;
  (right; eexists; split; [reflexivity|lia]).
Qed.

Theorem final event s : step event Finished s -> s = Finished.
Proof. now inversion 1. Qed.

Section Fair.
Variables (run : nat -> state) (activity : nat -> event).
Hypothesis legal : forall i, step (activity i) (run i) (run (S i)).

(** The worker terminates or is cancelled. Once a callback is queued
    the owner thread continues serving its FIFO, including earlier I/O,
    or the owner releases this ticket. These assumptions allow arbitrarily
    many intervening ticks. *)
Hypothesis worker_returns : forall i, run i = Worker ->
  exists j, i <= j /\ activity j <> Other.
Hypothesis owner_runs : forall i a n, run i = Mailbox a n ->
  exists j, i <= j /\ activity j <> Other.

Lemma next i :
  run i <> Finished ->
  exists j, i <= j /\ run j = run i /\ activity j <> Other.
Proof.
  intro P.
  assert (W : exists j, i <= j /\ activity j <> Other).
  { destruct (run i) eqn:E; [now apply worker_returns|eapply owner_runs; eauto|contradiction]. }
  destruct W as [k [L K]].
  assert (F : forall j, i <= j -> run j = run i \/
      exists t, i <= t /\ run t = run i /\ activity t <> Other).
  { intros j H. induction H as [|n N IH]; [auto|].
    destruct IH as [E|]; [|auto]. pose proof (legal n) as T.
    destruct (activity n) eqn:A0; try (right; exists n; intuition congruence).
    inversion T. left. congruence. }
  destruct (F k L) as [E|]; [exists k; auto|auto].
Qed.

Lemma queued_ends a n i :
  run i = Mailbox a n -> exists j, i <= j /\ run j = Finished.
Proof.
  revert i. induction n as [|n IH]; intros i H;
    destruct (@next i ltac:(rewrite H; discriminate)) as [k [I [E N]]];
    pose proof (legal k) as L; rewrite E,H in L; inversion L; subst;
    try contradiction; try (exists (S k); split; [lia|congruence]).
  destruct (IH (S k) ltac:(congruence)) as [j [J F]].
  exists j. split; [lia|exact F].
Qed.

Theorem every_ask_ends i : exists j, i <= j /\ run j = Finished.
Proof.
  destruct (run i) eqn:H; [|eapply queued_ends; eauto|exists i; auto].
  destruct (@next i ltac:(rewrite H; discriminate)) as [k [I [E N]]].
  pose proof (legal k) as L. rewrite E,H in L. inversion L; subst;
    try contradiction; try (exists (S k); split; [lia|congruence]).
  assert (Q : exists j, S k <= j /\ run j = Finished)
    by (eapply queued_ends; eauto).
  destruct Q as [j [J F]]. exists j. split; [lia|exact F].
Qed.

Theorem finished_stays i j : i <= j -> run i = Finished -> run j = Finished.
Proof.
  intros N E. induction N as [|n _ IH]; auto.
  pose proof (legal n) as T. rewrite IH in T. now apply final in T.
Qed.

Theorem callback_once i j result other n m :
  activity i = Callback result n ->
  activity j = Callback other m ->
  i = j.
Proof.
  assert (lost : forall i result n j, activity i = Callback result n ->
      i < j -> run j <> Worker).
  { intros k v p l A0 N.
    induction N as [|q _ IH].
    - pose proof (legal k) as T. rewrite A0 in T. inversion T; congruence.
    - pose proof (legal q) as T. inversion T; congruence. }
  intros I J. pose proof (legal i) as TI. pose proof (legal j) as TJ.
  rewrite I in TI. rewrite J in TJ.
  assert (WI : run i = Worker) by (inversion TI; congruence).
  assert (WJ : run j = Worker) by (inversion TJ; congruence).
  destruct (Nat.lt_trichotomy i j) as [L|[E|G]]; auto.
  - exfalso. exact (lost i result n j I L WJ).
  - exfalso. exact (lost j other m i J G WI).
Qed.
End Fair.
End One.
End Completion.

(** A worker can see an empty log after a cut just before another
    turn closes. A newly observed version receives another immediate ask.
    An unavailable version cannot refresh the retry allowance.
    Unlike a quiet pulse this never makes the writer idle. *)
Module Advance.
Inductive attempt (V : Type) := Initial | Checking (seen : option V).
Arguments Initial {V}.
Arguments Checking {V} _.
Inductive action (V : Type) := Caught_up | Ask (why : attempt V) | Rest.
Arguments Caught_up {V}.
Arguments Ask {V} _.
Arguments Rest {V}.

Section Read.
Context {V : Type} (same : V -> V -> bool).
Hypothesis reflexive : forall x, same x x = true.

Definition no_new_version (before now : option V) :=
  match before, now with
  | Some a, Some b => same a b
  | _, None => true
  | None, Some _ => false
  end.

Definition probe (previous : option (attempt V)) now (pending : bool) :=
  if pending then
    match previous with
    | None => Ask Initial
    | Some Initial => Ask (Checking now)
    | Some (Checking old) => if no_new_version old now then Rest else Ask (Checking now)
    end
  else Caught_up.

Theorem idle_exact prev now pending :
  probe prev now pending = Caught_up <-> pending = false.
Proof.
  destruct pending; [|cbn; tauto]. destruct prev as [[|old]|]; cbn;
    try destruct (no_new_version old now); intuition discriminate.
Qed.

Theorem first_retry now : probe (Some Initial) now true = Ask (Checking now).
Proof. reflexivity. Qed.

Theorem pulse_retries now : probe None now true = Ask Initial.
Proof. reflexivity. Qed.

Theorem no_empty_loop previous now u check v :
  probe (Some previous) now u = Ask check ->
  probe (Some check) now v = Caught_up \/ probe (Some check) now v = Rest.
Proof.
  assert (R : no_new_version now now = true) by (destruct now; cbn; auto).
  destruct u; [|discriminate].
  destruct previous as [|old]; cbn; try destruct (no_new_version old now);
    try discriminate; intro H; injection H as <-; destruct v; cbn; try rewrite R; auto.
Qed.

Theorem no_callback_skip prev now u :
  probe prev now u = Rest <->
  u = true /\ exists old, prev = Some (Checking old) /\ no_new_version old now = true.
Proof.
  destruct prev as [[|old]|], u; cbn;
    try destruct (no_new_version old now) eqn:E;
    split; try discriminate; try (intro; split; [reflexivity|exists old; auto]);
    intros [? [x [? ?]]]; congruence.
Qed.

Theorem newly_observed old now :
  no_new_version old now = false ->
  probe (Some (Checking old)) now true = Ask (Checking now).
Proof. intro E. cbn. now rewrite E. Qed.

Theorem unresolved_read :
  probe (Some (Checking None)) None true = Rest /\
  Pulse.changed same None None = true.
Proof. split; reflexivity. Qed.
(** A turn can close after the first stat but before the scan. Only
    the path about to rest needs a second observation. *)
Definition confirm previous before work (after : unit -> option V) :=
  match probe previous before work with
  | Rest => probe previous (after tt) work
  | result => result
  end.

Theorem stable_check prev before work after :
  before = after tt ->
  confirm prev before work after = probe prev before work.
Proof.
  intro E. unfold confirm. rewrite <- E. destruct (probe _ _ _); auto.
Qed.

Theorem resting_check prev before work after :
  confirm prev before work after = Rest <->
  probe prev before work = Rest /\ probe prev (after tt) work = Rest.
Proof. unfold confirm. destruct (probe prev before work); intuition discriminate. Qed.

Theorem closing_during_scan old before after :
  no_new_version old (after tt) = false ->
  exists check, confirm (Some (Checking old)) before true after = Ask check.
Proof.
  intro E. unfold confirm.
  rewrite (newly_observed old (after tt) E).
  cbn. destruct (no_new_version old before); eauto.
Qed.

Theorem interrupted_observation v :
  confirm (Some (Checking (Some v))) None true (fun _ => Some v) = Rest /\
  confirm (Some (Checking (Some v))) (Some v) true (fun _ => None) = Rest.
Proof. unfold confirm. cbn. rewrite reflexive. split; reflexivity. Qed.

Theorem no_refresh_on_loss old before after fresh :
  confirm (Some (Checking old)) before true after = Ask (Checking fresh) ->
  exists v, fresh = Some v /\ no_new_version old (Some v) = false.
Proof.
  unfold confirm. cbn.
  destruct (no_new_version old before) eqn:E.
  - destruct (no_new_version old (after tt)) eqn:F; [discriminate|].
    injection 1 as <-. destruct (after tt) as [v|]; [eauto|now destruct old].
  - injection 1 as <-. destruct before as [v|]; [eauto|now destruct old].
Qed.

Theorem no_second_stat_on_idle prev before after :
  confirm prev before false after = Caught_up.
Proof. reflexivity. Qed.
End Read.

Theorem closing_witness :
  confirm Nat.eqb (Some (Checking (Some 7))) (Some 7) true (fun _ => Some 9)
    = Ask (Checking (Some 9)).
Proof. reflexivity. Qed.

(** A pass works through the remaining categories. A previous step may
    have emptied some. No arrival occurs inside the same pass. *)
Section Chunks.
Context {Category : Type} (nonempty : Category -> bool).
Fixpoint take (pending : list Category) :=
  match pending with
  | [] => None
  | x :: rest => if nonempty x then Some (x,rest) else take rest
  end.

Theorem take_first pending x tail :
  take pending = Some (x,tail) <->
  exists prefix,
    pending = prefix ++ x :: tail /\
    Forall (fun c => nonempty c = false) prefix /\ nonempty x = true.
Proof.
  split.
  - induction pending as [|y rest IH]; cbn; [discriminate|].
    destruct (nonempty y) eqn:E.
    + intro I. injection I as -> ->. exists []. cbn. auto.
    + intro I. destruct (IH I) as [prefix [R [F H]]].
      exists (y :: prefix). cbn. rewrite R. auto.
  - intros [prefix [-> [F H]]]. induction F as [|c rest E _ IH]; cbn; [now rewrite H|now rewrite E].
Qed.

Theorem empty_pass pending :
  take pending = None <-> Forall (fun c => nonempty c = false) pending.
Proof.
  induction pending as [|c tail IH]; cbn; [split; auto|].
  destruct (nonempty c) eqn:E.
  - split; [discriminate|intro F; inversion F; congruence].
  - rewrite IH. split; [auto|intro F; now inversion F].
Qed.

Theorem strictly_fewer pending x tail :
  take pending = Some (x,tail) -> length tail < length pending.
Proof.
  rewrite take_first. intros [prefix [-> _]]. rewrite length_app. cbn. lia.
Qed.

Theorem no_second_turn pending x tail :
  NoDup pending -> take pending = Some (x,tail) -> ~ In x tail /\ NoDup tail.
Proof.
  intros N T. apply take_first in T as [pre [E _]]. rewrite E in N. clear E.
  induction pre as [|c rest IH]; cbn in N; inversion N; subst; auto.
Qed.
End Chunks.

(** Recompute nonemptiness from the current store before each chunk. *)
Section Drain.
Context {C : Type}.
Inductive pass : list C -> list C -> list C -> Prop :=
| Start pending : pass pending [] pending
| More pending c tail seen final ready :
    take ready pending = Some (c, tail) ->
    pass tail seen final -> pass pending (c :: seen) final.

Theorem finite_pass pending seen final :
  pass pending seen final -> length seen + length final <= length pending.
Proof.
  induction 1; cbn; [lia|].
  pose proof (strictly_fewer _ _ H). lia.
Qed.

Theorem nonduplicating pending seen final :
  pass pending seen final -> NoDup pending -> NoDup (seen ++ final).
Proof.
  intro P.
  assert (F : forall a b d, pass a b d -> incl (b ++ d) a).
  { intros a b d T. induction T; [apply incl_refl|].
    apply take_first in H as [pre [-> _]]. cbn. intros k [E|I];
      apply in_or_app; right; cbn; auto. }
  induction P as [|rows c rest acc ending ready T P IH]; cbn; auto. intro N.
  destruct (@no_second_turn C ready rows c rest N T) as [A B].
  constructor; [intro I; apply A; eapply F; eauto|now apply IH].
Qed.
End Drain.
End Advance.
