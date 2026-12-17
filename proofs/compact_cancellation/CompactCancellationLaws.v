(** A compact cancellation keeps two independent commitments. The
    operator supplies the original reason again. Project that request
    using the writer's encodings before acknowledging a replay. *)
From Stdlib Require Import Bool Setoid.

Record request (text generation : Type) := {
  operation : text;
  source : text;
  incarnation : generation;
  reason : text
}.
Record evidence (text generation : Type) := {
  operation_id : text;
  source_ref : text;
  admitted : generation;
  reason_ref : text;
  transition_ref : text
}.

Arguments operation {text generation}.
Arguments source {text generation}.
Arguments incarnation {text generation}.
Arguments reason {text generation}.
Arguments operation_id {text generation}.
Arguments source_ref {text generation}.
Arguments admitted {text generation}.
Arguments reason_ref {text generation}.
Arguments transition_ref {text generation}.

Section Replay.
Context {text generation : Type}.
Variable same : text -> text -> bool.
Variable same_generation : generation -> generation -> bool.
Variable reason_digest : text -> text.
Variable transition_digest : request text generation -> text.

Definition project (r : request text generation) : evidence text generation :=
  {| operation_id := operation r; source_ref := source r;
     admitted := incarnation r; reason_ref := reason_digest (reason r);
     transition_ref := transition_digest r |}.

Definition current (recorded candidate : request text generation) : bool :=
  same (operation recorded) (operation candidate) &&
  same (source recorded) (source candidate) &&
  same_generation (incarnation recorded) (incarnation candidate) &&
  same (reason recorded) (reason candidate).

Definition compact (stored : evidence text generation)
    (candidate : request text generation) : bool :=
  let expected := project candidate in
  same (operation_id stored) (operation_id expected) &&
  same (source_ref stored) (source_ref expected) &&
  same_generation (admitted stored) (admitted expected) &&
  same (reason_ref stored) (reason_ref expected) &&
  same (transition_ref stored) (transition_ref expected).

Hypothesis text_eq : forall x y, same x y = true <-> x = y.
Hypothesis generation_eq : forall x y, same_generation x y = true <-> x = y.

Theorem current_iff recorded candidate :
  current recorded candidate = true <-> recorded = candidate.
Proof.
  destruct recorded, candidate. unfold current. simpl.
  rewrite !andb_true_iff, !text_eq, generation_eq.
  intuition congruence.
Qed.

Theorem compact_iff stored candidate :
  compact stored candidate = true <-> stored = project candidate.
Proof.
  destruct stored, candidate. unfold compact, project. simpl.
  rewrite !andb_true_iff, !text_eq, generation_eq.
  intuition congruence.
Qed.

Theorem survives_compaction recorded candidate :
  current recorded candidate = true -> compact (project recorded) candidate = true.
Proof. rewrite current_iff, compact_iff. intros ->. reflexivity. Qed.

Theorem agreement recorded candidate :
  compact (project recorded) candidate = true <->
  operation recorded = operation candidate /\
  source recorded = source candidate /\
  incarnation recorded = incarnation candidate /\
  reason_digest (reason recorded) = reason_digest (reason candidate) /\
  transition_digest recorded = transition_digest candidate.
Proof.
  rewrite compact_iff. unfold project. intuition congruence.
Qed.

Theorem stale_transition stored candidate :
  transition_ref stored <> transition_digest candidate ->
  compact stored candidate = false.
Proof.
  intro Different. apply not_true_is_false. rewrite compact_iff.
  intros ->. apply Different. reflexivity.
Qed.

Theorem stale_reason stored candidate :
  reason_ref stored <> reason_digest (reason candidate) ->
  compact stored candidate = false.
Proof.
  intro Different. apply not_true_is_false. rewrite compact_iff.
  intros ->. apply Different. reflexivity.
Qed.

Theorem other_selection stored candidate :
  operation_id stored <> operation candidate \/
  source_ref stored <> source candidate \/
  admitted stored <> incarnation candidate ->
  compact stored candidate = false.
Proof.
  intros Different. apply not_true_is_false. rewrite compact_iff.
  intros ->. unfold project in Different. simpl in Different. intuition.
Qed.

(** Equality of the two digests alone is insufficient to recover raw
    bytes. The converse explicitly requires separation on this pair. *)
Theorem preserves_decision recorded candidate :
  (reason_digest (reason recorded) = reason_digest (reason candidate) ->
   transition_digest recorded = transition_digest candidate ->
   reason recorded = reason candidate) ->
  compact (project recorded) candidate = current recorded candidate.
Proof.
  intro Separate. apply eq_true_iff_eq. rewrite agreement, current_iff.
  split.
  - intros (Op & Src & Gen & Why & Tr).
    specialize (Separate Why Tr). destruct recorded, candidate. simpl in *. congruence.
  - intros ->. intuition.
Qed.

Theorem two_replays stored first second :
  compact stored first = true -> compact stored second = true ->
  project first = project second.
Proof. rewrite !compact_iff. congruence. Qed.

End Replay.
