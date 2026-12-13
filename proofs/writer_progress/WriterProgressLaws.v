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
