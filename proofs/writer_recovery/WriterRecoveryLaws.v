(** One Keeper's Memory journal, including the interval between the
    durable append and publication of its snapshot. A snapshot identity
    is the revision decoded from its bytes and the digest of those bytes. *)
From Coq Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Definition image (D : Type) := (nat * D)%type.
Definition matches {D} (same : D -> D -> bool) (left right : image D) :=
  Nat.eqb (fst left) (fst right) && same (snd left) (snd right).

Inductive resolution := Reuse | Replay | Conflict | Invalid_revision.

(** A Started has no basis. A rewrite can advance one revision from
    the observed basis. Compare against the predecessor of the named
    revision to avoid computing the successor of a native maximum. *)
Definition recover {D} (same : D -> D -> bool)
    (basis : option D) (named observed : image D) :=
  if same (snd named) (snd observed)
  then if Nat.eqb (fst named) (fst observed) then Reuse else Invalid_revision
  else match basis, fst named with
  | Some prior, S previous =>
    if same prior (snd observed) && Nat.eqb previous (fst observed)
    then Replay else Conflict
  | _, _ => Conflict
  end.

Section Recovery.
Context {D : Type} (same : D -> D -> bool)
  (equal : forall a b, same a b = true <-> a = b).

Theorem matches_iff (a b : image D) : matches same a b = true <-> a = b.
Proof. destruct a,b. unfold matches. cbn. rewrite andb_true_iff,Nat.eqb_eq,equal.
  split; [intros [-> ->]|intros E; inversion E]; auto.
Qed.

Lemma different a b : same a b = false <-> a <> b.
Proof. rewrite <- equal. destruct (same a b); intuition discriminate. Qed.

Theorem current_iff basis named observed :
  recover same basis named observed = Reuse <-> named = observed.
Proof.
  destruct named as [n a],observed as [p b]. unfold recover; cbn.
  destruct (same a b) eqn:E.
  - apply equal in E. subst. destruct (Nat.eqb n p) eqn:F.
    + apply Nat.eqb_eq in F. subst. tauto.
    + apply Nat.eqb_neq in F. intuition congruence.
  - apply different in E. destruct basis,n; try intuition congruence.
    destruct (_ && _); intuition congruence.
Qed.

Theorem replay_iff basis n after p before :
  recover same basis (n,after) (p,before) = Replay <->
  after <> before /\ basis = Some before /\ n = S p.
Proof.
  unfold recover; cbn. destruct (same after before) eqn:E.
  - apply equal in E. destruct (Nat.eqb n p); intuition congruence.
  - apply different in E. destruct basis as [prior|], n as [|k]; try intuition congruence.
    destruct (_ && _) eqn:F.
    + rewrite andb_true_iff,equal,Nat.eqb_eq in F. intuition congruence.
    + split; [discriminate|]. intros [_ [B N]]. inversion B; inversion N; subst.
      rewrite (proj2 (equal _ _) eq_refl), Nat.eqb_refl in F. discriminate.
Qed.

Theorem revision_disagrees basis n p digest :
  n <> p -> recover same basis (n,digest) (p,digest) = Invalid_revision.
Proof.
  intros N. apply Nat.eqb_neq in N. unfold recover; cbn.
  now rewrite (proj2 (equal _ _) eq_refl), N.
Qed.

Theorem started_never_replays named observed :
  recover same None named observed <> Replay.
Proof.
  destruct named,observed. rewrite replay_iff. intuition congruence.
Qed.

(** Reconstruction and I/O are inputs. Refusing a replay, or being
    unable to publish it, never releases a store. *)
Definition open_image basis named observed (rebuild : option (image D)) (saved : bool) :=
  match recover same basis named observed with
  | Reuse => Some observed
  | Replay =>
    match rebuild with
    | Some made => if matches same named made && saved then Some made else None
    | None => None
    end
  | Invalid_revision | Conflict => None
  end.

Theorem ready_exact basis named observed made saved actual :
  open_image basis named observed made saved = Some actual ->
  actual = named.
Proof.
  unfold open_image. destruct (recover _ _ _ _) eqn:R; try discriminate.
  - apply current_iff in R. congruence.
  - destruct made as [rebuilt|]; [|discriminate].
    destruct (_ && _) eqn:E; [|discriminate].
    apply andb_true_iff in E as [M _]. apply matches_iff in M. congruence.
Qed.

Theorem recovery_idempotent basis named observed made saved actual other success :
  open_image basis named observed made saved = Some actual ->
  open_image basis named actual other success = Some actual.
Proof.
  intro E. apply ready_exact in E. unfold open_image.
  now rewrite (proj2 (current_iff _ _ _) (eq_sym E)).
Qed.

Theorem publication_required basis named observed made saved :
  recover same basis named observed = Replay ->
  (open_image basis named observed made saved = Some named <->
   made = Some named /\ saved = true).
Proof.
  intro R. unfold open_image. rewrite R. destruct made as [rebuilt|]; [|intuition congruence].
  destruct (_ && _) eqn:E.
  - rewrite andb_true_iff, matches_iff in E. intuition congruence.
  - split; [discriminate|]. intros [M S]. inversion M; subst.
    rewrite (proj2 (matches_iff _ _) eq_refl) in E. discriminate.
Qed.
End Recovery.

Theorem boot_table :
  recover Nat.eqb None (7,90) (7,90) = Reuse /\
  recover Nat.eqb None (7,90) (6,90) = Invalid_revision /\
  recover Nat.eqb None (7,90) (6,80) = Conflict /\
  recover Nat.eqb (Some 80) (7,90) (6,80) = Replay /\
  recover Nat.eqb (Some 80) (7,90) (5,80) = Conflict /\
  recover Nat.eqb (Some 80) (7,90) (6,81) = Conflict /\
  open_image Nat.eqb (Some 80) (7,90) (6,80) (Some (7,91)) true = None /\
  open_image Nat.eqb (Some 80) (7,90) (6,80) (Some (7,90)) false = None.
Proof. repeat split. Qed.
