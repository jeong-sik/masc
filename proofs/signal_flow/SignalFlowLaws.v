(** How much the signal bridge lets through, and how long it waits before it
    connects again (add-on OCaml RFC #60623, layer 6). Times are whole numbers
    on a clock that does not go back. *)

From Stdlib Require Import Arith Lia List.
Import ListNotations.

(* -- A source may send a burst, and after it one signal in every [cost]. -- *)

(** What is left to spend, and when that was counted. *)
Record budget := Budget { left_over : nat; counted : nat }.

(** Time pays for signals, up to [most] of it. *)
Definition admit (cost most : nat) (now : nat) (has : budget) : bool * budget :=
  let left := Nat.min most (left_over has + (now - counted has)) in
  if cost <=? left then (true, Budget (left - cost) now) else (false, Budget left now).

Fixpoint admitted (cost most : nat) (has : budget) (times : list nat) : nat :=
  match times with
  | [] => 0
  | now :: rest =>
    let (passes, has) := admit cost most now has in
    (if passes then 1 else 0) + admitted cost most has rest
  end.

Fixpoint forward (from : nat) (times : list nat) : Prop :=
  match times with
  | [] => True
  | now :: rest => from <= now /\ forward now rest
  end.

Fixpoint ended (from : nat) (times : list nat) : nat :=
  match times with
  | [] => from
  | now :: rest => ended now rest
  end.

Lemma spent_is_paid cost most times : forall has,
  forward (counted has) times ->
  admitted cost most has times * cost + counted has <= left_over has + ended (counted has) times.
Proof.
  induction times as [|now rest IH]; intros has F; cbn [admitted ended]; [lia|].
  destruct F as [L F]. unfold admit.
  set (left := Nat.min most (left_over has + (now - counted has))).
  assert (B : left + counted has <= left_over has + now) by (unfold left; lia).
  destruct (cost <=? left) eqn:C.
  - apply Nat.leb_le in C. specialize (IH (Budget (left - cost) now) F).
    cbn [left_over counted] in IH. rewrite Nat.mul_add_distr_r, Nat.mul_1_l. lia.
  - specialize (IH (Budget left now) F). cbn [left_over counted] in IH. cbn [Nat.add]. lia.
Qed.

(** Whatever a source sends, between two moments no more passes than one burst
    and what the time between them pays for. *)
Theorem a_flood_is_held_back cost most from times :
  forward from times ->
  admitted cost most (Budget most from) times * cost <= most + (ended from times - from).
Proof.
  intros F. pose proof (spent_is_paid cost most times (Budget most from) F) as H.
  cbn [left_over counted] in H. lia.
Qed.

(** A source that was quiet for as long as one signal costs is heard. *)
Theorem a_quiet_source_is_heard cost most now has :
  cost <= most -> counted has + cost <= now -> fst (admit cost most now has) = true.
Proof.
  intros B Q. unfold admit.
  assert (C : (cost <=? Nat.min most (left_over has + (now - counted has))) = true)
    by (apply Nat.leb_le; lia).
  rewrite C. reflexivity.
Qed.

(* -- Connecting again. -- *)

(** [next] is the wait that is due, [healthy] whether the connection that ended
    had worked, [asked] the wait that the other side asked for. Gives this wait
    and the one after it. *)
Definition retry (first longest next : nat) (healthy : bool) (asked : nat) : nat * nat :=
  let next := if healthy then first else next in
  (Nat.max first (Nat.min longest (Nat.max next asked)), Nat.min longest (next + next)).

Theorem a_wait_stays_in_its_bounds first longest next healthy asked :
  first <= longest -> first <= fst (retry first longest next healthy asked) <= longest.
Proof. intros B. unfold retry. cbn [fst]. destruct healthy; lia. Qed.

(** What is due after so many connections in a row that did not work. *)
Fixpoint due_after (first longest failures : nat) : nat :=
  match failures with
  | 0 => first
  | S before => snd (retry first longest (due_after first longest before) false 0)
  end.

(** The waits double until they reach the longest one. *)
Theorem the_waits_double first longest failures :
  first <= longest -> due_after first longest failures = Nat.min longest (first * 2 ^ failures).
Proof.
  intros B. induction failures as [|before IH]; cbn [due_after].
  - rewrite Nat.pow_0_r, Nat.mul_1_r. lia.
  - unfold retry. cbn [snd]. rewrite IH, Nat.pow_succ_r'.
    replace (first * (2 * 2 ^ before)) with (first * 2 ^ before + first * 2 ^ before) by ring.
    generalize (first * 2 ^ before). intros n. lia.
Qed.
