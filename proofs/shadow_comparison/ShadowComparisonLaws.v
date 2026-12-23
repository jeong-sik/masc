(** A shadow record contains two choices. The recorded candidate must
    agree with a fresh decision on the stored input, even when it matches
    the observed effect. Only a real difference needs an explanation.
    The callback is pure. Its domain and the meaning of its rows belong
    to the decision being compared. *)
From Stdlib Require Import List Bool.
Import ListNotations.
Set Implicit Arguments.

Inductive outcome (Choice Reason : Type) :=
| Drift (current : Choice)
| Matched
| Explained (first : Reason) (rest : list Reason)
| Unexplained.

Arguments Drift {_ _} _.
Arguments Matched {_ _}.
Arguments Explained {_ _} _ _.
Arguments Unexplained {_ _}.

Definition accepted {Choice Reason} (result : outcome Choice Reason) : bool :=
  match result with
  | Matched | Explained _ _ => true
  | Drift _ | Unexplained => false
  end.

(** A host can require more than equality of the actions. A missing
    witness changes only a provisional match. In particular, it cannot
    hide drift or change the reasons for an observed difference. *)
Definition validate_match {Choice Reason Evidence} (missing : option Evidence)
    (result : outcome Choice Reason) : outcome Choice Reason :=
  match result, missing with
  | Matched, Some _ => Unexplained
  | _, _ => result
  end.

Section Evidence.
Context {Choice Reason Witness : Type}.
Variable missing : option Witness.
Variable result : outcome Choice Reason.

Theorem validated_iff :
  accepted (validate_match missing result) = true <->
  accepted result = true /\ (result = Matched -> missing = None).
Proof. destruct result, missing; simpl; intuition congruence. Qed.

Theorem validated_unexplained_iff :
  validate_match missing result = Unexplained <->
  result = Unexplained \/ (result = Matched /\ missing <> None).
Proof. destruct result, missing; simpl; intuition congruence. Qed.

Theorem preserve_nonmatch :
  result <> Matched -> validate_match missing result = result.
Proof. destruct result, missing; congruence || reflexivity. Qed.
End Evidence.

Section Comparison.
Context {Choice Reason : Type} (same : Choice -> Choice -> bool).
Variable current recorded observed : Choice.
Variable explain : unit -> list Reason.
Hypothesis exact : forall x y, same x y = true <-> x = y.

Definition assess : outcome Choice Reason :=
  if same current recorded then
    if same recorded observed then Matched
    else match explain tt with [] => Unexplained | r :: rs => Explained r rs end
  else Drift current.

Lemma different x y : same x y = false <-> x <> y.
Proof. rewrite <- (exact x y). destruct (same x y); intuition discriminate. Qed.

Theorem drift_iff actual :
  assess = Drift actual <-> current <> recorded /\ actual = current.
Proof.
  unfold assess. destruct (same current recorded) eqn:C.
  - apply exact in C. destruct (same recorded observed), (explain tt); intuition congruence.
  - apply different in C. intuition congruence.
Qed.

Theorem matched_iff : assess = Matched <-> current = recorded /\ recorded = observed.
Proof.
  unfold assess. destruct (same current recorded) eqn:C.
  - apply exact in C. destruct (same recorded observed) eqn:S.
    + apply exact in S. intuition congruence.
    + apply different in S. destruct (explain tt); intuition congruence.
  - apply different in C. intuition congruence.
Qed.

Theorem explained_iff r rs :
  assess = Explained r rs <->
  current = recorded /\ recorded <> observed /\ explain tt = r :: rs.
Proof.
  unfold assess. destruct (same current recorded) eqn:C.
  - apply exact in C. destruct (same recorded observed) eqn:S.
    + apply exact in S. intuition congruence.
    + apply different in S. destruct (explain tt); intuition congruence.
  - apply different in C. intuition congruence.
Qed.

Theorem unexplained_iff :
  assess = Unexplained <->
  current = recorded /\ recorded <> observed /\ explain tt = [].
Proof.
  unfold assess. destruct (same current recorded) eqn:C.
  - apply exact in C. destruct (same recorded observed) eqn:S.
    + apply exact in S. intuition congruence.
    + apply different in S. destruct (explain tt); intuition congruence.
  - apply different in C. intuition congruence.
Qed.

Theorem accepted_iff :
  accepted assess = true <->
  current = recorded /\ (recorded = observed \/ explain tt <> []).
Proof.
  unfold assess. destruct (same current recorded) eqn:C.
  - apply exact in C. destruct (same recorded observed) eqn:S.
    + apply exact in S. cbn. intuition congruence.
    + apply different in S. destruct (explain tt); cbn; intuition discriminate.
  - apply different in C. cbn. intuition congruence.
Qed.
End Comparison.
