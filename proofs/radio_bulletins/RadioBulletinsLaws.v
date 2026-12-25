(** Reports that a radio station records and reads by itself: the weather of
    the country, with an ending for every city, and the traffic.

    A report is out of date within the hour, and it is recorded while the
    station is on air. These rules say which recording may start, which one
    takes the place of another, and how long a listener can still get it. *)

From Stdlib Require Import List Bool PeanoNat Lia.
Import ListNotations.

(** ---- What may start ---- *)

(** A recording of so many milliseconds about something that holds [from] one
    instant and [ends] at another. [room] is the time that is left before
    whatever comes next, if anything does. *)
Definition fits (from ends lasts now : nat) (room : option nat) : bool :=
  ((from <=? now) && (now + lasts <=? ends)) &&
  match room with
  | Some gap => lasts <=? gap
  | None => true
  end.

Theorem a_report_is_read_while_it_holds_and_leaves_in_time :
  forall from ends lasts now room,
  fits from ends lasts now room = true <->
  from <= now /\ now + lasts <= ends /\
  (forall gap, room = Some gap -> lasts <= gap).
Proof.
  intros from ends lasts now room. unfold fits.
  rewrite !andb_true_iff, !Nat.leb_le.
  destruct room as [gap|]; cbv beta iota.
  - rewrite Nat.leb_le. split.
    + intros [[Hfrom Hends] Hgap].
      split; [exact Hfrom|]. split; [exact Hends|].
      intros other Hother. injection Hother as <-. exact Hgap.
    + intros [Hfrom [Hends Hgap]].
      split; [split; assumption|]. exact (Hgap gap eq_refl).
  - split.
    + intros [[Hfrom Hends] _].
      split; [exact Hfrom|]. split; [exact Hends|].
      intros other Hother. discriminate Hother.
    + intros [Hfrom [Hends _]].
      split; [split; assumption|reflexivity].
Qed.

(** ---- Who waits for a report ---- *)

(** A channel with room for a report that the station does not have asks for
    one, for as long as the room is there and never for longer than
    [longest]. Nothing is recorded that nobody asks for. *)
Definition asks_until (longest now room : nat) : nat :=
  now + Nat.min longest room.

Definition asks (now : nat) (asked : option nat) : bool :=
  match asked with
  | Some limit => now <? limit
  | None => false
  end.

Theorem nothing_is_recorded_for_a_gap_that_closed :
  forall longest early room now,
  asks now (Some (asks_until longest early room)) = true ->
  now < early + room /\ now < early + longest.
Proof.
  intros longest early room now H. unfold asks, asks_until in H.
  cbv beta iota in H.
  apply Nat.ltb_lt in H.
  pose proof (Nat.le_min_l longest room) as Hlongest.
  pose proof (Nat.le_min_r longest room) as Hroom. lia.
Qed.

Theorem nobody_is_asked_for_a_channel_that_did_not_ask :
  forall now, asks now None = false.
Proof. reflexivity. Qed.

(** ---- Recordings of one hour ---- *)

(** What listeners can hear of one measurement: the file that everybody gets,
    and the places that have an ending of their own. *)
Record edition (F : Type) := {
  ed_hour : nat;
  ed_file : F;
  ed_places : list nat
}.
Arguments ed_hour {F} _.
Arguments ed_file {F} _.
Arguments ed_places {F} _.

Definition known (places : list nat) (place : nat) : bool :=
  existsb (Nat.eqb place) places.

(** A place that had no ending so far. *)
Definition adds (old fresh : list nat) : bool :=
  existsb (fun place => negb (known old place)) fresh.

Definition takes_over {F : Type} (same : F -> F -> bool)
  (latest : option (edition F)) (fresh : edition F) : bool :=
  match latest with
  | None => true
  | Some old =>
    (ed_hour old <? ed_hour fresh) ||
    ((ed_hour old =? ed_hour fresh) &&
     (negb (same (ed_file old) (ed_file fresh)) ||
      adds (ed_places old) (ed_places fresh)))
  end.

Lemma known_iff : forall places place,
  known places place = true <-> In place places.
Proof.
  intros places place. unfold known. rewrite existsb_exists. split.
  - intros [other [Hother Hsame]]. apply Nat.eqb_eq in Hsame.
    subst other. exact Hother.
  - intros Hplace. exists place. split; [exact Hplace|].
    apply Nat.eqb_refl.
Qed.

Lemma nothing_added : forall old fresh,
  adds old fresh = false <-> incl fresh old.
Proof.
  intros old fresh. unfold adds. split.
  - intros Hnone place Hplace. apply known_iff.
    destruct (known old place) eqn:Hknown; [reflexivity|].
    assert (Hadded : existsb (fun p => negb (known old p)) fresh = true).
    { apply existsb_exists. exists place. split; [exact Hplace|].
      cbv beta. rewrite Hknown. reflexivity. }
    rewrite Hadded in Hnone. discriminate Hnone.
  - intros Hall.
    destruct (existsb (fun p => negb (known old p)) fresh) eqn:Hadded;
      [|reflexivity].
    apply existsb_exists in Hadded.
    destruct Hadded as [place [Hplace Hnew]]. cbv beta in Hnew.
    apply Hall in Hplace. apply known_iff in Hplace.
    rewrite Hplace in Hnew. discriminate Hnew.
Qed.

Theorem no_earlier_hour_comes_back :
  forall (F : Type) (same : F -> F -> bool) (old fresh : edition F),
  takes_over same (Some old) fresh = true -> ed_hour old <= ed_hour fresh.
Proof.
  intros F same old fresh H. unfold takes_over in H.
  cbv beta iota in H.
  apply orb_true_iff in H. destruct H as [Hlater|Hequal].
  - apply Nat.ltb_lt in Hlater. lia.
  - apply andb_true_iff in Hequal. destruct Hequal as [Hhour _].
    apply Nat.eqb_eq in Hhour. lia.
Qed.

Theorem a_later_hour_always_takes_over :
  forall (F : Type) (same : F -> F -> bool) (old fresh : edition F),
  ed_hour old < ed_hour fresh -> takes_over same (Some old) fresh = true.
Proof.
  intros F same old fresh H. unfold takes_over.
  cbv beta iota.
  apply orb_true_iff. left. apply Nat.ltb_lt. exact H.
Qed.

Theorem a_refused_recording_has_nothing_for_a_listener :
  forall (F : Type) (same : F -> F -> bool) (old fresh : edition F),
  takes_over same (Some old) fresh = false ->
  ed_hour fresh < ed_hour old \/
  (ed_hour fresh = ed_hour old /\
   same (ed_file old) (ed_file fresh) = true /\
   incl (ed_places fresh) (ed_places old)).
Proof.
  intros F same old fresh H. unfold takes_over in H.
  cbv beta iota in H.
  apply orb_false_iff in H. destruct H as [Hlater Hequal].
  apply Nat.ltb_ge in Hlater. apply andb_false_iff in Hequal.
  destruct Hequal as [Hhour|Hnew].
  - apply Nat.eqb_neq in Hhour. left. lia.
  - apply orb_false_iff in Hnew. destruct Hnew as [Hfile Hplaces].
    apply negb_false_iff in Hfile. apply nothing_added in Hplaces.
    destruct (Nat.eq_dec (ed_hour fresh) (ed_hour old)) as [Hsame|Hother].
    + right. split; [exact Hsame|]. split; [exact Hfile|exact Hplaces].
    + left. lia.
Qed.

(** ---- How long a recording can be fetched ---- *)

(** Another channel, or a receiver that is behind, may still play the one
    before. *)
Definition lives {F : Type} (same : F -> F -> bool) (lasts : nat)
  (fresh cut : edition F) : bool :=
  (ed_hour fresh <? ed_hour cut + lasts) &&
  negb (same (ed_file cut) (ed_file fresh)).

Definition served {F : Type} (same : F -> F -> bool) (lasts : nat)
  (cuts : list (edition F)) (fresh : edition F) : list (edition F) :=
  fresh :: filter (lives same lasts fresh) cuts.

Theorem what_a_listener_may_still_hear_stays :
  forall (F : Type) (same : F -> F -> bool) (lasts : nat)
         (cuts : list (edition F)) (fresh cut : edition F) (now : nat),
  In cut cuts -> ed_hour fresh <= now -> now < ed_hour cut + lasts ->
  same (ed_file cut) (ed_file fresh) = false ->
  In cut (served same lasts cuts fresh).
Proof.
  intros F same lasts cuts fresh cut now Hcut Hfresh Hcurrent Hfile.
  unfold served. right. apply filter_In. split; [exact Hcut|].
  unfold lives. apply andb_true_iff. split.
  - apply Nat.ltb_lt. lia.
  - apply negb_true_iff. exact Hfile.
Qed.

Theorem nothing_out_of_date_is_kept :
  forall (F : Type) (same : F -> F -> bool) (lasts : nat)
         (cuts : list (edition F)) (fresh cut : edition F),
  In cut (served same lasts cuts fresh) ->
  cut = fresh \/ ed_hour fresh < ed_hour cut + lasts.
Proof.
  intros F same lasts cuts fresh cut H. unfold served in H.
  destruct H as [Hfresh|Hkept].
  - left. symmetry. exact Hfresh.
  - right. apply filter_In in Hkept. destruct Hkept as [_ Hlives].
    unfold lives in Hlives. apply andb_true_iff in Hlives.
    destruct Hlives as [Hhour _]. apply Nat.ltb_lt in Hhour. exact Hhour.
Qed.

(** ---- When to publish what is there ---- *)

(** The endings take minutes. What there is of them is published [first]
    milliseconds after the start, with or without one, and then after every
    [round] of further places. *)
Definition shares (round first : nat) (shared : bool) (waited more : nat)
  : bool :=
  (round <=? more) || (negb shared && (first <=? waited)).

Theorem the_country_does_not_wait_for_its_cities :
  forall round first waited more,
  first <= waited -> shares round first false waited more = true.
Proof.
  intros round first waited more H. unfold shares.
  apply orb_true_iff. right. apply andb_true_iff.
  split; [reflexivity|]. apply Nat.leb_le. exact H.
Qed.

Theorem later_only_a_whole_round_is_published :
  forall round first waited more,
  shares round first true waited more = true <-> round <= more.
Proof.
  intros round first waited more. unfold shares.
  rewrite orb_true_iff, Nat.leb_le. split.
  - intros [Hround|Hnever]; [exact Hround|discriminate Hnever].
  - intros Hround. left. exact Hround.
Qed.

(** ---- After a failure ---- *)

Definition doubled (seconds : nat) : nat := seconds + seconds.

(** The time before the next attempt, after so many failures in a row. *)
Fixpoint pause (shortest longest failures : nat) : nat :=
  match failures with
  | 0 => Nat.min longest shortest
  | S less => Nat.min longest (doubled (pause shortest longest less))
  end.

Theorem a_pause_is_never_longer_than_allowed :
  forall shortest longest failures,
  pause shortest longest failures <= longest.
Proof.
  intros shortest longest failures.
  destruct failures as [|less]; cbn [pause]; apply Nat.le_min_l.
Qed.

Theorem another_failure_never_shortens_the_pause :
  forall shortest longest failures,
  pause shortest longest failures <= pause shortest longest (S failures).
Proof.
  intros shortest longest failures.
  pose proof (a_pause_is_never_longer_than_allowed
                shortest longest failures) as H.
  cbn [pause]. apply Nat.min_glb; [exact H|]. unfold doubled. lia.
Qed.
