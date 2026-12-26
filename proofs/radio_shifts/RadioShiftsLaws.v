(** Who holds a programme of a radio station.

    A shift gives one programme of one channel to a presenter. This says which
    bookings and changes a station takes, whether a presenter held or let go of
    a programme, what a change means for the words already on the air, and when
    nobody of the standby roster is left to ask. Starts and ends are whole
    seconds. Other instants are compared only with each other, in whatever unit
    the caller counts them. *)

From Stdlib Require Import String List Bool Arith Lia.
Import ListNotations.

Inductive status :=
| Invited
| Committed
| On_air
| Completed
| Declined
| Released
| Superseded.

Definition same_status (a b : status) : bool :=
  match a, b with
  | Invited, Invited
  | Committed, Committed
  | On_air, On_air
  | Completed, Completed
  | Declined, Declined
  | Released, Released
  | Superseded, Superseded => true
  | _, _ => false
  end.

(** Whether the presenter is expected in the studio. *)
Definition holds (s : status) : bool :=
  match s with
  | Committed | On_air => true
  | Invited | Completed | Declined | Released | Superseded => false
  end.

Record shift := {
  sh_id : string;
  sh_channel : string;
  sh_start : nat;
  sh_end : nat;
  sh_title : string;
  sh_host : string;
  sh_status : status;
  sh_note : string;
  sh_roster : bool   (* the timetable made it; nobody booked it *)
}.

(** ---- One presenter, one channel ---- *)

Definition meets (a b : shift) : bool :=
  (sh_start a <? sh_end b) && (sh_start b <? sh_end a).

Definition clash (a b : shift) : bool :=
  holds (sh_status a) && holds (sh_status b)
  && String.eqb (sh_host a) (sh_host b)
  && negb (String.eqb (sh_channel a) (sh_channel b))
  && meets a b.

Definition elsewhere (book : list shift) (s : shift) : option shift :=
  find (clash s) book.

(** A channel has one shift from each instant. *)
Definition same_place (a b : shift) : bool :=
  String.eqb (sh_channel a) (sh_channel b) && (sh_start a =? sh_start b).

Definition written (s : shift) (book : list shift) : list shift :=
  s :: filter (fun o => negb (same_place s o)) book.

Definition nobody_in_two_places (book : list shift) : Prop :=
  forall a b, In a book -> In b book -> clash a b = false.

Lemma clash_sym : forall a b, clash a b = clash b a.
Proof.
  intros a b. unfold clash, meets.
  rewrite (String.eqb_sym (sh_host a) (sh_host b)).
  rewrite (String.eqb_sym (sh_channel a) (sh_channel b)).
  destruct (holds (sh_status a)), (holds (sh_status b)),
    (String.eqb (sh_host b) (sh_host a)),
    (String.eqb (sh_channel b) (sh_channel a)),
    (sh_start a <? sh_end b), (sh_start b <? sh_end a); reflexivity.
Qed.

Lemma no_clash_with_itself : forall s, clash s s = false.
Proof.
  intros s. unfold clash. rewrite (String.eqb_refl (sh_channel s)).
  cbn [negb]. rewrite andb_false_r. reflexivity.
Qed.

Lemma what_a_clash_looks_at :
  forall a b o,
    sh_channel a = sh_channel b -> sh_start a = sh_start b ->
    sh_end a = sh_end b -> sh_host a = sh_host b ->
    sh_status a = sh_status b -> clash a o = clash b o.
Proof.
  intros a b o Hc Hs He Hh Ht. unfold clash, meets.
  rewrite Hc, Hs, He, Hh, Ht. reflexivity.
Qed.

Lemma a_free_shift_can_be_written :
  forall book s,
    nobody_in_two_places book ->
    (forall o, In o book -> clash s o = false) ->
    nobody_in_two_places (written s book).
Proof.
  intros book s Hbook Hs a b Ha Hb.
  unfold written in Ha, Hb. cbn [In] in Ha, Hb.
  destruct Ha as [Ha | Ha]; destruct Hb as [Hb | Hb].
  - subst a. subst b. apply no_clash_with_itself.
  - subst a. apply filter_In in Hb. destruct Hb as [Hb _]. exact (Hs b Hb).
  - subst b. apply filter_In in Ha. destruct Ha as [Ha _].
    rewrite clash_sym. exact (Hs a Ha).
  - apply filter_In in Ha. destruct Ha as [Ha _].
    apply filter_In in Hb. destruct Hb as [Hb _]. exact (Hbook a b Ha Hb).
Qed.

Lemma nobody_elsewhere :
  forall book s o, elsewhere book s = None -> In o book -> clash s o = false.
Proof.
  intros book s o Hn Ho. exact (find_none (clash s) book Hn o Ho).
Qed.

Lemma somebody_elsewhere :
  forall book s o,
    elsewhere book s = Some o ->
    In o book /\ sh_host o = sh_host s /\ sh_channel o <> sh_channel s
    /\ sh_start s < sh_end o /\ sh_start o < sh_end s.
Proof.
  intros book s o Hf. unfold elsewhere in Hf. apply find_some in Hf.
  destruct Hf as [Hin Hc]. unfold clash, meets in Hc.
  apply andb_true_iff in Hc. destruct Hc as [Hc Hm].
  apply andb_true_iff in Hc. destruct Hc as [Hc Hch].
  apply andb_true_iff in Hc. destruct Hc as [_ Hh].
  apply andb_true_iff in Hm. destruct Hm as [H1 H2].
  apply String.eqb_eq in Hh. apply Nat.ltb_lt in H1. apply Nat.ltb_lt in H2.
  split; [exact Hin |]. split; [symmetry; exact Hh |].
  split; [| split; [exact H1 | exact H2]].
  intros He. rewrite He in Hch. rewrite String.eqb_refl in Hch.
  discriminate Hch.
Qed.

(** The records are asked only for the hours of the same presenter. *)
Definition near (s o : shift) : bool :=
  String.eqb (sh_host s) (sh_host o) && meets s o.

Theorem the_presenters_own_hours_are_enough :
  forall book s, elsewhere (filter (near s) book) s = elsewhere book s.
Proof.
  intros book s. unfold elsewhere.
  induction book as [| o rest IH]; [reflexivity |].
  cbn [filter find]. destruct (clash s o) eqn:Hc.
  - assert (near s o = true) as Hn.
    { unfold clash in Hc. unfold near.
      apply andb_true_iff in Hc. destruct Hc as [Hc Hm].
      apply andb_true_iff in Hc. destruct Hc as [Hc _].
      apply andb_true_iff in Hc. destruct Hc as [_ Hh].
      rewrite Hh, Hm. reflexivity. }
    rewrite Hn. cbn [find]. rewrite Hc. reflexivity.
  - destruct (near s o); [| exact IH].
    cbn [find]. rewrite Hc. exact IH.
Qed.

(** ---- A booking ---- *)

Inductive booking :=
| Refused (other : shift)        (* its presenter has that time elsewhere *)
| Known (kept : shift)           (* it says nothing new *)
| Confirmed (was kept : shift)   (* its programme and presenter stay *)
| Assigned (anew : shift).

Definition same_programme (a b : shift) : bool :=
  String.eqb (sh_host a) (sh_host b) && (sh_end a =? sh_end b)
  && String.eqb (sh_title a) (sh_title b).

Definition says_the_same (a b : shift) : bool :=
  same_programme a b && same_status (sh_status a) (sh_status b)
  && String.eqb (sh_note a) (sh_note b)
  && (if sh_roster a then sh_roster b else negb (sh_roster b)).

(** A confirmation or a new note is no handover: the shift keeps its id, and
    with it what its presenter was asked and has aired. *)
Definition confirmed (known asked : shift) : shift :=
  {| sh_id := sh_id known; sh_channel := sh_channel known;
     sh_start := sh_start known; sh_end := sh_end known;
     sh_title := sh_title known; sh_host := sh_host known;
     sh_status := sh_status asked; sh_note := sh_note asked;
     sh_roster := sh_roster asked |}.

Definition placed (book : list shift) (known : option shift) (asked : shift)
  : booking :=
  match elsewhere book asked with
  | Some other => Refused other
  | None =>
      match known with
      | Some k =>
          if holds (sh_status k) && holds (sh_status asked)
             && same_programme k asked
          then Confirmed k (confirmed k asked)
          else Assigned asked
      | None => Assigned asked
      end
  end.

(** [known] is the shift that has the place now. *)
Definition booked (book : list shift) (known : option shift) (asked : shift)
  : booking :=
  match known with
  | Some k => if says_the_same k asked then Known k else placed book known asked
  | None => placed book known asked
  end.

Definition after_booking (b : booking) (book : list shift) : list shift :=
  match b with
  | Refused _ | Known _ => book
  | Confirmed _ s | Assigned s => written s book
  end.

Lemma a_placed_shift_is_free :
  forall book known asked,
    nobody_in_two_places book ->
    (forall k, known = Some k -> same_place k asked = true) ->
    nobody_in_two_places (after_booking (placed book known asked) book).
Proof.
  intros book known asked Hbook Hplace. unfold placed.
  destruct (elsewhere book asked) as [other |] eqn:E; [exact Hbook |].
  assert (nobody_in_two_places (written asked book)) as Hanew.
  { apply a_free_shift_can_be_written; [exact Hbook |].
    intros o Ho. exact (nobody_elsewhere book asked o E Ho). }
  destruct known as [k |]; [| exact Hanew].
  destruct (holds (sh_status k) && holds (sh_status asked)
            && same_programme k asked) eqn:Hsame; [| exact Hanew].
  apply andb_true_iff in Hsame. destruct Hsame as [_ Hsame].
  unfold same_programme in Hsame.
  apply andb_true_iff in Hsame. destruct Hsame as [Hsame _].
  apply andb_true_iff in Hsame. destruct Hsame as [Hh He].
  apply String.eqb_eq in Hh. apply Nat.eqb_eq in He.
  pose proof (Hplace k eq_refl) as Hp. unfold same_place in Hp.
  apply andb_true_iff in Hp. destruct Hp as [Hc Hs].
  apply String.eqb_eq in Hc. apply Nat.eqb_eq in Hs.
  cbn [after_booking]. apply a_free_shift_can_be_written; [exact Hbook |].
  intros o Ho.
  rewrite (what_a_clash_looks_at (confirmed k asked) asked o
             Hc Hs He Hh eq_refl).
  exact (nobody_elsewhere book asked o E Ho).
Qed.

Theorem a_booking_sends_nobody_to_two_places :
  forall book known asked,
    nobody_in_two_places book ->
    (forall k, known = Some k -> same_place k asked = true) ->
    nobody_in_two_places (after_booking (booked book known asked) book).
Proof.
  intros book known asked Hbook Hplace. unfold booked.
  destruct known as [k |].
  - destruct (says_the_same k asked); [exact Hbook |].
    exact (a_placed_shift_is_free book (Some k) asked Hbook Hplace).
  - exact (a_placed_shift_is_free book None asked Hbook Hplace).
Qed.

Theorem a_refusal_names_a_real_clash :
  forall book known asked other,
    booked book known asked = Refused other ->
    In other book /\ sh_host other = sh_host asked
    /\ sh_channel other <> sh_channel asked
    /\ sh_start asked < sh_end other /\ sh_start other < sh_end asked.
Proof.
  intros book known asked other Hb.
  assert (placed book known asked = Refused other) as Hp.
  { unfold booked in Hb. destruct known as [k |]; [| exact Hb].
    destruct (says_the_same k asked); [discriminate Hb | exact Hb]. }
  unfold placed in Hp.
  destruct (elsewhere book asked) as [o |] eqn:E.
  - injection Hp as Hp. subst o. exact (somebody_elsewhere book asked other E).
  - destruct known as [k |]; [| discriminate Hp].
    destruct (holds (sh_status k) && holds (sh_status asked)
              && same_programme k asked); discriminate Hp.
Qed.

Theorem a_confirmed_shift_keeps_its_id :
  forall book k asked was s,
    booked book (Some k) asked = Confirmed was s ->
    was = k /\ sh_id s = sh_id k /\ sh_host k = sh_host asked
    /\ sh_status s = sh_status asked.
Proof.
  intros book k asked was s Hb. unfold booked in Hb.
  destruct (says_the_same k asked); [discriminate Hb |].
  unfold placed in Hb.
  destruct (elsewhere book asked); [discriminate Hb |].
  destruct (holds (sh_status k) && holds (sh_status asked)
            && same_programme k asked) eqn:Hsame; [| discriminate Hb].
  injection Hb as Hw Hb. subst was. subst s.
  apply andb_true_iff in Hsame. destruct Hsame as [_ Hsame].
  unfold same_programme in Hsame.
  apply andb_true_iff in Hsame. destruct Hsame as [Hsame _].
  apply andb_true_iff in Hsame. destruct Hsame as [Hh _].
  apply String.eqb_eq in Hh.
  split; [reflexivity |]. split; [reflexivity |].
  split; [exact Hh | reflexivity].
Qed.

(** ---- A change of its status ---- *)

Inductive moving :=
| Not_theirs
| Busy (other : shift)
| Moved (to : shift).

Definition with_status (to : status) (note : option string) (s : shift)
  : shift :=
  {| sh_id := sh_id s; sh_channel := sh_channel s;
     sh_start := sh_start s; sh_end := sh_end s;
     sh_title := sh_title s; sh_host := sh_host s;
     sh_status := to;
     sh_note := match note with Some n => n | None => sh_note s end;
     sh_roster := sh_roster s |}.

(** [by_whom] is the presenter who asks, or nobody when the station does. *)
Definition moved (book : list shift) (by_whom : option string) (to : status)
  (note : option string) (s : shift) : moving :=
  if match by_whom with
     | Some who => String.eqb who (sh_host s)
     | None => true
     end
  then
    match elsewhere book (with_status to note s) with
    | Some other => Busy other
    | None => Moved (with_status to note s)
    end
  else Not_theirs.

Lemma what_moved :
  forall book by_whom to note s s',
    moved book by_whom to note s = Moved s' ->
    s' = with_status to note s
    /\ elsewhere book (with_status to note s) = None
    /\ (forall who, by_whom = Some who -> who = sh_host s).
Proof.
  intros book by_whom to note s s' Hm. unfold moved in Hm.
  destruct (match by_whom with
            | Some who => String.eqb who (sh_host s)
            | None => true
            end) eqn:Ew; [| discriminate Hm].
  destruct (elsewhere book (with_status to note s)) as [o |] eqn:E;
    [discriminate Hm |].
  injection Hm as Hm. split; [symmetry; exact Hm |].
  split; [reflexivity |].
  intros who Hw. subst by_whom.
  change (String.eqb who (sh_host s) = true) in Ew.
  apply String.eqb_eq in Ew. exact Ew.
Qed.

Theorem a_change_sends_nobody_to_two_places :
  forall book by_whom to note s s',
    nobody_in_two_places book ->
    moved book by_whom to note s = Moved s' ->
    nobody_in_two_places (written s' book).
Proof.
  intros book by_whom to note s s' Hbook Hm.
  apply what_moved in Hm. destruct Hm as [Hs [E _]]. subst s'.
  apply a_free_shift_can_be_written; [exact Hbook |].
  intros o Ho. exact (nobody_elsewhere book _ o E Ho).
Qed.

Theorem a_shift_moves_for_its_own_presenter :
  forall book who to note s s',
    moved book (Some who) to note s = Moved s' ->
    who = sh_host s /\ sh_id s' = sh_id s /\ sh_status s' = to.
Proof.
  intros book who to note s s' Hm.
  apply what_moved in Hm. destruct Hm as [Hs [_ Hw]]. subst s'.
  split; [exact (Hw who eq_refl) |]. split; reflexivity.
Qed.

Theorem letting_go_is_never_refused :
  forall book to note s,
    holds to = false ->
    moved book None to note s = Moved (with_status to note s).
Proof.
  intros book to note s Hto. unfold moved.
  destruct (elsewhere book (with_status to note s)) as [o |] eqn:E;
    [| reflexivity].
  unfold elsewhere in E. apply find_some in E. destruct E as [_ Hc].
  unfold clash in Hc. cbn [with_status sh_status] in Hc.
  rewrite Hto in Hc. cbn [andb] in Hc. discriminate Hc.
Qed.

(** What a change means for the words on the air. [aired] says whether the
    programme was observed there. *)
Inductive follow :=
| Nothing
| Ends_its_words
| Resumes_its_programme
| Closes_its_channel.

Definition follows (was to : status) (aired : bool) : follow :=
  match to with
  | Completed => Ends_its_words
  | On_air =>
      match was with
      | On_air => Nothing
      | Invited | Committed | Completed | Declined | Released | Superseded =>
          Resumes_its_programme
      end
  | Released | Superseded =>
      match was with
      | On_air => if aired then Closes_its_channel else Nothing
      | Invited | Committed | Completed | Declined | Released | Superseded =>
          Nothing
      end
  | Invited | Committed | Declined => Nothing
  end.

Theorem a_programme_that_aired_is_ended :
  forall to,
    to = Completed \/ to = Released \/ to = Superseded ->
    follows On_air to true = Ends_its_words
    \/ follows On_air to true = Closes_its_channel.
Proof.
  intros to [H | [H | H]]; subst to; cbn;
    [left | right | right]; reflexivity.
Qed.

(** ---- At an instant ---- *)

Definition on_duty (now : nat) (s : shift) : bool :=
  holds (sh_status s) && (sh_start s <=? now) && (now <? sh_end s).

Definition over (now : nat) (s : shift) : bool :=
  holds (sh_status s) && (sh_end s <=? now).

(** Whether somebody still counts on this shift, or on an answer to it. *)
Definition outstanding (now : nat) (s : shift) : bool :=
  match sh_status s with
  | Invited | Committed | On_air => now <? sh_end s
  | Completed | Declined | Released | Superseded => false
  end.

Theorem a_held_shift_is_outstanding_until_it_is_over :
  forall now s,
    holds (sh_status s) = true -> outstanding now s = negb (over now s).
Proof.
  intros now s Hh. unfold outstanding, over. rewrite Hh. cbn [andb].
  destruct (sh_status s); cbn in Hh; try discriminate Hh;
    destruct (sh_end s <=? now) eqn:E; cbn [negb].
  - apply Nat.leb_le in E. apply Nat.ltb_ge. exact E.
  - apply Nat.leb_gt in E. apply Nat.ltb_lt. exact E.
  - apply Nat.leb_le in E. apply Nat.ltb_ge. exact E.
  - apply Nat.leb_gt in E. apply Nat.ltb_lt. exact E.
Qed.

Theorem a_presenter_is_on_duty_on_one_channel :
  forall book now a b,
    nobody_in_two_places book -> In a book -> In b book ->
    sh_host a = sh_host b ->
    on_duty now a = true -> on_duty now b = true ->
    sh_channel a = sh_channel b.
Proof.
  intros book now a b Hbook Ha Hb Hh Da Db.
  pose proof (Hbook a b Ha Hb) as Hc. unfold clash, meets in Hc.
  unfold on_duty in Da, Db.
  apply andb_true_iff in Da. destruct Da as [Da A2].
  apply andb_true_iff in Da. destruct Da as [A0 A1].
  apply andb_true_iff in Db. destruct Db as [Db B2].
  apply andb_true_iff in Db. destruct Db as [B0 B1].
  apply Nat.leb_le in A1. apply Nat.leb_le in B1.
  apply Nat.ltb_lt in A2. apply Nat.ltb_lt in B2.
  assert ((sh_start a <? sh_end b) = true) as H1 by (apply Nat.ltb_lt; lia).
  assert ((sh_start b <? sh_end a) = true) as H2 by (apply Nat.ltb_lt; lia).
  rewrite A0, B0, Hh, String.eqb_refl, H1, H2 in Hc. cbn [andb] in Hc.
  rewrite andb_true_r in Hc. apply negb_false_iff in Hc.
  apply String.eqb_eq in Hc. exact Hc.
Qed.

(** A programme that the clock noted for a shift, and whether it still goes. *)
Record noted := { nt_key : string; nt_open : bool }.

(** Whether the clock notes that this programme is on the air. [last] is the
    last one that it noted for the shift. *)
Definition observes (now : nat) (key : string) (last : option noted)
  (s : shift) : bool :=
  match sh_status s with
  | On_air =>
      (sh_start s <=? now) && (now <? sh_end s)
      && match last with
         | Some n => negb (String.eqb (nt_key n) key && nt_open n)
         | None => true
         end
  | Invited | Committed | Completed | Declined | Released | Superseded => false
  end.

(** ---- Who held it, who let it go ---- *)

(** A status that a shift had, and since when. *)
Record past := { ps_status : status; ps_since : nat }.

Record tenure := {
  tn_shift : shift;
  tn_booked : bool;   (* somebody booked it *)
  tn_created : nat;
  tn_updated : nat;
  tn_before : list past;
  tn_observed : option nat   (* when it was first on the air *)
}.

Definition invited (p : past) : bool :=
  match ps_status p with
  | Invited => true
  | Committed | On_air | Completed | Declined | Released | Superseded => false
  end.

Definition accepted_by (moment : nat) (p : past) : bool :=
  holds (ps_status p) && (ps_since p <=? moment).

Definition present (t : tenure) : past :=
  {| ps_status := sh_status (tn_shift t); ps_since := tn_updated t |}.

Definition held_then (moment : nat) (t : tenure) : bool :=
  negb (existsb invited (tn_before t))
  || existsb (accepted_by moment) (present t :: tn_before t)
  || match tn_observed t with
     | Some seen => seen <=? moment
     | None => false
     end.

(** Whether [host] held the shift at a moment. The timetable holds its
    programmes before the clock writes them down, so a planned one may be older
    than its record. A cover may not, and an invitation is no commitment before
    its answer. *)
Definition held_at (host : string) (moment : nat) (planned : bool) (t : tenure)
  : bool :=
  match sh_status (tn_shift t) with
  | Committed | On_air | Completed =>
      String.eqb (sh_host (tn_shift t)) host
      && (if tn_booked t
          then (tn_created t <=? moment) && held_then moment t
          else (tn_created t <=? moment) || (planned && sh_roster (tn_shift t)))
  | Invited | Declined | Released | Superseded => false
  end.

Theorem a_booking_does_not_reach_back :
  forall host moment planned t,
    tn_booked t = true -> moment < tn_created t ->
    held_at host moment planned t = false.
Proof.
  intros host moment planned t Hb Hm.
  assert ((tn_created t <=? moment) = false) as Hc by (apply Nat.leb_gt; exact Hm).
  unfold held_at. rewrite Hb, Hc. cbn [andb].
  destruct (sh_status (tn_shift t)); try reflexivity; apply andb_false_r.
Qed.

Theorem an_unanswered_invitation_holds_nothing :
  forall host moment planned t,
    tn_booked t = true -> existsb invited (tn_before t) = true ->
    existsb (accepted_by moment) (present t :: tn_before t) = false ->
    (forall seen, tn_observed t = Some seen -> moment < seen) ->
    held_at host moment planned t = false.
Proof.
  intros host moment planned t Hb Hi Ha Ho.
  assert (held_then moment t = false) as Hh.
  { unfold held_then. rewrite Hi, Ha. cbn [negb orb].
    destruct (tn_observed t) as [seen |]; [| reflexivity].
    apply Nat.leb_gt. exact (Ho seen eq_refl). }
  unfold held_at. rewrite Hb, Hh, andb_false_r. cbv iota.
  destruct (sh_status (tn_shift t)); try reflexivity; apply andb_false_r.
Qed.

(** What the place was before tells whether [host] let its programme go: a later
    assignment of [host] or a replaced programme does, an invitation does not. *)
Definition decides (host : string) (s was : shift) : bool :=
  match sh_status was with
  | Superseded => true
  | Committed | On_air | Released =>
      (sh_end was =? sh_end s) && String.eqb (sh_title was) (sh_title s)
      && String.eqb (sh_host was) host
  | Invited | Completed | Declined => false
  end.

Definition released_before (host : string) (s : shift) (before : list shift)
  : bool :=
  match find (decides host s) before with
  | Some was => same_status (sh_status was) Released
  | None => false
  end.

(** [before] lists what the place was, the latest first. *)
Definition released (host : string) (s : shift) (before : list shift) : bool :=
  match sh_status s with
  | Released => String.eqb (sh_host s) host || released_before host s before
  | Invited | Declined => released_before host s before
  | Committed | On_air | Completed | Superseded => false
  end.

Theorem an_invitation_does_not_undo_a_release :
  forall host s was before,
    sh_status was = Invited \/ sh_status was = Declined ->
    released host s (was :: before) = released host s before.
Proof.
  intros host s was before Hw.
  assert (released_before host s (was :: before)
          = released_before host s before) as Hb.
  { unfold released_before. cbn [find].
    assert (decides host s was = false) as Hd.
    { unfold decides. destruct Hw as [Hw | Hw]; rewrite Hw; reflexivity. }
    rewrite Hd. reflexivity. }
  unfold released. rewrite Hb. reflexivity.
Qed.

Theorem a_replaced_programme_clears_a_release :
  forall host s was before,
    sh_status was = Superseded -> sh_host s <> host ->
    released host s (was :: before) = false.
Proof.
  intros host s was before Hw Hh.
  assert (released_before host s (was :: before) = false) as Hb.
  { unfold released_before. cbn [find].
    assert (decides host s was = true) as Hd
      by (unfold decides; rewrite Hw; reflexivity).
    rewrite Hd. cbv beta iota. rewrite Hw. reflexivity. }
  assert (String.eqb (sh_host s) host = false) as He
    by (apply String.eqb_neq; exact Hh).
  unfold released. rewrite Hb, He.
  destruct (sh_status s); reflexivity.
Qed.

(** ---- Relief from the standby roster ---- *)

Inductive answer :=
| Awaited
| Accepted
| Turned_down
| Expired
| Cancelled.

Record offer := {
  of_host : string;
  of_answer : answer;
  of_updated : nat;
  of_expires : nat
}.

Definition is_accepted (o : offer) : bool :=
  match of_answer o with
  | Accepted => true
  | Awaited | Turned_down | Expired | Cancelled => false
  end.

(** When an offer passed without a relief. The station can note much later that
    one expired. *)
Definition passed_at (o : offer) : option nat :=
  match of_answer o with
  | Turned_down => Some (of_updated o)
  | Expired => Some (of_expires o)
  | Awaited | Accepted | Cancelled => None
  end.

Definition passed_by (moment : nat) (o : offer) : bool :=
  match passed_at o with
  | Some passed => passed <=? moment
  | None => false
  end.

Definition passed_after (moment : nat) (o : offer) : bool :=
  match passed_at o with
  | Some passed => moment <? passed
  | None => false
  end.

(** An offer takes one answer. *)
Definition answered (to : answer) (now : nat) (o : offer) : option offer :=
  match of_answer o with
  | Awaited =>
      Some {| of_host := of_host o; of_answer := to; of_updated := now;
              of_expires := of_expires o |}
  | Accepted | Turned_down | Expired | Cancelled => None
  end.

Definition lapsed (now : nat) (o : offer) : bool :=
  match of_answer o with
  | Awaited => of_expires o <=? now
  | Accepted | Turned_down | Expired | Cancelled => false
  end.

(** Whether this presenter was asked and did not come, or did not yet. *)
Definition asked_already (a : answer) : bool :=
  match a with
  | Awaited | Turned_down | Expired => true
  | Accepted | Cancelled => false
  end.

Theorem an_offer_is_answered_once :
  forall to now o o' again later,
    to <> Awaited -> answered to now o = Some o' ->
    of_answer o' = to /\ answered again later o' = None.
Proof.
  intros to now o o' again later Hto Ha. unfold answered in Ha.
  destruct (of_answer o); try discriminate Ha.
  injection Ha as Ha. subst o'. split; [reflexivity |].
  unfold answered. cbn [of_answer].
  destruct to; [exfalso; apply Hto; reflexivity | | | |]; reflexivity.
Qed.

Theorem an_offer_that_lapses_has_passed :
  forall now o,
    lapsed now o = true ->
    exists o', answered Expired now o = Some o' /\ passed_by now o' = true.
Proof.
  intros now o Hl. unfold lapsed in Hl. unfold answered.
  destruct (of_answer o); try discriminate Hl.
  exists {| of_host := of_host o; of_answer := Expired; of_updated := now;
            of_expires := of_expires o |}.
  split; [reflexivity | exact Hl].
Qed.

Theorem who_passed_was_asked :
  forall o passed,
    passed_at o = Some passed -> asked_already (of_answer o) = true.
Proof.
  intros o passed Hp. unfold passed_at in Hp.
  destruct (of_answer o); try discriminate Hp; reflexivity.
Qed.

Inductive relief :=
| Comes
| Nobody_comes
| Unanswered.

(** What to tell the presenter who was reminded at [told]. Only an answer since
    then is news, and [boundary] is the end of the clip that is on the air. *)
Definition relief_from (roster : list string) (told boundary : nat)
  (offers : list offer) : relief :=
  if existsb is_accepted offers then Comes
  else if forallb (fun host =>
            existsb (fun o => String.eqb (of_host o) host
                              && passed_by boundary o) offers) roster
          && existsb (fun o =>
               existsb (String.eqb (of_host o)) roster
               && passed_by boundary o && passed_after told o) offers
  then Nobody_comes
  else Unanswered.

Theorem a_relief_that_comes_settles_it :
  forall roster told boundary offers o,
    In o offers -> of_answer o = Accepted ->
    relief_from roster told boundary offers = Comes.
Proof.
  intros roster told boundary offers o Hin Ha. unfold relief_from.
  assert (existsb is_accepted offers = true) as He.
  { apply existsb_exists. exists o. split; [exact Hin |].
    unfold is_accepted. rewrite Ha. reflexivity. }
  rewrite He. reflexivity.
Qed.

Theorem everybody_was_asked_before_nobody_comes :
  forall roster told boundary offers host,
    relief_from roster told boundary offers = Nobody_comes ->
    In host roster ->
    exists o passed, In o offers /\ of_host o = host
                     /\ passed_at o = Some passed /\ passed <= boundary.
Proof.
  intros roster told boundary offers host Hn Hh. unfold relief_from in Hn.
  destruct (existsb is_accepted offers); [discriminate Hn |].
  destruct (forallb (fun host =>
              existsb (fun o => String.eqb (of_host o) host
                                && passed_by boundary o) offers) roster) eqn:Ea;
    [| discriminate Hn].
  rewrite forallb_forall in Ea. pose proof (Ea host Hh) as Ho. cbn beta in Ho.
  apply existsb_exists in Ho. destruct Ho as [o [Hin Ho]].
  apply andb_true_iff in Ho. destruct Ho as [Hname Hp].
  apply String.eqb_eq in Hname. unfold passed_by in Hp.
  destruct (passed_at o) as [passed |] eqn:Ep; [| discriminate Hp].
  apply Nat.leb_le in Hp. exists o, passed.
  split; [exact Hin |]. split; [exact Hname |].
  split; [exact Ep | exact Hp].
Qed.

(** ---- Who has the microphone ---- *)

(** What the timetable says of a channel at one instant. *)
Record slot := {
  sl_start : nat;
  sl_end : nat;
  sl_title : string;
  sl_host : option string;
  sl_open : bool;    (* the channel is on the air *)
  sl_empty : bool;   (* it has programmes, but none now *)
  sl_reads : bool    (* the station reads a book; nobody presents *)
}.

(** The station names its regular presenters, including the timetable and
    channel defaults. Standing by can qualify someone to take an invitation,
    but never gives them the right to invite somebody else. *)
Definition regular (free : bool) (roster : list string) (who : string) : bool :=
  free || existsb (String.eqb who) roster.

Definition may_cover (free : bool) (roster subs : list string) (who : string) : bool :=
  regular free roster who || existsb (String.eqb who) subs.

Lemma on_the_roster :
  forall who roster, existsb (String.eqb who) roster = true <-> In who roster.
Proof.
  intros who roster. rewrite existsb_exists. split.
  - intros [p [Hin He]]. apply String.eqb_eq in He. now subst p.
  - intro Hin. exists who. split; [exact Hin | apply String.eqb_refl].
Qed.

Theorem a_regular_presenter_needs_no_invitation :
  forall free roster who,
    regular free roster who = true <-> free = true \/ In who roster.
Proof.
  intros. unfold regular. rewrite orb_true_iff, on_the_roster. reflexivity.
Qed.

Theorem standing_by_only_adds_the_right_to_cover :
  forall free roster subs who,
    may_cover free roster subs who = true <->
    regular free roster who = true \/ In who subs.
Proof.
  intros. unfold may_cover. rewrite orb_true_iff, on_the_roster. reflexivity.
Qed.

Definition airing (t : slot) : bool :=
  sl_open t && negb (sl_empty t).

Definition hosted (t : slot) : bool :=
  airing t && negb (sl_reads t).

Theorem a_closed_or_empty_slot_has_no_programme :
  forall t, airing t = false <-> sl_open t = false \/ sl_empty t = true.
Proof.
  intro t. unfold airing. destruct (sl_open t), (sl_empty t); cbn; intuition discriminate.
Qed.

Definition names (t : slot) (who : string) : bool :=
  match sl_host t with
  | Some p => String.eqb p who
  | None => false
  end.

Definition of_slot (t : slot) (s : shift) : bool :=
  (sh_start s =? sl_start t) && (sh_end s =? sl_end t)
  && String.eqb (sh_title s) (sl_title t).

(** The timetable now, by channel and instant. A channel can be gone. *)
Definition timetable := string -> nat -> option slot.

(** Whether the timetable still has what a shift was made for. *)
Definition still_planned (plan : timetable) (s : shift) : bool :=
  match plan (sh_channel s) (sh_start s) with
  | Some t =>
      hosted t && of_slot t s
      && (if sh_roster s then names t (sh_host s) else true)
  | None => false
  end.

(** Whether the shift that has the place says anything about this programme. *)
Definition counts (t : slot) (s : shift) : bool :=
  of_slot t s
  && match sh_status s with
     | Superseded => false
     | On_air => if sh_roster s then names t (sh_host s) else true
     | Invited | Committed | Completed | Declined | Released => true
     end.

Definition expected (s : status) : bool :=
  match s with
  | Invited | Committed | On_air => true
  | Completed | Declined | Released | Superseded => false
  end.

Definition without_presenter (s : shift) : shift :=
  with_status Released (Some "presenter_removed"%string) s.

Definition without_programme (s : shift) : shift :=
  with_status Superseded (Some "programme_removed"%string) s.

(** What becomes of an outstanding shift after the station was changed. [may]
    says who may present here. Nothing, when it stays as it is. *)
Definition tidied (plan : timetable) (may : string -> bool) (s : shift)
  : option shift :=
  if still_planned plan s
  then if may (sh_host s) then None else Some (without_presenter s)
  else Some (without_programme s).

(** Who presents, and the shift that says so or that says why nobody does. *)
Record microphone := {
  mc_host : option string;
  mc_shift : option shift
}.

Definition nobody (s : option shift) : microphone :=
  {| mc_host := None; mc_shift := s |}.

Definition promised (channel : string) (t : slot) (p : string) : shift :=
  {| sh_id := ""%string; sh_channel := channel;
     sh_start := sl_start t; sh_end := sl_end t; sh_title := sl_title t;
     sh_host := p; sh_status := Committed; sh_note := "scheduled"%string;
     sh_roster := true |}.

(** The timetable's own presenter, unless another channel has them then. *)
Definition by_timetable (plan : timetable) (book : list shift)
  (channel : string) (t : slot) (s : option shift) : microphone :=
  match sl_host t with
  | Some p =>
      match elsewhere (filter (still_planned plan) book) (promised channel t p)
      with
      | Some _ => nobody s
      | None => {| mc_host := Some p; mc_shift := s |}
      end
  | None => nobody s
  end.

(** Whether the timetable's presenter let this programme go. *)
Definition let_go (t : slot) (s : shift) (before : list shift) : bool :=
  match sl_host t with
  | Some p =>
      released p s before
      || (same_status (sh_status s) Declined && String.eqb (sh_host s) p)
  | None => false
  end.

Definition by_shift (plan : timetable) (book before : list shift)
  (channel : string) (t : slot) (s : shift) : microphone :=
  if holds (sh_status s)
  then {| mc_host := Some (sh_host s); mc_shift := Some s |}
  else if let_go t s before then nobody (Some s)
  else match sh_status s with
       | Declined | Released => by_timetable plan book channel t None
       | Invited | Committed | On_air | Completed | Superseded =>
           by_timetable plan book channel t (Some s)
       end.

Definition still_here (may : string -> bool) (s : shift) : shift :=
  if expected (sh_status s) && negb (may (sh_host s))
  then without_presenter s else s.

(** [known] is the shift that has the place of [t] on [channel], and [before]
    lists what the place was, the latest first. *)
Definition presents (plan : timetable) (may : string -> bool)
  (book before : list shift) (channel : string) (t : slot)
  (known : option shift) : microphone :=
  if hosted t
  then match known with
       | Some k =>
           if counts t k
           then by_shift plan book before channel t (still_here may k)
           else by_timetable plan book channel t None
       | None => by_timetable plan book channel t None
       end
  else nobody None.

Theorem a_reading_has_no_presenter :
  forall plan may book before channel t known,
    sl_reads t = true ->
    presents plan may book before channel t known = nobody None.
Proof.
  intros plan may book before channel t known Hr.
  unfold presents, hosted. rewrite Hr. cbn [negb].
  rewrite andb_false_r. reflexivity.
Qed.

Lemma who_is_still_here :
  forall may s,
    holds (sh_status (still_here may s)) = true ->
    still_here may s = s /\ may (sh_host s) = true.
Proof.
  intros may s Hh. unfold still_here in Hh |- *.
  destruct (expected (sh_status s)) eqn:He;
    destruct (may (sh_host s)) eqn:Hm; cbn [andb negb] in Hh |- *.
  - split; reflexivity.
  - discriminate Hh.
  - split; reflexivity.
  - exfalso. destruct (sh_status s); cbn in He, Hh;
      try discriminate He; discriminate Hh.
Qed.

Lemma the_timetable_names_its_presenter :
  forall plan book channel t s p,
    mc_host (by_timetable plan book channel t s) = Some p ->
    sl_host t = Some p
    /\ elsewhere (filter (still_planned plan) book) (promised channel t p)
       = None.
Proof.
  intros plan book channel t s p Hm. unfold by_timetable in Hm.
  destruct (sl_host t) as [q |]; [| discriminate Hm].
  destruct (elsewhere (filter (still_planned plan) book)
              (promised channel t q)) as [o |] eqn:E; [discriminate Hm |].
  cbn [mc_host] in Hm. injection Hm as Hm. subst q.
  split; [reflexivity | exact E].
Qed.

(** Nobody gets a microphone but by a shift that holds, or because the
    timetable names them and no other channel has them. *)
Lemma how_somebody_presents :
  forall plan may book before channel t known p,
    mc_host (presents plan may book before channel t known) = Some p ->
    hosted t = true
    /\ ((exists k, known = Some k /\ counts t k = true /\ sh_host k = p
                   /\ holds (sh_status k) = true /\ may p = true)
        \/ (sl_host t = Some p
            /\ elsewhere (filter (still_planned plan) book)
                 (promised channel t p) = None)).
Proof.
  intros plan may book before channel t known p Hm. unfold presents in Hm.
  destruct (hosted t); [| discriminate Hm]. split; [reflexivity |].
  destruct known as [k |].
  - destruct (counts t k) eqn:Hc.
    + unfold by_shift in Hm.
      destruct (holds (sh_status (still_here may k))) eqn:Hh.
      * destruct (who_is_still_here may k Hh) as [Hk Hmay].
        rewrite Hk in Hm, Hh. cbn [mc_host] in Hm. injection Hm as Hm.
        left. exists k. rewrite Hm in Hmay.
        split; [reflexivity |]. split; [exact Hc |]. split; [exact Hm |].
        split; [exact Hh | exact Hmay].
      * destruct (let_go t (still_here may k) before); [discriminate Hm |].
        right. clear Hh.
        destruct (sh_status (still_here may k)); cbv beta iota in Hm;
          exact (the_timetable_names_its_presenter _ _ _ _ _ _ Hm).
    + right. exact (the_timetable_names_its_presenter _ _ _ _ _ _ Hm).
  - right. exact (the_timetable_names_its_presenter _ _ _ _ _ _ Hm).
Qed.

(** An accepted shift is what counts, whomever the timetable names. *)
Theorem who_took_the_shift_presents :
  forall plan may book before channel t k,
    hosted t = true -> counts t k = true -> holds (sh_status k) = true ->
    may (sh_host k) = true ->
    presents plan may book before channel t (Some k)
    = {| mc_host := Some (sh_host k); mc_shift := Some k |}.
Proof.
  intros plan may book before channel t k Ht Hc Hh Hm.
  assert (still_here may k = k) as Hk.
  { unfold still_here. rewrite Hm. cbn [negb].
    rewrite andb_false_r. reflexivity. }
  unfold presents. rewrite Ht, Hc, Hk. unfold by_shift. rewrite Hh.
  reflexivity.
Qed.

(** The timetable does not call back who let the programme go. *)
Theorem who_let_go_is_not_called_back :
  forall plan may book before channel t k p,
    sl_host t = Some p -> counts t k = true -> holds (sh_status k) = false ->
    released p k before = true ->
    mc_host (presents plan may book before channel t (Some k)) = None.
Proof.
  intros plan may book before channel t k p Hp Hc Hh Hr.
  assert (released p (still_here may k) before = true
          /\ holds (sh_status (still_here may k)) = false) as [Hr2 Hh2].
  { unfold still_here.
    destruct (expected (sh_status k) && negb (may (sh_host k))) eqn:He;
      [| split; assumption].
    apply andb_true_iff in He. destruct He as [He _].
    split; [| reflexivity].
    assert (released_before p k before = true) as Hb.
    { unfold released in Hr.
      destruct (sh_status k); cbn in He, Hh; try discriminate He;
        try discriminate Hh.
      exact Hr. }
    change (String.eqb (sh_host k) p || released_before p k before = true).
    rewrite Hb. apply orb_true_r. }
  unfold presents. destruct (hosted t); [| reflexivity]. rewrite Hc.
  unfold by_shift. rewrite Hh2. unfold let_go. rewrite Hp. cbv beta iota.
  rewrite Hr2. reflexivity.
Qed.

(** ---- One presenter, one microphone ---- *)

(** A shift that the timetable made is on the air from the start. *)
Definition made_on_the_air (s : shift) : Prop :=
  sh_roster s = true -> expected (sh_status s) = true -> sh_status s = On_air.

Lemma what_counts_is_still_planned :
  forall (plan : timetable) t s,
    plan (sh_channel s) (sl_start t) = Some t -> hosted t = true ->
    made_on_the_air s -> expected (sh_status s) = true ->
    sh_start s = sl_start t ->
    still_planned plan s = counts t s.
Proof.
  intros plan t s Hplan Ht Hmade He Hs. unfold still_planned, counts.
  rewrite Hs, Hplan. cbv beta iota. rewrite Ht. cbn [andb].
  destruct (of_slot t s); [| reflexivity]. cbn [andb].
  unfold made_on_the_air in Hmade. destruct (sh_roster s).
  - rewrite (Hmade eq_refl He). reflexivity.
  - destruct (sh_status s); cbn in He; try discriminate He; reflexivity.
Qed.

Lemma a_shift_that_counts_has_its_hours :
  forall t s,
    counts t s = true -> sh_start s = sl_start t /\ sh_end s = sl_end t.
Proof.
  intros t s Hc. unfold counts in Hc. apply andb_true_iff in Hc.
  destruct Hc as [Hof _]. unfold of_slot in Hof.
  apply andb_true_iff in Hof. destruct Hof as [Hof _].
  apply andb_true_iff in Hof. destruct Hof as [H1 H2].
  apply Nat.eqb_eq in H1. apply Nat.eqb_eq in H2. split; assumption.
Qed.

Lemma two_held_hours_clash :
  forall a b now,
    holds (sh_status a) = true -> holds (sh_status b) = true ->
    sh_host a = sh_host b -> sh_channel a <> sh_channel b ->
    sh_start a <= now < sh_end a -> sh_start b <= now < sh_end b ->
    clash a b = true.
Proof.
  intros a b now Ha Hb Hh Hc Ta Tb.
  assert (String.eqb (sh_channel a) (sh_channel b) = false) as Hn
    by (apply String.eqb_neq; exact Hc).
  assert ((sh_start a <? sh_end b) = true) as H1 by (apply Nat.ltb_lt; lia).
  assert ((sh_start b <? sh_end a) = true) as H2 by (apply Nat.ltb_lt; lia).
  unfold clash, meets. rewrite Ha, Hb, Hh, String.eqb_refl, Hn, H1, H2.
  reflexivity.
Qed.

Lemma a_held_hour_is_in_the_way :
  forall (plan : timetable) book now a b ta tb x p,
    plan a (sl_start ta) = Some ta -> hosted ta = true ->
    made_on_the_air x -> In x book -> sh_channel x = a ->
    sh_start x = sl_start ta -> counts ta x = true ->
    holds (sh_status x) = true -> sh_host x = p -> a <> b ->
    sl_start ta <= now < sl_end ta -> sl_start tb <= now < sl_end tb ->
    elsewhere (filter (still_planned plan) book) (promised b tb p) = None ->
    False.
Proof.
  intros plan book now a b ta tb x p Hplan Ho Hm Hin Hch Hs Hc Hl Hp Hab Ta Tb
    Hn.
  destruct (a_shift_that_counts_has_its_hours ta x Hc) as [_ He].
  assert (expected (sh_status x) = true) as Hx.
  { destruct (sh_status x); cbn in Hl; try discriminate Hl; reflexivity. }
  assert (plan (sh_channel x) (sl_start ta) = Some ta) as Hpx
    by (rewrite Hch; exact Hplan).
  assert (still_planned plan x = true) as Hsp.
  { rewrite (what_counts_is_still_planned plan ta x Hpx Ho Hm Hx Hs).
    exact Hc. }
  assert (In x (filter (still_planned plan) book)) as Hf.
  { apply filter_In. split; assumption. }
  pose proof (nobody_elsewhere _ _ x Hn Hf) as Hno.
  assert (clash (promised b tb p) x = true) as Hyes.
  { apply (two_held_hours_clash (promised b tb p) x now).
    - reflexivity.
    - exact Hl.
    - symmetry. exact Hp.
    - rewrite Hch. intros Hsame. apply Hab. symmetry. exact Hsame.
    - exact Tb.
    - rewrite Hs, He. exact Ta. }
  rewrite Hyes in Hno. discriminate Hno.
Qed.

Definition has_place (book : list shift) (channel : string) (t : slot)
  (known : option shift) : Prop :=
  forall k, known = Some k ->
    In k book /\ sh_channel k = channel /\ sh_start k = sl_start t.

(** At any instant two channels have two presenters, or none. The timetable
    itself names nobody twice: [nobody_presents_two_channels] of
    RadioScheduleLaws. *)
Theorem nobody_has_two_microphones :
  forall (plan : timetable) may book now a b ta tb ka kb ea eb p,
    nobody_in_two_places book ->
    (forall s, In s book -> made_on_the_air s) ->
    plan a (sl_start ta) = Some ta -> plan b (sl_start tb) = Some tb ->
    sl_start ta <= now < sl_end ta -> sl_start tb <= now < sl_end tb ->
    has_place book a ta ka -> has_place book b tb kb ->
    a <> b -> ~ (sl_host ta = Some p /\ sl_host tb = Some p) ->
    mc_host (presents plan may book ea a ta ka) = Some p ->
    mc_host (presents plan may book eb b tb kb) = Some p -> False.
Proof.
  intros plan may book now a b ta tb ka kb ea eb p Hbook Hmade Pa Pb Ta Tb
    Ka Kb Hab Hplan Ha Hb.
  destruct (how_somebody_presents _ _ _ _ _ _ _ _ Ha) as [Oa Wa].
  destruct (how_somebody_presents _ _ _ _ _ _ _ _ Hb) as [Ob Wb].
  destruct Wa as [[x [Ex [Cx [Hx [Lx _]]]]] | [Na Ea]];
    destruct Wb as [[y [Ey [Cy [Hy [Ly _]]]]] | [Nb Eb]].
  - destruct (Ka x Ex) as [Ix [Chx _]]. destruct (Kb y Ey) as [Iy [Chy _]].
    destruct (a_shift_that_counts_has_its_hours ta x Cx) as [Sx Fx].
    destruct (a_shift_that_counts_has_its_hours tb y Cy) as [Sy Fy].
    assert (clash x y = true) as Hc.
    { apply (two_held_hours_clash x y now).
      - exact Lx.
      - exact Ly.
      - rewrite Hx, Hy. reflexivity.
      - rewrite Chx, Chy. exact Hab.
      - rewrite Sx, Fx. exact Ta.
      - rewrite Sy, Fy. exact Tb. }
    rewrite (Hbook x y Ix Iy) in Hc. discriminate Hc.
  - destruct (Ka x Ex) as [Ix [Chx Sx]].
    exact (a_held_hour_is_in_the_way plan book now a b ta tb x p Pa Oa
             (Hmade x Ix) Ix Chx Sx Cx Lx Hx Hab Ta Tb Eb).
  - destruct (Kb y Ey) as [Iy [Chy Sy]].
    exact (a_held_hour_is_in_the_way plan book now b a tb ta y p Pb Ob
             (Hmade y Iy) Iy Chy Sy Cy Ly Hy (not_eq_sym Hab) Tb Ta Ea).
  - exact (Hplan (conj Na Nb)).
Qed.

Lemma one_filter_and_the_other :
  forall (f g : shift -> bool) l, filter f (filter g l) = filter g (filter f l).
Proof.
  intros f g l. induction l as [| x rest IH]; [reflexivity |].
  cbn [filter]. destruct (f x) eqn:Hf; destruct (g x) eqn:Hg; cbn [filter];
    rewrite ?Hf, ?Hg, IH; reflexivity.
Qed.

(** The records are asked only for the hours of the timetable's presenter. *)
Theorem the_timetables_presenter_is_enough :
  forall plan book channel t p s,
    sl_host t = Some p ->
    by_timetable plan (filter (near (promised channel t p)) book) channel t s
    = by_timetable plan book channel t s.
Proof.
  intros plan book channel t p s Hp. unfold by_timetable. rewrite Hp.
  cbv beta iota.
  rewrite (one_filter_and_the_other (still_planned plan)
             (near (promised channel t p)) book).
  rewrite (the_presenters_own_hours_are_enough
             (filter (still_planned plan) book) (promised channel t p)).
  reflexivity.
Qed.

(** ---- A tick ---- *)

Lemma who_left_adds_no_release :
  forall p k before,
    expected (sh_status k) = true ->
    released p (without_presenter k) (k :: before)
    = released p (without_presenter k) before.
Proof.
  intros p k before He.
  change (String.eqb (sh_host k) p
          || released_before p (without_presenter k) (k :: before)
          = String.eqb (sh_host k) p
            || released_before p (without_presenter k) before).
  destruct (String.eqb (sh_host k) p) eqn:Hp; [reflexivity |].
  assert (decides p (without_presenter k) k = false) as Hd.
  { unfold decides. destruct (sh_status k); cbn in He; try discriminate He;
      [reflexivity | |]; rewrite Hp; apply andb_false_r. }
  unfold released_before. cbn [find]. rewrite Hd. reflexivity.
Qed.

(** Tidying this shift preserves its presenter for the same bookings. A
    full tick can also complete other shifts and thus change the bookings. *)
Theorem tidying_one_shift_preserves_the_presenter :
  forall (plan : timetable) may book before channel t k s,
    plan (sh_channel k) (sl_start t) = Some t -> sh_start k = sl_start t ->
    made_on_the_air k -> expected (sh_status k) = true ->
    tidied plan may k = Some s ->
    presents plan may book (k :: before) channel t (Some s)
    = presents plan may book before channel t (Some k).
Proof.
  intros plan may book before channel t k s Hplan Hs Hmade He Ht.
  unfold presents. destruct (hosted t) eqn:Ho; [| reflexivity].
  pose proof (what_counts_is_still_planned plan t k Hplan Ho Hmade He Hs)
    as Hw.
  unfold tidied in Ht. destruct (still_planned plan k).
  - destruct (may (sh_host k)) eqn:Hm; [discriminate Ht |].
    assert (without_presenter k = s) as Hk
      by (injection Ht as Ht; exact Ht).
    subst s. symmetry in Hw.
    assert (counts t (without_presenter k) = true) as Hc.
    { unfold counts in Hw. apply andb_true_iff in Hw. destruct Hw as [Hof _].
      change (of_slot t k && true = true). rewrite Hof. reflexivity. }
    assert (still_here may k = without_presenter k) as Hh.
    { unfold still_here. rewrite He, Hm. reflexivity. }
    rewrite Hc, Hw, Hh. cbv iota.
    change (still_here may (without_presenter k)) with (without_presenter k).
    assert (let_go t (without_presenter k) (k :: before)
            = let_go t (without_presenter k) before) as Hl.
    { unfold let_go. destruct (sl_host t) as [p |]; [| reflexivity].
      rewrite (who_left_adds_no_release p k before He). reflexivity. }
    unfold by_shift. rewrite Hl. reflexivity.
  - assert (without_programme k = s) as Hk
      by (injection Ht as Ht; exact Ht).
    subst s. symmetry in Hw.
    assert (counts t (without_programme k) = false) as Hc.
    { change (of_slot t k && false = false). apply andb_false_r. }
    rewrite Hc, Hw. reflexivity.
Qed.

(** What a tick does for the one who presents. *)
Inductive entrance :=
| Nobody_enters
| Goes_on
| Enters_anew (p : string)     (* the timetable makes them a shift *)
| Takes_it_up (s : shift).     (* they accepted this one before *)

Definition entering (m : microphone) : entrance :=
  match mc_host m with
  | Some p =>
      match mc_shift m with
      | Some s =>
          match sh_status s with
          | Invited | Declined | Released => Enters_anew p
          | Committed => Takes_it_up s
          | On_air | Completed | Superseded => Goes_on
          end
      | None => Enters_anew p
      end
  | None => Nobody_enters
  end.

Definition opened (channel : string) (t : slot) (p : string) : shift :=
  with_status On_air None (promised channel t p).

Lemma who_enters_presents :
  forall m p, entering m = Enters_anew p -> mc_host m = Some p.
Proof.
  intros m p He. unfold entering in He.
  destruct (mc_host m) as [q |]; [| discriminate He].
  destruct (mc_shift m) as [s |]; [destruct (sh_status s) |];
    try discriminate He; injection He as He; subst q; reflexivity.
Qed.

Lemma an_opened_shift_counts :
  forall channel t p,
    sl_host t = Some p -> counts t (opened channel t p) = true.
Proof.
  intros channel t p Hp.
  change ((sl_start t =? sl_start t) && (sl_end t =? sl_end t)
          && String.eqb (sl_title t) (sl_title t) && names t p = true).
  unfold names. rewrite Hp. cbv beta iota.
  rewrite !Nat.eqb_refl, !String.eqb_refl. reflexivity.
Qed.

(** The shift that a tick writes is the one that the next tick finds. *)
Theorem a_presenter_enters_once :
  forall plan may book before channel t known p book2 before2,
    may p = true ->
    entering (presents plan may book before channel t known) = Enters_anew p ->
    entering (presents plan may book2 before2 channel t
                (Some (opened channel t p))) = Goes_on.
Proof.
  intros plan may book before channel t known p book2 before2 Hm He.
  pose proof (who_enters_presents _ _ He) as Hp.
  destruct (how_somebody_presents _ _ _ _ _ _ _ _ Hp)
    as [Ho [[k [Ek [Ck [Hk [Lk _]]]]] | [Hn _]]].
  - exfalso. rewrite <- Hk in Hm.
    rewrite Ek, (who_took_the_shift_presents plan may book before channel t k
                   Ho Ck Lk Hm) in He.
    unfold entering in He. cbn [mc_host mc_shift] in He.
    destruct (sh_status k); cbn in Lk; try discriminate Lk; discriminate He.
  - rewrite (who_took_the_shift_presents plan may book2 before2 channel t
               (opened channel t p) Ho (an_opened_shift_counts channel t p Hn)
               eq_refl Hm).
    reflexivity.
Qed.
