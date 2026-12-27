(** What a judge is shown of the calls that ended before the one it judges.

    A question has room for so much. The judge is shown the newest calls, from
    the last one back, for as long as there is room, and is told how much was
    left out. The text that a call gave back is dropped as soon as newer calls
    have taken its room, so that a long turn does not hold every text it read.

    The OCaml side measures the calls and their texts, and writes the question
    ([lib/keeper/keeper_gate_causal_context.ml]). *)

From Stdlib Require Import List Arith Lia.
Import ListNotations.

Section Room.
Context {item room : Type}.

(** What an item leaves of the room. [None]: there is no room for it. *)
Variable spend : room -> item -> option room.

(** The items that are shown, and the rest. [items] begins with the newest. An
    item without room ends the walk, for the items behind it are older. *)
Fixpoint newest_that_fit (r : room) (items : list item)
  : list item * list item :=
  match items with
  | [] => ([], [])
  | newest :: older =>
    match spend r newest with
    | Some after =>
      let (shown, rest) := newest_that_fit after older in
      (newest :: shown, rest)
    | None => ([], items)
    end
  end.

(** What is not shown is in the rest, so the judge can be told how much it is.
    And nothing in the rest is newer than something that is shown. *)
Theorem what_is_not_shown_is_counted : forall items r,
  fst (newest_that_fit r items) ++ snd (newest_that_fit r items) = items.
Proof.
  induction items as [| newest older IH]; intros r; simpl; [reflexivity |].
  destruct (spend r newest) as [after |]; [| reflexivity].
  generalize (IH after).
  destruct (newest_that_fit after older) as [shown rest]. simpl.
  intros whole. now rewrite whole.
Qed.

(** The walk ends before the last item only where there is no room. *)
Theorem room_is_not_left_unused : forall items r shown next rest,
  newest_that_fit r items = (shown, next :: rest) ->
  exists what_is_left, spend what_is_left next = None.
Proof.
  induction items as [| newest older IH]; intros r shown next rest; simpl;
    [discriminate |].
  destruct (spend r newest) as [after |] eqn:fits.
  - destruct (newest_that_fit after older) as [shown' rest'] eqn:behind.
    intros walk. injection walk as _ same. subst rest'.
    exact (IH after shown' next rest behind).
  - intros walk. injection walk as _ same _. subst next.
    exists r. exact fits.
Qed.

Section Bound.
Variable free : room -> nat.
Variable cost : item -> nat.
Hypothesis an_item_takes_its_cost : forall r x after,
  spend r x = Some after -> cost x + free after <= free r.

Fixpoint taken (items : list item) : nat :=
  match items with
  | [] => 0
  | x :: others => cost x + taken others
  end.

Theorem what_is_shown_has_room : forall items r,
  taken (fst (newest_that_fit r items)) <= free r.
Proof.
  induction items as [| newest older IH]; intros r; simpl;
    [apply Nat.le_0_l |].
  destruct (spend r newest) as [after |] eqn:fits; [| apply Nat.le_0_l].
  generalize (IH after).
  destruct (newest_that_fit after older) as [shown rest]. simpl.
  intros behind. pose proof (an_item_takes_its_cost r newest after fits). lia.
Qed.
End Bound.

(** [drop] forgets the text of a call and keeps its length. *)
Variable drop : item -> item.

Definition held (r : room) (items : list item) : list item :=
  let (shown, rest) := newest_that_fit r items in shown ++ map drop rest.

(** The calls of a turn once each of them was recorded. A new call goes in
    front, and the texts that have lost their room are dropped at once. *)
Fixpoint recorded (r : room) (items : list item) : list item :=
  match items with
  | [] => []
  | newest :: older => held r (newest :: recorded r older)
  end.

Section Early.
Variable within : room -> room -> Prop.
Hypothesis dropped_once : forall x, drop (drop x) = drop x.
Hypothesis dropped_is_not_shown : forall r x, spend r (drop x) = None.
Hypothesis more_room_fits_it_too : forall small large x after,
  within small large -> spend small x = Some after ->
  exists after', spend large x = Some after' /\ within after after'.
Hypothesis an_item_makes_no_room : forall r x after,
  spend r x = Some after -> within after r.

Lemma held_unfolds : forall r newest older,
  held r (newest :: older) =
  match spend r newest with
  | Some after => newest :: held after older
  | None => drop newest :: map drop older
  end.
Proof.
  intros r newest older. unfold held. simpl.
  destruct (spend r newest) as [after |]; [| reflexivity].
  destruct (newest_that_fit after older) as [shown rest]. reflexivity.
Qed.

Lemma dropping_twice : forall items,
  map drop (map drop items) = map drop items.
Proof.
  intros items. rewrite map_map. apply map_ext. exact dropped_once.
Qed.

Lemma dropping_what_is_held : forall items r,
  map drop (held r items) = map drop items.
Proof.
  induction items as [| newest older IH]; intros r; [reflexivity |].
  rewrite held_unfolds. destruct (spend r newest) as [after |]; cbn [map].
  - rewrite IH. reflexivity.
  - rewrite dropped_once, dropping_twice. reflexivity.
Qed.

Lemma less_room_sees_the_same : forall items small large,
  within small large -> held small (held large items) = held small items.
Proof.
  induction items as [| newest older IH]; intros small large less;
    [reflexivity |].
  rewrite (held_unfolds large newest older).
  destruct (spend large newest) as [large' |] eqn:fits'.
  - rewrite (held_unfolds small newest (held large' older)).
    rewrite (held_unfolds small newest older).
    destruct (spend small newest) as [small' |] eqn:fits.
    + destruct (more_room_fits_it_too small large newest small' less fits)
        as [other [found less']].
      rewrite fits' in found. injection found as equal. subst other.
      rewrite (IH small' large' less'). reflexivity.
    + rewrite dropping_what_is_held. reflexivity.
  - rewrite (held_unfolds small (drop newest) (map drop older)).
    rewrite (held_unfolds small newest older).
    rewrite dropped_is_not_shown. cbv iota.
    destruct (spend small newest) as [small' |] eqn:fits.
    + destruct (more_room_fits_it_too small large newest small' less fits)
        as [other [found _]].
      rewrite fits' in found. discriminate found.
    + rewrite dropped_once, dropping_twice. reflexivity.
Qed.

(** Texts are dropped while the turn goes on. A question shows what it would
    show if every text had been kept until then. *)
Theorem dropping_early_changes_no_question : forall items r,
  recorded r items = held r items.
Proof.
  induction items as [| newest older IH]; intros r; [reflexivity |].
  cbn [recorded]. rewrite IH.
  rewrite (held_unfolds r newest (held r older)).
  rewrite (held_unfolds r newest older).
  destruct (spend r newest) as [after |] eqn:fits.
  - f_equal. apply less_room_sees_the_same.
    exact (an_item_makes_no_room r newest after fits).
  - rewrite dropping_what_is_held. reflexivity.
Qed.
End Early.
End Room.

(** How the host measures a text: by its bytes, and by no more of them than
    the [most] it shows of one text. *)
Inductive text :=
  | Whole (bytes : nat)
  | Dropped (bytes : nat).

Definition without_the_words (x : text) : text :=
  match x with
  | Whole bytes => Dropped bytes
  | Dropped bytes => Dropped bytes
  end.

Definition room_for (most r : nat) (x : text) : option nat :=
  match x with
  | Whole bytes =>
    if Nat.min bytes most <=? r then Some (r - Nat.min bytes most) else None
  | Dropped _ => None
  end.

(** The measure has what the theorem above asks for. *)
Theorem texts_may_be_dropped_early : forall most items r,
  recorded (room_for most) without_the_words r items =
  held (room_for most) without_the_words r items.
Proof.
  intros most items r.
  apply (dropping_early_changes_no_question
           (room_for most) without_the_words le).
  - intros [bytes | bytes]; reflexivity.
  - intros r' [bytes | bytes]; reflexivity.
  - intros small large [bytes | bytes] after less; simpl; [| discriminate].
    destruct (Nat.min bytes most <=? small) eqn:fits; [| discriminate].
    intros same. injection same as equal. subst after.
    apply Nat.leb_le in fits.
    assert (enough : (Nat.min bytes most <=? large) = true)
      by (apply Nat.leb_le; lia).
    rewrite enough. exists (large - Nat.min bytes most).
    split; [reflexivity | lia].
  - intros r' [bytes | bytes] after; simpl; [| discriminate].
    destruct (Nat.min bytes most <=? r'); [| discriminate].
    intros same. injection same as equal. lia.
Qed.

(** A walk that steps over an item without room and goes on. *)
Fixpoint bug_every_item_that_fits (r : nat) (items : list nat) : list nat :=
  match items with
  | [] => []
  | newest :: older =>
    if newest <=? r
    then newest :: bug_every_item_that_fits (r - newest) older
    else bug_every_item_that_fits r older
  end.

(** It shows an older call and hides the newer one, which the judged call may
    follow from. *)
Theorem bug_stepping_over_hides_a_newer_call :
  exists r newer older,
    bug_every_item_that_fits r [newer; older] = [older] /\ newer <> older.
Proof. exists 2, 5, 1. split; [reflexivity | discriminate]. Qed.
