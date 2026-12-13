(** A receipt may publish counts only for the whole ordered registry.
    The caller validates JSON, the clock, and natural-number inputs.
    A successful source comparison returns the bytes read from the
    publication path again after hashing and checking the inventory. *)

From Coq Require Import List Bool Arith.
Import ListNotations.

Record descriptor (Text : Type) := {
  suite_name : Text;
  logical_name : Text;
  proof_path : Text;
  extraction_path : Text;
  listed : nat
}.

Inductive observation (Text : Type) :=
| Source_unreadable | Inventory_drift | Digest_drift
| Compared (published : option Text).

Inductive failure := Bad_report | Different_inventory | Unreadable | Different_inputs.
Inductive verdict (Suite : Type) :=
| Reject (reason : failure)
| Accept (counts : list (Suite * nat)).

Arguments listed {_} _.
Arguments Reject {_} _.
Arguments Accept {_} _.
Arguments Source_unreadable {_}.
Arguments Inventory_drift {_}.
Arguments Digest_drift {_}.
Arguments Compared {_} _.

Section Admission.
Context {Text Suite : Type} (same : Text -> Text -> bool)
        (describe : Suite -> descriptor Text) (limit : nat).
Hypothesis equality : forall x y, same x y = true <-> x = y.

Definition agrees (x y : descriptor Text) :=
  same (suite_name _ x) (suite_name _ y) &&
  same (logical_name _ x) (logical_name _ y) &&
  same (proof_path _ x) (proof_path _ y) &&
  same (extraction_path _ x) (extraction_path _ y) &&
  (listed x =? listed y).

Lemma agrees_iff x y : agrees x y = true <-> x = y.
Proof.
  destruct x, y. unfold agrees. simpl.
  rewrite !andb_true_iff, !equality, Nat.eqb_eq.
  split; [intros [[[[-> ->] ->] ->] ->] | intro H; inversion H]; auto.
Qed.

Definition row := (descriptor Text * nat)%type.

Definition valid (item : row) :=
  (0 <? listed (fst item)) && (listed (fst item) <=? snd item)
    && (snd item <=? limit).

Definition matches (s : Suite) (item : row) :=
  describe s = fst item /\ 0 < listed (fst item) /\
  listed (fst item) <= snd item /\ snd item <= limit.

Lemma matches_iff s item :
  valid item = true /\ agrees (describe s) (fst item) = true <-> matches s item.
Proof.
  unfold valid, matches.
  rewrite !andb_true_iff, Nat.ltb_lt, !Nat.leb_le, agrees_iff. tauto.
Qed.

Fixpoint align (suites : list Suite) (rows : list row) acc :=
  match suites, rows with
  | [], [] => Accept (rev acc)
  | s :: more, item :: rest =>
    if valid item then
      if agrees (describe s) (fst item)
      then align more rest ((s, snd item) :: acc)
      else Reject Different_inventory
    else Reject Bad_report
  | _, _ => Reject Different_inventory
  end.

Lemma cons_iff s item more rest :
  Forall2 matches (s :: more) (item :: rest) <->
  matches s item /\ Forall2 matches more rest.
Proof.
  split; [intro H; inversion H; auto | intros [H T]; constructor; assumption].
Qed.

Lemma align_iff suites rows acc counts :
  align suites rows acc = Accept counts <->
  Forall2 matches suites rows /\
  counts = rev acc ++ combine suites (map snd rows).
Proof.
  revert rows acc.
  induction suites as [|s more IH]; intros [|item rest] acc; cbn [align combine map].
  - rewrite app_nil_r. split.
    + intro H. inversion H; auto.
    + intros [_ ->]; reflexivity.
  - split; [discriminate | intros [H _]; inversion H].
  - split; [discriminate | intros [H _]; inversion H].
  - rewrite cons_iff, <- matches_iff.
    destruct (valid item), (agrees (describe s) (fst item)).
    + rewrite IH. cbn [rev]. rewrite <- app_assoc. simpl. tauto.
    + split; [discriminate | intros [[[_ H] _] _]; discriminate].
    + split; [discriminate | intros [[[H _] _] _]; discriminate].
    + split; [discriminate | intros [[[H _] _] _]; discriminate].
Qed.

Definition settle (original : Text) counts (observed : observation Text) : verdict Suite :=
  match observed with
  | Source_unreadable => Reject Unreadable
  | Inventory_drift => Reject Different_inventory
  | Digest_drift => Reject Different_inputs
  | Compared None => Reject Bad_report
  | Compared (Some current) =>
    if same original current then Accept counts else Reject Bad_report
  end.

Lemma settle_iff original before observed after :
  settle original before observed = Accept after <->
  observed = Compared (Some original) /\ after = before.
Proof.
  destruct observed as [| | |[current|]]; simpl;
    try solve [split; [discriminate | intros [H _]; discriminate]].
  destruct (same original current) eqn:E.
  - apply equality in E. subst current.
    split; [intro H; inversion H; auto | intros [_ ->]; reflexivity].
  - split; [discriminate|]. intros [H _]. inversion H; subst.
    rewrite (proj2 (equality _ _) eq_refl) in E. discriminate.
Qed.

(** The callback performs I/O only once and only after the cheap checks.
    The theorems concern the observations, not atomicity across files. *)
Definition review (suites : list Suite) rows original
    (compare_inputs : unit -> observation Text) : verdict Suite :=
  match suites with
  | [] => Reject Different_inventory
  | _ :: _ =>
    match align suites rows [] with
    | Reject reason => Reject reason
    | Accept counts => settle original counts (compare_inputs tt)
    end
  end.

Theorem review_iff suites rows original compare_inputs counts :
  review suites rows original compare_inputs = Accept counts <->
  suites <> [] /\ Forall2 matches suites rows /\
  counts = combine suites (map snd rows) /\
  compare_inputs tt = Compared (Some original).
Proof.
  unfold review. destruct suites as [|s more].
  - split; [discriminate | tauto].
  - destruct (align (s :: more) rows []) as [reason|before] eqn:A.
    + split; [discriminate|]. intros [_ [M [E _]]].
      assert (B : align (s :: more) rows [] = Accept counts).
      { apply align_iff; auto. }
      congruence.
    + apply align_iff in A. cbn [rev app] in A.
      destruct A as [M ->]. rewrite settle_iff.
      assert (s :: more <> []) by discriminate. tauto.
Qed.

Theorem exact_projection suites rows original compare_inputs counts :
  review suites rows original compare_inputs = Accept counts ->
  map fst counts = suites /\ map snd counts = map snd rows.
Proof.
  rewrite review_iff. intros [_ [H [-> _]]].
  clear original compare_inputs.
  induction H as [|s item more rest _ _ IH]; simpl.
  - auto.
  - destruct IH as [A B]. rewrite A, B. auto.
Qed.

Theorem no_mixed_report suites rows original compare_inputs current :
  compare_inputs tt = Compared (Some current) -> original <> current ->
  forall counts, review suites rows original compare_inputs <> Accept counts.
Proof.
  intros H N counts A. apply review_iff in A.
  destruct A as [_ [_ [_ E]]]. congruence.
Qed.

Theorem reject_misalignment suites rows original compare_inputs :
  ~ Forall2 matches suites rows ->
  exists reason, review suites rows original compare_inputs = Reject reason.
Proof.
  intros N. destruct (review suites rows original compare_inputs) eqn:R.
  - eauto.
  - apply review_iff in R. tauto.
Qed.

End Admission.
