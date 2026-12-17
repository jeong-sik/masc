(** The operator's row is a function of one Writer observation. It
    never gates an operation. Read coverage and request coverage are
    measured independently. *)
From Stdlib Require Import List Arith Bool Lia.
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

(** Structural consolidation and growth share one wake token. Recover
    both reasons if the owner takes that token and the event then raises.
    The order on growth is lexicographic, current size first. *)
Module Molt.
Record measurement := Growth { current_bytes : nat; threshold_bytes : nat }.
Record held := Held { compaction_epoch : option nat; growth : option measurement }.
Definition bottom := Held None None.
Definition vacant t :=
  match compaction_epoch t, growth t with None, None => true | _, _ => false end.

Definition above a b :=
  (current_bytes b <? current_bytes a) ||
  ((current_bytes a =? current_bytes b) && (threshold_bytes b <=? threshold_bytes a)).
Definition larger a b := if above a b then a else b.

Lemma above_spec a b :
  above a b = true <->
  current_bytes a > current_bytes b \/
  current_bytes a = current_bytes b /\ threshold_bytes a >= threshold_bytes b.
Proof.
  unfold above. rewrite orb_true_iff, andb_true_iff, Nat.ltb_lt, Nat.eqb_eq, Nat.leb_le.
  tauto.
Qed.

Lemma above_self x : above x x = true.
Proof. apply above_spec. lia. Qed.
Lemma both x y : above x y = true -> above y x = true -> x = y.
Proof.
  rewrite !above_spec. destruct x,y; cbn. intros. f_equal; lia.
Qed.
Lemma trans x y z : above x y = true -> above y z = true -> above x z = true.
Proof. rewrite !above_spec. lia. Qed.
Lemma reverse x y : above x y = false -> above y x = true.
Proof. rewrite <- not_true_iff_false, !above_spec. lia. Qed.

Lemma larger_comm a b : larger a b = larger b a.
Proof.
  unfold larger. destruct (above a b) eqn:A, (above b a) eqn:B;
    auto using both. apply reverse in A. congruence.
Qed.
Lemma larger_assoc a b c : larger a (larger b c) = larger (larger a b) c.
Proof.
  unfold larger. destruct (above b c) eqn:B, (above a b) eqn:A, (above a c) eqn:C;
    try rewrite A; try rewrite B; try rewrite C; auto.
  - now rewrite (trans a b c A B) in C.
  - apply reverse in A. now rewrite (trans b a c A C) in B.
Qed.

Definition join_option {A : Type} (combine : A -> A -> A) (a b : option A) :=
  match a,b with
  | None,x | x,None => x
  | Some x,Some y => Some (combine x y)
  end.

Definition join a b :=
  Held (join_option Nat.max (compaction_epoch a) (compaction_epoch b))
       (join_option larger (growth a) (growth b)).

Lemma join_comm_option A (f : A -> A -> A) (H : forall x y, f x y = f y x) a b :
  join_option f a b = join_option f b a.
Proof. destruct a,b; cbn; auto. now rewrite H. Qed.

Lemma join_assoc_option A (f : A -> A -> A)
    (H : forall x y z, f x (f y z) = f (f x y) z) a b c :
  join_option f a (join_option f b c) = join_option f (join_option f a b) c.
Proof. destruct a,b,c; cbn; auto. now rewrite H. Qed.

Theorem comm a b : join a b = join b a.
Proof.
  unfold join. f_equal; apply join_comm_option; [apply Nat.max_comm|apply larger_comm].
Qed.
Theorem assoc a b c : join a (join b c) = join (join a b) c.
Proof.
  unfold join; cbn. f_equal; apply join_assoc_option; [apply Nat.max_assoc|apply larger_assoc].
Qed.
Theorem idem a : join a a = a.
Proof.
  destruct a as [[n|] [g|]]; unfold join; cbn; unfold larger;
    try rewrite above_self; try rewrite Nat.max_id; reflexivity.
Qed.
Theorem unit_left a : join bottom a = a.
Proof. now destruct a. Qed.

Definition includes a b := join a b = a.
Lemma unite a b : includes (join a b) a /\ includes (join a b) b.
Proof.
  assert (R : forall x y, includes (join x y) y)
    by (intros x y; unfold includes; now rewrite <- assoc, idem).
  split; [rewrite comm|]; apply R.
Qed.
Lemma inherits a b c : includes a b -> includes b c -> includes a c.
Proof.
  unfold includes. intros U V. now rewrite <- U at 1; rewrite <- assoc,V,U.
Qed.

Definition wake before incoming := vacant before && negb (vacant incoming).
Definition recover before taken published := join (join before taken) published.

Theorem recovers_pending before taken published :
  let h := recover before taken published in
  includes h before /\ includes h taken /\ includes h published.
Proof.
  unfold recover. cbn zeta.
  destruct (unite before taken). destruct (unite (join before taken) published).
  repeat split; eauto using inherits.
Qed.

Theorem unspent_epoch h n :
  includes h (Held (Some n) None) ->
  exists k, compaction_epoch h = Some k /\ n <= k.
Proof.
  unfold includes. destruct h as [[k|] g]; cbn; unfold join; cbn; [|discriminate].
  intro H. injection H as E _. exists k. split; [reflexivity|lia].
Qed.

Theorem unspent_growth h g :
  includes h (Held None (Some g)) ->
  exists k, growth h = Some k /\ above k g = true.
Proof.
  unfold includes. destruct h as [n [k|]]; unfold join; cbn; [|discriminate].
  unfold larger. destruct (above k g) eqn:E.
  - intro. exists k. auto.
  - intro H. injection H as _ I. subst k. rewrite above_self in E. discriminate.
Qed.

Theorem vacant_join a b : vacant (join a b) = vacant a && vacant b.
Proof. destruct a as [[] []], b as [[] []]; reflexivity. Qed.

Theorem wake_exact a b :
  wake a b = true <-> vacant a = true /\ vacant (join a b) = false.
Proof.
  unfold wake. rewrite vacant_join. destruct (vacant a),(vacant b); cbn; intuition discriminate.
Qed.

Definition offer before incoming := (join before incoming, wake before incoming).
Fixpoint notifications before arrivals :=
  match arrivals with
  | [] => 0
  | x :: rest =>
    let '(next, notify) := offer before x in
    (if notify then 1 else 0) + notifications next rest
  end.

Theorem coalesces arrivals before :
  notifications before arrivals =
    if vacant before && negb (vacant (fold_left join arrivals before)) then 1 else 0.
Proof.
  revert before. induction arrivals as [|x rest IH]; intros before0; cbn.
  - now destruct (vacant before0).
  - rewrite IH. unfold wake. rewrite vacant_join.
    assert (M : forall acc, vacant (fold_left join rest acc) = true -> vacant acc = true).
    { clear IH. induction rest as [|r rs R]; cbn; auto.
      intros acc E. apply R in E. now rewrite vacant_join, andb_true_iff in E. }
    destruct (vacant (fold_left join rest (join before0 x))) eqn:E.
    + apply M in E. rewrite vacant_join in E. destruct (vacant before0),(vacant x); cbn in *; congruence.
    + now destruct (vacant before0),(vacant x).
Qed.

(** A concurrent offer either won before the exchange or belongs to
    the new mailbox. Recovery joins the drained reasons with the owner.
    The two possible partitions account for the same combined work. *)
Theorem exchange_race before taken fresh :
  join (recover before taken before) (join bottom fresh) =
  recover before (join taken fresh) before.
Proof.
  pose proof (fun a b => proj1 (unite a b)) as U. unfold includes in U.
  unfold recover. now rewrite unit_left, !U, assoc.
Qed.

Theorem failed_clock :
  let old := Held (Some 7) None in
  let incoming := Held None (Some (Growth 900 200)) in
  recover old incoming old = Held (Some 7) (Some (Growth 900 200)) /\
  wake bottom incoming = true /\ wake incoming old = false.
Proof. repeat split; reflexivity. Qed.
End Molt.

(** After a worker settles, a held compaction cannot be lost just
    because reading has reached a rest or a size stop. Growth alone
    is conditional on the current store. *)
Module Schedule.
Import Molt.
Inductive reason := Epoch (n : nat) | Growth_request (size : measurement).
Inductive plan (Lane : Type) :=
  | Hold (work : held)
  | Launch (lane : Lane) (cause : reason).
Arguments Hold {Lane} _.
Arguments Launch {Lane} _ _.

Definition primary h :=
  match compaction_epoch h, growth h with
  | Some n, _ => Some (Epoch n)
  | None, Some size => Some (Growth_request size)
  | None, None => None
  end.

Definition trim (needed : measurement -> bool) h :=
  match growth h with
  | Some size => if needed size then h else Held (compaction_epoch h) None
  | None => h
  end.

Section Ready.
Context {Lane : Type} (needed : measurement -> bool).
Definition schedule (lane : option Lane) h :=
  let active := trim needed h in
  match lane, primary active with
  | Some l, Some why => Launch l why
  | _, _ => Hold active
  end.

Theorem no_lane h : schedule None h = Hold (trim needed h).
Proof. reflexivity. Qed.

Theorem epoch_survives h :
  compaction_epoch (trim needed h) = compaction_epoch h.
Proof. unfold trim. destruct (growth h) as [g|]; [destruct (needed g)|]; reflexivity. Qed.

Theorem compaction_first h lane n :
  schedule (Some lane) h = Launch lane (Epoch n) <-> compaction_epoch h = Some n.
Proof.
  unfold schedule, primary. rewrite epoch_survives.
  destruct (compaction_epoch h), (growth (trim needed h)); intuition congruence.
Qed.

Theorem only_growth h lane g :
  schedule (Some lane) h = Launch lane (Growth_request g) <->
  compaction_epoch h = None /\ growth h = Some g /\ needed g = true.
Proof.
  destruct h as [[n|] [v|]]; unfold schedule, trim; cbn;
    try destruct (needed v) eqn:E; cbn; intuition congruence.
Qed.

Theorem no_work lane h rest :
  schedule (Some lane) h = Hold rest -> rest = bottom.
Proof.
  unfold schedule. destruct (trim needed h) as [[] []]; cbn; unfold bottom; congruence.
Qed.

Theorem one_launch lane :
  schedule (Some lane) bottom = Hold bottom.
Proof. reflexivity. Qed.

Theorem epoch_after_exception old taken latest lane n :
  compaction_epoch taken = Some n ->
  exists k, n <= k /\ schedule (Some lane) (recover old taken latest) = Launch lane (Epoch k).
Proof.
  intro E. destruct (recovers_pending old taken latest) as [_ [I _]].
  assert (C : includes taken (Held (Some n) None)).
  { destruct taken as [[j|] [g|]]; cbn in E; try discriminate;
      injection E as ->; unfold includes, join; cbn; now rewrite Nat.max_id. }
  destruct (unspent_epoch (inherits I C)) as [k [A B]].
  exists k. split; [exact B|now apply compaction_first].
Qed.

Theorem epoch_not_stranded before taken latest lane n :
  compaction_epoch before = Some n ->
  exists k, n <= k /\ schedule (Some lane) (recover before taken latest) = Launch lane (Epoch k).
Proof.
  intro E. unfold recover. rewrite (comm before taken).
  now apply epoch_after_exception.
Qed.

Theorem never_dispatch_disabled h lane why :
  schedule None h <> Launch lane why.
Proof. discriminate. Qed.

Theorem issued_on_current current h lane why :
  schedule current h = Launch lane why -> current = Some lane.
Proof.
  unfold schedule. destruct current, (primary (trim needed h)); congruence.
Qed.

Theorem no_lapsed_growth lane g :
  needed g = false -> schedule (Some lane) (Held None (Some g)) = Hold bottom.
Proof. intros N. unfold schedule, trim. cbn. now rewrite N. Qed.
End Ready.

Theorem failed_hint_stale :
  let pending := Held (Some 7) None in
  let needed := fun _ : measurement => false in
  schedule needed (Some true) pending = Launch true (Epoch 7) /\
  schedule needed (@None bool) pending = Hold pending.
Proof. split; reflexivity. Qed.
End Schedule.

(** Only the original walk can supply observations. If the lane moved
    and no result belongs to it, reissue the question instead of treating
    a different walk as a silent provider on the new lane. *)
Module LaneChange.
Inductive action := Retry | Narrow | Pause.
Definition wide replaced refused :=
  if replaced : bool then Retry else if refused : bool then Narrow else Pause.

Section Changes.
Context {L : Type} (same : L -> L -> bool).
Hypothesis identical : forall x, same x x = true.

Definition same_lane old next :=
  match old, next with
  | Some a, Some b => same a b
  | None, None => true
  | _, _ => false
  end.

Definition moved (issued : L) (now : option L) :=
  match now with None => true | Some current => negb (same current issued) end.
Definition replaced issued now (empty : bool) := empty && moved issued now.

Theorem no_rest_on_foreign issued now refusal :
  moved issued now = true ->
  wide (replaced issued now true) refusal = Retry.
Proof. intro H. unfold replaced. now rewrite H. Qed.

Theorem overlapping issued now :
  replaced issued now false = false.
Proof. reflexivity. Qed.

Theorem same_walk issued empty :
  replaced issued (Some issued) empty = false.
Proof. unfold replaced, moved. now rewrite identical, andb_false_r. Qed.

Record account := Account {
  declared : option L;
  owner : option L;
  changes : nat;
  redirects : nat
}.
Inductive event :=
  | Published (to : option L)
  | Issued
  | Refusal (empty : bool)
  | Cancelled
  | Other.
Definition advance s e :=
  let lane := declared s in let origin := owner s in
  let count := changes s in let used := redirects s in
  match e with
  | Published to =>
    (* A resolution refresh preserves the semantic value. *)
    if same_lane lane to then s else Account to origin (S count) used
  | Issued => Account lane lane count used
  | Refusal empty =>
    let charged := match origin with
      | None => false
      | Some i => replaced i lane empty
      end in
    Account lane None count (if charged then S used else used)
  | Cancelled => Account lane None count used
  | Other => s
  end.

Definition balanced s :=
  redirects s <= changes s /\
  forall l, owner s = Some l -> moved l (declared s) = true -> redirects s < changes s.

Theorem repeat_declaration s : advance s (Published (declared s)) = s.
Proof.
  cbn. unfold same_lane. destruct (declared s); [rewrite identical|]; reflexivity.
Qed.

Theorem preserved s e : balanced s -> balanced (advance s e).
Proof.
  intros [U R]. destruct e; cbn.
  - destruct (same_lane (declared s) to); [now split|].
    unfold balanced. cbn. split; intros; lia.
  - unfold balanced. cbn. split; [assumption|].
    intros l E. rewrite E. unfold moved. rewrite identical. discriminate.
  - unfold balanced. cbn. split; [|discriminate].
    destruct (owner s) as [i|] eqn:I; [|exact U].
    unfold replaced. destruct empty; cbn; [|exact U].
    destruct (moved i (declared s)) eqn:M; [now apply (R i eq_refl M)|exact U].
  - unfold balanced. cbn. split; [exact U|discriminate].
  - now split.
Qed.

Theorem foreign_lane_once_per_change initial events :
  let final := fold_left advance events (Account initial None 0 0) in
  redirects final <= changes final.
Proof.
  assert (B : forall s, balanced s -> balanced (fold_left advance events s)).
  { induction events as [|e tail IH]; intros s I; cbn; [exact I|].
    apply IH. now apply preserved. }
  assert (I : balanced (Account initial None 0 0)).
  { unfold balanced. cbn. split; [lia|discriminate]. }
  exact (proj1 (B _ I)).
Qed.
End Changes.

Theorem refresh_witness :
  let b := @Published bool (Some false) in
  let final := fold_left (advance Bool.eqb)
    [Issued; b; b; Refusal true; Issued; b; Refusal false]
    (Account (Some true) None 0 0) in
  (changes final, redirects final) = (1, 1).
Proof. reflexivity. Qed.
End LaneChange.

(** Cursor replacement, an explicit skip and a restart clear even the
    display history. Automatic progress may report a size skip, but
    cannot carry over a fault or a refusal from the previous head. *)
Module Head.
Inductive crossing (L : Type) :=
  | Reset
  | Read_or_skip
  | Skipped_large (report : L).
Arguments Reset {L}.
Arguments Read_or_skip {L}.
Arguments Skipped_large {L} _.

Definition last {R L : Type} (committed : R) (lane : L -> R) how :=
  match how with
  | Reset => None
  | Read_or_skip => Some committed
  | Skipped_large report => Some (lane report)
  end.

Section History.
Context {Cursor Report : Type}.
Inductive event :=
  | Move (next : Cursor) (how : crossing Report)
  | Read_error
  | Not_sized
  | Other_lane
  | Keep.

Inductive result :=
  | Failed_at (at_cursor : Cursor)
  | Refused_at (at_cursor : Cursor)
  | No_verdict (what : last_read).
Record stamp := Stamp { position : Cursor; previous : result }.

Definition advance s event :=
  let cursor := position s in
  match event with
  | Move next how =>
    let after := last Committed (fun _ => Lane) how in
    Stamp next (No_verdict (match after with Some r => r | None => Fresh end))
  | Read_error => Stamp cursor (Failed_at cursor)
  | Not_sized => Stamp cursor (Refused_at cursor)
  | Other_lane => Stamp cursor (No_verdict Lane)
  | Keep => s
  end.

Definition initial cursor := Stamp cursor (No_verdict Fresh).
Definition current s :=
  match previous s with
  | Failed_at at_cursor | Refused_at at_cursor => at_cursor = position s
  | No_verdict (Refused _ _ | Fault) => False
  | No_verdict _ => True
  end.

Theorem current_after s event : current s -> current (advance s event).
Proof.
  intro H. destruct event; cbn; try reflexivity; try exact H.
  now destruct how.
Qed.

Theorem history_current cursor events :
  current (fold_left advance events (initial cursor)).
Proof.
  assert (H : forall s, current s -> current (fold_left advance events s)).
  { induction events as [|e tail IH]; intros s I; cbn; [exact I|].
    apply IH. now apply current_after. }
  apply H. exact I.
Qed.

Definition verdict s memory lane :=
  match previous s with
  | Failed_at _ => Fault
  | Refused_at _ => Refused memory lane
  | No_verdict what => what
  end.

Variable e4 : bool -> bool -> bool -> bool.
Definition row s memory lane mode room d u b a :=
  alarms e4 (Running mode (verdict s memory lane) room d u b a).

Theorem e3_on_head_line cursor events memory lane mode room d u b a :
  let s := fold_left advance events (initial cursor) in
  In E3 (row s memory lane mode room d u b a) ->
  previous s = Failed_at (position s).
Proof.
  cbn zeta. pose proof (history_current cursor events) as H.
  unfold row. rewrite fault_visible. unfold current in H. unfold verdict.
  destruct (previous _) as [at_cursor|at_cursor|[]]; intuition congruence.
Qed.

Theorem e4_on_head_line cursor events memory lane mode room d u b a :
  let s := fold_left advance events (initial cursor) in
  In E4 (row s memory lane mode room d u b a) ->
  previous s = Refused_at (position s).
Proof.
  cbn zeta. pose proof (history_current cursor events) as H.
  unfold row. rewrite displayed. unfold current in H. unfold verdict.
  destruct (previous _) as [at_cursor|at_cursor|[]]; cbn; intuition congruence.
Qed.

Theorem no_stale_head s next how m l mode room d u b a :
  let after := row (advance s (Move next how)) m l mode room d u b a in
  ~ In E3 after /\ ~ In E4 after.
Proof.
  cbn zeta. unfold row. rewrite !displayed. destruct how; cbn; intuition discriminate.
Qed.

Theorem explicit_reset s next m l :
  verdict (advance s (Move next Reset)) m l = Fresh.
Proof. reflexivity. Qed.

Theorem one_item_input s m l room d u b a :
  ~ In E4 (row (advance s Other_lane) m l Asking room d u b a).
Proof. apply alone_after_input. Qed.
End History.

Theorem skip_must_clear :
  let stale := @Stamp nat 1 (Failed_at 0) in
  let good := @advance nat unit (Stamp 0 (Failed_at 0)) (Move 1 Reset) in
  ~ current stale /\ current good.
Proof. cbn. split; [discriminate|exact I]. Qed.
Section Adoption.
Context {Tip : Type} (same : Tip -> Tip -> bool).
Hypothesis correct : forall x y, same x y = true <-> x = y.

Definition retain (stopped predecessor : option Tip) :=
  match stopped, predecessor with
  | Some x, Some y => same x y
  | _, _ => false
  end.

Theorem retains_exactly stopped predecessor :
  retain stopped predecessor = true <->
  exists tip, stopped = Some tip /\ predecessor = Some tip.
Proof.
  destruct stopped, predecessor; cbn; try rewrite correct;
    split; (intros [? [? ?]] || intros); try discriminate; try congruence; subst; eauto.
Qed.

Context {Cursor : Type} (cursor : Tip -> Cursor).
Definition adopt (s : @stamp Cursor) stopped predecessor next :=
  advance (Report := unit) s
    (if retain stopped predecessor then Keep else Move next Reset).

Theorem adoption_head s stopped predecessor next :
  current s ->
  (forall tip, stopped = Some tip -> position s = cursor tip) ->
  (forall tip, predecessor = Some tip -> next = cursor tip) ->
  let resumed := adopt s stopped predecessor next in
  current resumed /\ position resumed = next /\
    (previous resumed = No_verdict Fresh \/ position s = next).
Proof.
  intros H Stop New. unfold adopt.
  destruct (retain stopped predecessor) eqn:R; cbn.
  - apply retains_exactly in R as [tip [A B]]. specialize (Stop tip A).
    specialize (New tip B). intuition congruence.
  - split; [exact I|]. auto.
Qed.

Theorem discarded_no_adoption s stopped next :
  adopt s stopped None next = initial next.
Proof. destruct stopped; reflexivity. Qed.
End Adoption.
End Head.

(** Each transition is linearized by a successful compare-and-set on
    one owner's mailbox. Only that owner drains. Sealing runs after the
    last event and lock release, or when publication failed before boot.
    The caller retries a rejected send against the registry. *)
Module Handoff.
Import Molt.

Inductive slot := Receiving (queued : held) | Sealed (pending : held).

Definition send s incoming :=
  match s with
  | Receiving q => Some (Receiving (join q incoming), wake q incoming)
  | Sealed _ => None
  end.

Definition take s :=
  match s with
  | Receiving q => (Receiving bottom, q)
  | Sealed _ => (s, bottom)
  end.

Definition seal pending s :=
  match s with
  | Receiving q => Sealed (join pending q)
  | Sealed _ => s
  end.

Definition carry s :=
  match s with Receiving _ => bottom | Sealed h => h end.

Definition seed h := (Receiving h, negb (vacant h)).

Theorem irreversible s p :
  (forall i, send (seal p s) i = None) /\
  (forall later, seal later (seal p s) = seal p s) /\
  take (seal p s) = (seal p s, bottom).
Proof. destruct s; repeat split; reflexivity. Qed.

Theorem accepted_or_retry s incoming :
  (exists q, s = Receiving q /\
    send s incoming = Some (Receiving (join q incoming), wake q incoming)) \/
  (exists h, s = Sealed h /\ send s incoming = None).
Proof. destruct s; [left | right]; eexists; auto. Qed.

Theorem accepted_survives s i next signal pending :
  send s i = Some (next, signal) ->
  includes (carry (seal pending next)) pending /\
  includes (carry (seal pending next)) i.
Proof.
  destruct s as [q|]; [|discriminate]. intro H. inversion H; subst.
  change (includes (join pending (join q i)) pending /\
          includes (join pending (join q i)) i).
  destruct (unite pending (join q i)) as [P Q].
  split; [exact P | eapply inherits; [exact Q|apply (proj2 (unite q i))]].
Qed.

(** A racing offer is either in the old queue captured by seal or
    retried after the new reservation. Both outcomes agree, including
    the number of wake tokens before the successor's first take. *)
Theorem both_linearizations p q i :
  let early := carry (seal p (Receiving (join q i))) in
  let late := carry (seal p (Receiving q)) in
  early = join late i /\
  ((if snd (seed late) then 1 else 0) + (if wake late i then 1 else 0)) =
    (if snd (seed early) then 1 else 0).
Proof.
  change (join p (join q i) = join (join p q) i /\
    ((if negb (vacant (join p q)) then 1 else 0) +
     (if wake (join p q) i then 1 else 0)) =
    (if negb (vacant (join p (join q i))) then 1 else 0)).
  rewrite assoc. split; [reflexivity|].
  unfold wake. rewrite (vacant_join (join p q) i).
  now destruct (vacant (join p q)), (vacant i).
Qed.

Theorem seeded_wake h :
  take (fst (seed h)) = (Receiving bottom, h) /\
  (snd (seed h) = true <-> vacant h = false).
Proof. split; [reflexivity | apply negb_true_iff]. Qed.

Theorem aborted_successor h :
  carry (seal bottom (fst (seed h))) = h.
Proof. apply unit_left. Qed.

(** A consumed reason is no longer in the queue. Only the machine's
    *unissued* reasons survive. A later offer still gets through. *)
Theorem issued_does_not_replay q p :
  carry (seal p (fst (take (Receiving q)))) = p.
Proof. change (join p bottom = p). now rewrite comm, unit_left. Qed.

Theorem interruption_keeps_taken prior q published fresh :
  let stop := recover prior (snd (take (Receiving q))) published in
  let h := carry (seal stop (Receiving fresh)) in
  includes h q /\ includes h fresh.
Proof.
  cbn zeta.
  change (includes (join (recover prior q published) fresh) q /\
          includes (join (recover prior q published) fresh) fresh).
  destruct (unite (recover prior q published) fresh) as [A B].
  split; [eapply inherits; [exact A|apply (proj1 (proj2 (recovers_pending prior q published)))]|exact B].
Qed.

Theorem repeated_handover h offers :
  let final := fold_left (fun acc package =>
    carry (seal bottom (Receiving (join acc package)))) offers h in
  final = fold_left join offers h /\ includes final h.
Proof.
  cbn zeta. revert h. induction offers as [|x xs IH]; intro h.
  - split; [reflexivity | apply idem].
  - change (let first := join bottom (join h x) in
              let final := fold_left (fun acc package => join bottom (join acc package)) xs first in
              final = fold_left join xs (join h x) /\ includes final h).
    rewrite unit_left. destruct (IH (join h x)) as [E I].
    split; [exact E|eapply inherits; [exact I | apply (proj1 (unite h x))]].
Qed.

Theorem forgotten_offer_mutant :
  let pending := Held (Some 9) None in
  let fresh := Held None (Some (Growth 640 500)) in
  let handed := carry (seal pending (Receiving fresh)) in
  handed = Held (Some 9) (Some (Growth 640 500)) /\
  ~ includes bottom handed /\ ~ includes pending handed.
Proof. repeat split; discriminate || reflexivity. Qed.
End Handoff.

(** Publication of a proposed state precedes the fiber change. A wake
    taken before the change still belongs to the owner. Once the change
    has run, a failing observer cannot resurrect reasons already spent. *)
Module Dispatch.
Import Molt.

Inductive phase := Before_follow | Followed.

Definition pending phase before taken published :=
  match phase with
  | Before_follow => recover before taken published
  | Followed => published
  end.

Theorem interrupted_before before taken published fresh :
  let h := Handoff.carry (Handoff.seal (pending Before_follow before taken published)
                            (Handoff.Receiving fresh)) in
  includes h before /\ includes h taken /\ includes h published /\ includes h fresh.
Proof.
  change (let h := join (recover before taken published) fresh in
          includes h before /\ includes h taken /\ includes h published /\ includes h fresh).
  destruct (recovers_pending before taken published) as [A [B C]].
  destruct (unite (recover before taken published) fresh) as [R F].
  repeat split; eauto using inherits.
Qed.

Theorem interrupted_after before taken published fresh :
  Handoff.carry (Handoff.seal (pending Followed before taken published)
                    (Handoff.Receiving fresh)) = join published fresh.
Proof. reflexivity. Qed.

Theorem sent_never_resurrects old batch later :
  Handoff.carry (Handoff.seal (pending Followed old batch bottom)
                    (Handoff.Receiving later)) = later.
Proof. apply unit_left. Qed.

Theorem stale_retry_mutant :
  let sent := Held (Some 12) None in
  let later := Held (Some 7) None in
  let handover phase := Handoff.carry (Handoff.seal
    (pending phase sent bottom bottom) (Handoff.Receiving later)) in
  handover Followed = later /\ handover Before_follow = sent /\
  handover Followed <> handover Before_follow.
Proof. repeat split; reflexivity || discriminate. Qed.
End Dispatch.
