(** Callback admission in [Librarian_machine.verified] and [ended].
    The held ticket is checked before the callback is inspected.
    Counts below have passed the adapter's signed input checks. *)
From Stdlib Require Import Arith List Bool Lia.
From MascWriterQuestion Require WriterQuestionLaws.
From MascLibrarianBottom Require LibrarianBottomLaws.
Import ListNotations.
Set Implicit Arguments.
Module B := LibrarianBottomLaws.
Module E := WriterQuestionLaws.Envelope.
Module F := WriterQuestionLaws.Refusal.

Module Callback.
Section Result.
Context {Ticket Question Slot : Type}.
Variable same : Ticket -> Ticket -> bool.
Hypothesis ticket_eq : forall a b, same a b = true <-> a = b.
Variable question : Question -> Question -> bool.
Hypothesis question_eq : forall a b, question a b = true <-> a = b.
Variable slot : Slot -> Slot -> bool.
Hypothesis slot_eq : forall a b, slot a b = true <-> a = b.
Variable issued : list Slot.

Definition answer held returned sent reported shown units items asked echoed who :=
  E.route same held returned (fun _ =>
    E.verified question slot issued
      (if B.fits sent reported shown units items then E.Answer asked echoed who
       else E.Invalid)).

Theorem answer_iff held returned sent reported shown units items asked echoed who :
  answer held returned sent reported shown units items asked echoed who = E.Deliver <->
  held = returned /\ B.fits sent reported shown units items = true /\
  asked = echoed /\ In who issued.
Proof.
  unfold answer. rewrite (E.delivered same ticket_eq).
  destruct (B.fits _ _ _ _ _).
  - rewrite (E.exact_answer question question_eq slot slot_eq). tauto.
  - cbn. intuition discriminate.
Qed.

Theorem solo_answer held returned reported shown units items asked echoed who :
  answer held returned B.Item_alone reported shown units items asked echoed who = E.Deliver <->
  held = returned /\ reported = B.Item_alone /\ shown = B.Alone /\
  units = 1 /\ items = 1 /\ asked = echoed /\ In who issued.
Proof.
  rewrite answer_iff. split.
  - intros [H [A T]]. apply B.alone_shape in A. tauto.
  - intros [H [-> [-> [-> [-> T]]]]]. auto.
Qed.

Definition missing held returned sent reported units items whole :=
  E.route same held returned (fun _ =>
    E.verified question slot issued
      (if B.missing_offer F.missing sent reported units items whole
       then E.No_answer else E.Invalid)).

(** The physical item limit applies even when no item survives.
    A solo read uses the same one-unit window but cannot echo
    [Item_limit 1] in place of [Item_alone]. *)
Definition fits_empty sent units :=
  match sent with
  | B.Unbounded => True
  | B.Unit_limit n => units <= n
  | B.Item_limit _ | B.Item_alone => units = 1
  end.

Theorem missing_iff held returned sent reported units items whole :
  missing held returned sent reported units items whole = E.Deliver <->
  held = returned /\ sent = reported /\ 0 < units /\ items = 0 /\
  whole = true /\ fits_empty sent units.
Proof.
  unfold missing. rewrite (E.delivered same ticket_eq).
  assert (Pass : forall b : bool,
    E.verified question slot issued (if b then E.No_answer else E.Invalid) = true <->
    b = true) by (intros []; reflexivity).
  rewrite Pass. unfold B.missing_offer.
  rewrite F.missing_exact, B.echo_exact.
  destruct sent; cbn [B.within fits_empty]; try rewrite andb_true_iff;
    rewrite ?Nat.leb_le, ?Nat.eqb_eq; intuition lia.
Qed.

(** Question.make tests the content of all decoded units. The offered
    width counts declared nonempty spans only, so we keep it separate
    from the list length. On a made question the slot walk, not the
    missing-content branch, determines the callback. *)
Definition produced_missing {A} (has : A -> bool) rows
    held returned sent units items whole :=
  if F.empty_read has rows
  then Some (missing held returned sent sent units items whole)
  else None.

Theorem produced_iff {A} (has : A -> bool) rows held returned sent units items whole :
  produced_missing has rows held returned sent units items whole = Some E.Deliver <->
  Forall (fun x => has x = false) rows /\ held = returned /\ 0 < units /\
  items = 0 /\ whole = true /\ fits_empty sent units.
Proof.
  unfold produced_missing. rewrite <- F.empty_read_iff.
  destruct (F.empty_read has rows); [|intuition discriminate].
  assert (I : forall v, Some v = Some E.Deliver <-> v = E.Deliver)
    by (intros; split; congruence).
  rewrite I, missing_iff. tauto.
Qed.

Theorem later_item {A} (has : A -> bool) prefix x rest
    held returned sent units items whole :
  has x = true ->
  produced_missing has (prefix ++ x :: rest) held returned sent units items whole = None.
Proof.
  intro H. unfold produced_missing, F.empty_read.
  rewrite existsb_app. cbn [existsb]. now rewrite H, orb_true_r.
Qed.

Theorem late_before_width held returned sent reported units items whole :
  held <> returned ->
  missing held returned sent reported units items whole = E.Late.
Proof. unfold missing. now rewrite (E.ignore_old same ticket_eq). Qed.
End Result.

Theorem same_width_different_ask :
  let route := missing Nat.eqb Nat.eqb Nat.eqb [5] 7 7 B.Item_alone in
  route B.Item_alone 1 0 true = E.Deliver /\
  route (B.Item_limit 1) 1 0 true = E.Reject /\
  route B.Item_alone 1 0 false = E.Reject /\
  route B.Item_alone 2 0 true = E.Reject /\
  route B.Item_alone 1 1 true = E.Reject.
Proof. repeat split. Qed.

Theorem missing_head_is_not_empty :
  let ask := B.Unit_limit 2 in
  let missing_case rows :=
    produced_missing Nat.eqb Nat.eqb Nat.eqb [5] (fun x => x) rows 7 7 ask 2 0 true in
  missing_case [false;false] = Some E.Deliver /\
  missing_case [false;true] = None /\
  answer Nat.eqb Nat.eqb Nat.eqb [5] 7 7 ask ask B.With_memory 2 0 3 3 5 = E.Deliver /\
  missing Nat.eqb Nat.eqb Nat.eqb [5] 7 7 ask ask 2 0 true = E.Deliver.
Proof. repeat split. Qed.
End Callback.
