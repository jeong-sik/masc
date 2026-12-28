(** A script can be accepted again while its voice is still being
    recorded. The old task must finish before another starts. Its
    refusal must not impose a pause on the new request. *)
From Stdlib Require Import Bool Arith Lia.

Inductive stage := Idle | Recording | Superseded.

Definition reset (s : stage) : stage :=
  match s with Idle => Idle | _ => Superseded end.

Definition due (s : stage) (live first approved : bool) (at_or_after : nat) (now : nat) : bool :=
  match s with
  | Idle => live && first && approved && (at_or_after <=? now)
  | Recording | Superseded => false
  end.

Definition working (s : stage) : bool :=
  match s with Recording => true | Idle | Superseded => false end.

Definition may_finish (s : stage) (same : bool) : bool := working s && same.

(** Count up to the ceiling. At one second per attempt even the
    slowest increase has reached the full pause by then. *)
Definition failures (limit previous : nat) : nat := Nat.min limit (S previous).

Definition pause (base limit count : nat) : nat := Nat.min limit (count * base).

Theorem only_one_voice_at_a_time : forall s live first approved target now,
    due s live first approved target now = true ->
    s = Idle /\ live = true /\ first = true /\ approved = true /\ target <= now.
Proof.
  intros s live first approved target now H.
  destruct s; simpl in H; try discriminate.
  rewrite !andb_true_iff, Nat.leb_le in H. intuition.
Qed.

Theorem a_pause_ends_at_its_boundary : forall target,
    due Idle true true true target target = true.
Proof. intros. simpl. apply Nat.leb_refl. Qed.

Theorem reapproval_waits_for_the_old_reading : forall s live first approved now,
    s <> Idle -> due (reset s) live first approved 0 now = false.
Proof. destruct s; intros; [congruence | reflexivity | reflexivity]. Qed.

Theorem only_the_current_attempt_can_finish : forall s same,
    may_finish s same = true <-> s = Recording /\ same = true.
Proof. destruct s, same; simpl; split; intros; intuition discriminate. Qed.

Theorem a_new_decision_discards_the_old_result : forall s same,
    may_finish (reset s) same = false.
Proof. destruct s; reflexivity. Qed.

Theorem failure_count_is_bounded : forall limit previous,
    failures limit previous <= limit.
Proof. intros. apply Nat.le_min_l. Qed.

Theorem retry_within_the_configured_limits : forall base limit previous,
    0 < base -> base <= limit ->
    base <= pause base limit (failures limit previous) <= limit.
Proof.
  intros base limit previous B L. unfold pause, failures.
  split; [apply Nat.min_glb; [exact L |] | apply Nat.le_min_l].
  assert (1 <= Nat.min limit (S previous)) as C by (apply Nat.min_glb; lia).
  pose proof (Nat.mul_le_mono_r _ _ base C). lia.
Qed.

Theorem a_new_failure_cannot_shorten_the_pause : forall base limit previous,
    previous <= limit ->
    pause base limit previous <= pause base limit (failures limit previous).
Proof.
  intros base limit previous H. unfold pause, failures.
  apply Nat.min_glb; [apply Nat.le_min_l |].
  eapply Nat.le_trans; [apply Nat.le_min_r |].
  apply Nat.mul_le_mono_r. apply Nat.min_glb; lia.
Qed.
