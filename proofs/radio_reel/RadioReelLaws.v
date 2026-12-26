(** The station's approved recordings (radio RFC #60381, section 4).
    The sound reader supplies measured lengths and the station's local
    calendar. An occurrence is a real Unix second, including either side
    of a repeated local minute. *)

From Stdlib Require Import Bool PeanoNat.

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
