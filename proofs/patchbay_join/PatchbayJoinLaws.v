(** Patchbay Join barrier laws: arrival accumulation by slot upsert and
    the completion predicate that releases a barrier, with mechanized
    proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to
    [lib/patchbay_join_laws/patchbay_join_laws.{ml,mli}].

    The wake decision table is proved by the separate [patchbay_wake]
    suite; this suite covers only the stateful Join barrier that suite
    does not mention.

    Outside the Rocq proof boundary (in
    [lib/patchbay/patchbay_engine.ml]):
    - Slot identity beyond equality (slots are strings there, natural
      numbers here), the envelopes carried per slot, barrier keying by
      patch, utility and subject, combined-reference deduplication,
      [Barrier_released] envelope construction and routing, and all
      state persistence. The extracted decisions are fed booleans the
      adapter computes from those lists. *)

From Coq Require Import List Bool Arith Lia.
Import ListNotations.

(** Arrival accumulation: a fresh arrival for a slot replaces any earlier
    arrival for that slot and moves to the end, exactly like the engine's
    filter-then-append upsert. Slot identities are natural numbers; the
    adapter threads the boolean facts below. *)
Definition upsert (slot : nat) (arrivals : list nat) : list nat :=
  filter (fun s => negb (Nat.eqb s slot)) arrivals ++ [ slot ].

(** The completion predicate: the required slot list is nonempty and
    every required slot has arrived. *)
Definition complete (required arrivals : list nat) : bool :=
  negb (List.length required =? 0) &&
  forallb (fun r => existsb (Nat.eqb r) arrivals) required.

Fixpoint count_occ (slot : nat) (arrivals : list nat) : nat :=
  match arrivals with
  | [] => 0
  | s :: rest => (if Nat.eqb s slot then 1 else 0) + count_occ slot rest
  end.

Lemma count_occ_app :
  forall slot left right,
    count_occ slot (left ++ right) = count_occ slot left + count_occ slot right.
Proof.
  intros slot left; induction left as [| x rest IH]; intros right; simpl.
  - lia.
  - rewrite IH; lia.
Qed.

Lemma count_occ_filter_absent :
  forall slot arrivals,
    count_occ slot (filter (fun s => negb (Nat.eqb s slot)) arrivals) = 0.
Proof.
  intros slot arrivals; induction arrivals as [| x rest IH].
  - reflexivity.
  - destruct (Nat.eqb x slot) eqn:E.
    + assert (Hdrop : filter (fun s : nat => negb (s =? slot)) (x :: rest)
                      = filter (fun s : nat => negb (s =? slot)) rest).
      { simpl; rewrite E; reflexivity. }
      rewrite Hdrop; exact IH.
    + assert (Hkeep : filter (fun s : nat => negb (s =? slot)) (x :: rest)
                      = x :: filter (fun s : nat => negb (s =? slot)) rest).
      { simpl; rewrite E; reflexivity. }
      rewrite Hkeep; simpl; rewrite E; simpl; exact IH.
Qed.

Theorem upsert_present :
  forall slot arrivals, In slot (upsert slot arrivals).
Proof.
  intros slot arrivals; unfold upsert; apply in_or_app; right; simpl; auto.
Qed.

Theorem upsert_count_once :
  forall slot arrivals, count_occ slot (upsert slot arrivals) = 1.
Proof.
  intros slot arrivals; unfold upsert.
  rewrite count_occ_app, count_occ_filter_absent.
  simpl; rewrite Nat.eqb_refl; lia.
Qed.

Theorem upsert_keeps_others :
  forall slot other arrivals,
    other <> slot -> (In other (upsert slot arrivals) <-> In other arrivals).
Proof.
  intros slot other arrivals Hne; unfold upsert; rewrite in_app_iff.
  split.
  - intros [Hin | Hin].
    + apply filter_In in Hin as [Hin _]; exact Hin.
    + simpl in Hin; destruct Hin as [Heq | [] ]; congruence.
  - intros Hin; left; apply filter_In; split; auto.
    apply negb_true_iff, Nat.eqb_neq; auto.
Qed.

Lemma filter_all_kept :
  forall slot arrivals,
    ~ In slot arrivals ->
    filter (fun s => negb (Nat.eqb s slot)) arrivals = arrivals.
Proof.
  intros slot arrivals; induction arrivals as [| x rest IH]; intros Hnotin;
    simpl.
  - reflexivity.
  - assert (Hx : x <> slot).
    { intros Heq; subst x; apply Hnotin; left; reflexivity. }
    assert (Hrest : ~ In slot rest).
    { intros Hin; apply Hnotin; right; exact Hin. }
    rewrite IH by exact Hrest.
    destruct (Nat.eqb x slot) eqn:E.
    + apply Nat.eqb_eq in E; congruence.
    + reflexivity.
Qed.

Theorem upsert_absent_length :
  forall slot arrivals,
    ~ In slot arrivals -> length (upsert slot arrivals) = S (length arrivals).
Proof.
  intros slot arrivals Hnotin; unfold upsert.
  rewrite filter_all_kept by exact Hnotin.
  rewrite length_app; simpl; lia.
Qed.

Theorem complete_true_iff :
  forall required arrivals,
    complete required arrivals = true <->
    required <> [] /\ (forall r, In r required -> In r arrivals).
Proof.
  intros required arrivals; unfold complete.
  rewrite andb_true_iff, negb_true_iff, Nat.eqb_neq, forallb_forall.
  split.
  - intros [Hlen Hall]; split.
    + destruct required; simpl in *; congruence.
    + intros r Hin; specialize (Hall r Hin).
      apply existsb_exists in Hall as [x [Hinarr Heq]].
      apply Nat.eqb_eq in Heq; subst x; exact Hinarr.
  - intros [Hne Hall]; split.
    + destruct required.
      * exfalso; apply Hne; reflexivity.
      * simpl; intros Heq; discriminate Heq.
    + intros r Hin; apply existsb_exists; exists r; split; auto.
      apply Nat.eqb_refl.
Qed.

Theorem complete_nil_false :
  forall arrivals, complete [] arrivals = false.
Proof.
  intros arrivals; reflexivity.
Qed.

Theorem complete_mono :
  forall required left right,
    (forall r, In r left -> In r right) ->
    complete required left = true -> complete required right = true.
Proof.
  intros required left right Hsub Hcomp.
  apply complete_true_iff in Hcomp as [Hne Hall].
  apply complete_true_iff; split; auto.
Qed.

(** Extracted decisions. The engine adapter computes the two booleans for
    [join_decide] (required slots nonempty, every required slot present)
    and the one boolean for [upsert_decide] (slot already arrived). *)
Inductive join_decision :=
| JD_Release
| JD_Accumulate.

Definition all_join_decisions : list join_decision :=
  [ JD_Release; JD_Accumulate ].

Definition join_decide (required_nonempty all_present : bool) : join_decision :=
  if required_nonempty && all_present then JD_Release else JD_Accumulate.

Inductive upsert_decision :=
| UD_Replace
| UD_Append.

Definition all_upsert_decisions : list upsert_decision :=
  [ UD_Replace; UD_Append ].

Definition upsert_decide (slot_present : bool) : upsert_decision :=
  if slot_present then UD_Replace else UD_Append.

Theorem join_decide_release_iff :
  forall required_nonempty all_present,
    join_decide required_nonempty all_present = JD_Release <->
    required_nonempty = true /\ all_present = true.
Proof.
  intros a b; unfold join_decide.
  split.
  - intros H; destruct (a && b) eqn:E.
    + apply andb_true_iff in E; exact E.
    + congruence.
  - intros [Ea Eb]; rewrite Ea, Eb; reflexivity.
Qed.

Theorem join_decide_matches_complete :
  forall required arrivals,
    join_decide (negb (List.length required =? 0))
      (forallb (fun r => existsb (Nat.eqb r) arrivals) required) = JD_Release <->
    complete required arrivals = true.
Proof.
  intros required arrivals; unfold complete, join_decide.
  destruct (negb (List.length required =? 0) &&
            forallb (fun r => existsb (Nat.eqb r) arrivals) required);
    split; intros H; try congruence; exact H.
Qed.

Theorem upsert_decide_append_iff_absent :
  forall slot arrivals,
    upsert_decide (existsb (Nat.eqb slot) arrivals) = UD_Append <->
    ~ In slot arrivals.
Proof.
  intros slot arrivals; unfold upsert_decide.
  split.
  - intros H; destruct (existsb (Nat.eqb slot) arrivals) eqn:E.
    + congruence.
    + intros Hin.
      assert (Etrue : existsb (Nat.eqb slot) arrivals = true).
      { apply existsb_exists; exists slot; split; auto; apply Nat.eqb_refl. }
      congruence.
  - intros Hnotin; destruct (existsb (Nat.eqb slot) arrivals) eqn:E.
    + apply existsb_exists in E as [x [Hin Heq]].
      apply Nat.eqb_eq in Heq; subst x; congruence.
    + reflexivity.
Qed.

Theorem join_enumerations_complete_and_nodup :
  (forall d, In d all_join_decisions) /\
  (forall d, In d all_upsert_decisions) /\
  NoDup all_join_decisions /\
  NoDup all_upsert_decisions.
Proof.
  split; [| split; [| split]].
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
Qed.
