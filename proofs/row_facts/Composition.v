(** The append settles facts before calling the turn's publication hook.
    [link] projects the runtime and dated path of the actual appended row.
    It does not uniquely identify a row within that file. *)
From Coq Require Import List Bool PeanoNat.
From MascTurnFsm Require TurnFsmLaws.
From MascRowFacts Require RowFactsLaws.
Import ListNotations.
Module D := RowFactsLaws.
Module F := TurnFsmLaws.Finish.

Module Receipt.
Section OneStore.
Context {entry candidate reference : Type}.
Variable link : entry -> reference.
Definition line := option (option entry).
Definition parsed (x : entry) : line := Some (Some x).
Definition select (r : line) held := D.selected_step held r.
Definition store := @D.state line (option entry).

(** For an append to an earlier day, the guard compares against the
    file containing the newest selected JSON. If no later selected row
    exists, the physical suffix can still contain malformed lines. *)
Definition update older (seen : nat) (x : entry) : @D.update line :=
  if D.may_follow older false false then D.Append seen (parsed x) else D.Invalidate.
Definition cell_after (s : store) seen older x :=
  D.publish select (D.epoch s) (D.cell s) (update older seen x).
Definition read disk (held : D.slot (option entry)) :=
  match held with D.Filled v => v | D.Unfilled => D.latest disk end.

Theorem reader_agrees disk (s : store) :
  D.reached D.latest select disk s -> D.pending s = [] ->
  read (D.rows s) (D.cell s) = D.latest (D.rows s).
Proof.
  intros Trace Quiet. pose proof (@D.all_selected_reads entry disk s Trace Quiet) as Good.
  unfold read. destruct (D.cell s) eqn:E; [reflexivity|]. now apply Good.
Qed.

(** The successful branch of the joint transition. An unconfirmed
    attempt may have written bytes, but cannot call [Publish] on that
    basis. Newer attempts or a duplicate close are allowed in [tail]. *)
Definition committed (s : store) seen older x (active : option candidate)
    (tail : list (F.notice candidate reference)) :=
  (cell_after s seen older x,
   F.follow (Some (F.Driver active)) (F.Publish (link x) :: tail)).

Theorem settled_before_notification disk (s : store) seen x active tail :
  D.reached D.latest select disk s -> D.pending s = [] -> seen <= D.epoch s ->
  In F.Close tail ->
  let '(held, finish) := committed s seen false x active tail in
  let after := D.landed s (D.rows s ++ [parsed x]) (D.Append seen (parsed x)) in
  let next := D.moved after held [] (D.readers s) in
  D.reached D.latest select disk next /\
  read (D.rows after) held = Some x /\
  finish = (None, [F.Recorded (link x)]) /\
  (forall ticket rest, fst ticket <= D.epoch s ->
     D.finish_read next ticket rest = D.with_reads next rest).
Proof.
  intros Trace Quiet Before Close. cbv zeta.
  set (after := D.landed s _ _).
  assert (Landed : D.reached D.latest select disk after).
  { eapply D.Next; [exact Trace|]. apply D.Write. exact Before. }
  assert (Settled : D.reached D.latest select disk
    (D.moved after (cell_after s seen false x) [] (D.readers s))).
  { eapply D.Next; [exact Landed|].
    apply (@D.Settle line (option entry) D.latest select after (D.Append seen (parsed x)) []).
    unfold after. simpl. rewrite Quiet. constructor. }
  split; [exact Settled|]. split.
  - pose proof (reader_agrees disk _ Settled eq_refl) as Read.
    change (read (D.rows after) (cell_after s seen false x) = D.latest (D.rows after)) in Read.
    rewrite Read. apply D.selected_is_last with (tail := []); constructor.
  - split; [apply F.confirmed; assumption|].
    intros ticket rest Old. apply D.stale_fill_cannot_overwrite.
    simpl. now apply Nat.lt_succ_r.
Qed.

(** A cached selection from a newer day makes an older insertion an
    opaque disk change. The callback still has evidence for this turn.
    A successful reread must consult the files in day order. *)
Theorem earlier_day disk (s : store) seen x active tail prefix newer later :
  D.reached D.latest select disk s -> D.pending s = [] ->
  D.rows s = prefix ++ parsed newer :: later ->
  Forall (fun r => forall y, r <> parsed y) later ->
  In F.Close tail ->
  let '(held, finish) := committed s seen true x active tail in
  let reordered := prefix ++ parsed x :: parsed newer :: later in
  let changed := D.landed s reordered D.Invalidate in
  D.reached D.latest select disk (D.moved changed held [] (D.readers s)) /\
  held = D.Unfilled /\ read reordered held = read (D.rows s) (D.cell s) /\
  read reordered held = Some newer /\ finish = (None, [F.Recorded (link x)]).
Proof.
  intros Trace Quiet Order Last Close. cbv zeta. set (changed := D.landed s _ _).
  assert (Changed : D.reached D.latest select disk changed).
  { eapply D.Next; [exact Trace|]. apply D.Change. }
  split.
  - eapply D.Next; [exact Changed|].
    apply (@D.Settle line (option entry) D.latest select changed D.Invalidate []).
    unfold changed. simpl. rewrite Quiet. constructor.
  - assert (Newest : read (prefix ++ parsed x :: parsed newer :: later)
                           (cell_after s seen true x) = Some newer).
    { change (D.latest (prefix ++ parsed x :: parsed newer :: later) = Some newer).
      replace (prefix ++ parsed x :: parsed newer :: later)
        with ((prefix ++ [parsed x]) ++ parsed newer :: later)
        by (rewrite <- app_assoc; reflexivity).
      apply D.selected_is_last, Last. }
    split; [reflexivity|]. split.
    + rewrite Newest, (reader_agrees _ _ Trace Quiet), Order. symmetry.
      apply D.selected_is_last, Last.
    + split; [assumption|]. apply F.confirmed. assumption.
Qed.

Theorem warmed seen older x (s : store) v :
  D.cell s = D.Filled v ->
  (cell_after s seen older x = D.Filled (Some x) <->
   seen = D.epoch s /\ older = false).
Proof.
  intro Warm. unfold cell_after, update, D.publish, D.may_follow. rewrite Warm.
  destruct older; simpl; [intuition discriminate|].
  destruct (Nat.eqb_spec seen (D.epoch s)); simpl; intuition congruence.
Qed.
End OneStore.

Section TwoDays.
Definition first_day : line := @parsed bool false.
Definition second_day : line := @parsed bool true.
Definition store_today : @store bool :=
  D.State [second_day] 1 (D.Filled (Some true)) [] [].

(** Same timestamp order as two day files. The delayed attempt cannot
    rename the run that committed the older file. If the guard were
    removed, a warm read would incorrectly follow this insertion. *)
Theorem crossover :
  let tail := [F.Attempt true; F.Close; F.Close] in
  let written := [first_day;second_day] in
  let '(held, finish) := committed (fun x => x) store_today 1 true false None tail in
  finish = (None, [F.Recorded false]) /\
  read written held = Some true /\
  read written (cell_after store_today 1 false false) = Some false.
Proof. repeat split; reflexivity. Qed.

(** A row landing on disk does not supply a publication hook. The
    previous cached value can remain observable until settlement. *)
Theorem missed_hook :
  let landed := D.landed store_today [second_day;first_day] (D.Append 1 first_day) in
  read (D.rows landed) (D.cell landed) = Some true /\
  D.latest (D.rows landed) = Some false /\
  F.follow (Some (@F.Driver bool bool (Some true))) [F.Close;F.Publish false] =
    (None, [F.Driver (Some true)]).
Proof. repeat split; reflexivity. Qed.
End TwoDays.
End Receipt.
