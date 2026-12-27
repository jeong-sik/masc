(** What a presenter can learn from the microphone. The ledger records a
    playout order independent of wall time. Read it newest first. A slot
    alone never identifies the speaker of a completed programme. *)

From Stdlib Require Import Bool Arith List Lia.
Import ListNotations.

Definition window : nat := 3.

Definition complete (finished positive whole ended : bool) :=
  finished && positive && whole && ended.

Definition own_voice (panel fill newsroom recorded spoken : bool) :=
  negb panel && negb fill && negb newsroom && recorded && spoken.

Theorem a_cut_recording_does_not_count :
  forall finished positive ended, complete finished positive false ended = false.
Proof. intros. unfold complete. rewrite andb_false_r. reflexivity. Qed.

Theorem a_line_must_have_ended :
  forall finished positive whole ended,
    complete finished positive whole ended = true ->
    finished = true /\ positive = true /\ whole = true /\ ended = true.
Proof.
  intros finished positive whole ended H. unfold complete in H.
  rewrite !andb_true_iff in H. tauto.
Qed.

Theorem only_the_presenters_own_voice :
  forall panel fill newsroom recorded spoken,
    own_voice panel fill newsroom recorded spoken = true <->
    panel = false /\ fill = false /\ newsroom = false /\
    recorded = true /\ spoken = true.
Proof.
  intros. unfold own_voice. rewrite !andb_true_iff, !negb_true_iff. tauto.
Qed.

(** Both ends of the assignment have to be recorded. A wall-clock
    observation never supplies a missing start number. *)
Inductive bounds := Incomplete | Reversed | Recorded (first last : nat).

Definition interval (lower upper : option nat) : bounds :=
  match lower, upper with
  | Some lo, Some hi => if lo <=? hi then Recorded lo hi else Reversed
  | _, _ => Incomplete
  end.

Theorem a_missing_start_never_identifies_a_shift :
  forall upper, interval None upper = Incomplete.
Proof. intros. reflexivity. Qed.

Theorem a_missing_end_never_identifies_a_shift :
  forall lower, interval lower None = Incomplete.
Proof. destruct lower; reflexivity. Qed.

Theorem an_archive_uses_both_recorded_boundaries :
  forall lower upper first last, interval lower upper = Recorded first last <->
    lower = Some first /\ upper = Some last /\ first <= last.
Proof.
  intros [a|] [b|] first last.
  - unfold interval. destruct (a <=? b) eqn:E.
    + apply Nat.leb_le in E. split.
      * intros H. inversion H. subst. auto.
      * intros [L [U _]]. inversion L. inversion U. subst. reflexivity.
    + apply Nat.leb_gt in E. split; [discriminate |].
      intros [L [U H]]. inversion L. inversion U. subst. lia.
  - cbn. intuition discriminate.
  - cbn. intuition discriminate.
  - cbn. intuition discriminate.
Qed.

Definition inside (floor : nat) (ceiling : option nat) (seq : nat) :=
  (floor <? seq) && match ceiling with
                    | Some last => seq <=? last
                    | None => true
                    end.

Theorem the_lower_boundary_belongs_to_the_previous_shift :
  forall floor ceiling, inside floor ceiling floor = false.
Proof. intros. unfold inside. rewrite Nat.ltb_irrefl. reflexivity. Qed.

Theorem closed_turns_only :
  forall floor last seq, inside floor (Some last) seq = true <->
    floor < seq /\ seq <= last.
Proof. intros. unfold inside. rewrite andb_true_iff, Nat.ltb_lt, Nat.leb_le. tauto. Qed.

(** A current citation dies on the next interruption. A past programme
    has its own closing sequence and does not depend on the live cursor. *)
Definition retained (archived : bool) (interruption seq : nat) :=
  archived || (interruption <? seq).

Theorem another_programme_closes_the_live_comparison :
  forall interruption seq, seq <= interruption ->
    retained false interruption seq = false.
Proof. intros. unfold retained. cbn. apply Nat.ltb_ge. assumption. Qed.

Theorem a_later_interruption_preserves_the_archive :
  forall interruption seq, retained true interruption seq = true.
Proof. intros. reflexivity. Qed.

Definition linked (line : nat) (songs : list nat) :=
  match songs with
  | song :: nil => line <? song
  | _ => false
  end.

Theorem one_introduction_has_one_later_song :
  forall line songs, linked line songs = true ->
    exists song, songs = song :: nil /\ line < song.
Proof.
  intros line [|song [|second tail]] H; try discriminate.
  exists song. split; [reflexivity | apply Nat.ltb_lt; exact H].
Qed.

Definition feedback (author approved has_note : bool) :=
  author && approved && has_note.

Theorem the_feedback_stays_with_its_author :
  forall author approved has_note, feedback author approved has_note = true ->
    author = true.
Proof. destruct author; intros; [reflexivity | discriminate]. Qed.

(** Public reports and the private review have different readers. *)
Inductive access := Elsewhere | Forbidden | Still_live | Not_completed
                  | Shared | Personal.

Definition read_report (same_channel operator current enabled newsroom
                        own ended completed : bool) : access :=
  if same_channel then
    if operator || (current && enabled && (newsroom || (own && completed))) then
      if ended then
        if completed then
          if own && negb operator then Personal else Shared
        else Not_completed
      else Still_live
    else Forbidden
  else Elsewhere.

Theorem a_personal_report_needs_the_completed_host :
  forall same operator current enabled newsroom own ended completed,
    read_report same operator current enabled newsroom own ended completed = Personal ->
    same = true /\ operator = false /\ current = true /\ enabled = true /\
    own = true /\ ended = true /\ completed = true.
Proof.
  intros same op cur enabled desk own ended done H. unfold read_report in H.
  destruct same; [ | discriminate H ].
  destruct op.
  - destruct ended, done, own; discriminate.
  - destruct cur; [ | discriminate H ].
    destruct enabled; [ | discriminate H ].
    destruct desk, own, ended, done; try discriminate; repeat split; reflexivity.
Qed.

Theorem no_review_while_still_on_air :
  forall same operator current enabled newsroom own completed,
    read_report same operator current enabled newsroom own false completed <> Shared /\
    read_report same operator current enabled newsroom own false completed <> Personal.
Proof.
  intros. unfold read_report. destruct same;
    destruct (operator || (current && enabled && (newsroom || (own && completed))));
    split; discriminate.
Qed.

Theorem the_operator_only_sees_the_shared_report :
  forall current enabled newsroom own,
    read_report true true current enabled newsroom own true true = Shared.
Proof. intros. destruct own; reflexivity. Qed.

Definition offer_report (current enabled allowed observed : bool) :=
  current && enabled && allowed && observed.

Theorem a_prior_booking_is_not_a_recording :
  forall current enabled allowed,
    offer_report current enabled allowed false = false.
Proof. intros. unfold offer_report. apply andb_false_r. Qed.

Inductive edit := No_line | Unchanged | Conflict | Save.

Definition edit_note (visible same : bool) (expected current : nat) : edit :=
  if visible then
    if same then Unchanged
    else if expected =? current then Save else Conflict
  else No_line.

Theorem a_revision_is_for_an_aired_line :
  forall visible same expected current, edit_note visible same expected current = Save <->
    visible = true /\ same = false /\ expected = current.
Proof.
  intros. unfold edit_note. destruct (expected =? current) eqn:E.
  - apply Nat.eqb_eq in E. destruct visible, same; intuition discriminate.
  - apply Nat.eqb_neq in E. destruct visible, same; intuition discriminate.
Qed.

Theorem a_retry_keeps_the_original_revision :
  forall expected current, edit_note true true expected current = Unchanged.
Proof. intros. reflexivity. Qed.

Theorem a_missing_line_cannot_be_revised :
  forall same expected current, edit_note false same expected current = No_line.
Proof. intros. reflexivity. Qed.
