(** Who is on the air at an hour of a radio station's day.

    A channel has programmes, each from one whole hour to another. This says
    which programme covers an hour, who presents it, who may join it, which
    schedules a station may load, and what a channel or a timetable added on the
    air changes. Hours are the station's local hours. Turning an instant into an
    hour is the caller's. *)

From Stdlib Require Import String List Bool Arith Permutation Lia.
Import ListNotations.

(** ---- The programmes of one channel ---- *)

Section Programmes.

(** What a programme is about. No rule here looks at it. *)
Context {A : Type}.

Record show := {
  sh_start : nat;
  sh_end : nat;
  sh_reads : bool;            (* the station reads a book; nobody presents *)
  sh_host : option string;
  sh_panel : list string;
  sh_about : A
}.

Definition covers (h : nat) (s : show) : bool :=
  (sh_start s <=? h) && (h <? sh_end s).

Definition show_at (h : nat) (shows : list show) : option show :=
  find (covers h) shows.

Definition within_day (s : show) : bool :=
  (sh_start s <? sh_end s) && (sh_end s <=? 24).

Definition apart (a b : show) : bool :=
  (sh_end a <=? sh_start b) || (sh_end b <=? sh_start a).

Fixpoint schedule_ok (shows : list show) : bool :=
  match shows with
  | [] => true
  | s :: rest => within_day s && forallb (apart s) rest && schedule_ok rest
  end.

Lemma apart_excludes :
  forall a b h,
    apart a b = true -> covers h a = true -> covers h b = true -> False.
Proof.
  intros a b h Hab Ha Hb. unfold apart in Hab. unfold covers in Ha, Hb.
  apply andb_true_iff in Ha. destruct Ha as [Ha1 Ha2].
  apply andb_true_iff in Hb. destruct Hb as [Hb1 Hb2].
  apply Nat.leb_le in Ha1. apply Nat.leb_le in Hb1.
  apply Nat.ltb_lt in Ha2. apply Nat.ltb_lt in Hb2.
  apply orb_true_iff in Hab.
  destruct Hab as [Hab | Hab]; apply Nat.leb_le in Hab; lia.
Qed.

(** An hour belongs to one programme at most. *)
Theorem one_show_covers_an_hour :
  forall shows h a b,
    schedule_ok shows = true -> In a shows -> In b shows ->
    covers h a = true -> covers h b = true -> a = b.
Proof.
  induction shows as [| s rest IH]; intros h a b Hok Ha Hb Ca Cb.
  - destruct Ha.
  - cbn [schedule_ok] in Hok.
    apply andb_true_iff in Hok. destruct Hok as [Hok Hrest].
    apply andb_true_iff in Hok. destruct Hok as [_ Hapart].
    rewrite forallb_forall in Hapart.
    destruct Ha as [Ha | Ha]; destruct Hb as [Hb | Hb].
    + congruence.
    + subst a. exfalso. exact (apart_excludes s b h (Hapart b Hb) Ca Cb).
    + subst b. exfalso. exact (apart_excludes s a h (Hapart a Ha) Cb Ca).
    + exact (IH h a b Hrest Ha Hb Ca Cb).
Qed.

Theorem the_covering_show_is_found :
  forall shows h s,
    schedule_ok shows = true -> In s shows -> covers h s = true ->
    show_at h shows = Some s.
Proof.
  intros shows h s Hok Hin Hc. unfold show_at.
  destruct (find (covers h) shows) as [t |] eqn:E.
  - apply find_some in E. destruct E as [Ht Hct].
    f_equal. exact (one_show_covers_an_hour shows h t s Hok Ht Hin Hct Hc).
  - pose proof (find_none (covers h) shows E s Hin) as Hn. congruence.
Qed.

Lemma all_in_any_order :
  forall (keep : show -> bool) one other,
    Permutation one other -> forallb keep one = forallb keep other.
Proof.
  intros keep one other Hp.
  induction Hp as [| s l r _ IH | a b l | l m r _ IH1 _ IH2].
  - reflexivity.
  - cbn [forallb]. rewrite IH. reflexivity.
  - cbn [forallb]. destruct (keep a), (keep b); reflexivity.
  - congruence.
Qed.

Lemma any_order_keeps_the_rule :
  forall one other,
    Permutation one other -> schedule_ok one = schedule_ok other.
Proof.
  intros one other Hp.
  induction Hp as [| s l r Hp IH | a b l | l m r _ IH1 _ IH2].
  - reflexivity.
  - cbn [schedule_ok].
    rewrite IH, (all_in_any_order (apart s) l r Hp). reflexivity.
  - cbn [schedule_ok forallb].
    assert (apart b a = apart a b) as Hs
      by (unfold apart; apply orb_comm).
    rewrite Hs.
    destruct (within_day a), (within_day b), (apart a b),
      (forallb (apart a) l), (forallb (apart b) l), (schedule_ok l);
      reflexivity.
  - congruence.
Qed.

(** The order in which the settings list the programmes changes nothing: a
    schedule that was checked in one order answers alike in any other. *)
Theorem the_listed_order_does_not_matter :
  forall one other h,
    schedule_ok one = true -> Permutation one other ->
    show_at h one = show_at h other.
Proof.
  intros one other h H1 Hp.
  assert (schedule_ok other = true) as H2.
  { rewrite <- (any_order_keeps_the_rule one other Hp). exact H1. }
  assert (forall s, In s one <-> In s other) as Hsame.
  { intros s. split; intros Hin; eapply Permutation_in;
      [exact Hp | exact Hin | apply Permutation_sym; exact Hp | exact Hin]. }
  destruct (show_at h one) as [s |] eqn:E1.
  - unfold show_at in E1. apply find_some in E1. destruct E1 as [Hin Hc].
    symmetry. apply the_covering_show_is_found;
      [exact H2 | apply Hsame; exact Hin | exact Hc].
  - destruct (show_at h other) as [s |] eqn:E2; [| reflexivity].
    unfold show_at in E2. apply find_some in E2. destruct E2 as [Hin Hc].
    assert (show_at h one = Some s) as E.
    { apply the_covering_show_is_found;
        [exact H1 | apply Hsame; exact Hin | exact Hc]. }
    congruence.
Qed.

(** ---- Who presents ---- *)

Record channel := {
  ch_enabled : bool;
  ch_default : option string;   (* presents where no programme names a host *)
  ch_shows : list show
}.

Definition host_during (c : channel) (on : option show) : option string :=
  if ch_enabled c then
    match on with
    | None => ch_default c
    | Some s =>
        if sh_reads s then None
        else match sh_host s with
             | Some p => Some p
             | None => ch_default c
             end
    end
  else None.

Definition host_at (h : nat) (c : channel) : option string :=
  host_during c (show_at h (ch_shows c)).

Theorem a_reading_has_no_host :
  forall c s, sh_reads s = true -> host_during c (Some s) = None.
Proof.
  intros c s H. unfold host_during. rewrite H. destruct (ch_enabled c); reflexivity.
Qed.

Theorem a_closed_channel_has_no_host :
  forall c on, ch_enabled c = false -> host_during c on = None.
Proof.
  intros c on H. unfold host_during. rewrite H. reflexivity.
Qed.

(** The first presenter whom an hour gives to two channels. *)
Fixpoint clash_in (h : nat) (taken : list string) (cs : list channel) : option string :=
  match cs with
  | [] => None
  | c :: rest =>
      match host_at h c with
      | None => clash_in h taken rest
      | Some p =>
          if existsb (String.eqb p) taken then Some p
          else clash_in h (p :: taken) rest
      end
  end.

Fixpoint first_clash (hours : list nat) (cs : list channel) : option (nat * string) :=
  match hours with
  | [] => None
  | h :: later =>
      match clash_in h [] cs with
      | Some p => Some (h, p)
      | None => first_clash later cs
      end
  end.

Definition double_booked (cs : list channel) : option (nat * string) :=
  first_clash (seq 0 24) cs.

Lemma no_clash_leaves_the_taken_alone :
  forall cs h taken p c,
    clash_in h taken cs = None -> In c cs -> host_at h c = Some p -> ~ In p taken.
Proof.
  induction cs as [| d rest IH]; intros h taken p c Hn Hin Hh Ht.
  - destruct Hin.
  - cbn [clash_in] in Hn. destruct Hin as [Hin | Hin].
    + subst d. rewrite Hh in Hn.
      assert (existsb (String.eqb p) taken = true) as Hx.
      { apply existsb_exists. exists p. split; [exact Ht | apply String.eqb_refl]. }
      rewrite Hx in Hn. discriminate Hn.
    + destruct (host_at h d) as [q |].
      * destruct (existsb (String.eqb q) taken); [discriminate Hn |].
        apply (IH h (q :: taken) p c Hn Hin Hh). right. exact Ht.
      * exact (IH h taken p c Hn Hin Hh Ht).
Qed.

Lemma no_clash_keeps_channels_apart :
  forall cs h taken i j a b p,
    clash_in h taken cs = None -> i < j ->
    nth_error cs i = Some a -> nth_error cs j = Some b ->
    host_at h a = Some p -> host_at h b = Some p -> False.
Proof.
  induction cs as [| d rest IH]; intros h taken i j a b p Hn Hij Hi Hj Ha Hb.
  - destruct i; discriminate Hi.
  - destruct j as [| j']; [lia |]. cbn [nth_error] in Hj.
    cbn [clash_in] in Hn. destruct i as [| i']; cbn [nth_error] in Hi.
    + injection Hi as Hi. subst d. rewrite Ha in Hn.
      destruct (existsb (String.eqb p) taken); [discriminate Hn |].
      apply (no_clash_leaves_the_taken_alone rest h (p :: taken) p b Hn).
      * exact (nth_error_In rest j' Hj).
      * exact Hb.
      * left. reflexivity.
    + assert (i' < j') as Hlt by lia.
      destruct (host_at h d) as [q |].
      * destruct (existsb (String.eqb q) taken); [discriminate Hn |].
        exact (IH h (q :: taken) i' j' a b p Hn Hlt Hi Hj Ha Hb).
      * exact (IH h taken i' j' a b p Hn Hlt Hi Hj Ha Hb).
Qed.

Lemma no_first_clash_at_any_hour :
  forall hours cs h,
    first_clash hours cs = None -> In h hours -> clash_in h [] cs = None.
Proof.
  induction hours as [| k later IH]; intros cs h Hn Hin.
  - destruct Hin.
  - cbn [first_clash] in Hn.
    destruct (clash_in k [] cs) as [p |] eqn:E; [discriminate Hn |].
    destruct Hin as [Hin | Hin].
    + subst k. exact E.
    + exact (IH cs h Hn Hin).
Qed.

(** In a schedule that loads, nobody presents two channels in the same hour. *)
Theorem nobody_presents_two_channels :
  forall cs h i j a b p,
    double_booked cs = None -> h < 24 -> i < j ->
    nth_error cs i = Some a -> nth_error cs j = Some b ->
    host_at h a = Some p -> host_at h b = Some p -> False.
Proof.
  intros cs h i j a b p Hn Hh Hij Hi Hj Ha Hb.
  assert (clash_in h [] cs = None) as Hc.
  { apply (no_first_clash_at_any_hour (seq 0 24) cs h Hn). apply in_seq. lia. }
  exact (no_clash_keeps_channels_apart cs h [] i j a b p Hc Hij Hi Hj Ha Hb).
Qed.

Lemma a_clash_names_two_channels :
  forall cs h taken p,
    clash_in h taken cs = Some p ->
    (In p taken /\ exists c, In c cs /\ host_at h c = Some p)
    \/ (exists i j a b,
          i < j /\ nth_error cs i = Some a /\ nth_error cs j = Some b
          /\ host_at h a = Some p /\ host_at h b = Some p).
Proof.
  induction cs as [| d rest IH]; intros h taken p Hs.
  - discriminate Hs.
  - cbn [clash_in] in Hs. destruct (host_at h d) as [q |] eqn:Hd.
    + destruct (existsb (String.eqb q) taken) eqn:Hx.
      * injection Hs as Hs. subst q. left. split.
        -- apply existsb_exists in Hx. destruct Hx as [x [Hx1 Hx2]].
           apply String.eqb_eq in Hx2. subst x. exact Hx1.
        -- exists d. split; [left; reflexivity | exact Hd].
      * destruct (IH h (q :: taken) p Hs)
          as [[Ht [c [Hc Hh]]] | [i [j [a [b [Hij [Hi [Hj [Ha Hb]]]]]]]]].
        -- destruct Ht as [Ht | Ht].
           ++ subst q. right. apply In_nth_error in Hc. destruct Hc as [n Hc].
              exists 0, (S n), d, c.
              split; [lia |]. split; [reflexivity |].
              split; [exact Hc |]. split; [exact Hd | exact Hh].
           ++ left. split; [exact Ht |].
              exists c. split; [right; exact Hc | exact Hh].
        -- right. exists (S i), (S j), a, b.
           split; [lia |]. split; [exact Hi |].
           split; [exact Hj |]. split; [exact Ha | exact Hb].
    + destruct (IH h taken p Hs)
        as [[Ht [c [Hc Hh]]] | [i [j [a [b [Hij [Hi [Hj [Ha Hb]]]]]]]]].
      * left. split; [exact Ht |].
        exists c. split; [right; exact Hc | exact Hh].
      * right. exists (S i), (S j), a, b.
        split; [lia |]. split; [exact Hi |].
        split; [exact Hj |]. split; [exact Ha | exact Hb].
Qed.

Lemma the_first_clash_is_one_of_an_hour :
  forall hours cs h p,
    first_clash hours cs = Some (h, p) -> In h hours /\ clash_in h [] cs = Some p.
Proof.
  induction hours as [| k later IH]; intros cs h p Hs.
  - discriminate Hs.
  - cbn [first_clash] in Hs. destruct (clash_in k [] cs) as [q |] eqn:E.
    + injection Hs as Hk Hq. subst k q. split; [left; reflexivity | exact E].
    + destruct (IH cs h p Hs) as [Hin Hc]. split; [right; exact Hin | exact Hc].
Qed.

(** A schedule is refused only for two channels that really share a presenter. *)
Theorem a_refused_schedule_shares_a_presenter :
  forall cs h p,
    double_booked cs = Some (h, p) ->
    h < 24 /\ exists i j a b,
      i < j /\ nth_error cs i = Some a /\ nth_error cs j = Some b
      /\ host_at h a = Some p /\ host_at h b = Some p.
Proof.
  intros cs h p Hs. unfold double_booked in Hs.
  destruct (the_first_clash_is_one_of_an_hour (seq 0 24) cs h p Hs) as [Hin Hc].
  apply in_seq in Hin. split; [lia |].
  destruct (a_clash_names_two_channels cs h [] p Hc) as [[Ht _] | Hx].
  - destruct Ht.
  - exact Hx.
Qed.

(** ---- Who may join ---- *)

(** A programme's own list, even an empty one. The station's list serves only a
    channel without programmes. *)
Definition panel_during (c : channel) (everyone : list string) (on : option show)
  : list string :=
  if ch_enabled c then
    match on with
    | Some s => sh_panel s
    | None => match ch_shows c with [] => everyone | _ :: _ => [] end
    end
  else [].

Theorem an_empty_hour_has_no_panel :
  forall c everyone, ch_shows c <> [] -> panel_during c everyone None = [].
Proof.
  intros c everyone H. unfold panel_during.
  destruct (ch_enabled c); [| reflexivity].
  destruct (ch_shows c); [contradiction | reflexivity].
Qed.

Theorem a_closed_channel_has_no_panel :
  forall c everyone on, ch_enabled c = false -> panel_during c everyone on = [].
Proof.
  intros c everyone on H. unfold panel_during. rewrite H. reflexivity.
Qed.

(** ---- What is added on the air ---- *)

(** A channel opened on the air has one programme at most. With one, it has a
    presenter only during that programme. *)
Definition popped_up (enabled : bool) (host : option string) (programme : option show)
  : channel :=
  match programme with
  | Some s => {| ch_enabled := enabled; ch_default := None; ch_shows := [s] |}
  | None => {| ch_enabled := enabled; ch_default := host; ch_shows := [] |}
  end.

Theorem a_popped_up_channel_has_no_host_outside_its_programme :
  forall enabled host s h,
    covers h s = false -> host_at h (popped_up enabled host (Some s)) = None.
Proof.
  intros enabled host s h H. unfold host_at.
  assert (show_at h (ch_shows (popped_up enabled host (Some s))) = None) as Hn.
  { unfold popped_up, show_at. cbn [ch_shows find]. rewrite H. reflexivity. }
  rewrite Hn. destruct enabled; reflexivity.
Qed.

(** The channel's own presenter has a programme that names nobody. *)
Definition hosted (default : option string) (s : show) : show :=
  if sh_reads s then s
  else match sh_host s with
       | Some _ => s
       | None =>
           {| sh_start := sh_start s; sh_end := sh_end s; sh_reads := sh_reads s;
              sh_host := default; sh_panel := sh_panel s; sh_about := sh_about s |}
       end.

(** A timetable takes the place of all the channel's programmes. An empty one
    leaves them. *)
Definition retimed (timetable : list show) (c : channel) : channel :=
  match timetable with
  | [] => c
  | _ :: _ =>
      {| ch_enabled := ch_enabled c; ch_default := ch_default c;
         ch_shows := map (hosted (ch_default c)) timetable |}
  end.

Lemma naming_a_host_moves_no_hour :
  forall default s,
    sh_start (hosted default s) = sh_start s /\ sh_end (hosted default s) = sh_end s.
Proof.
  intros default s. unfold hosted.
  destruct (sh_reads s); [split; reflexivity |].
  destruct (sh_host s); split; reflexivity.
Qed.

Lemma the_hosted_programme_of_an_hour :
  forall default shows h,
    show_at h (map (hosted default) shows)
    = option_map (hosted default) (show_at h shows).
Proof.
  intros default shows h. unfold show_at.
  induction shows as [| s rest IH]; [reflexivity |].
  cbn [map find].
  assert (covers h (hosted default s) = covers h s) as Hc.
  { unfold covers. destruct (naming_a_host_moves_no_hour default s) as [Hs He].
    rewrite Hs, He. reflexivity. }
  rewrite Hc. destruct (covers h s); [reflexivity | exact IH].
Qed.

Lemma naming_a_host_changes_no_presenter :
  forall c on,
    host_during c (Some (hosted (ch_default c) on)) = host_during c (Some on).
Proof.
  intros c on. unfold host_during, hosted.
  destruct (ch_enabled c); [| reflexivity].
  destruct (sh_reads on) eqn:Hr; cbv beta iota.
  - rewrite Hr. reflexivity.
  - destruct (sh_host on) as [p |] eqn:Hh; cbv beta iota.
    + rewrite Hr, Hh. reflexivity.
    + cbn [sh_reads sh_host]. destruct (ch_default c); reflexivity.
Qed.

(** The timetable and the channel's own presenter say who has an hour. The
    programmes it had before say nothing. *)
Theorem a_timetable_decides_every_hour :
  forall timetable c h,
    timetable <> [] ->
    host_at h (retimed timetable c) = host_during c (show_at h timetable).
Proof.
  intros timetable c h Hsome.
  destruct timetable as [| s rest]; [exfalso; exact (Hsome eq_refl) |].
  unfold host_at.
  change (ch_shows (retimed (s :: rest) c))
    with (map (hosted (ch_default c)) (s :: rest)).
  rewrite the_hosted_programme_of_an_hour.
  destruct (show_at h (s :: rest)) as [on |]; [| reflexivity].
  exact (naming_a_host_changes_no_presenter c on).
Qed.

Lemma naming_a_host_breaks_no_rule :
  forall default shows,
    schedule_ok (map (hosted default) shows) = schedule_ok shows.
Proof.
  intros default shows.
  induction shows as [| s rest IH]; [reflexivity |].
  cbn [map schedule_ok]. rewrite IH.
  destruct (naming_a_host_moves_no_hour default s) as [Hs He].
  assert (within_day (hosted default s) = within_day s) as Hw.
  { unfold within_day. rewrite Hs, He. reflexivity. }
  assert (forallb (apart (hosted default s)) (map (hosted default) rest)
          = forallb (apart s) rest) as Ha.
  { clear IH. induction rest as [| t later IH]; [reflexivity |].
    cbn [map forallb]. rewrite IH.
    destruct (naming_a_host_moves_no_hour default t) as [Ts Te].
    assert (apart (hosted default s) (hosted default t) = apart s t) as Hp.
    { unfold apart. rewrite Hs, He, Ts, Te. reflexivity. }
    rewrite Hp. reflexivity. }
  rewrite Hw, Ha. reflexivity.
Qed.

Theorem a_timetable_keeps_the_schedule_right :
  forall timetable c,
    schedule_ok timetable = true -> schedule_ok (ch_shows c) = true ->
    schedule_ok (ch_shows (retimed timetable c)) = true.
Proof.
  intros timetable c Ht Hc. destruct timetable as [| s rest]; [exact Hc |].
  change (ch_shows (retimed (s :: rest) c))
    with (map (hosted (ch_default c)) (s :: rest)).
  rewrite naming_a_host_breaks_no_rule. exact Ht.
Qed.

End Programmes.

(** ---- The minutes at which a timed notice opens ---- *)

Definition minutes_apart (window a b : nat) : bool :=
  (window <? 60 * ((a - b) + (b - a)))
  && (window <? 60 * (60 - ((a - b) + (b - a)))).

Fixpoint minutes_ok (window : nat) (ms : list nat) : bool :=
  match ms with
  | [] => true
  | m :: rest =>
      (m <? 60) && forallb (minutes_apart window m) rest && minutes_ok window rest
  end.

Lemma minutes_ok_pairs :
  forall ms window i j a b,
    minutes_ok window ms = true -> i < j ->
    nth_error ms i = Some a -> nth_error ms j = Some b ->
    minutes_apart window a b = true.
Proof.
  induction ms as [| m rest IH]; intros window i j a b Hok Hij Hi Hj.
  - destruct i; discriminate Hi.
  - cbn [minutes_ok] in Hok.
    apply andb_true_iff in Hok. destruct Hok as [Hok Hrest].
    apply andb_true_iff in Hok. destruct Hok as [_ Hall].
    destruct j as [| j']; [lia |]. cbn [nth_error] in Hj.
    destruct i as [| i']; cbn [nth_error] in Hi.
    + injection Hi as Hi. subst m. rewrite forallb_forall in Hall.
      apply Hall. exact (nth_error_In rest j' Hj).
    + assert (i' < j') as Hlt by lia.
      exact (IH window i' j' a b Hrest Hlt Hi Hj).
Qed.

(** Two of the minutes never have their windows open at once, also not across
    the turn of an hour: [x] and [y] are seconds into each window, [k] hours
    lie between them. *)
Theorem timed_windows_never_meet :
  forall ms window i j a b x y k,
    minutes_ok window ms = true -> i < j ->
    nth_error ms i = Some a -> nth_error ms j = Some b ->
    x <= window -> y <= window ->
    60 * a + x <> 60 * b + y + 3600 * k
    /\ 60 * b + y <> 60 * a + x + 3600 * k.
Proof.
  intros ms window i j a b x y k Hok Hij Hi Hj Hx Hy.
  pose proof (minutes_ok_pairs ms window i j a b Hok Hij Hi Hj) as Hp.
  unfold minutes_apart in Hp. apply andb_true_iff in Hp. destruct Hp as [H1 H2].
  apply Nat.ltb_lt in H1. apply Nat.ltb_lt in H2. lia.
Qed.

(** A live edit replaces one channel's contribution to the station.
    [None] removes the override, so the base timetable becomes visible
    again. The caller checks the resulting station with [double_booked]
    even in this case. *)
Section Changes.
Context {A : Type}.

Fixpoint without_channel (name : string) (entries : list (string * A)) : list (string * A) :=
  match entries with
  | [] => []
  | (id, x) :: rest =>
      let others := without_channel name rest in
      if String.eqb name id then others else (id, x) :: others
  end.

Definition replacing (name : string) (entry : option A) (entries : list (string * A)) :=
  let others := without_channel name entries in
  match entry with Some x => (name, x) :: others | None => others end.

Lemma retained_exactly : forall name id (x : A) entries,
  In (id, x) (without_channel name entries) <-> name <> id /\ In (id, x) entries.
Proof.
  intros name id x entries. induction entries as [|[key value] rest IH].
  - cbn. tauto.
  - cbn. destruct (String.eqb name key) eqn:E.
    + apply String.eqb_eq in E. subst key. rewrite IH.
      split; intros [N H]; split; try assumption.
      * right. exact H.
      * destruct H as [H|H]; [injection H; congruence | exact H].
    + apply String.eqb_neq in E. cbn. rewrite IH.
      split.
      * intros [H | [N H]].
        -- injection H as I J. subst. auto.
        -- auto.
      * intros [N [H | H]]; auto.
Qed.

Theorem another_channel_keeps_its_timetable : forall name entry entries id (x : A),
  name <> id -> (In (id, x) (replacing name entry entries) <-> In (id, x) entries).
Proof.
  intros name [new|] entries id x N; unfold replacing; cbn; rewrite retained_exactly.
  - split.
    + intros [H | [_ H]]; [injection H; congruence | exact H].
    + intro H. right. auto.
  - tauto.
Qed.

Theorem there_is_only_the_requested_override : forall name entry entries (x : A),
  In (name, x) (replacing name entry entries) <-> entry = Some x.
Proof.
  intros name [new|] entries x; unfold replacing; cbn; rewrite retained_exactly.
  - split.
    + intros [H | [N _]]; [injection H; congruence | contradiction].
    + intro E. left. injection E; congruence.
  - split; [intros [N _]; contradiction | discriminate].
Qed.
End Changes.

Inductive change := Open_channel | Set_schedule | Clear_schedule.

(** A timetable left by a removed channel may still be cleared.
    It cannot be used as permission to install another timetable. *)
Definition target (edit : change) (known saved : bool) : bool :=
  match edit with
  | Open_channel => true
  | Set_schedule => known
  | Clear_schedule => known || saved
  end.

Definition editor (newsroom : list string) (name : string) : bool :=
  existsb (String.eqb name) newsroom.

Theorem orphaned_hours_can_only_be_cleared :
  target Clear_schedule false true = true /\ target Set_schedule false true = false.
Proof. split; reflexivity. Qed.

Theorem an_editor_belongs_to_the_newsroom : forall newsroom name,
  editor newsroom name = true <-> In name newsroom.
Proof.
  intros newsroom name. unfold editor. rewrite existsb_exists. split.
  - intros [who [H E]]. apply String.eqb_eq in E. now subst.
  - intro H. exists name. split; [exact H | apply String.eqb_refl].
Qed.
