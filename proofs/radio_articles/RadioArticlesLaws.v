(** A quotation never overstates how much of the original fits.
    All positions are counts of Unicode scalar values. *)

From Stdlib Require Import Bool Arith Lia.

Definition prefer (first next : nat) := first <? next.

Theorem earlier_language_wins_ties :
  forall n, prefer n n = false.
Proof. exact Nat.ltb_irrefl. Qed.

Inductive excerpt :=
| Whole
| Sentence (stop : nat)
| Ellipsis (stop : nat).

Definition inside (ending limit : nat) :=
  (0 <? ending) && (ending <=? limit).

Definition quote (size limit stop word : nat) :=
  if size <=? limit then Whole
  else if inside stop limit then Sentence stop
  else let room := limit - 1 in
       Ellipsis (if inside word room then word else room).

Theorem whole_means_unabridged :
  forall size limit stop word,
    quote size limit stop word = Whole <-> size <= limit.
Proof.
  intros size limit stop word. unfold quote.
  destruct (size <=? limit) eqn:Fit.
  - apply Nat.leb_le in Fit. split; [now intros|intros; reflexivity].
  - apply Nat.leb_gt in Fit. destruct (inside stop limit);
      split; [discriminate|lia|discriminate|lia].
Qed.

Theorem complete_sentence_precedes_ellipsis :
  forall size limit stop word, limit < size -> 0 < stop <= limit ->
    quote size limit stop word = Sentence stop.
Proof.
  intros size limit stop word Over [Start End].
  unfold quote, inside. apply Nat.leb_gt in Over.
  apply Nat.ltb_lt in Start. apply Nat.leb_le in End.
  rewrite Over, Start, End. reflexivity.
Qed.

Theorem the_ellipsis_fits_too :
  forall size limit stop word n, 0 < limit ->
    quote size limit stop word = Ellipsis n ->
    n + 1 <= limit.
Proof.
  intros size limit stop word n Positive Cut. unfold quote in Cut.
  destruct (size <=? limit); [discriminate|].
  destruct (inside stop limit); [discriminate|].
  destruct (inside word (limit - 1)) eqn:Fit; injection Cut as E.
  - unfold inside in Fit. apply andb_true_iff in Fit as [_ Bound].
    apply Nat.leb_le in Bound. lia.
  - lia.
Qed.

Definition include_section (room size : nat) :=
  if size <=? room then Some (room - size) else None.

Theorem included_sections_spend_exactly_their_length :
  forall room size left, include_section room size = Some left ->
    size + left = room.
Proof.
  intros room size left H. unfold include_section in H.
  destruct (size <=? room) eqn:Fit; [|discriminate].
  apply Nat.leb_le in Fit. injection H as E. lia.
Qed.

Theorem only_omitted_sections_exceed_the_space_left :
  forall room size, include_section room size = None <-> room < size.
Proof.
  intros room size. unfold include_section.
  destruct (size <=? room) eqn:Fit.
  - apply Nat.leb_le in Fit. split; [discriminate|lia].
  - apply Nat.leb_gt in Fit. split; [now intros|intros; reflexivity].
Qed.

Definition picture (free artist licence : bool) := free && artist && licence.

Theorem a_picture_requires_permission_and_credit :
  forall free artist licence, picture free artist licence = true <->
    free = true /\ artist = true /\ licence = true.
Proof. intros [] [] []; simpl; intuition discriminate. Qed.
