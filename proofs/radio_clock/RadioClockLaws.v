(** What one radio channel does next.

    [state] is the product of the station regime, the hourly clip that is due,
    the slot, the queue head, the DJ Keeper's turn, the panel Keeper, what is
    on air, and what could fill a quiet moment. [decide] is the only place
    that picks the next sound. [clock] derives the state from lengths in
    seconds and from the last occurrence that aired; [history] follows one
    channel over time. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** Live; held, when the station starts nothing of its own (an operator's STOP
    pause, stage audio, no programme at this hour); or playback off. *)
Inductive regime := RG_live | RG_held | RG_off.

(** The hourly clip that is due and has not aired for this occurrence. *)
Inductive minute_due := MD_none | MD_notice | MD_paid.

Inductive slot := SL_hosted | SL_reading | SL_hostless.

(** The queue head: nothing ready, something ready, or something that belongs
    right after the last item, such as a song after its introduction. *)
Inductive head := HD_none | HD_ready | HD_continues.

(** The panel Keeper: no question, an answer still to come, an answer ready to
    air, or the host owing a follow-up. *)
Inductive panel := PA_none | PA_waiting | PA_answer_ready | PA_pickup.

Inductive playing :=
| PL_nothing | PL_ambience | PL_opening | PL_queue | PL_panel | PL_song
| PL_timed | PL_news | PL_reading | PL_report.

Record state := mk {
  regime_of : regime;
  minute : minute_due;
  slot_of : slot;
  head_of : head;
  turn_running : bool;    (* the DJ Keeper is in a turn and may queue nothing *)
  panel_of : panel;
  on_air : playing;
  opening_fits : bool;    (* the programme has just begun and has its own sound *)
  song_fits : bool;
  news_fits : bool;
  report_fits : bool;
  part_fits : bool;       (* the next part of a reading; outside a reading slot the last filler *)
  ambience_ready : bool;
  listener_first : bool   (* a listener's request holds the floor for the host *)
}.

Inductive action :=
| A_continue | A_stop | A_silence | A_ambience
| A_opening | A_timed | A_queue | A_panel | A_report | A_song | A_news | A_read.

Definition hold (s : state) : action :=
  if ambience_ready s then A_ambience else A_silence.

Definition quiet_fill (s : state) : action :=
  if listener_first s then hold s
  else if report_fits s then A_report
  else if song_fits s then A_song
  else if news_fits s then A_news
  else if part_fits s then A_read
  else hold s.

Definition due (s : state) : bool :=
  match minute s with MD_none => false | MD_notice | MD_paid => true end.

(** The speech that waits for nothing: a ready answer, then an item that
    belongs to the last one. *)
Definition bound_speech (s : state) : option action :=
  match panel_of s with
  | PA_answer_ready => Some A_panel
  | PA_none | PA_waiting | PA_pickup =>
      match head_of s with
      | HD_continues => Some A_queue
      | HD_none | HD_ready => None
      end
  end.

Definition head_ready (s : state) : bool :=
  match head_of s with HD_none => false | HD_ready | HD_continues => true end.

(** What starts on a live channel when nothing but ambience is on air. *)
Definition choose_live (s : state) : action :=
  match bound_speech s with
  | Some a => a
  | None =>
      match panel_of s with
      | PA_waiting | PA_pickup | PA_answer_ready =>
          if head_ready s then A_queue else if due s then A_timed else hold s
      | PA_none =>
          if due s then A_timed
          else if opening_fits s then A_opening
          else if head_ready s then A_queue
          else match slot_of s with
               | SL_reading => if part_fits s then A_read else hold s
               | SL_hosted | SL_hostless => quiet_fill s
               end
      end
  end.

Definition choose (s : state) : action :=
  match regime_of s with
  | RG_live => choose_live s
  | RG_held =>
      match bound_speech s with
      | Some a => a
      | None => if head_ready s then A_queue else A_silence
      end
  | RG_off => A_silence
  end.

Definition decide (s : state) : action :=
  match on_air s with
  | PL_nothing => choose s
  | PL_ambience =>
      match choose s with
      | A_ambience => A_continue
      | A_silence => A_stop
      | a => a
      end
  | PL_opening | PL_queue | PL_panel | PL_song | PL_timed | PL_news | PL_reading | PL_report =>
      match regime_of s with
      | RG_off => A_stop
      | RG_live | RG_held => A_continue
      end
  end.

(** ---- Seconds and occurrences ---- *)

(** One due minute of one hour. [oc_slot] is its instant in whole seconds and
    [oc_paid] says whether a campaign or an ad can air. *)
Record occurrence := { oc_slot : nat; oc_paid : bool }.

(** [w_left] is the whole seconds until the next deadline: the next timed
    minute, the slot end, the end of the broadcast day or the end of the time
    set aside for a panel answer, whichever is first. *)
Record world := {
  w_regime : regime;
  w_occurrence : option occurrence;
  w_slot : slot;
  w_head : head;
  w_turn : bool;
  w_panel : panel;
  w_air : playing;
  w_left : nat;
  w_opening : option nat;
  w_song : option nat;
  w_news : option nat;
  w_report : option nat;
  w_part : option nat;
  w_ambience : bool;
  w_listener : bool
}.

Definition fits (left : nat) (length : option nat) : bool :=
  match length with Some seconds => Nat.leb seconds left | None => false end.

(** [served] is the last occurrence that aired on this channel. *)
Definition due_of (served : nat) (o : option occurrence) : minute_due :=
  match o with
  | Some oc => if Nat.leb (oc_slot oc) served then MD_none
               else if oc_paid oc then MD_paid else MD_notice
  | None => MD_none
  end.

Definition abstract (served : nat) (w : world) : state :=
  mk (w_regime w) (due_of served (w_occurrence w)) (w_slot w) (w_head w) (w_turn w)
     (w_panel w) (w_air w)
     (fits (w_left w) (w_opening w)) (fits (w_left w) (w_song w))
     (fits (w_left w) (w_news w)) (fits (w_left w) (w_report w))
     (fits (w_left w) (w_part w)) (w_ambience w) (w_listener w).

Definition clock (served : nat) (w : world) : action := decide (abstract served w).

(** The occurrence that a timed start uses up. *)
Definition timed_slot (served : nat) (w : world) : option nat :=
  match clock served w with
  | A_timed => match w_occurrence w with Some oc => Some (oc_slot oc) | None => None end
  | A_continue | A_stop | A_silence | A_ambience | A_opening | A_queue | A_panel
  | A_report | A_song | A_news | A_read => None
  end.

(** The occurrences that air while a channel goes through [ws]. *)
Fixpoint history (served : nat) (ws : list world) : list nat :=
  match ws with
  | [] => []
  | w :: rest =>
      match timed_slot served w with
      | Some n => n :: history n rest
      | None => history served rest
      end
  end.

(** ---- Laws ---- *)

Ltac cases s :=
  destruct s as [g m sl h b1 p pl b2 b3 b4 b5 b6 b7 b8];
  unfold decide, choose, choose_live, bound_speech, head_ready, quiet_fill, hold, due in *;
  simpl in *.

(** L1. A timed clip starts only when one is due and has not aired. *)
Theorem timed_clip_only_when_due :
  forall s, decide s = A_timed -> minute s <> MD_none.
Proof.
  intros s H. cases s. destruct m; [ exfalso | discriminate | discriminate ].
  destruct g, pl; try discriminate H; destruct p, h, b2, sl; try discriminate H;
  destruct b3, b4, b5, b6, b7, b8; discriminate H.
Qed.

(** L2. The station starts nothing of its own unless the channel is live. *)
Theorem station_starts_only_when_live :
  forall s, In (decide s) [A_opening; A_timed; A_report; A_song; A_news; A_read; A_ambience] ->
    regime_of s = RG_live.
Proof.
  intros s I. cases s. destruct g; auto; exfalso;
  destruct pl, p, h; simpl in I;
  repeat (destruct I as [I|I]; [ discriminate I | ]); contradiction.
Qed.

(** L3. An open conversation starts no opening, song, news, report or
    reading. *)
Theorem conversation_keeps_the_floor :
  forall s, panel_of s <> PA_none ->
    ~ In (decide s) [A_opening; A_song; A_news; A_report; A_read].
Proof.
  intros s N I. cases s.
  destruct p; [ congruence | | | ]; destruct g, pl, h, m, b7; simpl in I;
  repeat (destruct I as [I|I]; [ discriminate I | ]); contradiction.
Qed.

Definition with_air (s : state) (p : playing) : state :=
  mk (regime_of s) (minute s) (slot_of s) (head_of s) (turn_running s) (panel_of s) p
     (opening_fits s) (song_fits s) (news_fits s) (report_fits s) (part_fits s)
     (ambience_ready s) (listener_first s).

(** L4. Ambience delays nothing: what would start on silence starts over it. *)
Theorem ambience_delays_nothing :
  forall s, on_air s = PL_ambience ->
    ~ In (decide (with_air s PL_nothing)) [A_ambience; A_silence] ->
    decide s = decide (with_air s PL_nothing).
Proof.
  intros s A N. unfold decide. rewrite A. simpl.
  assert (E : choose (with_air s PL_nothing) = choose s) by reflexivity.
  unfold decide in N. simpl in N. rewrite E in *.
  destruct (choose s); simpl in N; tauto.
Qed.

(** L5. While playback is on, the decision cuts nothing but ambience. *)
Theorem only_ambience_is_cut :
  forall s, on_air s <> PL_nothing -> on_air s <> PL_ambience -> regime_of s <> RG_off ->
    decide s = A_continue.
Proof. intros s N1 N2 R. cases s. destruct pl, g; congruence. Qed.

(** L6. A live channel with an ambience recording is never silent. *)
Theorem ambience_prevents_silence :
  forall s, regime_of s = RG_live -> ambience_ready s = true ->
    decide s <> A_silence /\ decide s <> A_stop.
Proof.
  intros s R B. cases s. subst. split; intro H;
  destruct pl; try discriminate H; destruct p, h, m, b2, sl, b6, b8, b5, b3, b4; discriminate H.
Qed.

(** L7. Fillers keep their order: news only when no song fits, and a book in
    a host's silence only when neither does. *)
Theorem fillers_keep_their_order :
  forall s,
    (decide s = A_news -> song_fits s = false) /\
    (decide s = A_read -> slot_of s <> SL_reading -> song_fits s = false /\ news_fits s = false).
Proof.
  intros s. cases s. split; intro H.
  - destruct b3; auto.
    destruct g, pl; try discriminate H; destruct p, h, m, b2, sl, b6, b8, b5, b7; discriminate H.
  - intro N. destruct sl; try congruence;
    destruct g, pl; try discriminate H; destruct p, h, m, b2; try discriminate H;
    destruct b8, b5, b3, b4, b6, b7; try discriminate H; split; reflexivity.
Qed.

(** L8. On a live channel the due clip starts as soon as the air is free. Only
    a ready answer, an item that belongs to the last one and a ready line of
    an open conversation go first. *)
Theorem due_clip_is_kept :
  forall s, regime_of s = RG_live -> minute s <> MD_none ->
    (on_air s = PL_nothing \/ on_air s = PL_ambience) ->
    bound_speech s = None ->
    (panel_of s <> PA_none -> head_ready s = false) ->
    decide s = A_timed.
Proof.
  intros s R M A B C. cases s. subst.
  destruct m; [ congruence | | ]; (destruct A as [A|A]; subst pl);
  destruct p, h; try discriminate B; try reflexivity;
  exfalso; assert (X : true = false) by (apply C; discriminate); discriminate X.
Qed.

(** L9. That a DJ turn is running changes nothing: it may queue nothing. *)
Definition with_turn (s : state) (running : bool) : state :=
  mk (regime_of s) (minute s) (slot_of s) (head_of s) running (panel_of s) (on_air s)
     (opening_fits s) (song_fits s) (news_fits s) (report_fits s) (part_fits s)
     (ambience_ready s) (listener_first s).
Theorem running_turn_holds_nothing :
  forall s, decide (with_turn s true) = decide (with_turn s false).
Proof. reflexivity. Qed.

(** L10. While a listener's request holds the floor, the station picks no
    song, news or report, and no book outside a reading slot. *)
Theorem request_holds_station_fillers :
  forall s, listener_first s = true ->
    ~ In (decide s) [A_song; A_news; A_report] /\
    (slot_of s <> SL_reading -> decide s <> A_read).
Proof.
  intros s L. cases s. subst. split.
  - intro I. destruct g, pl, p, h, m, b2, sl, b6, b7; simpl in I;
    repeat (destruct I as [I|I]; [ discriminate I | ]); contradiction.
  - intros N H. destruct sl; try congruence;
    destruct g, pl, p, h, m, b2, b7; discriminate H.
Qed.

(** L11. What the station picks ends by the deadline. *)
Lemma fits_bound : forall left length,
  fits left length = true -> exists seconds, length = Some seconds /\ seconds <= left.
Proof.
  intros left [n|] H; simpl in H; [ | discriminate ].
  exists n. split; [ reflexivity | apply Nat.leb_le; exact H ].
Qed.

Lemma started_filler_fits :
  forall s, (decide s = A_opening -> opening_fits s = true) /\
            (decide s = A_song -> song_fits s = true) /\
            (decide s = A_news -> news_fits s = true) /\
            (decide s = A_report -> report_fits s = true) /\
            (decide s = A_read -> part_fits s = true).
Proof.
  intros s. cases s. repeat split; intro H;
  destruct g, pl; try discriminate H;
  destruct p, h, m, b2; try discriminate H; try reflexivity;
  destruct sl, b3, b4, b5, b6, b7, b8; simpl in H; congruence.
Qed.

Theorem station_filler_ends_by_the_deadline :
  forall served w,
    (clock served w = A_opening -> exists n, w_opening w = Some n /\ n <= w_left w) /\
    (clock served w = A_song -> exists n, w_song w = Some n /\ n <= w_left w) /\
    (clock served w = A_news -> exists n, w_news w = Some n /\ n <= w_left w) /\
    (clock served w = A_report -> exists n, w_report w = Some n /\ n <= w_left w) /\
    (clock served w = A_read -> exists n, w_part w = Some n /\ n <= w_left w).
Proof.
  intros served w. unfold clock.
  destruct (started_filler_fits (abstract served w)) as [O [S [N [R P]]]].
  repeat split; intro H; apply fits_bound; auto.
Qed.

(** L12. Over any history no occurrence airs twice. *)
Lemma timed_slot_is_new :
  forall served w n, timed_slot served w = Some n -> served < n.
Proof.
  intros served w n H. unfold timed_slot in H.
  destruct (clock served w) eqn:E; try discriminate H.
  apply timed_clip_only_when_due in E. unfold abstract in E. simpl in E.
  destruct (w_occurrence w) as [oc|]; [ | discriminate H ].
  injection H as H. subst n. simpl in E.
  destruct (Nat.leb (oc_slot oc) served) eqn:L; [ congruence | ].
  apply Nat.leb_gt in L. exact L.
Qed.

Lemma timed_start_names_its_occurrence :
  forall served w, clock served w = A_timed -> exists n, timed_slot served w = Some n.
Proof.
  intros served w H. unfold timed_slot. rewrite H.
  apply timed_clip_only_when_due in H. unfold abstract in H. simpl in H.
  destruct (w_occurrence w) as [oc|]; [ exists (oc_slot oc); reflexivity | ].
  simpl in H. congruence.
Qed.

Lemma history_is_later :
  forall ws served n, In n (history served ws) -> served < n.
Proof.
  induction ws as [|w rest IH]; intros served n I; simpl in I; [ contradiction | ].
  destruct (timed_slot served w) as [k|] eqn:E.
  - apply timed_slot_is_new in E. destruct I as [I|I]; [ subst; exact E | ].
    apply IH in I. lia.
  - apply IH. exact I.
Qed.

Theorem no_occurrence_airs_twice :
  forall ws served, NoDup (history served ws).
Proof.
  induction ws as [|w rest IH]; intros served; simpl; [ constructor | ].
  destruct (timed_slot served w) as [k|]; [ | apply IH ].
  constructor; [ | apply IH ].
  intro I. apply history_is_later in I. lia.
Qed.

(** ---- Bug models: each wrong clock breaks a law ---- *)

Definition quiet : state :=
  mk RG_live MD_none SL_hosted HD_none false PA_none PL_nothing
     false false false false false false false.

(** B1. Notices and the standby ID fill any quiet moment. Breaks L1. *)
Definition decide_notice_filler (s : state) : action :=
  match decide s with A_silence | A_ambience => A_timed | a => a end.
Theorem bug_notice_filler : decide_notice_filler quiet = A_timed /\ minute quiet = MD_none.
Proof. split; reflexivity. Qed.

(** B2. A picked notice is swapped for station music. Breaks L8. *)
Definition decide_swap (s : state) : action :=
  match decide s, minute s with
  | A_timed, MD_notice => if song_fits s then A_song else A_timed
  | a, _ => a
  end.
Definition notice_due_and_song : state :=
  mk RG_live MD_notice SL_hosted HD_none false PA_none PL_nothing
     false true false false false false false.
Theorem bug_swap : decide notice_due_and_song = A_timed /\ decide_swap notice_due_and_song = A_song.
Proof. split; reflexivity. Qed.

(** B3. A song starts while the panel prepares an answer. Breaks L3. *)
Definition decide_fill_over_panel (s : state) : action :=
  match panel_of s, decide s with
  | PA_waiting, (A_silence | A_ambience) => if song_fits s then A_song else decide s
  | _, a => a
  end.
Definition panel_waits : state :=
  mk RG_live MD_none SL_hosted HD_none false PA_waiting PL_nothing
     false true false false false true false.
Theorem bug_fill_over_panel :
  decide panel_waits = A_ambience /\ decide_fill_over_panel panel_waits = A_song.
Proof. split; reflexivity. Qed.

(** B4. A reading part that misses the deadline leaves silence. Breaks L6. *)
Definition decide_reading_gap (s : state) : action :=
  match slot_of s, decide s with SL_reading, A_ambience => A_silence | _, a => a end.
Definition reading_gap : state :=
  mk RG_live MD_none SL_reading HD_none false PA_none PL_nothing
     false false false false false true false.
Theorem bug_reading_gap :
  decide reading_gap = A_ambience /\ decide_reading_gap reading_gap = A_silence.
Proof. split; reflexivity. Qed.

(** B5. No station song while the DJ's turn runs. Breaks L9. *)
Definition decide_turn_lock (s : state) : action :=
  match turn_running s, decide s with true, A_song => hold s | _, a => a end.
Definition song_ready : state :=
  mk RG_live MD_none SL_hosted HD_none false PA_none PL_nothing
     false true false false false false false.
Theorem bug_turn_lock :
  decide_turn_lock (with_turn song_ready true) <> decide_turn_lock (with_turn song_ready false).
Proof. discriminate. Qed.

(** B6. A host's line cuts the station's song. Breaks L5. *)
Definition decide_reclaim (s : state) : action :=
  match on_air s, head_ready s with PL_song, true => A_queue | _, _ => decide s end.
Definition song_playing_line_ready : state :=
  mk RG_live MD_none SL_hosted HD_ready false PA_none PL_song
     false false false false false false false.
Theorem bug_reclaim :
  decide song_playing_line_ready = A_continue /\ decide_reclaim song_playing_line_ready = A_queue.
Proof. split; reflexivity. Qed.

(** B7. The start does not record its occurrence, so one minute repeats its
    clip on every tick. Breaks L12. *)
Definition due_world : world :=
  {| w_regime := RG_live; w_occurrence := Some {| oc_slot := 1; oc_paid := false |};
     w_slot := SL_hosted; w_head := HD_none; w_turn := false; w_panel := PA_none;
     w_air := PL_nothing; w_left := 0; w_opening := None; w_song := None; w_news := None;
     w_report := None; w_part := None; w_ambience := false; w_listener := false |}.
Fixpoint history_forgetful (served : nat) (ws : list world) : list nat :=
  match ws with
  | [] => []
  | w :: rest =>
      match timed_slot served w with
      | Some n => n :: history_forgetful served rest
      | None => history_forgetful served rest
      end
  end.
Theorem bug_forgotten_occurrence :
  ~ NoDup (history_forgetful 0 [due_world; due_world]).
Proof.
  intro N. vm_compute in N. inversion N as [|x l I _ E]. apply I. left. reflexivity.
Qed.

(** B8. The due clip splits a host's introduction from its song. The item
    that belongs to the last one goes first (L8 names it). *)
Definition decide_split (s : state) : action :=
  match head_of s, due s, decide s with HD_continues, true, A_queue => A_timed | _, _, a => a end.
Definition song_after_introduction : state :=
  mk RG_live MD_paid SL_hosted HD_continues false PA_none PL_nothing
     false false false false false false false.
Theorem continuation_goes_first :
  forall s, regime_of s <> RG_off -> head_of s = HD_continues -> panel_of s <> PA_answer_ready ->
    (on_air s = PL_nothing \/ on_air s = PL_ambience) -> decide s = A_queue.
Proof.
  intros s R H P A. cases s. subst. destruct A as [A|A]; subst pl;
  destruct g, p; try congruence; reflexivity.
Qed.
Theorem bug_split_introduction :
  decide song_after_introduction = A_queue /\ decide_split song_after_introduction = A_timed.
Proof. split; reflexivity. Qed.

(** ---- Stage 1 evidence, RFC #60381 §6.1 ----

    These rows describe a difference only after the recorded choice
    has been replayed successfully. Station labels and the deadline
    that won a tie are known to the host, not to [clock]. So is
    [turn_held]: the station keeps the turn for a listener request
    whose hold is over in the world the model was asked about. *)

Inductive material := M_other | M_id | M_interlude | M_news | M_booking.

Record observation := {
  started : material;
  cut : bool;
  asked_ahead : bool;
  turn_held : bool;
  timed_deadline : bool
}.

(** The same [A_timed] decision can require different station material.
    A booked campaign or ad and an ordinary ID are not interchangeable.
    Other decisions carry no additional start requirement here. *)
Definition required_material (minute : minute_due) (aired : action) : option material :=
  match aired, minute with
  | A_timed, MD_paid => Some M_booking
  | A_timed, MD_notice => Some M_id
  | _, _ => None
  end.

Definition material_mismatch (served : nat) (w : world) (obs : observation) (aired : action)
    : option material :=
  match required_material (due_of served (w_occurrence w)) aired, started obs with
  | Some M_booking, M_booking | Some M_id, M_id => None
  | expected, _ => expected
  end.

Theorem material_mismatch_iff served w obs aired expected :
  material_mismatch served w obs aired = Some expected <->
    required_material (due_of served (w_occurrence w)) aired = Some expected /\
    started obs <> expected.
Proof.
  unfold material_mismatch, required_material.
  destruct aired; try (simpl; intuition discriminate).
  destruct (due_of served (w_occurrence w)), (started obs); simpl; intuition congruence.
Qed.

Theorem material_compatible_iff served w obs aired :
  material_mismatch served w obs aired = None <->
    forall expected, required_material (due_of served (w_occurrence w)) aired = Some expected ->
                     started obs = expected.
Proof.
  split.
  - intros ok expected needed.
    assert (eq : started obs = expected \/ started obs <> expected).
    { destruct (started obs), expected; intuition discriminate. }
    destruct eq as [yes|no]; [exact yes|].
    pose proof (proj2 (material_mismatch_iff served w obs aired expected) (conj needed no)).
    congruence.
  - intros agrees. destruct (material_mismatch served w obs aired) as [expected|] eqn:E.
    + apply material_mismatch_iff in E as [needed wrong]. exfalso. exact (wrong (agrees expected needed)).
    + reflexivity.
Qed.

Inductive reason :=
| Notice_fills | Interlude_at_notice | Free_timed_minute | Reserve_deferred
| Music_cut_for_line | Fill_while_panel_waits | Song_after_decline
| Notices_after_answer | Timed_waits_for_turn | Station_audio_for_listener
| Timed_waits_for_news | Turn_kept_for_request | Opening_blocked
| Report_waits | Notice_for_part | Book_first | Head_before_timed
| Edited_news_unused.

Definition all_reasons :=
  [Notice_fills; Interlude_at_notice; Free_timed_minute; Reserve_deferred;
   Music_cut_for_line; Fill_while_panel_waits; Song_after_decline;
   Notices_after_answer; Timed_waits_for_turn; Station_audio_for_listener;
   Timed_waits_for_news; Turn_kept_for_request; Opening_blocked;
   Report_waits; Notice_for_part; Book_first; Head_before_timed;
   Edited_news_unused].

Definition fills a :=
  match a with A_report | A_song | A_news | A_read => true | _ => false end.
Definition holds a :=
  match a with A_ambience | A_silence => true | _ => false end.

Definition aired_length (w : world) (aired : action) : option nat :=
  match aired with
  | A_report => w_report w | A_song => w_song w | A_read => w_part w | _ => None
  end.

Definition crosses_minute (w : world) (obs : observation) aired :=
  timed_deadline obs &&
  match aired_length w aired with
  | None => false
  | Some seconds => negb (Nat.leb seconds (w_left w))
  end.

Theorem crosses_minute_iff w obs aired :
  crosses_minute w obs aired = true <->
  timed_deadline obs = true /\ exists n, aired_length w aired = Some n /\ w_left w < n.
Proof.
  unfold crosses_minute. rewrite andb_true_iff.
  destruct (aired_length w aired) as [n|].
  - rewrite negb_true_iff, Nat.leb_gt.
    split; [intros [D H]; split; [exact D|exists n; auto] |
            intros [D [k [E H]]]; injection E as E; subst; auto].
  - split; [intros [_ E]|intros [_ [k [E _]]]]; discriminate.
Qed.

Definition describes (minute : minute_due) (w : world) (obs : observation)
    (aired candidate : action) (row : reason) :=
  let notice := match aired, started obs with A_timed, M_id => true | _, _ => false end in
  let pending := match minute with MD_none => false | _ => true end in
  let fill_or_hold := fills candidate || holds candidate in
  match row with
  | Notice_fills =>
      (notice && negb pending && fill_or_hold) ||
      match aired with
      | A_silence => match candidate with A_ambience => true | _ => fills candidate end
      | _ => false
      end
  | Interlude_at_notice =>
      match aired, started obs, candidate with
      | A_song, M_interlude, A_timed => pending
      | A_song, M_interlude, _ => fill_or_hold
      | _, _, _ => false
      end
  | Free_timed_minute =>
      match candidate, minute with
      | A_timed, MD_notice => true
      | _, _ => crosses_minute w obs aired && fill_or_hold
      end
  | Reserve_deferred =>
      match aired, candidate with A_silence, A_song => true | _, _ => false end
  | Music_cut_for_line =>
      match w_air w, candidate, aired with
      | PL_song, A_continue, (A_queue | A_panel) => cut obs
      | _, _, _ => false
      end
  | Fill_while_panel_waits =>
      match w_panel w with
      | PA_waiting =>
          (notice || match aired with A_report => true | _ => false end) &&
          match candidate with A_timed => true | _ => holds candidate end
      | _ => false
      end
  | Song_after_decline =>
      match w_panel w, aired with PA_pickup, A_song => holds candidate | _, _ => false end
  | Notices_after_answer =>
      match w_panel w with
      | PA_pickup =>
          (notice || match aired with A_report => true | _ => false end) && holds candidate
      | _ => false
      end
  | Timed_waits_for_turn =>
      match candidate, w_panel w with
      | A_timed, (PA_waiting | PA_pickup) => true
      | A_timed, _ => w_listener w || turn_held obs
      | _, _ => false
      end
  | Station_audio_for_listener =>
      (notice || match aired with A_song => true | _ => false end) &&
      (w_listener w && holds candidate ||
       turn_held obs && match candidate with A_report => true | _ => false end)
  | Timed_waits_for_news =>
      match candidate, aired, w_head w, started obs with
      | A_timed, A_queue, HD_ready, M_news => true
      | _, _, _, _ => false
      end
  | Turn_kept_for_request =>
      match aired with A_silence => negb (w_listener w) && fills candidate | _ => false end
  | Opening_blocked =>
      match candidate, aired with
      | A_opening, (A_silence | A_timed | A_queue) => true
      | _, _ => false
      end
  | Report_waits =>
      match candidate, aired with
      | A_report, (A_silence | A_timed | A_song) => asked_ahead obs
      | _, _ => false
      end
  | Notice_for_part =>
      match w_slot w with SL_reading => notice && holds candidate | _ => false end
  | Book_first =>
      match aired, candidate with
      | A_read, (A_report | A_song | A_news) => true
      | _, _ => false
      end
  | Head_before_timed =>
      match candidate, aired, w_head w with
      | A_timed, A_queue, HD_ready => true
      | _, _, _ => false
      end
  | Edited_news_unused =>
      match candidate, aired with
      | A_news, (A_silence | A_timed) => true
      | _, _ => false
      end
  end.

Definition explanations served w obs aired candidate :=
  filter (describes (due_of served (w_occurrence w)) w obs aired candidate) all_reasons.

Theorem reasons_complete r : In r all_reasons.
Proof. destruct r; cbv; tauto. Qed.

Theorem reasons_distinct : NoDup all_reasons.
Proof. repeat constructor; simpl; intuition discriminate. Qed.

Theorem explanations_iff served w obs aired candidate r :
  In r (explanations served w obs aired candidate) <->
  describes (due_of served (w_occurrence w)) w obs aired candidate r = true.
Proof. unfold explanations. rewrite filter_In. pose proof (reasons_complete r). tauto. Qed.

Theorem explanations_distinct served w obs aired candidate :
  NoDup (explanations served w obs aired candidate).
Proof. apply NoDup_filter. apply reasons_distinct. Qed.

Theorem cut_requires_music served w obs aired candidate :
  In Music_cut_for_line (explanations served w obs aired candidate) ->
  w_air w = PL_song /\ candidate = A_continue /\ cut obs = true /\
  (aired = A_queue \/ aired = A_panel).
Proof.
  rewrite explanations_iff. unfold describes.
  destruct (w_air w); try discriminate. destruct candidate; try discriminate.
  destruct aired; intuition discriminate.
Qed.

Theorem report_requires_window served w obs aired candidate :
  In Report_waits (explanations served w obs aired candidate) ->
  asked_ahead obs = true /\ candidate = A_report.
Proof.
  rewrite explanations_iff. unfold describes.
  destruct candidate; try discriminate. destruct aired; intuition discriminate.
Qed.

Theorem timed_wait_requires_a_held_turn served w obs aired candidate :
  In Timed_waits_for_turn (explanations served w obs aired candidate) ->
  candidate = A_timed /\
  (w_panel w = PA_waiting \/ w_panel w = PA_pickup \/
   w_listener w = true \/ turn_held obs = true).
Proof.
  rewrite explanations_iff. unfold describes.
  destruct candidate; try discriminate.
  destruct (w_panel w), (w_listener w), (turn_held obs); intuition discriminate.
Qed.

(** A turn held too long explains a station song in place of a report.
    It never explains one that the model had no material for. *)
Theorem station_audio_requires_a_held_turn served w obs aired candidate :
  In Station_audio_for_listener (explanations served w obs aired candidate) ->
  (w_listener w = true /\ holds candidate = true) \/
  (turn_held obs = true /\ candidate = A_report).
Proof.
  rewrite explanations_iff. unfold describes. intro H.
  apply andb_true_iff in H. destruct H as [_ H].
  destruct (w_listener w), (turn_held obs), candidate; cbn in *; intuition discriminate.
Qed.

Theorem paid_due_is_not_free served w obs aired :
  due_of served (w_occurrence w) = MD_paid ->
  ~ In Free_timed_minute (explanations served w obs aired A_timed).
Proof.
  intro D. rewrite explanations_iff, D. unfold describes.
  destruct (crosses_minute w obs aired); discriminate.
Qed.

Theorem untimed_free_row_requires_overrun served w obs aired candidate :
  In Free_timed_minute (explanations served w obs aired candidate) ->
  candidate <> A_timed ->
  timed_deadline obs = true /\ exists n, aired_length w aired = Some n /\ w_left w < n.
Proof.
  rewrite explanations_iff. unfold describes.
  intros H N. apply crosses_minute_iff.
  destruct candidate; try contradiction; apply andb_true_iff in H; exact (proj1 H).
Qed.

(** ---- Building the world at a channel's tick ----

    All instants and durations entering this section use the same subdivisions
    of a second. Only the projection to [world] uses whole seconds. The last
    served occurrence and the identity of a booking are unchanged. *)

Inductive boundary := Day_end | Slot_end | Timed_minute | Answer_window.
Record limit := { lim_at : nat; lim_reason : boundary }.

Definition earlier (current : limit) (why : boundary) (at_time : option nat) : limit :=
  match at_time with
  | Some t => if t <? lim_at current then {| lim_at := t; lim_reason := why |} else current
  | None => current
  end.

(** A tie keeps the first reason in this order. An unscheduled channel
    has no programme end, even though its timetable has hourly ticks. *)
Definition deadline (day : nat) (closing timed panel_end : option nat) : limit :=
  let last := {| lim_at := day; lim_reason := Day_end |} in
  let slot_limit := earlier last Slot_end closing in
  let booked := earlier slot_limit Timed_minute timed in
  earlier booked Answer_window panel_end.

Definition rounded_up (scale ticks : nat) : nat :=
  match ticks with 0 => 0 | S n => S (n / scale) end.

Definition length_in (scale left : nat) (duration : option nat) : option nat :=
  match duration with
  | None => None
  | Some n =>
      let whole := rounded_up scale n in
      Some (if n <=? left then Nat.min whole (left / scale) else whole)
  end.

(** A length that fits in the remaining fraction of the last second must
    still fit. A length one subdivision too long must not. *)
Theorem the_projection_preserves_fit :
  forall scale left ticks, 0 < scale ->
    fits (left / scale) (length_in scale left (Some ticks)) = true <-> ticks <= left.
Proof.
  intros scale left ticks Hscale. cbn [length_in fits].
  rewrite Nat.leb_le.
  destruct (Nat.leb_spec ticks left) as [Hfit|Hlong].
  - split; [intros _; exact Hfit|intros _; apply Nat.le_min_r].
  - destruct ticks as [|n]; [lia|]. cbn [rounded_up].
    assert (Hle : left <= n) by lia.
    pose proof (Nat.Div0.div_le_mono left n scale Hle). lia.
Qed.

Lemma earlier_never_extends :
  forall current why t, lim_at (earlier current why t) <= lim_at current.
Proof.
  intros current why [t|]; [|reflexivity].
  cbn [earlier]. destruct (Nat.ltb_spec t (lim_at current)); cbn [lim_at]; lia.
Qed.

Theorem the_day_is_a_hard_limit :
  forall day closing timed window, lim_at (deadline day closing timed window) <= day.
Proof.
  intros. unfold deadline.
  eapply Nat.le_trans; [apply earlier_never_extends|].
  eapply Nat.le_trans; [apply earlier_never_extends|].
  eapply Nat.le_trans; [apply earlier_never_extends|]. reflexivity.
Qed.

Lemma earlier_limits_both :
  forall prior why t, lim_at (earlier prior why (Some t)) <= t.
Proof.
  intros prior why t. unfold earlier.
  destruct (Nat.ltb_spec t (lim_at prior)); cbn [lim_at]; lia.
Qed.

Theorem the_answer_window_is_a_hard_limit :
  forall day closing timed window,
    lim_at (deadline day closing timed (Some window)) <= window.
Proof. intros. unfold deadline. apply earlier_limits_both. Qed.

Theorem the_first_deadline_owns_a_tie :
  forall prior why, earlier prior why (Some (lim_at prior)) = prior.
Proof. intros. unfold earlier. rewrite Nat.ltb_irrefl. reflexivity. Qed.

(** ---- Where a presenter's song ends ----

    The end is fixed when the song starts, so [decide] still cuts nothing
    (L5). [hard] is the end of the day or the programme. [cut] is the same
    limit with the next booked minute. *)

(** The minute ends a song only when it leaves the song [least]. Otherwise
    its clip has gone first or waits, and the song airs whole. That also
    covers an introduction that runs past the minute. *)
Definition song_limit (start least : nat) (hard cut : limit) : limit :=
  match lim_reason cut with
  | Timed_minute => if lim_at cut <? start + least then hard else cut
  | Day_end | Slot_end | Answer_window => hard
  end.

Definition song_end (start length least : nat) (hard cut : limit) : nat :=
  Nat.min (start + length) (lim_at (song_limit start least hard cut)).

(** Nothing airs between an introduction and its song, so the two are weighed
    together before the introduction. When the booked minute would leave the
    song less than [least], its clip airs first and the song follows whole. *)
Definition clip_goes_first (now intro length least : nat) (cut : limit) : bool :=
  match lim_reason cut with
  | Timed_minute =>
      (lim_at cut <? now + intro + length) && (lim_at cut <? now + intro + least)
  | Day_end | Slot_end | Answer_window => false
  end.

(** The instant after which the next booked minute is looked up. A clip that
    went first has served a minute that is still ahead. *)
Definition booked_after (now served : nat) : nat := Nat.max now served.

Lemma booked_limit :
  forall day closing minute,
    deadline day closing (Some minute) None =
    if minute <? lim_at (deadline day closing None None)
    then {| lim_at := minute; lim_reason := Timed_minute |}
    else deadline day closing None None.
Proof. reflexivity. Qed.

(** L13. A song with room for [least] never passes the booked minute. *)
Theorem a_song_ends_by_the_booked_minute :
  forall day closing minute start length least,
    start + least <= minute ->
    song_end start length least (deadline day closing None None)
      (deadline day closing (Some minute) None) <= minute.
Proof.
  intros day closing minute start length least E.
  unfold song_end. eapply Nat.le_trans; [apply Nat.le_min_r|].
  unfold song_limit. rewrite booked_limit.
  destruct (Nat.ltb_spec minute (lim_at (deadline day closing None None)))
    as [Lt|Ge]; cbn [lim_at lim_reason].
  - destruct (Nat.ltb_spec minute (start + least)); cbn [lim_at]; lia.
  - destruct (lim_reason (deadline day closing None None));
      try destruct (_ <? _); assumption.
Qed.

(** L14. No song passes the end of its programme or the day. *)
Theorem a_song_ends_with_its_programme :
  forall day closing timed start length least,
    song_end start length least (deadline day closing None None)
      (deadline day closing timed None) <= lim_at (deadline day closing None None).
Proof.
  intros day closing timed start length least.
  unfold song_end. eapply Nat.le_trans; [apply Nat.le_min_r|].
  unfold song_limit. destruct timed as [minute|].
  - rewrite booked_limit.
    destruct (Nat.ltb_spec minute (lim_at (deadline day closing None None)))
      as [Lt|Ge]; cbn [lim_at lim_reason].
    + destruct (minute <? start + least); cbn [lim_at]; lia.
    + destruct (lim_reason (deadline day closing None None));
        try destruct (_ <? _); apply Nat.le_refl.
  - destruct (lim_reason (deadline day closing None None));
      try destruct (_ <? _); apply Nat.le_refl.
Qed.

(** L15. A song that fits plays to its own end. *)
Theorem a_song_that_fits_is_whole :
  forall day closing timed start length least,
    start + length <= lim_at (deadline day closing timed None) ->
    song_end start length least (deadline day closing None None)
      (deadline day closing timed None) = start + length.
Proof.
  intros day closing timed start length least E.
  unfold song_end. apply Nat.min_l. revert E.
  unfold song_limit. destruct timed as [minute|].
  - rewrite booked_limit.
    destruct (Nat.ltb_spec minute (lim_at (deadline day closing None None)))
      as [Lt|Ge]; cbn [lim_at lim_reason]; intros E.
    + destruct (minute <? start + least); cbn [lim_at]; lia.
    + destruct (lim_reason (deadline day closing None None));
        try destruct (_ <? _); assumption.
  - intros E. destruct (lim_reason (deadline day closing None None));
      try destruct (_ <? _); assumption.
Qed.

(** L16. A song that ends before its own end and its programme's has played
    for [least]. *)
Theorem a_song_cut_by_a_clip_had_its_least :
  forall day closing timed start length least,
    let hard := deadline day closing None None in
    let ending := song_end start length least hard (deadline day closing timed None) in
    ending < Nat.min (start + length) (lim_at hard) -> start + least <= ending.
Proof.
  intros day closing timed start length least. cbv zeta.
  unfold song_end, song_limit. destruct timed as [minute|].
  - rewrite booked_limit.
    destruct (Nat.ltb_spec minute (lim_at (deadline day closing None None)))
      as [Lt|Ge]; cbn [lim_at lim_reason].
    + destruct (Nat.ltb_spec minute (start + least)); cbn [lim_at]; lia.
    + destruct (lim_reason (deadline day closing None None));
        try destruct (_ <? _); lia.
  - destruct (lim_reason (deadline day closing None None));
      try destruct (_ <? _); lia.
Qed.

(** L17. A clip goes early by less than the introduction and [least]. *)
Theorem a_clip_goes_first_only_just_before :
  forall now intro length least cut,
    clip_goes_first now intro length least cut = true ->
    lim_reason cut = Timed_minute /\ lim_at cut < now + intro + least.
Proof.
  intros now intro length least cut F. unfold clip_goes_first in F.
  destruct (lim_reason cut); try discriminate F.
  apply Bool.andb_true_iff in F. rewrite !Nat.ltb_lt in F.
  split; [reflexivity|exact (proj2 F)].
Qed.

(** L18. A minute whose clip went first neither ends nor delays the song
    that follows it. [next] is the timetable's lookup. *)
Theorem a_served_minute_does_not_return :
  forall next : nat -> option nat,
    (forall after minute, next after = Some minute -> after < minute) ->
    forall now served minute, next (booked_after now served) = Some minute ->
      now < minute /\ served < minute.
Proof.
  intros next H now served minute E. apply H in E. unfold booked_after in E. lia.
Qed.

(** L19. Once its clip has gone first, [decide] no longer finds the minute
    due, so L12 covers the early clip as well. *)
Theorem a_clip_that_went_first_is_served :
  forall minute paid,
    due_of minute (Some {| oc_slot := minute; oc_paid := paid |}) = MD_none.
Proof.
  intros. unfold due_of. cbn [oc_slot]. rewrite Nat.leb_refl. reflexivity.
Qed.

(** B9. Weighed without its introduction, the song seems to have room for
    [least]. It has not, and the clip waits for the whole song. *)
Theorem bug_song_weighed_alone :
  exists now intro length least day minute,
    let hard := deadline day None None None in
    let cut := deadline day None (Some minute) None in
    clip_goes_first now 0 length least cut = false /\
    clip_goes_first now intro length least cut = true /\
    minute + 100 < song_end (now + intro) length least hard cut.
Proof.
  exists 100, 20, 200, 60, 4000, 170. cbv zeta.
  split; [reflexivity|split; [reflexivity|]]. apply Nat.ltb_lt. reflexivity.
Qed.

(** B10. Looking the next minute up from [now] finds the minute just served,
    and the same song waits for its clip again. *)
Theorem bug_served_minute_returns :
  exists (next : nat -> option nat) now served,
    (forall after minute, next after = Some minute -> after < minute) /\
    next now = Some served /\
    clip_goes_first now 20 200 60 (deadline 4000 None (next now) None) = true /\
    clip_goes_first now 20 200 60
      (deadline 4000 None (next (booked_after now served)) None) = false.
Proof.
  exists (fun after => if after <? 1800 then Some 1800
                       else if after <? 3600 then Some 3600 else None), 1740, 1800.
  repeat split; try reflexivity.
  intros after minute E. cbv beta in E.
  destruct (Nat.ltb_spec after 1800); [injection E as <-; assumption|].
  destruct (Nat.ltb_spec after 3600); [injection E as <-; assumption|discriminate E].
Qed.

(** B11. Ending every song at the next booked minute gives a song whose
    introduction runs past the minute an end before its start. *)
Theorem bug_song_ends_before_it_starts :
  exists start length least day minute,
    let hard := deadline day None None None in
    let cut := deadline day None (Some minute) None in
    Nat.min (start + length) (lim_at cut) < start /\
    song_end start length least hard cut = start + length.
Proof.
  exists 1810, 240, 60, 4000, 1800. cbv zeta.
  split; [apply Nat.ltb_lt; reflexivity|reflexivity].
Qed.

(** A private question is still in the queue while the station waits
    for its recording. It cannot air, nor can a promised song replace it. *)
Record line := {
  ln_private : bool;
  ln_panel : bool;
  ln_linked : bool;
  ln_own_voice : bool
}.

Inductive following := Nobody | From_queue | Announced_song | Reply_chime.
Inductive pickup := No_pickup | Reply_on_air | Signed_off (ended : nat).

Record floor := {
  fl_line : option line;
  fl_announced : bool;
  fl_chime : bool;
  fl_question : bool;
  fl_pickup : pickup;
  fl_turn : bool
}.

Definition follows (f : floor) : following :=
  let next := if fl_chime f then Reply_chime else Nobody in
  match fl_line f with
  | Some l => if ln_private l then next else From_queue
  | None => if fl_announced f then Announced_song else next
  end.

Definition front (f : floor) : head :=
  match follows f with
  | Nobody => HD_none
  | From_queue =>
      match fl_line f with
      | Some l => if ln_linked l then HD_continues else HD_ready
      | None => HD_none
      end
  | Announced_song | Reply_chime => HD_continues
  end.

Definition answer_ready (f : floor) : bool :=
  match fl_line f with
  | Some l => negb (ln_private l) && ln_panel l
  | None => false
  end.

Definition waiting_for_host (now hold : nat) (p : pickup) : bool :=
  match p with
  | No_pickup => false
  | Reply_on_air => true
  | Signed_off ended => now <? ended + hold
  end.

Definition conversation (now hold : nat) (f : floor) : panel :=
  if answer_ready f then PA_answer_ready
  else if fl_question f then PA_waiting
  else if waiting_for_host now hold (fl_pickup f) then PA_pickup else PA_none.

Theorem a_private_question_is_never_offered :
  forall f l, fl_line f = Some l -> ln_private l = true ->
    follows f <> From_queue /\ follows f <> Announced_song /\ answer_ready f = false.
Proof.
  intros f l H P. unfold follows, answer_ready. rewrite H, P.
  destruct (fl_chime f); repeat split; discriminate.
Qed.

Theorem a_ready_answer_has_the_floor :
  forall f now hold, answer_ready f = true ->
    conversation now hold f = PA_answer_ready /\ follows f = From_queue.
Proof.
  intros f now hold E. unfold conversation. rewrite E. split; [reflexivity|].
  unfold answer_ready in E. unfold follows.
  destruct (fl_line f) as [l|]; [|discriminate E].
  destruct (ln_private l); [discriminate E|reflexivity].
Qed.

Theorem the_host_gets_no_extra_tick :
  forall ended hold, waiting_for_host (ended + hold) hold (Signed_off ended) = false.
Proof. intros. cbn [waiting_for_host]. apply Nat.ltb_irrefl. Qed.

Record programme := {
  pr_live : bool;
  pr_stopped_until : option nat;
  pr_stage : bool;
  pr_unfilled : bool;
  pr_booked : bool;
  pr_reading : bool;
  pr_host : bool
}.

Definition before_end (now : nat) (finish : option nat) : bool :=
  match finish with Some t => now <? t | None => false end.

Definition running (now : nat) (p : programme) : regime :=
  if pr_live p then
    if before_end now (pr_stopped_until p) || pr_stage p || pr_unfilled p
    then RG_held else RG_live
  else RG_off.

Definition format_of (p : programme) : slot :=
  if pr_reading p then SL_reading else if pr_host p then SL_hosted else SL_hostless.

Record requests := {
  rq_pending : bool;
  rq_recording : bool;
  rq_holds : bool;
  rq_reserved : bool
}.

Definition listener_turn (p : programme) (r : requests) : bool :=
  negb (pr_reading p) && rq_pending r &&
  (rq_recording r || rq_holds r || rq_reserved r).

(** A request at the programme start belongs to it. A request exactly
    [hold] ticks old no longer holds the floor. *)
Definition request_start (now start hold : nat) : nat :=
  Nat.max start (if now <? hold then 0 else S (now - hold)).

Theorem request_time_is_half_open :
  forall now start hold asked,
    request_start now start hold <= asked <-> start <= asked /\ now < asked + hold.
Proof.
  intros now start hold asked. unfold request_start.
  destruct (Nat.ltb_spec now hold); lia.
Qed.

(** A script reserves time only for its own pending request. An approved
    answer awaiting audio has its own deadline and does not block fill. *)
Definition reserves (since first : nat) (pending recording : bool) : bool :=
  pending && (since <=? first) && negb recording.

Theorem only_the_waiting_listener_can_reserve :
  forall since first pending recording,
    reserves since first pending recording = true <->
    pending = true /\ since <= first /\ recording = false.
Proof.
  intros. unfold reserves.
  rewrite !Bool.andb_true_iff, Nat.leb_le, Bool.negb_true_iff. tauto.
Qed.

Definition before_line (f : floor) : bool :=
  match fl_line f with
  | Some l => ln_own_voice l && negb (ln_panel l)
  | None => true
  end.

Definition welcomes (p : programme) (f : floor) (listener : bool) : bool :=
  pr_booked p && negb (pr_reading p) && pr_host p && negb listener && before_line f.

Record offers := {
  of_timed : option occurrence;
  of_opening : option nat;
  of_song : option nat;
  of_news : option nat;
  of_report : option nat;
  of_part : option nat;
  of_ambience : bool
}.

Definition world_of (scale now hold : nat) (cut : limit)
    (p : programme) (f : floor) (r : requests) (o : offers)
    (active : playing) (ends : option nat) : world :=
  let left := lim_at cut - now in
  let seconds := length_in scale left in
  let listener := listener_turn p r in
  {| w_regime := running now p;
     w_occurrence := of_timed o;
     w_slot := format_of p;
     w_head := front f;
     w_turn := fl_turn f;
     w_panel := conversation now hold f;
     w_air := if before_end now ends then active else PL_nothing;
     w_left := left / scale;
     w_opening := if welcomes p f listener then seconds (of_opening o) else None;
     w_song := seconds (of_song o);
     w_news := seconds (of_news o);
     w_report := seconds (of_report o);
     w_part := seconds (of_part o);
     w_ambience := of_ambience o;
     w_listener := listener |}.

Theorem a_reading_is_not_held_for_a_listener :
  forall p r, pr_reading p = true -> listener_turn p r = false.
Proof. intros p r H. unfold listener_turn. rewrite H. reflexivity. Qed.

Theorem an_opening_waits_for_a_listener :
  forall p f, welcomes p f true = false.
Proof.
  intros p f. unfold welcomes.
  destruct (pr_booked p), (pr_reading p), (pr_host p); reflexivity.
Qed.

Theorem the_previous_sound_has_ended :
  forall scale now hold cut p f r o active,
    w_air (world_of scale now hold cut p f r o active (Some now)) = PL_nothing.
Proof.
  intros. cbn [world_of w_air before_end]. rewrite Nat.ltb_irrefl. reflexivity.
Qed.

Theorem a_world_keeps_the_booking :
  forall scale now hold cut p f r o active ends,
    w_occurrence (world_of scale now hold cut p f r o active ends) = of_timed o.
Proof. reflexivity. Qed.

(** The material table supplies the ordinary sound and, when present,
    the rule for playing that recording between chapters. *)
Inductive reading_rule := Ordinary | Unslotted | Chapter.

Definition station_sound (air : playing) (rule : reading_rule)
    (booked chapter : bool) : option playing :=
  if chapter then
    match rule with
    | Chapter => Some PL_reading
    | Ordinary | Unslotted => None
    end
  else
    match rule with
    | Unslotted => if booked then Some air else Some PL_reading
    | Ordinary | Chapter => Some air
    end.

Definition unmarked (news guest track spot filled : bool) : playing :=
  if news then PL_news
  else if guest then PL_panel
  else if track then PL_song
  else if spot && filled then PL_timed else PL_queue.

Definition book_sound (read intro track song : bool) : bool :=
  read || intro || (track && song).

Theorem a_chapter_signal_is_part_of_the_reading : forall air booked,
  station_sound air Chapter booked true = Some PL_reading.
Proof. reflexivity. Qed.

Theorem only_a_chapter_signal_has_the_chapter_purpose : forall air rule booked sound,
  station_sound air rule booked true = Some sound ->
  rule = Chapter /\ sound = PL_reading.
Proof.
  intros air rule booked sound H. destruct rule; try discriminate H.
  inversion H. split; reflexivity.
Qed.

Theorem only_an_unslotted_ad_joins_the_book : forall booked,
  station_sound PL_timed Unslotted booked false = Some PL_reading <-> booked = false.
Proof. destruct booked; split; intros; try discriminate; reflexivity. Qed.

Theorem a_guest_never_turns_into_a_standby_id : forall track spot filled,
  unmarked false true track spot filled = PL_panel.
Proof. reflexivity. Qed.

Theorem a_book_song_is_a_track : forall track song,
  book_sound false false track song = true -> track = true /\ song = true.
Proof.
  intros track song H. change (track && song = true) in H.
  apply andb_true_iff in H. exact H.
Qed.

(** Only the newest active cue is visible. An external video carries
    audio when shown. A vault video carries its own audio. *)
Definition stage_audio (audio apple spotify video shown local_video : bool) : bool :=
  audio || apple || spotify || (video && shown) || local_video.

Theorem a_still_picture_leaves_the_microphone_free :
  forall shown, stage_audio false false false false shown false = false.
Proof. reflexivity. Qed.

Theorem a_hidden_video_alone_does_not_hold_the_microphone :
  stage_audio false false false true false false = false.
Proof. reflexivity. Qed.

Theorem the_stage_holds_only_an_audible_source :
  forall audio apple spotify video shown local_video,
    stage_audio audio apple spotify video shown local_video = true <->
    audio = true \/ apple = true \/ spotify = true \/
    (video = true /\ shown = true) \/ local_video = true.
Proof.
  intros. unfold stage_audio.
  repeat rewrite orb_true_iff. rewrite andb_true_iff. tauto.
Qed.
