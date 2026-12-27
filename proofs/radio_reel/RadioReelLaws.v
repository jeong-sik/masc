(** The station's approved recordings (radio RFC #60381, section 4).
    The sound reader supplies measured lengths and the station's local
    calendar. An occurrence is a real Unix second, including either side
    of a repeated local minute. *)

From Stdlib Require Import Bool PeanoNat Lia.

Inductive kind := Bumper | Promo | Ad | Campaign | Original.
Inductive role := Notice | Booked | Introduced.

Definition purpose (k : kind) : role :=
  match k with
  | Bumper | Promo => Notice
  | Ad | Campaign => Booked
  | Original => Introduced
  end.

(** [dated] means both boundaries are given. [listed] checks the
    declared minute against the station's minutes, where configured. *)
Definition accepts (k : kind) (minute dated listed music : bool) : bool :=
  match purpose k with
  | Notice => negb minute && negb music
  | Booked => minute && dated && listed && negb music
  | Introduced => negb minute && music
  end.

Theorem every_booking_names_a_valid_minute_and_a_period :
  forall k minute dated listed music,
    purpose k = Booked -> accepts k minute dated listed music = true ->
    minute = true /\ dated = true /\ listed = true /\ music = false.
Proof.
  intros k minute dated listed music H. unfold accepts. rewrite H.
  rewrite !andb_true_iff, negb_true_iff. tauto.
Qed.

Theorem only_an_original_contains_music :
  forall k minute dated listed music,
    accepts k minute dated listed music = true ->
    (music = true <-> k = Original).
Proof.
  intros k minute dated listed music.
  destruct k, music; cbn; rewrite ?andb_false_r; intuition discriminate.
Qed.

Theorem a_notice_never_names_a_minute :
  forall k minute dated listed music,
    purpose k = Notice -> accepts k minute dated listed music = true ->
    minute = false.
Proof.
  intros k minute dated listed music H. unfold accepts. rewrite H.
  rewrite andb_true_iff, negb_true_iff. tauto.
Qed.

(** A suspended reel may let an unrestricted notice finish. The station
    cannot start any of its recordings while it is suspended. *)
Definition evergreen (k : kind) (bounded targeted : bool) : bool :=
  match purpose k with
  | Notice => negb bounded && negb targeted
  | Booked | Introduced => false
  end.

Definition permitted (suspended continuing unrestricted : bool) : bool :=
  negb suspended || (continuing && unrestricted).

Theorem suspension_bars_new_starts :
  forall unrestricted, permitted true false unrestricted = false.
Proof. intros. reflexivity. Qed.

Theorem suspension_only_spares_an_unrestricted_notice :
  forall k bounded targeted,
    permitted true true (evergreen k bounded targeted) = true ->
    purpose k = Notice /\ bounded = false /\ targeted = false.
Proof.
  intros k bounded targeted. unfold permitted, evergreen.
  destruct (purpose k); cbn; try discriminate.
  rewrite andb_true_iff, !negb_true_iff. intuition.
Qed.

(** A start is inclusive. The end is exclusive. [whole] includes a
    recording whose last instant is the specified boundary. The caller
    checks all the calendar months touched by the occupied interval. *)
Definition covers (channel begun whole months : bool) : bool :=
  channel && begun && whole && months.

Theorem the_entire_recording_is_allowed :
  forall channel begun whole months,
    covers channel begun whole months = true <->
    channel = true /\ begun = true /\ whole = true /\ months = true.
Proof. intros. unfold covers. rewrite !andb_true_iff. tauto. Qed.

Definition within (slot now width : nat) : bool :=
  (slot <=? now) && (now <? slot + width).

Theorem the_closing_second_is_outside :
  forall slot now width, within slot now width = true <-> slot <= now < slot + width.
Proof. intros. unfold within. rewrite andb_true_iff, Nat.leb_le, Nat.ltb_lt. tauto. Qed.

(** An ad starting late still belongs to the campaign at the instant
    when the minute opened. The minutes of the station can coalesce
    several such bookings into one occurrence. *)
Definition due (slot now width : nat) (opened allowed : bool) : bool :=
  within slot now width && opened && allowed.

Theorem a_late_start_cannot_backdate_a_campaign :
  forall slot now width opened allowed,
    due slot now width opened allowed = true ->
    slot <= now < slot + width /\ opened = true /\ allowed = true.
Proof.
  intros. unfold due in H.
  rewrite !andb_true_iff, the_closing_second_is_outside in H. tauto.
Qed.

Definition unserved (served : option nat) (slot : nat) : bool :=
  match served with
  | None => true
  | Some last => last <? slot
  end.

Definition playable (served : option nat) (slot : nat) (rested fits : bool) : bool :=
  unserved served slot && rested && fits.

Theorem a_served_booking_never_plays_again :
  forall last slot rested fits,
    playable (Some last) slot rested fits = true -> last < slot.
Proof.
  intros last slot rested fits. unfold playable, unserved.
  rewrite !andb_true_iff, Nat.ltb_lt. tauto.
Qed.

Theorem each_booking_fits_and_has_rested :
  forall served slot rested fits,
    playable served slot rested fits = true -> rested = true /\ fits = true.
Proof.
  intros served slot rested fits. unfold playable. rewrite !andb_true_iff. tauto.
Qed.

(** A planning view can include a dated recording with no suitable
    programme. It counts as stock only after a whole play fits. *)
Definition in_month (supplied targeted month overlaps : bool) : bool :=
  supplied && targeted && month && overlaps.

Theorem the_calendar_only_lists_recoverable_recordings :
  forall supplied targeted month overlaps,
    in_month supplied targeted month overlaps = true <->
    supplied = true /\ targeted = true /\ month = true /\ overlaps = true.
Proof. intros. unfold in_month. rewrite !andb_true_iff. tauto. Qed.

Definition fits_day (continuous music complete allowed : bool) : bool :=
  allowed && (complete || (continuous && negb music)).

Theorem a_scheduled_programme_needs_the_whole_recording :
  forall music complete allowed,
    fits_day false music complete allowed = true ->
    complete = true /\ allowed = true.
Proof. destruct music, complete, allowed; cbn; intuition discriminate. Qed.

Theorem music_stops_at_the_end_of_the_day :
  forall continuous allowed, fits_day continuous true false allowed = false.
Proof. destruct continuous, allowed; reflexivity. Qed.

Theorem a_continuous_notice_may_finish_tomorrow :
  fits_day true false false true = true.
Proof. reflexivity. Qed.

(** Every candidate in a run of hourly bookings must be distinct
    when the first start plus rest reaches the end of the last
    grace period. The end itself is excluded. *)
Definition inside_rest (early late width rest : nat) : bool :=
  late + width <=? early + rest.

Theorem one_recording_cannot_cover_both_bookings :
  forall early late width rest x y,
    inside_rest early late width rest = true ->
    early <= x -> within late y width = true ->
    y < x + rest.
Proof.
  intros early late width rest x y H X Y.
  unfold inside_rest in H. apply Nat.leb_le in H.
  apply the_closing_second_is_outside in Y. lia.
Qed.

(** Count distinct recordings across all the opportunities in the
    run. Keep the first example of the greatest unavoidable shortage.
    Adding more recordings, even ones that would not fit before a
    handover, can only reduce the reported shortage. *)
Definition stronger (slots recordings missing : nat) : bool :=
  recordings + missing <? slots.

Theorem a_report_needs_more_slots_than_recordings :
  forall slots recordings missing,
    stronger slots recordings missing = true -> recordings < slots.
Proof.
  intros slots recordings missing H. unfold stronger in H.
  apply Nat.ltb_lt in H. lia.
Qed.

Theorem a_larger_pool_cannot_invent_a_shortage :
  forall slots small large missing,
    small <= large -> stronger slots large missing = true ->
    stronger slots small missing = true.
Proof.
  intros slots small large missing S H. unfold stronger in *.
  apply Nat.ltb_lt in H. apply Nat.ltb_lt. lia.
Qed.

Theorem an_equal_shortage_keeps_the_earlier_report :
  forall recordings missing,
    stronger (recordings + missing) recordings missing = false.
Proof. intros. unfold stronger. apply Nat.ltb_irrefl. Qed.

(** One alert covers three months of a channel.
    A material page belongs to a particular month of that alert. *)
Definition scheduled (enabled programmes continuous : bool) : bool :=
  enabled && (programmes || continuous).

Definition current (roster library today : bool) : bool :=
  roster && library && today.

Definition page (continuation named same : bool) : bool :=
  if named then same else negb continuation.

Theorem a_closed_channel_has_no_forecast :
  forall programmes continuous, scheduled false programmes continuous = false.
Proof. reflexivity. Qed.

Theorem a_forecast_needs_all_its_original_inputs :
  forall roster library today, current roster library today = true <->
    roster = true /\ library = true /\ today = true.
Proof. intros. unfold current. rewrite !andb_true_iff. tauto. Qed.

Theorem continuing_needs_the_same_month_edition :
  forall named same, page true named same = true <-> named = true /\ same = true.
Proof. destruct named, same; cbn; intuition discriminate. Qed.

Theorem a_stale_edition_cannot_even_open_a_first_page :
  forall continuation, page continuation true false = false.
Proof. reflexivity. Qed.

Theorem an_unnamed_first_page_opens :
  forall same, page false false same = true.
Proof. reflexivity. Qed.

(** Only the recordings that can actually play on this channel at the
    instant of the read contribute to its supply. A booked campaign
    cannot fill the place of an untimed announcement. *)
Record supply := Supply { has_notice : bool; has_music : bool }.

Definition empty_supply := Supply false false.

Definition include_kind (seen : supply) (k : kind) :=
  match purpose k with
  | Notice => Supply true (has_music seen)
  | Introduced => Supply (has_notice seen) true
  | Booked => seen
  end.

Definition ready (seen : supply) :=
  has_notice seen && has_music seen.

Theorem a_booking_never_fills_a_gap :
  forall seen k, purpose k = Booked -> include_kind seen k = seen.
Proof. intros seen k H. unfold include_kind. rewrite H. reflexivity. Qed.

Theorem one_kind_cannot_supply_a_station :
  forall k, ready (include_kind empty_supply k) = false.
Proof. intros []; reflexivity. Qed.

Theorem readiness_requires_both_kinds :
  forall seen, ready seen = true <-> has_notice seen = true /\ has_music seen = true.
Proof. intros. apply andb_true_iff. Qed.

Theorem either_order_can_supply_the_channel :
  forall notice music,
    purpose notice = Notice -> purpose music = Introduced ->
    ready (include_kind (include_kind empty_supply notice) music) = true /\
    ready (include_kind (include_kind empty_supply music) notice) = true.
Proof.
  intros notice music N M. unfold include_kind. rewrite N, M. split; reflexivity.
Qed.
