(** A script can be accepted again while its voice is still being
    recorded. The old task must finish before another starts. Its
    refusal must not impose a pause on the new request. *)
From Stdlib Require Import Bool Arith Lia.

Inductive stage := Idle | Recording | Superseded.

Definition reset (s : stage) : stage :=
  match s with Idle => Idle | _ => Superseded end.

Definition due (s : stage) (live first approved : bool) (at_or_after : nat) (now : nat) : bool :=
  match s with
  | Idle => live && first && approved && (at_or_after <=? now)
  | Recording | Superseded => false
  end.

Definition working (s : stage) : bool :=
  match s with Recording => true | Idle | Superseded => false end.

Definition may_finish (s : stage) (same : bool) : bool := working s && same.

(** Count up to the ceiling. At one second per attempt even the
    slowest increase has reached the full pause by then. *)
Definition failures (limit previous : nat) : nat := Nat.min limit (S previous).

Definition pause (base limit count : nat) : nat := Nat.min limit (count * base).

Theorem only_one_voice_at_a_time : forall s live first approved target now,
    due s live first approved target now = true ->
    s = Idle /\ live = true /\ first = true /\ approved = true /\ target <= now.
Proof.
  intros s live first approved target now H.
  destruct s; simpl in H; try discriminate.
  rewrite !andb_true_iff, Nat.leb_le in H. intuition.
Qed.

Theorem a_pause_ends_at_its_boundary : forall target,
    due Idle true true true target target = true.
Proof. intros. simpl. apply Nat.leb_refl. Qed.

Theorem reapproval_waits_for_the_old_reading : forall s live first approved now,
    s <> Idle -> due (reset s) live first approved 0 now = false.
Proof. destruct s; intros; [congruence | reflexivity | reflexivity]. Qed.

Theorem only_the_current_attempt_can_finish : forall s same,
    may_finish s same = true <-> s = Recording /\ same = true.
Proof. destruct s, same; simpl; split; intros; intuition discriminate. Qed.

Theorem a_new_decision_discards_the_old_result : forall s same,
    may_finish (reset s) same = false.
Proof. destruct s; reflexivity. Qed.

Theorem failure_count_is_bounded : forall limit previous,
    failures limit previous <= limit.
Proof. intros. apply Nat.le_min_l. Qed.

Theorem retry_within_the_configured_limits : forall base limit previous,
    0 < base -> base <= limit ->
    base <= pause base limit (failures limit previous) <= limit.
Proof.
  intros base limit previous B L. unfold pause, failures.
  split; [apply Nat.min_glb; [exact L |] | apply Nat.le_min_l].
  assert (1 <= Nat.min limit (S previous)) as C by (apply Nat.min_glb; lia).
  pose proof (Nat.mul_le_mono_r _ _ base C). lia.
Qed.

Theorem a_new_failure_cannot_shorten_the_pause : forall base limit previous,
    previous <= limit ->
    pause base limit previous <= pause base limit (failures limit previous).
Proof.
  intros base limit previous H. unfold pause, failures.
  apply Nat.min_glb; [apply Nat.le_min_l |].
  eapply Nat.le_trans; [apply Nat.le_min_r |].
  apply Nat.mul_le_mono_r. apply Nat.min_glb; lia.
Qed.

(** Compare the end of an actual queued recording with the end of
    its programme. A handoff needs another clock tick. A promised
    recording may end exactly at its deadline. *)
Definition by_deadline (finish : nat) (limit : option nat) : bool :=
  match limit with Some t => finish <=? t | None => true end.

Definition room_to_speak (after_tick song_end : nat) (limit : option nat) : bool :=
  match limit with
  | Some t => (after_tick <? t) && (song_end <=? t)
  | None => true
  end.

Inductive capacity := Fits | Wait_for_room | Too_long.

Definition capacity_for (measured immediately projected : bool) : capacity :=
  if projected then Fits
  else if measured then
    if immediately then Wait_for_room else Too_long
  else Wait_for_room.

(** An answer can move ahead of a song in playout order. It must
    not cost a listener a recording that used to fit. *)
Definition displaces (without with_reply : nat) (limit : option nat) : bool :=
  match limit with
  | Some stop => (without <=? stop) && (stop <? with_reply)
  | None => false
  end.

Theorem an_introduction_leaves_the_listener_the_whole_recording : forall next finish stop,
  room_to_speak next finish (Some stop) = true <-> next < stop /\ finish <= stop.
Proof.
  intros. unfold room_to_speak. rewrite andb_true_iff, Nat.ltb_lt, Nat.leb_le. reflexivity.
Qed.

Theorem only_a_measured_recording_can_be_too_long : forall measured immediately projected,
    capacity_for measured immediately projected = Too_long <->
    measured = true /\ immediately = false /\ projected = false.
Proof. intros [] [] []; simpl; split; intros; intuition discriminate. Qed.

Theorem a_fit_uses_the_projected_start : forall measured immediately projected,
    capacity_for measured immediately projected = Fits <-> projected = true.
Proof. intros [] [] []; simpl; split; congruence. Qed.

Theorem an_existing_queue_alone_cannot_end_an_approval : forall measured,
    capacity_for measured true false = Wait_for_room.
Proof. intros []; reflexivity. Qed.

Theorem the_answer_must_be_what_pushes_the_song_past_handover :
  forall without with_reply stop,
    displaces without with_reply (Some stop) = true <->
    without <= stop /\ stop < with_reply.
Proof.
  intros. unfold displaces. rewrite andb_true_iff, Nat.leb_le, Nat.ltb_lt. reflexivity.
Qed.

Theorem a_continuous_channel_has_no_such_conflict :
  forall without with_reply, displaces without with_reply None = false.
Proof. reflexivity. Qed.

(** Only a guest answer can be moved between an introduction and the
    listener's song. Reservation checks also apply on an open channel. *)
Definition reserve_guest (answer buffer followup : bool) : bool :=
  answer && (buffer || followup).

Inductive placement :=
| In_place
| Wait_for_queue
| Cannot_finish
| Guest_booked
| Cuts_request.

Definition place (booked cuts : bool) (room : capacity) : placement :=
  match room with
  | Fits =>
    if booked then Guest_booked else if cuts then Cuts_request else In_place
  | Wait_for_room => Wait_for_queue
  | Too_long => Cannot_finish
  end.

Theorem the_station_only_reserves_a_held_guest : forall answer buffer followup,
    reserve_guest answer buffer followup = true <->
    answer = true /\ (buffer = true \/ followup = true).
Proof.
  intros. unfold reserve_guest. rewrite andb_true_iff, orb_true_iff. reflexivity.
Qed.

Theorem a_place_keeps_the_guest_and_the_listener_free : forall booked cuts room,
    place booked cuts room = In_place <->
    room = Fits /\ booked = false /\ cuts = false.
Proof. intros [] [] []; simpl; intuition congruence. Qed.

Theorem only_the_voice_can_be_too_long : forall booked cuts measured now later,
    place booked cuts (capacity_for measured now later) = Cannot_finish ->
    measured = true /\ now = false.
Proof. intros [] [] [] [] []; simpl; intuition congruence. Qed.

Theorem the_queue_cannot_revoke_an_approval : forall booked cuts measured,
    place booked cuts (capacity_for measured true false) = Wait_for_queue.
Proof. intros [] [] []; reflexivity. Qed.

(** An early question needs a direct wire when the answer must be
    reviewed. A guest's turn blocks music but preserves the approval. *)
Inductive invitation :=
| No_invitation
| On_start
| Prepare_now
| Missing_route.

Definition announce (asks review wired : bool) : invitation :=
  if asks then
    if wired then Prepare_now else if review then Missing_route else On_start
  else No_invitation.

Definition note_return (later buffer after_song : bool) : bool :=
  later && buffer && after_song.

Inductive release_action :=
| Keep_recording
| Postpone_recording
| Withdraw_recording.

Definition release_action_for (slot : placement) : release_action :=
  match slot with
  | In_place => Keep_recording
  | Cannot_finish => Withdraw_recording
  | Wait_for_queue | Guest_booked | Cuts_request => Postpone_recording
  end.

Theorem a_shared_route_never_prepares_a_question : forall asks review,
    announce asks review false <> Prepare_now.
Proof. intros [] []; discriminate. Qed.

Theorem a_reviewed_question_needs_a_private_route : forall wired,
    announce true true wired = Prepare_now \/ announce true true wired = Missing_route.
Proof. intros []; simpl; auto. Qed.

Theorem only_a_later_turn_can_note_a_song : forall later buffer after_song,
    note_return later buffer after_song = true ->
    later = true /\ buffer = true /\ after_song = true.
Proof. intros [] [] []; simpl; intuition congruence. Qed.

Theorem queueing_and_withdrawal_do_not_overlap : forall p,
    release_action_for p = Keep_recording <-> p = In_place.
Proof. intros []; simpl; split; congruence. Qed.

Theorem the_request_keeps_the_decision : release_action_for Cuts_request = Postpone_recording.
Proof. reflexivity. Qed.

(** Facts which cannot affect placement must not require another read. *)
Definition check_booking (room : capacity) :=
  match room with Fits => true | _ => false end.

Definition check_requests (room : capacity) (busy panel : bool) :=
  if busy then false else check_booking room && panel.

Theorem omitted_reads_preserve_placement : forall room busy panel cuts,
  let checked := check_booking room && busy in
  place checked (check_requests room checked panel && cuts) room =
  place busy (panel && cuts) room.
Proof. intros [] [] [] []; reflexivity. Qed.
(** A plain pick may be cut short at the boundary. A listener's
    requested track must play to the end. Neither starts at handover. *)
Definition song_fits (requested : bool) (start finish : nat) (limit : option nat) :=
  room_to_speak start (if requested then finish else start) limit.

Theorem a_listener_gets_the_entire_song : forall start finish limit,
    song_fits true start finish (Some limit) = true <->
    start < limit /\ finish <= limit.
Proof.
  intros. unfold song_fits, room_to_speak.
  rewrite andb_true_iff, Nat.ltb_lt, Nat.leb_le. reflexivity.
Qed.

Theorem an_unrequested_song_still_begins_before_handover : forall start finish limit,
    song_fits false start finish (Some limit) = true <-> start < limit.
Proof.
  intros. unfold song_fits, room_to_speak.
  rewrite andb_true_iff, Nat.ltb_lt, Nat.leb_le. lia.
Qed.

(** Only a script can supply the guest and prompt again at first play.
    An immediate question must persist now, even on a shared line. *)
Definition register_question (scripted : bool) (route : invitation) :=
  match route with
  | No_invitation => false
  | On_start => if scripted then false else true
  | Prepare_now => true
  | Missing_route => false
  end.

Theorem an_immediate_question_survives_the_queue : forall wired,
    register_question false (announce true false wired) = true.
Proof. intros []; reflexivity. Qed.

Theorem a_script_can_wait_for_the_shared_line :
    register_question true (announce true false false) = false.
Proof. reflexivity. Qed.

Theorem an_unroutable_question_is_never_recorded : forall scripted,
    register_question scripted Missing_route = false.
Proof. reflexivity. Qed.

(** The introduction itself fits, but the guest may have moved its
    song later. An absent or displaced selection is a queue refusal. *)
Definition with_selection (reachable : bool) := capacity_for true true reachable.

Theorem a_queued_pair_requires_the_song : forall busy cuts reachable,
    place busy cuts (with_selection reachable) = In_place -> reachable = true.
Proof. intros busy cuts []; simpl; intro H; [reflexivity | discriminate H]. Qed.

Theorem a_missing_song_never_withdraws_the_approval : forall busy cuts,
    release_action_for (place busy cuts (with_selection false)) = Postpone_recording.
Proof. intros. reflexivity. Qed.

Theorem an_intervening_line_cannot_take_the_listeners_time : forall start finish limit,
    limit < finish -> with_selection (song_fits true start finish (Some limit)) = Wait_for_room.
Proof.
  intros start finish limit late.
  assert (H : song_fits true start finish (Some limit) = false).
  { destruct (song_fits true start finish (Some limit)) eqn:ok.
    - apply a_listener_gets_the_entire_song in ok. lia.
    - reflexivity. }
  rewrite H. reflexivity.
Qed.
