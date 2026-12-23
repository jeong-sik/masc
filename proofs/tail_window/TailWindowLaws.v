(** Where a request may start when its provider holds only so many bytes.

    A conversation is a list of atoms, oldest first. An atom is one user
    message, or one assistant message with the tool results that answer it.
    Each opens at a message number of the whole history and weighs some
    bytes. A cut leaves out the first atoms and keeps the rest.

    A cut lands on the grid when it can: on the first atom that opens at or
    after a multiple of [quantum] messages. A conversation that grows inside
    one step then keeps its cut, and the provider's prompt cache with it.

    A Keeper may read back only the end of its history. These laws say when
    the end alone gives the start the whole history gives. *)
From Stdlib Require Import List PeanoNat Lia.
Import ListNotations.

Record atom := { opens : nat; bytes : nat }.

(** A grid of no messages has no lines, so a step is at least one. *)
Definition step (quantum : nat) := Nat.max 1 quantum.

(** The last line at or before a message, and the first one after it. *)
Definition line_at_or_below (quantum message : nat) :=
  Init.Nat.div message (step quantum) * step quantum.

Definition line_after (quantum message : nat) :=
  S (Init.Nat.div message (step quantum)) * step quantum.

Definition line_at_or_after (quantum message : nat) :=
  match message with
  | 0 => 0
  | S before => line_after quantum before
  end.

(** Each atom with the bytes a request that starts there holds, and the bytes
    of them all. *)
Fixpoint weigh (atoms : list atom) : list (nat * nat) * nat :=
  match atoms with
  | [] => ([], 0)
  | a :: rest =>
    let (weighed, after) := weigh rest in
    let held := bytes a + after in
    ((opens a, held) :: weighed, held)
  end.

Fixpoint on_grid (quantum line room at_atom : nat) (weighed : list (nat * nat)) :=
  match weighed with
  | [] => None
  | (opened, held) :: rest =>
    if line <=? opened then
      if held <=? room then Some at_atom
      else on_grid quantum (line_after quantum opened) room (S at_atom) rest
    else on_grid quantum line room (S at_atom) rest
  end.

Fixpoint anywhere (room at_atom : nat) (weighed : list (nat * nat)) :=
  match weighed with
  | [] => at_atom
  | (_, held) :: rest =>
    if held <=? room then at_atom else anywhere room (S at_atom) rest
  end.

(** The atoms to leave out of a list whose first message is number [first]:
    up to the first cut that fits, on the grid, or anywhere when none on it
    does. It is the length of the list when not even the newest atom fits. *)
Definition cut (quantum first room : nat) (atoms : list atom) :=
  let (weighed, _) := weigh atoms in
  match on_grid quantum (line_at_or_after quantum first) room 0 weighed with
  | Some kept => kept
  | None => anywhere room 0 weighed
  end.

(** How far back a history is read when the earliest atom a request may start
    from opens at [message]: to a line of every grid in [quanta] before it. *)
Definition reach_back (quanta : list nat) (message : nat) :=
  fold_left (fun line quantum => Nat.min line (line_at_or_below quantum (pred message)))
    quanta (pred message).

Definition weight (atoms : list atom) := snd (weigh atoms).
Definition on_a_line (quantum line : nat) := exists n, line = n * step quantum.

(** * The grid *)

Lemma step_positive quantum : 0 < step quantum.
Proof. unfold step. lia. Qed.

Theorem line_at_or_below_is_a_line quantum message :
  on_a_line quantum (line_at_or_below quantum message)
  /\ line_at_or_below quantum message <= message.
Proof.
  split.
  - now exists (message / step quantum).
  - unfold line_at_or_below.
    pose proof (Nat.Div0.mul_div_le message (step quantum)). lia.
Qed.

Lemma line_after_is_after quantum message : message < line_after quantum message.
Proof.
  unfold line_after.
  pose proof (Nat.mul_succ_div_gt message (step quantum)) as above.
  pose proof (step_positive quantum). lia.
Qed.

(** No line lies between a message and the next line. *)
Lemma line_after_is_next quantum message line :
  on_a_line quantum line -> message < line -> line_after quantum message <= line.
Proof.
  intros [n ->] past. unfold line_after.
  pose proof (step_positive quantum).
  apply Nat.mul_le_mono_r, Nat.le_succ_l, Nat.Div0.div_lt_upper_bound. lia.
Qed.

Lemma line_after_on quantum message : on_a_line quantum (line_after quantum message).
Proof. now exists (S (message / step quantum)). Qed.

Lemma line_at_or_after_on quantum message :
  on_a_line quantum (line_at_or_after quantum message).
Proof. destruct message; [now exists 0 | apply line_after_on]. Qed.

Lemma line_at_or_after_reaches quantum message :
  message <= line_at_or_after quantum message.
Proof.
  destruct message; cbn [line_at_or_after]; [lia |].
  pose proof (line_after_is_after quantum message). lia.
Qed.

Lemma line_at_or_after_is_next quantum message line :
  on_a_line quantum line -> message <= line -> line_at_or_after quantum message <= line.
Proof.
  destruct message; cbn [line_at_or_after]; intros; [lia |].
  apply line_after_is_next; [assumption | lia].
Qed.

(** * Weights *)

Lemma weigh_cons a rest :
  weigh (a :: rest)
  = ((opens a, bytes a + weight rest) :: fst (weigh rest), bytes a + weight rest).
Proof. unfold weight. cbn [weigh]. now destruct (weigh rest). Qed.

Lemma cut_of_weighed quantum first room atoms :
  cut quantum first room atoms
  = match on_grid quantum (line_at_or_after quantum first) room 0 (fst (weigh atoms)) with
    | Some kept => kept
    | None => anywhere room 0 (fst (weigh atoms))
    end.
Proof. unfold cut. now destruct (weigh atoms). Qed.

Lemma weight_cons a rest : weight (a :: rest) = bytes a + weight rest.
Proof. unfold weight at 1. now rewrite weigh_cons. Qed.

Lemma weight_app older newer : weight (older ++ newer) = weight older + weight newer.
Proof.
  induction older as [|a older IH]; [reflexivity |].
  cbn [app]. rewrite !weight_cons, IH. lia.
Qed.

Lemma weighed_length atoms : length (fst (weigh atoms)) = length atoms.
Proof.
  induction atoms as [|a atoms IH]; [reflexivity |].
  rewrite weigh_cons. cbn [fst length]. now rewrite IH.
Qed.

(** What a request that leaves out the first [n] atoms holds. *)
Definition held_from (n : nat) (atoms : list atom) := weight (skipn n atoms).

Lemma anywhere_fits room atoms :
  forall at_atom,
  let kept := anywhere room at_atom (fst (weigh atoms)) in
  exists n, kept = at_atom + n /\ n <= length atoms
    /\ (n < length atoms -> held_from n atoms <= room)
    /\ (forall m, m < n -> room < held_from m atoms).
Proof.
  induction atoms as [|a atoms IH]; intros at_atom; cbn zeta.
  - exists 0. cbn. repeat split; lia.
  - rewrite weigh_cons. cbn [fst anywhere].
    destruct (Nat.leb_spec (bytes a + weight atoms) room) as [fits | over].
    + exists 0. unfold held_from. cbn [skipn length]. rewrite weight_cons.
      repeat split; lia.
    + destruct (IH (S at_atom)) as (n & -> & short & fits & earlier).
      exists (S n). cbn [length]. repeat split; try lia.
      * intros inside. apply fits. lia.
      * intros [|m] before; unfold held_from in *; cbn [skipn].
        -- rewrite weight_cons. lia.
        -- apply earlier. lia.
Qed.

Lemma on_grid_fits quantum room atoms :
  forall line at_atom kept,
  on_grid quantum line room at_atom (fst (weigh atoms)) = Some kept ->
  exists n, kept = at_atom + n /\ n < length atoms /\ held_from n atoms <= room.
Proof.
  induction atoms as [|a atoms IH]; intros line at_atom kept; [discriminate |].
  rewrite weigh_cons. cbn [fst on_grid].
  assert (later : forall line',
    on_grid quantum line' room (S at_atom) (fst (weigh atoms)) = Some kept ->
    exists n, kept = at_atom + n /\ n < length (a :: atoms)
      /\ held_from n (a :: atoms) <= room).
  { intros line' found. destruct (IH _ _ _ found) as (n & -> & short & fits).
    exists (S n). cbn [length]. unfold held_from in *. cbn [skipn]. repeat split; lia. }
  destruct (line <=? opens a); [| apply later].
  destruct (Nat.leb_spec (bytes a + weight atoms) room) as [fits | over]; [| apply later].
  intros [= <-]. exists 0. unfold held_from. cbn [skipn length]. rewrite weight_cons.
  repeat split; lia.
Qed.

(** What is kept fits, unless nothing is. *)
Theorem a_cut_fits quantum first room atoms :
  cut quantum first room atoms <= length atoms
  /\ (cut quantum first room atoms < length atoms ->
      held_from (cut quantum first room atoms) atoms <= room).
Proof.
  rewrite cut_of_weighed.
  destruct (on_grid _ _ _ _ _) as [kept |] eqn:G.
  - destruct (on_grid_fits _ _ _ _ _ _ G) as (n & -> & short & held). cbn [Nat.add].
    split; [lia | auto].
  - destruct (anywhere_fits room atoms 0) as (n & -> & short & held & _). cbn [Nat.add].
    split; [lia | auto].
Qed.

(** Nothing is kept only when no atom could have been. *)
Theorem nothing_is_kept_only_when_nothing_fits quantum first room atoms n :
  cut quantum first room atoms = length atoms -> n < length atoms ->
  room < held_from n atoms.
Proof.
  rewrite cut_of_weighed.
  destruct (on_grid _ _ _ _ _) as [kept |] eqn:G.
  - destruct (on_grid_fits _ _ _ _ _ _ G) as (m & -> & short & held). lia.
  - destruct (anywhere_fits room atoms 0) as (m & -> & short & held & earlier).
    cbn [Nat.add]. intros -> inside. now apply earlier.
Qed.

(** * The end of a history

    [older ++ newer] is the whole history, and [newer] is what was read of
    it, from message [first] on. *)

Definition splits_at (first : nat) (older newer : list atom) :=
  Forall (fun a => opens a < first) older
  /\ match newer with
     | [] => False
     | a :: _ => first <= opens a
     end.

(** An atom that does not fit brings every earlier line to the same next one. *)
Lemma earlier_lines_agree quantum first line room at_atom a rest :
  on_a_line quantum line -> line <= line_at_or_after quantum first -> first <= opens a ->
  room < bytes a + weight rest ->
  on_grid quantum line room at_atom (fst (weigh (a :: rest)))
  = on_grid quantum (line_at_or_after quantum first) room at_atom (fst (weigh (a :: rest))).
Proof.
  intros is_line earlier starts over. rewrite weigh_cons. cbn [fst on_grid].
  replace (bytes a + weight rest <=? room) with false
    by (symmetry; apply Nat.leb_gt; exact over).
  destruct (Nat.leb_spec (line_at_or_after quantum first) (opens a)) as [named | later].
  - now replace (line <=? opens a) with true by (symmetry; apply Nat.leb_le; lia).
  - assert (next : line_after quantum (opens a) = line_at_or_after quantum first).
    { apply Nat.le_antisymm.
      - apply line_after_is_next; [apply line_at_or_after_on | exact later].
      - apply line_at_or_after_is_next; [apply line_after_on |].
        pose proof (line_after_is_after quantum (opens a)). lia. }
    destruct (Nat.leb_spec line (opens a)) as [before | past].
    + now rewrite next.
    + replace line with (line_at_or_after quantum first); [reflexivity |].
      apply Nat.le_antisymm; [| exact earlier].
      apply line_at_or_after_is_next; [exact is_line | lia].
Qed.

Lemma the_grid_passes_what_was_not_read quantum first room older newer :
  splits_at first older newer -> room < weight newer ->
  forall line at_atom,
  on_a_line quantum line -> line <= line_at_or_after quantum first ->
  on_grid quantum line room at_atom (fst (weigh (older ++ newer)))
  = on_grid quantum (line_at_or_after quantum first) room (at_atom + length older)
      (fst (weigh newer)).
Proof.
  intros [before starts] over.
  induction before as [|a older opened before IH]; intros line at_atom is_line earlier.
  - cbn [app length]. rewrite Nat.add_0_r.
    destruct newer as [|a newer]; [contradiction |].
    rewrite weight_cons in over. now apply earlier_lines_agree.
  - cbn [app length]. rewrite weigh_cons. cbn [fst on_grid].
    replace (bytes a + weight (older ++ newer) <=? room) with false
      by (symmetry; apply Nat.leb_gt; rewrite weight_app; lia).
    replace (at_atom + S (length older)) with (S at_atom + length older) by lia.
    destruct (line <=? opens a); apply IH; auto.
    + apply line_after_on.
    + apply line_after_is_next; [apply line_at_or_after_on |].
      pose proof (line_at_or_after_reaches quantum first). lia.
Qed.

Lemma anywhere_passes_what_was_not_read room older newer :
  room < weight newer ->
  forall at_atom,
  anywhere room at_atom (fst (weigh (older ++ newer)))
  = anywhere room (at_atom + length older) (fst (weigh newer)).
Proof.
  intros over. induction older as [|a older IH]; intros at_atom.
  - cbn [app length]. now rewrite Nat.add_0_r.
  - cbn [app length]. rewrite weigh_cons. cbn [fst anywhere].
    replace (bytes a + weight (older ++ newer) <=? room) with false
      by (symmetry; apply Nat.leb_gt; rewrite weight_app; lia).
    rewrite IH. f_equal. lia.
Qed.

Lemma on_grid_counts quantum room weighed :
  forall line at_atom,
  on_grid quantum line room at_atom weighed
  = option_map (Nat.add at_atom) (on_grid quantum line room 0 weighed).
Proof.
  induction weighed as [|[opened held] weighed IH]; intros line at_atom; [reflexivity |].
  cbn [on_grid].
  assert (later : forall line',
    on_grid quantum line' room (S at_atom) weighed
    = option_map (Nat.add at_atom) (on_grid quantum line' room 1 weighed)).
  { intros line'. rewrite (IH line' (S at_atom)), (IH line' 1).
    destruct (on_grid quantum line' room 0 weighed); cbn; f_equal; lia. }
  destruct (line <=? opened); [| apply later].
  destruct (held <=? room); [cbn; f_equal; lia | apply later].
Qed.

Lemma anywhere_counts room weighed :
  forall at_atom, anywhere room at_atom weighed = at_atom + anywhere room 0 weighed.
Proof.
  induction weighed as [|[opened held] weighed IH]; intros at_atom; cbn [anywhere]; [lia |].
  destruct (held <=? room); [lia |].
  rewrite (IH (S at_atom)), (IH 1). lia.
Qed.

(** What was read does not fit whole: the cut is the one the whole history
    has, wherever the reading began. *)
Theorem an_end_that_does_not_fit_is_cut_as_the_whole_history_is quantum first room older newer :
  splits_at first older newer -> room < weight newer ->
  cut quantum 0 room (older ++ newer) = length older + cut quantum first room newer.
Proof.
  intros split_at over. rewrite !cut_of_weighed.
  rewrite (the_grid_passes_what_was_not_read quantum first room older newer split_at over)
    by (first [now exists 0 | cbn [line_at_or_after]; lia]).
  rewrite (anywhere_passes_what_was_not_read room older newer over).
  rewrite on_grid_counts, anywhere_counts. cbn [Nat.add].
  now destruct (on_grid _ _ _ 0 _).
Qed.

(** * Where a request starts

    A request starts at the later of a place it has a reason to start from
    and the cut. [place] counts the atoms of [newer] before that place. *)

(** An atom that opens at or after a line bounds the cut the grid gives, when
    every atom after that line fits. *)
Lemma the_grid_stops_by_the_line quantum line room :
  on_a_line quantum line ->
  forall older newer from at_atom place a,
  Forall (fun a => opens a < line) older -> weight newer <= room ->
  on_a_line quantum from -> from <= line ->
  nth_error (older ++ newer) place = Some a -> line <= opens a ->
  exists kept,
    on_grid quantum from room at_atom (fst (weigh (older ++ newer))) = Some kept
    /\ kept <= at_atom + place.
Proof.
  intros is_line older newer. remember (older ++ newer) as atoms eqn:E.
  revert older newer E.
  induction atoms as [|b atoms IH]; intros older newer E from at_atom place a
    before fits is_from earlier found past; [now destruct place |].
  rewrite weigh_cons. cbn [fst on_grid].
  assert (later : forall from',
    opens b < line -> on_a_line quantum from' -> from' <= line ->
    exists kept,
      on_grid quantum from' room (S at_atom) (fst (weigh atoms)) = Some kept
      /\ kept <= at_atom + place).
  { intros from' short is_from' earlier'.
    destruct place as [|place].
    { cbn in found. injection found as ->. lia. }
    cbn [nth_error] in found.
    assert (rest : exists older' newer',
      atoms = older' ++ newer' /\ Forall (fun a => opens a < line) older'
      /\ weight newer' <= room).
    { destruct older as [|c older].
      - cbn [app] in E. subst newer. exists [], atoms. rewrite weight_cons in fits.
        repeat split; [constructor | lia].
      - cbn [app] in E. injection E as -> ->. exists older, newer.
        inversion before; subst. auto. }
    destruct rest as (older' & newer' & split_rest & before' & fits').
    destruct (IH older' newer' split_rest from' (S at_atom) place a) as (kept & found' & bound);
      auto.
    exists kept. split; [exact found' | lia]. }
  destruct (Nat.leb_spec from (opens b)) as [named | skipped].
  - destruct (Nat.leb_spec (bytes b + weight atoms) room) as [here | over].
    + exists at_atom. split; [reflexivity | lia].
    + assert (short : opens b < line).
      { destruct older as [|c older].
        - cbn [app] in E. subst newer. rewrite weight_cons in fits. lia.
        - cbn [app] in E. injection E as -> _. now inversion before. }
      apply later; [exact short | apply line_after_on |].
      now apply line_after_is_next.
  - apply later; [lia | exact is_from | exact earlier].
Qed.

(** The place is the end of what was read, or an atom that opens at or after
    the message the history was read back for. *)
Definition is_at_or_after (message place : nat) (newer : list atom) :=
  place = length newer
  \/ exists a, nth_error newer place = Some a /\ message <= opens a.

Lemma reach_back_from quantum quanta message :
  forall line,
  In quantum quanta ->
  fold_left (fun line quantum => Nat.min line (line_at_or_below quantum (pred message)))
    quanta line <= line_at_or_below quantum (pred message).
Proof.
  assert (falls : forall quanta line,
    fold_left (fun line quantum => Nat.min line (line_at_or_below quantum (pred message)))
      quanta line <= line).
  { induction quanta0 as [|q quanta0 IH]; intros line; cbn [fold_left]; [lia |].
    etransitivity; [apply IH | lia]. }
  induction quanta as [|q quanta IH]; intros line; [contradiction |].
  intros [-> | among]; cbn [fold_left].
  - etransitivity; [apply falls | lia].
  - now apply IH.
Qed.

(** The history is read back to a line of each grid at the latest. *)
Theorem reach_back_reaches_each_grid quantum quanta message :
  In quantum quanta -> reach_back quanta message <= line_at_or_below quantum (pred message).
Proof. apply reach_back_from. Qed.

(** What fits is cut no later than such a place, wherever the reading began. *)
Lemma what_fits_is_cut_by_the_place
    quantum quanta message first room older newer place :
  Forall (fun a => opens a < line_at_or_below quantum (pred message)) older ->
  weight newer <= room -> In quantum quanta -> first <= reach_back quanta message ->
  is_at_or_after message place newer ->
  cut quantum first room (older ++ newer) <= length older + place.
Proof.
  intros before fits among far [-> | (a & found & past)].
  { pose proof (proj1 (a_cut_fits quantum first room (older ++ newer))) as short.
    now rewrite length_app in short. }
  pose proof (reach_back_reaches_each_grid quantum quanta message among) as reached.
  destruct (line_at_or_below_is_a_line quantum (pred message)) as [is_line below].
  destruct (the_grid_stops_by_the_line quantum
      (line_at_or_below quantum (pred message)) room is_line
      older newer (line_at_or_after quantum first) 0 (length older + place) a)
    as (kept & found_kept & bound).
  - exact before.
  - exact fits.
  - apply line_at_or_after_on.
  - apply line_at_or_after_is_next; [exact is_line | lia].
  - rewrite nth_error_app2 by lia. now rewrite Nat.add_comm, Nat.add_sub.
  - lia.
  - rewrite cut_of_weighed, found_kept. lia.
Qed.

(** The end of a history that was read back for the atom a request may start
    from starts the request where the whole history does. *)
Theorem the_end_starts_where_the_whole_history_does
    quantum quanta message first room older newer place :
  splits_at first older newer -> In quantum quanta -> first <= reach_back quanta message ->
  is_at_or_after message place newer ->
  Nat.max (length older + place) (cut quantum 0 room (older ++ newer))
  = length older + Nat.max place (cut quantum first room newer).
Proof.
  intros split_at among far at_or_after.
  destruct (Nat.le_gt_cases (weight newer) room) as [fits | over].
  2: { rewrite (an_end_that_does_not_fit_is_cut_as_the_whole_history_is quantum first room)
         by assumption. lia. }
  pose proof (reach_back_reaches_each_grid quantum quanta message among) as reached.
  destruct split_at as [before _].
  pose proof (what_fits_is_cut_by_the_place quantum quanta message 0 room older newer place)
    as whole.
  pose proof (what_fits_is_cut_by_the_place quantum quanta message first room [] newer place)
    as read.
  cbn [app length Nat.add] in read.
  rewrite Nat.max_l, Nat.max_l; [reflexivity | |].
  - apply read; auto.
  - apply whole; auto; [| lia].
    eapply Forall_impl; [| exact before]. cbn. lia.
Qed.

(** Hence a place holds against the cut on both, or on neither. *)
Theorem a_place_holds_against_the_cut_on_both
    quantum quanta message first room older newer place :
  splits_at first older newer -> In quantum quanta -> first <= reach_back quanta message ->
  is_at_or_after message place newer ->
  (cut quantum first room newer <= place
   <-> cut quantum 0 room (older ++ newer) <= length older + place).
Proof.
  intros split_at among far at_or_after.
  pose proof (the_end_starts_where_the_whole_history_does
    quantum quanta message first room older newer place split_at among far at_or_after). lia.
Qed.

(** The history has to be read back for the message the atom opens at. An
    assistant message opens at 119 with six tool results behind it, and the
    last turn ended at message 122, inside that atom. Read back for message
    122, the end starts at 119, and its first line is 120: everything read
    fits, and still the grid cuts after the atom. Read back for message 119,
    the end starts the request at the atom, as the whole history does. *)
Example a_place_inside_an_atom_is_read_back_for_its_opening :
  let far := {| opens := 0; bytes := 9 |} in
  let holds_the_place := {| opens := 119; bytes := 7 |} in
  let newest := {| opens := 126; bytes := 1 |} in
  reach_back [120] 122 = 120 /\ reach_back [120] 119 = 0
  /\ cut 120 0 20 [far; holds_the_place; newest] = 0
  /\ cut 120 119 20 [holds_the_place; newest] = 1.
Proof. repeat split; reflexivity. Qed.
