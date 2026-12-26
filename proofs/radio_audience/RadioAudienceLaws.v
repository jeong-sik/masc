(** Who listens to a radio station.

    A receiver says regularly that it plays, so the station counts receivers and
    knows nobody. One that was silent for too long has left. The station keeps
    how long receivers listened in each hour, and for each hour the lowest, the
    highest and the average number of them. Instants and lengths are whole parts
    of a second, and an hour is known by its number since the epoch. *)

From Stdlib Require Import String List Bool Arith Lia.
Import ListNotations.

(** ---- Receivers ---- *)

Record tab (state : Type) := {
  tb_key : string;
  tb_heard : nat;
  tb_state : state
}.

Arguments tb_key {state} _.
Arguments tb_heard {state} _.
Arguments tb_state {state} _.
Arguments Build_tab {state} _ _ _.

Definition own {state : Type} (key : string) (t : tab state) : bool :=
  String.eqb key (tb_key t).

(** It was heard within the last [gone]. *)
Definition still_here {state : Type} (gone now : nat)
  (tabs : list (tab state)) : list (tab state) :=
  filter (fun t => now <=? tb_heard t + gone) tabs.

Definition without {state : Type} (key : string)
  (tabs : list (tab state)) : list (tab state) :=
  filter (fun t => negb (own key t)) tabs.

(** There is no place for a receiver that is not counted yet. *)
Definition full {state : Type} (limit : nat) (key : string)
  (tabs : list (tab state)) : bool :=
  (limit <=? length tabs) && negb (existsb (own key) tabs).

Definition heard {state : Type} (key : string) (now : nat) (s : state)
  : tab state :=
  {| tb_key := key; tb_heard := now; tb_state := s |}.

(** What a receiver says: how it plays, or that it stopped. *)
Definition takes {state : Type} (limit : nat) (key : string) (now : nat)
  (said : option state) (tabs : list (tab state))
  : option (list (tab state)) :=
  match said with
  | Some s =>
    if full limit key tabs then None
    else Some (heard key now s :: without key tabs)
  | None => Some (without key tabs)
  end.

Definition counted {state : Type} (here : state -> bool)
  (tabs : list (tab state)) : nat :=
  length (filter (fun t => here (tb_state t)) tabs).

(** ---- Hours ---- *)

(** The first and the last part of the listening from [start] to [stop] that is
    in hour [h]. *)
Definition begins (hour start h : nat) : nat := Nat.max start (h * hour).

Definition ends (hour stop h : nat) : nat := Nat.min stop (h * hour + hour).

Definition within (hour start stop h : nat) : nat :=
  ends hour stop h - begins hour start h.

(** The numbers of an hour, or none before its first count. *)
Definition lowest (before : option nat) (n : nat) : nat :=
  match before with
  | Some m => Nat.min m n
  | None => n
  end.

Definition highest (before : option nat) (n : nat) : nat :=
  match before with
  | Some m => Nat.max m n
  | None => n
  end.

Definition added (before : option nat) (n : nat) : nat :=
  match before with
  | Some m => m + n
  | None => n
  end.

(** ---- When to count ---- *)

(** A receiver that played before the station began to count has said so after
    [gone]. *)
Definition counts_from (gone now : nat) (begun : option nat) : nat :=
  match begun with
  | Some first => first
  | None => now + gone
  end.

Definition due (from now : nat) : bool := from <=? now.

(** ---- Theorems about receivers ---- *)

Lemma own_iff : forall {state : Type} (key : string) (t : tab state),
  own key t = true <-> tb_key t = key.
Proof.
  intros state key t. unfold own. rewrite String.eqb_eq.
  split; intros H; symmetry; exact H.
Qed.

Lemma without_iff :
  forall {state : Type} (key : string) (tabs : list (tab state)) t,
    In t (without key tabs) <-> In t tabs /\ tb_key t <> key.
Proof.
  intros state key tabs t. unfold without. rewrite filter_In. cbv beta.
  split; intros [I K]; (split; [exact I |]).
  - intros E. apply own_iff in E. rewrite E in K. discriminate K.
  - destruct (own key t) eqn:E; [| reflexivity].
    apply own_iff in E. destruct (K E).
Qed.

Lemma keys_stay_different :
  forall {state : Type} (keep : tab state -> bool) (tabs : list (tab state)),
    NoDup (map tb_key tabs) -> NoDup (map tb_key (filter keep tabs)).
Proof.
  intros state keep tabs.
  induction tabs as [| t tabs IH]; cbn [map filter]; intros N; [exact N |].
  apply NoDup_cons_iff in N. destruct N as [F N].
  destruct (keep t).
  - cbn [map]. apply NoDup_cons; [| exact (IH N)].
    intros I. apply F. apply in_map_iff in I. destruct I as [u [E I]].
    apply filter_In in I. destruct I as [I _].
    rewrite <- E. apply in_map. exact I.
  - exact (IH N).
Qed.

Theorem a_receiver_is_counted_once :
  forall (state : Type) limit key now said (tabs kept : list (tab state)),
    NoDup (map tb_key tabs) ->
    takes limit key now said tabs = Some kept ->
    NoDup (map tb_key kept).
Proof.
  intros state limit key now said tabs kept N H.
  pose proof (keys_stay_different (fun t => negb (own key t)) tabs N) as K.
  unfold takes in H. destruct said as [s |].
  - destruct (full limit key tabs); [discriminate H |].
    injection H as H. subst kept. cbn [map heard tb_key].
    apply NoDup_cons; [| exact K].
    intros I. apply in_map_iff in I. destruct I as [t [E I]].
    apply without_iff in I. destruct I as [_ D]. exact (D E).
  - injection H as H. subst kept. exact K.
Qed.

Lemma leaving_makes_room :
  forall {state : Type} (key : string) (tabs : list (tab state)),
    existsb (own key) tabs = true -> length (without key tabs) < length tabs.
Proof.
  intros state key tabs. unfold without.
  induction tabs as [| t tabs IH]; cbn [existsb filter length]; intros H;
    [discriminate H |].
  destruct (own key t) eqn:E; cbn [negb].
  - pose proof (filter_length_le (fun u => negb (own key u)) tabs) as L. lia.
  - cbn [length]. cbn [orb] in H. pose proof (IH H) as L. lia.
Qed.

Theorem no_more_receivers_than_the_limit :
  forall (state : Type) limit key now said (tabs kept : list (tab state)),
    length tabs <= limit ->
    takes limit key now said tabs = Some kept ->
    length kept <= limit.
Proof.
  intros state limit key now said tabs kept L H.
  pose proof (filter_length_le (fun t => negb (own key t)) tabs) as F.
  fold (without key tabs) in F.
  unfold takes in H. destruct said as [s |].
  - destruct (full limit key tabs) eqn:E; [discriminate H |].
    injection H as H. subst kept. cbn [length].
    unfold full in E. apply andb_false_iff in E. destruct E as [E | E].
    + apply Nat.leb_gt in E. lia.
    + apply negb_false_iff in E. apply leaving_makes_room in E. lia.
  - injection H as H. subst kept. lia.
Qed.

Theorem only_a_new_receiver_is_refused :
  forall (state : Type) limit key now said (tabs : list (tab state)),
    takes limit key now said tabs = None
    <-> said <> None /\ limit <= length tabs /\ ~ In key (map tb_key tabs).
Proof.
  intros state limit key now said tabs. unfold takes.
  destruct said as [s |].
  - destruct (full limit key tabs) eqn:E; unfold full in E.
    + split; intros _; [| reflexivity].
      apply andb_true_iff in E. destruct E as [L E].
      split; [discriminate |]. split; [apply Nat.leb_le; exact L |].
      apply negb_true_iff in E. intros I.
      apply in_map_iff in I. destruct I as [t [K I]].
      assert (T : existsb (own key) tabs = true)
        by (apply existsb_exists; exists t; split;
            [exact I | apply own_iff; exact K]).
      rewrite T in E. discriminate E.
    + split; [intros H; discriminate H |].
      intros [_ [L N]]. apply andb_false_iff in E. destruct E as [E | E].
      * apply Nat.leb_gt in E. exfalso. lia.
      * apply negb_false_iff in E. apply existsb_exists in E.
        destruct E as [t [I K]]. apply own_iff in K.
        destruct N. rewrite <- K. apply in_map. exact I.
  - split; [intros H; discriminate H |].
    intros [D _]. destruct D. reflexivity.
Qed.

Theorem the_others_stay_as_they_are :
  forall (state : Type) limit key now said (tabs kept : list (tab state)) t,
    takes limit key now said tabs = Some kept ->
    tb_key t <> key ->
    (In t kept <-> In t tabs).
Proof.
  intros state limit key now said tabs kept t H D.
  assert (W : In t (without key tabs) <-> In t tabs).
  { rewrite without_iff. split; [intros [I _]; exact I |].
    intros I. split; [exact I | exact D]. }
  unfold takes in H. destruct said as [s |].
  - destruct (full limit key tabs); [discriminate H |].
    injection H as H. subst kept. cbn [In].
    split; [intros [E | I] | intros I; right; apply W; exact I].
    + destruct D. rewrite <- E. reflexivity.
    + apply W. exact I.
  - injection H as H. subst kept. exact W.
Qed.

Theorem a_receiver_is_as_it_said :
  forall (state : Type) limit key now s (tabs kept : list (tab state)) t,
    takes limit key now (Some s) tabs = Some kept ->
    tb_key t = key ->
    (In t kept <-> t = heard key now s).
Proof.
  intros state limit key now s tabs kept t H K.
  unfold takes in H. destruct (full limit key tabs); [discriminate H |].
  injection H as H. subst kept. cbn [In]. split.
  - intros [E | I]; [symmetry; exact E |].
    apply without_iff in I. destruct I as [_ D]. destruct (D K).
  - intros E. left. symmetry. exact E.
Qed.

Theorem a_receiver_that_stopped_is_gone :
  forall (state : Type) limit key now (tabs kept : list (tab state)),
    takes limit key now None tabs = Some kept ->
    ~ In key (map tb_key kept).
Proof.
  intros state limit key now tabs kept H I.
  unfold takes in H. injection H as H. subst kept.
  apply in_map_iff in I. destruct I as [t [E I]].
  apply without_iff in I. destruct I as [_ D]. exact (D E).
Qed.

Theorem a_silent_receiver_has_left :
  forall (state : Type) gone now (tabs : list (tab state)) t,
    In t (still_here gone now tabs)
    <-> In t tabs /\ now <= tb_heard t + gone.
Proof.
  intros state gone now tabs t. unfold still_here.
  rewrite filter_In. cbv beta. rewrite Nat.leb_le. reflexivity.
Qed.

Lemma sum_cons : forall n l, list_sum (n :: l) = n + list_sum l.
Proof. reflexivity. Qed.

Lemma one_of_the_names : forall name names,
  NoDup names -> In name names ->
  list_sum (map (fun n => if String.eqb n name then 1 else 0) names) = 1.
Proof.
  intros name names.
  assert (Z : forall l, ~ In name l ->
    list_sum (map (fun n => if String.eqb n name then 1 else 0) l) = 0).
  { induction l as [| n l IH]; intros A; [reflexivity |].
    cbn [map]. rewrite sum_cons.
    destruct (String.eqb n name) eqn:E.
    - apply String.eqb_eq in E. destruct A. left. exact E.
    - rewrite IH; [reflexivity |]. intros I. apply A. right. exact I. }
  induction names as [| n names IH]; intros N I; [destruct I |].
  apply NoDup_cons_iff in N. destruct N as [F N].
  cbn [map]. rewrite sum_cons.
  destruct (String.eqb n name) eqn:E.
  - apply String.eqb_eq in E. subst n. rewrite (Z names F). reflexivity.
  - destruct I as [I | I].
    + subst n. rewrite String.eqb_refl in E. discriminate E.
    + rewrite (IH N I). reflexivity.
Qed.

Lemma sums_add : forall (names : list string) (f g : string -> nat),
  list_sum (map (fun n => f n + g n) names)
  = list_sum (map f names) + list_sum (map g names).
Proof.
  intros names f g. induction names as [| n names IH]; [reflexivity |].
  cbn [map]. rewrite !sum_cons, IH. lia.
Qed.

Theorem every_receiver_is_in_one_channel :
  forall (state : Type) (channel : state -> string) channels
         (tabs : list (tab state)),
    NoDup channels ->
    (forall t, In t tabs -> In (channel (tb_state t)) channels) ->
    list_sum
      (map (fun c => counted (fun s => String.eqb c (channel s)) tabs)
         channels)
    = length tabs.
Proof.
  intros state channel channels tabs N.
  induction tabs as [| t tabs IH]; intros A.
  - clear N A. induction channels as [| c channels IC]; [reflexivity |].
    cbn [map]. rewrite sum_cons.
    rewrite IC. reflexivity.
  - assert (E : forall c,
      counted (fun s => String.eqb c (channel s)) (t :: tabs)
      = (if String.eqb c (channel (tb_state t)) then 1 else 0)
        + counted (fun s => String.eqb c (channel s)) tabs).
    { intros c. unfold counted. cbn [filter].
      destruct (String.eqb c (channel (tb_state t))); reflexivity. }
    rewrite (map_ext _ _ E).
    rewrite (sums_add channels
      (fun c => if String.eqb c (channel (tb_state t)) then 1 else 0)
      (fun c => counted (fun s => String.eqb c (channel s)) tabs)).
    rewrite (one_of_the_names _ _ N (A t (in_eq t tabs))).
    rewrite IH; [reflexivity |].
    intros u I. apply A. right. exact I.
Qed.

(** ---- Theorems about hours ---- *)

Theorem all_the_time_is_in_one_hour_or_another :
  forall hour start stop first count,
    start <= stop -> first * hour <= start ->
    stop <= (first + count) * hour ->
    list_sum (map (within hour start stop) (seq first count)) = stop - start.
Proof.
  intros hour start stop first count L F T.
  assert (G : forall n,
    list_sum (map (within hour start stop) (seq first n))
    = Nat.min stop ((first + n) * hour) - start).
  { induction n as [| n IH].
    - rewrite Nat.add_0_r. cbn [seq map list_sum fold_right]. lia.
    - rewrite seq_S, map_app, list_sum_app, IH. cbn [map].
      rewrite sum_cons. cbn [list_sum fold_right].
      unfold within, begins, ends.
      rewrite Nat.add_succ_r, Nat.mul_succ_l. lia. }
  rewrite G. lia.
Qed.

Lemma parts_in_a_stretch : forall first last n start,
  length (filter (fun part => (first <=? part) && (part <? last)) (seq start n))
  = Nat.min (start + n) last - Nat.max start first.
Proof.
  intros first last n start. induction n as [| n IH].
  - cbn [seq filter length]. lia.
  - rewrite seq_S, filter_app, length_app, IH. cbn [filter].
    destruct (Nat.leb_spec0 first (start + n)) as [A | A];
      destruct (Nat.ltb_spec0 (start + n) last) as [B | B];
      cbn [andb length]; lia.
Qed.

(** As many parts of a second as are in the listening and in the hour. *)
Theorem an_hour_gets_the_time_in_it :
  forall hour start stop h,
    within hour start stop h
    = length
        (filter (fun part => (h * hour <=? part) && (part <? h * hour + hour))
           (seq start (stop - start))).
Proof.
  intros hour start stop h.
  rewrite (parts_in_a_stretch (h * hour) (h * hour + hour)).
  unfold within, begins, ends. lia.
Qed.

Theorem another_hour_gets_nothing :
  forall hour start stop h,
    stop <= h * hour \/ h * hour + hour <= start ->
    within hour start stop h = 0.
Proof.
  intros hour start stop h H. unfold within, begins, ends. lia.
Qed.

Theorem the_average_is_between_the_lowest_and_the_highest :
  forall low high samples total n,
    samples * low <= total -> total <= samples * high ->
    added (Some samples) 1 * lowest (Some low) n <= added (Some total) n
    /\ added (Some total) n <= added (Some samples) 1 * highest (Some high) n.
Proof.
  intros low high samples total n L H. cbn [added lowest highest].
  rewrite !Nat.mul_add_distr_r, !Nat.mul_1_l.
  pose proof (Nat.mul_le_mono_l _ _ samples (Nat.le_min_l low n)) as A.
  pose proof (Nat.mul_le_mono_l _ _ samples (Nat.le_max_l high n)) as B.
  pose proof (Nat.le_min_r low n) as C.
  pose proof (Nat.le_max_r high n) as D.
  revert A B C D. generalize (Nat.min low n) (Nat.max high n).
  intros least most A B C D. split; lia.
Qed.

(** ---- A theorem about when to count ---- *)

Theorem the_count_waits_only_for_every_receiver :
  forall gone began now later,
    due (counts_from gone later (Some (counts_from gone began None))) now
    = true <-> began + gone <= now.
Proof.
  intros gone began now later. exact (Nat.leb_le (began + gone) now).
Qed.

(** ---- The hours an operator or presenter may read ---- *)

Inductive access (limits query : Type) :=
| Counting_off
| Invalid_values (why : string)
| Unknown_channel (asked : query)
| Show (settings : limits) (asked : query).

Arguments Counting_off {limits query}.
Arguments Invalid_values {limits query} _.
Arguments Unknown_channel {limits query} _.
Arguments Show {limits query} _ _.

(** The worker has already checked the field names. A station which
    does not count receivers never asks for the values of those fields. *)
Definition report {limits query : Type} (counting : option limits)
  (read : unit -> query + string) (known : query -> bool) : access limits query :=
  match counting with
  | None => Counting_off
  | Some settings =>
      match read tt with
      | inl asked => if known asked then Show settings asked else Unknown_channel asked
      | inr why => Invalid_values why
      end
  end.

Definition includes (requested : option string) (channel : string) : bool :=
  match requested with
  | Some named => String.eqb named channel
  | None => true
  end.

Theorem counting_off_precedes_the_values :
  forall (limits query : Type) read known,
    @report limits query None read known = Counting_off.
Proof. reflexivity. Qed.

Theorem invalid_values_precede_channel_lookup :
  forall (limits query : Type) settings read known why,
    read tt = inr why ->
    @report limits query (Some settings) read known = Invalid_values why.
Proof.
  intros limits query settings read known why E.
  cbn [report]. rewrite E. reflexivity.
Qed.

Theorem only_a_counted_station_can_be_read :
  forall (limits query : Type) counting read known settings asked,
    @report limits query counting read known = Show settings asked ->
    counting = Some settings /\ read tt = inl asked /\ known asked = true.
Proof.
  intros limits query [given|] read known settings asked E; [|discriminate E].
  cbn [report] in E.
  destruct (read tt) as [q|why] eqn:input; [|discriminate E].
  destruct (known q) eqn:channel; [|discriminate E].
  injection E as Es Eq. subst settings. subst asked.
  repeat split; assumption.
Qed.

Theorem no_other_channel_is_shown :
  forall asked channel, includes (Some asked) channel = true <-> asked = channel.
Proof. intros. apply String.eqb_eq. Qed.

(** The current hour is one of the requested hours. Count backwards in
    elapsed time even on a day when two local hours have the same name. *)
Definition first_hour (width current hours : nat) : nat :=
  current - (hours - 1) * width.

Definition complete (width start now : nat) : bool :=
  start + width <=? now.

Theorem one_hour_means_the_current_hour :
  forall width current, first_hour width current 1 = current.
Proof. intros. unfold first_hour. simpl. apply Nat.sub_0_r. Qed.

Theorem only_a_past_hour_is_complete :
  forall width start now, complete width start now = true <-> start + width <= now.
Proof. intros. apply Nat.leb_le. Qed.

(** [fits] measures the actual encoded reply with its own envelope.
    A successful page has a whole, nonempty suffix of the sampled hours.
    When no such page fits the transport retains its ordinary frame error. *)
Fixpoint newest {row : Type} (fits : nat -> list row -> bool)
  (omitted : nat) (rows : list row) : option (nat * list row) :=
  match rows with
  | [] => None
  | _ :: later =>
      if fits omitted rows then Some (omitted, rows)
      else newest fits (S omitted) later
  end.

Definition page {row : Type} (fits : nat -> list row -> bool) (rows : list row)
  : nat * list row :=
  match newest fits 0 rows with
  | Some result => result
  | None => (0, rows)
  end.

Theorem every_fitting_page_is_a_suffix :
  forall (row : Type) (fits : nat -> list row -> bool) rows omitted count keep,
    newest fits omitted rows = Some (count, keep) ->
    fits count keep = true /\ keep <> [] /\
    exists before, rows = before ++ keep /\ count = omitted + List.length before.
Proof.
  intros row fits rows. induction rows as [|one rest IH]; intros omitted count keep E.
  - discriminate E.
  - cbn [newest] in E.
    destruct (fits omitted (one :: rest)) eqn:F.
    + inversion E; subst. split; [assumption|].
      split; [discriminate|]. exists []. split; [reflexivity|].
      cbn [List.length]. lia.
    + destruct (IH (S omitted) count keep E) as [K [N [before [R C]]]].
      split; [exact K|]. split; [exact N|]. exists (one :: before).
      split; [now rewrite R|]. cbn [List.length]. lia.
Qed.

Theorem the_longest_fitting_suffix_is_kept :
  forall (row : Type) (fits : nat -> list row -> bool) (before keep : list row) omitted,
    keep <> [] ->
    fits (omitted + List.length before) keep = true ->
    exists count shown,
      newest fits omitted (before ++ keep) = Some (count, shown) /\
      count <= omitted + List.length before.
Proof.
  intros row fits before. induction before as [|one rest IH]; intros keep omitted N F.
  - destruct keep as [|h t]; [contradiction|].
    cbn [List.length] in F. rewrite Nat.add_0_r in F.
    exists omitted, (h :: t). split.
    + cbn [app newest]. now rewrite F.
    + cbn [List.length]. lia.
  - cbn [List.length] in F |- *. cbn [app newest].
    destruct (fits omitted (one :: (rest ++ keep))) eqn:E.
    + exists omitted, (one :: (rest ++ keep)). split; [reflexivity|lia].
    + replace (omitted + S (List.length rest)) with (S omitted + List.length rest) in F by lia.
      destruct (IH keep (S omitted) N F) as [count [shown [K L]]].
      exists count, shown. split; [exact K|lia].
Qed.

Theorem no_partial_hour_is_offered :
  forall (row : Type) (fits : nat -> list row -> bool) rows,
    newest fits 0 rows = None -> page fits rows = (0, rows).
Proof. intros row fits rows E. unfold page. now rewrite E. Qed.
