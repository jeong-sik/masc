(** What a presenter can learn from the microphone. The ledger records a
    playout order independent of wall time. Read it newest first. A slot
    alone never identifies the speaker of a completed programme. *)

From Stdlib Require Import Bool Arith List Lia.
Import ListNotations.

Definition window : nat := 3.

(** A finished recording is a fact of the playout log. Only a
    report with an explicit historical cut needs its upper limit. *)
Definition in_full (finished positive whole : bool) :=
  finished && positive && whole.

Definition complete (finished positive whole ended : bool) :=
  in_full finished positive whole && ended.

Theorem only_complete_takes_belong_to_the_archive :
  forall finished positive whole,
    in_full finished positive whole = true <->
    finished = true /\ positive = true /\ whole = true.
Proof. intros. unfold in_full. rewrite !andb_true_iff. tauto. Qed.

Definition own_voice (panel fill newsroom recorded spoken : bool) :=
  negb panel && negb fill && negb newsroom && recorded && spoken.

Theorem a_cut_recording_does_not_count :
  forall finished positive ended, complete finished positive false ended = false.
Proof. intros. unfold complete, in_full. rewrite andb_false_r. reflexivity. Qed.

Theorem a_line_must_have_ended :
  forall finished positive whole ended,
    complete finished positive whole ended = true ->
    finished = true /\ positive = true /\ whole = true /\ ended = true.
Proof.
  intros finished positive whole ended H. unfold complete, in_full in H.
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

(** A closed report covers the slot by a union of actual intervals.
    All timestamps are in exact station clock units. The caller supplies
    starts in clock order, carrying at most the last preceding start. *)
Record coverage := {
  covered_to : nat;
  unlogged : nat;
  gap_start : nat;
  longest : nat
}.

Definition blank (first : nat) : coverage :=
  {| covered_to := first; unlogged := 0; gap_start := first; longest := 0 |}.

Definition advance (c : coverage) (start finish : nat) : coverage :=
  let gap := start - covered_to c in
  {| covered_to := Nat.max (covered_to c) (Nat.max start finish);
     unlogged := unlogged c + gap;
     gap_start := if longest c <? gap then covered_to c else gap_start c;
     longest := Nat.max (longest c) gap |}.

Theorem overlap_leaves_no_new_gap :
  forall c start finish, start <= covered_to c ->
    unlogged (advance c start finish) = unlogged c /\
    longest (advance c start finish) = longest c.
Proof.
  intros. unfold advance. cbn [unlogged longest].
  replace (start - covered_to c) with 0 by lia. lia.
Qed.

Theorem an_equal_gap_keeps_the_earlier_example :
  forall c start finish, start - covered_to c = longest c ->
    gap_start (advance c start finish) = gap_start c.
Proof.
  intros c start finish H. unfold advance. cbn [gap_start].
  rewrite H, Nat.ltb_irrefl. reflexivity.
Qed.

Theorem coverage_is_monotone :
  forall c start finish,
    covered_to c <= covered_to (advance c start finish) /\
    unlogged c <= unlogged (advance c start finish).
Proof. intros. unfold advance. cbn [covered_to unlogged]. lia. Qed.

Theorem every_gap_is_within_the_elapsed_time :
  forall c start finish first, unlogged c + first <= covered_to c ->
    unlogged (advance c start finish) + first <= covered_to (advance c start finish).
Proof. intros. unfold advance. cbn [covered_to unlogged]. lia. Qed.

Definition finish_at (past recorded : nat) (handover : option nat) :=
  Nat.min recorded (match handover with Some next => Nat.min past next | None => past end).

Theorem no_credit_beyond_a_handover :
  forall past recorded next, finish_at past recorded (Some next) <= next.
Proof. intros. unfold finish_at. lia. Qed.

Definition music_during (first start onset finish : nat) :=
  (Nat.max first start <=? onset) && (onset <? finish).

Theorem a_station_original_needs_a_musical_onset :
  forall first start onset finish, music_during first start onset finish = true <->
    first <= onset /\ start <= onset /\ onset < finish.
Proof.
  intros. unfold music_during. rewrite andb_true_iff, Nat.leb_le, Nat.ltb_lt. lia.
Qed.

(** A previous assignment inside a bounded slot may have a later
    wall clock. Its starts are excluded by the recorded sequence. *)
Definition restart_at_cut (bounded other earlier : bool) :=
  bounded && (other || earlier).

Theorem restarting_at_the_cut_needs_sequence_bounds :
  forall other earlier, restart_at_cut false other earlier = false.
Proof. intros. reflexivity. Qed.

Definition continuous (since : bool) (next : option nat) (last : nat) :=
  since && match next with None => true | Some change => last <? change end.

Theorem no_link_through_a_change :
  forall since change last, change <= last ->
    continuous since (Some change) last = false.
Proof.
  intros. unfold continuous. destruct since; cbn; [apply Nat.ltb_ge; assumption | reflexivity].
Qed.

Definition presenter_start (recorded panel named news host_read : bool) :=
  recorded && negb panel && named && (negb news || host_read).

Theorem a_news_voice_only_counts_when_the_host_reads :
  forall recorded panel named host_read,
    presenter_start recorded panel named true host_read = true ->
    host_read = true.
Proof.
  intros recorded panel named host_read H. unfold presenter_start in H.
  apply andb_true_iff in H as [_ H]. exact H.
Qed.

(** An offer can be listed to the operator. Only the named substitute
    receives the preceding lines. *)
Inductive offering := No_offer | Offer_only | With_lines.

Definition cover_page (current available operator invited requested : bool) :=
  if current && available && (operator || invited) then
    if negb operator && invited && requested then With_lines else Offer_only
  else No_offer.

Theorem only_the_invited_substitute_gets_the_lines :
  forall current available operator invited requested,
    cover_page current available operator invited requested = With_lines <->
    current = true /\ available = true /\ operator = false /\
    invited = true /\ requested = true.
Proof.
  intros [] [] [] [] []; cbn; intuition discriminate.
Qed.

Theorem a_withdrawn_offer_gives_no_history :
  forall current operator invited requested,
    cover_page current false operator invited requested = No_offer.
Proof. intros [] operator invited requested; reflexivity. Qed.

(** Use actual starts even when the wall clock moved backwards. *)
Definition came_back (cover : nat) (presenter : option nat) :=
  match presenter with
  | Some seq => cover <? seq
  | None => false
  end.

Theorem the_presenter_spoke_after_the_cover :
  forall cover presenter, came_back cover presenter = true <->
    exists seq, presenter = Some seq /\ cover < seq.
Proof.
  intros cover [seq|].
  - unfold came_back. rewrite Nat.ltb_lt. split.
    + intros H. exists seq. auto.
    + intros [n [E H]]. injection E as E. now subst n.
  - split; [discriminate |]. intros [n [E _]]. discriminate.
Qed.

(** A recording can start with speech. A first note already heard
    stays heard across a clock correction. A cut before it does not. *)
Definition sounded (track inside due playing observed : bool) :=
  track || (inside && (due || negb playing || observed)).

Theorem an_introduction_does_not_start_the_music :
  forall inside, sounded false inside false true false = false.
Proof. intros []; reflexivity. Qed.

Theorem an_observed_onset_survives_a_clock_correction :
  forall due playing, sounded false true due playing true = true.
Proof. intros [] []; reflexivity. Qed.

(** A choice removed in the next revision can be recalled from a
    completed link only until the next music start. *)
Definition set_aside (queued approved revised removed alone : bool)
    (line song : nat) :=
  queued && approved && revised && removed && alone && (song <=? line).

Theorem only_a_reviewed_and_removed_choice_can_return :
  forall queued approved revised removed alone line song,
    set_aside queued approved revised removed alone line song = true <->
    queued = true /\ approved = true /\ revised = true /\
    removed = true /\ alone = true /\ song <= line.
Proof. intros. unfold set_aside. rewrite !andb_true_iff, Nat.leb_le. tauto. Qed.

Theorem a_new_song_closes_the_previous_choice :
  forall queued approved revised removed alone line song, line < song ->
    set_aside queued approved revised removed alone line song = false.
Proof.
  intros queued approved revised removed alone line song H.
  apply Nat.leb_gt in H. unfold set_aside. rewrite H, andb_false_r. reflexivity.
Qed.

(** A listener can revisit a recorded, complete turn of an announced
    programme during the station's sound retention window. News expires
    with its hour and is never part of the archive. *)
Definition replayable (whole recent recorded scheduled words news : bool) :=
  whole && recent && recorded && scheduled && words && negb news.

Definition introduces (replay presenter same_channel earlier : bool) :=
  replay && presenter && same_channel && earlier.

Theorem a_cut_turn_is_not_replayable :
  forall recent recorded scheduled words news,
    replayable false recent recorded scheduled words news = false.
Proof. reflexivity. Qed.

Theorem no_news_is_replayed :
  forall whole recent recorded scheduled words,
    replayable whole recent recorded scheduled words true = false.
Proof. intros. unfold replayable. apply andb_false_r. Qed.

Theorem a_replay_requires_the_sound_and_the_words :
  forall whole recent recorded scheduled words news,
    replayable whole recent recorded scheduled words news = true ->
    whole = true /\ recent = true /\ recorded = true /\
    scheduled = true /\ words = true /\ news = false.
Proof.
  intros whole recent recorded scheduled words news H. unfold replayable in H.
  repeat rewrite andb_true_iff in H.
  destruct H as [[[[[A B] C] D] E] F]. apply negb_true_iff in F. tauto.
Qed.

Theorem the_introduction_belongs_to_the_played_song :
  forall replay presenter same earlier,
    introduces replay presenter same earlier = true ->
    replay = true /\ presenter = true /\ same = true /\ earlier = true.
Proof.
  intros replay presenter same earlier H. unfold introduces in H.
  repeat rewrite andb_true_iff in H. tauto.
Qed.

(** Songs mark their places between spoken lines. A list with only
    those markers is not a replay of a programme. *)
Inductive replay_item (A B : Type) :=
| Speech (take : A)
| Music (marker : B).
Arguments Speech {A B} _.
Arguments Music {A B} _.

Fixpoint has_speech {A B} (items : list (replay_item A B)) : bool :=
  match items with
  | [] => false
  | Speech _ :: _ => true
  | Music _ :: rest => has_speech rest
  end.

Definition episode {A B} (items : list (replay_item A B)) :=
  if has_speech items then items else [].

Theorem an_episode_preserves_playout_order :
  forall A B (items : list (replay_item A B)),
    has_speech items = true -> episode items = items.
Proof. intros. unfold episode. now rewrite H. Qed.

Theorem a_replay_has_a_spoken_line :
  forall A B (items : list (replay_item A B)),
    episode items <> [] -> exists take, In (Speech take) items.
Proof.
  intros A B items H. unfold episode in H.
  destruct (has_speech items) eqn:Heard; [|contradiction].
  clear H. revert Heard. induction items as [|[take|marker] rest IH]; cbn; intros Heard.
  - discriminate.
  - exists take. now left.
  - destruct (IH Heard) as [take InRest]. exists take. now right.
Qed.

Definition release_sound (enabled same_take same_file : bool) :=
  enabled && same_take && same_file.

Theorem a_retracted_or_replaced_take_stays_private :
  forall enabled take file,
    release_sound enabled take file = true ->
    enabled = true /\ take = true /\ file = true.
Proof. intros. unfold release_sound in H. rewrite !andb_true_iff in H. tauto. Qed.
