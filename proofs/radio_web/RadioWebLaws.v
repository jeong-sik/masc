(** What the door of a radio station's pages decides: who is answered, how
    often one listener may ask, how many hear what happens as it happens, and
    which part of a recording is sent. A moment and a length are nonnegative
    whole numbers. *)

From Stdlib Require Import Bool List PeanoNat Lia.
Import ListNotations.

(* -- Who is answered. -- *)

(** Given once, and one of ours. *)
Definition only {name : Type} (same : name -> name -> bool)
  (ours given : list name) : bool :=
  match given with
  | [] => false
  | one :: others =>
      match others with
      | [] => existsb (same one) ours
      | _ :: _ => false
      end
  end.

Inductive refusal :=
| Another_host
| Packed
| Not_json
| Another_site.

(** [None]: come in. [packed]: the body would have to be unpacked. *)
Definition at_the_door {name : Type} (same : name -> name -> bool)
  (ours hosts : list name) (packed : bool) : option refusal :=
  if only same ours hosts
  then if packed then Some Packed else None
  else Some Another_host.

(** The same for a request that changes something: only our own page sends
    one, and a browser asks us before another page may send this type. *)
Definition to_change {name : Type} (same : name -> name -> bool)
  (page : name) (sites : list name) (json : bool) : option refusal :=
  if json
  then if only same [page] sites then None else Some Another_site
  else Some Not_json.

Lemma only_one_of_ours :
  forall (name : Type) (same : name -> name -> bool) ours given,
  (forall one other, same one other = true -> one = other) ->
  only same ours given = true ->
  exists one, given = [one] /\ In one ours.
Proof.
  intros name same ours given Hsame Honly. unfold only in Honly.
  destruct given as [| one others]; [discriminate Honly |].
  destruct others as [| other more]; [| discriminate Honly].
  apply existsb_exists in Honly. destruct Honly as [found [Hin He]].
  exists one. split; [reflexivity |].
  rewrite (Hsame one found He). exact Hin.
Qed.

Theorem only_our_own_names_are_answered :
  forall (name : Type) (same : name -> name -> bool) ours hosts packed,
  (forall one other, same one other = true -> one = other) ->
  at_the_door same ours hosts packed = None ->
  packed = false /\ exists one, hosts = [one] /\ In one ours.
Proof.
  intros name same ours hosts packed Hsame Hin. unfold at_the_door in Hin.
  destruct (only same ours hosts) eqn:Honly; [| discriminate Hin].
  destruct packed; [discriminate Hin |].
  split; [reflexivity |].
  exact (only_one_of_ours name same ours hosts Hsame Honly).
Qed.

Theorem another_site_changes_nothing :
  forall (name : Type) (same : name -> name -> bool) page sites json,
  (forall one other, same one other = true -> one = other) ->
  to_change same page sites json = None ->
  json = true /\ sites = [page].
Proof.
  intros name same page sites json Hsame Hin. unfold to_change in Hin.
  destruct json; [| discriminate Hin].
  destruct (only same [page] sites) eqn:Honly; [| discriminate Hin].
  split; [reflexivity |].
  destruct (only_one_of_ours name same [page] sites Hsame Honly)
    as [one [Hsites [He | []]]].
  rewrite Hsites, He. reflexivity.
Qed.

(** A station that answers only this machine always uses the peer address.
    Only an explicitly trusted public proxy may name the listener instead. *)
Definition trusts_address (local trusted : bool) (maximum size : nat) : bool :=
  if local then false
  else if trusted then (0 <? size) && (size <=? maximum) else false.

Theorem the_proxy_is_known :
  forall local trusted maximum size,
  trusts_address local trusted maximum size = true ->
  local = false /\ trusted = true /\ 0 < size <= maximum.
Proof.
  intros local trusted maximum size.
  destruct local, trusted; unfold trusts_address; try discriminate.
  intros H. apply andb_true_iff in H as [Hpos Hmax].
  apply Nat.ltb_lt in Hpos. apply Nat.leb_le in Hmax.
  repeat split; assumption.
Qed.

(* -- How often one listener may ask. -- *)

(** The visits that still count. *)
Definition recent (window now : nat) (visits : list nat) : list nat :=
  filter (fun visit => now <? visit + window) visits.

Definition one_more (most now : nat) (visits : list nat)
  : option (list nat) :=
  if length visits <? most then Some (now :: visits) else None.

(** [None]: too often. Otherwise the visits to remember. *)
Definition asks_again (most window now : nat) (visits : list nat)
  : option (list nat) :=
  one_more most now (recent window now visits).

(** Everybody who was let in, of those who asked one after another. *)
Fixpoint let_in (most window : nat) (asked visits came : list nat)
  : list nat :=
  match asked with
  | [] => came
  | now :: later =>
      match asks_again most window now visits with
      | Some more => let_in most window later more (now :: came)
      | None => let_in most window later visits came
      end
  end.

Fixpoint in_order (bygone : nat) (asked : list nat) : Prop :=
  match asked with
  | [] => True
  | now :: later => bygone <= now /\ in_order now later
  end.

Definition in_the_window (window moment visit : nat) : bool :=
  (visit <=? moment) && (moment <? visit + window).

Lemma recent_twice :
  forall window now later visits,
  now <= later ->
  recent window later (recent window now visits) =
  recent window later visits.
Proof.
  intros window now later visits Hle. unfold recent.
  induction visits as [| visit others IH]; [reflexivity |].
  cbn [filter]. destruct (Nat.ltb_spec now (visit + window)) as [Hlt | Hge].
  - cbn [filter]. rewrite IH. reflexivity.
  - cbv beta iota. rewrite IH.
    destruct (Nat.ltb_spec later (visit + window)); [lia | reflexivity].
Qed.

Lemma recent_with_one_more :
  forall window now later visits came,
  recent window later visits = recent window later came ->
  recent window later (now :: visits) = recent window later (now :: came).
Proof.
  intros window now later visits came He. unfold recent in *.
  cbn [filter]. rewrite He. reflexivity.
Qed.

Lemma fewer_in_a_later_window :
  forall window now moment came,
  now <= moment ->
  length (filter (in_the_window window moment) came) <=
  length (recent window now came).
Proof.
  intros window now moment came Hle. unfold recent.
  induction came as [| visit others IH]; [cbn [filter length]; lia |].
  cbn [filter].
  destruct (in_the_window window moment visit) eqn:Hin.
  - unfold in_the_window in Hin. apply andb_true_iff in Hin.
    destruct Hin as [_ Hlt]. apply Nat.ltb_lt in Hlt.
    destruct (Nat.ltb_spec now (visit + window)); cbn [length]; lia.
  - destruct (Nat.ltb_spec now (visit + window)); cbn [length]; lia.
Qed.

Lemma the_newcomer_fits :
  forall most window now came,
  (forall moment,
    length (filter (in_the_window window moment) came) <= most) ->
  length (recent window now came) < most ->
  forall moment,
  length (filter (in_the_window window moment) (now :: came)) <= most.
Proof.
  intros most window now came Hmost Hfew moment. cbn [filter].
  destruct (in_the_window window moment now) eqn:Hin; cbv beta iota;
    [| apply Hmost].
  unfold in_the_window in Hin. apply andb_true_iff in Hin.
  destruct Hin as [Hle _]. apply Nat.leb_le in Hle.
  pose proof (fewer_in_a_later_window window now moment came Hle) as Hless.
  cbn [length]. lia.
Qed.

Lemma never_more_are_let_in :
  forall most window asked visits came bygone,
  in_order bygone asked ->
  (forall moment,
    length (filter (in_the_window window moment) came) <= most) ->
  (forall now,
    bygone <= now -> recent window now visits = recent window now came) ->
  forall moment,
  length (filter (in_the_window window moment)
    (let_in most window asked visits came)) <= most.
Proof.
  intros most window asked.
  induction asked as [| now later IH];
    intros visits came bygone Horder Hmost Hsame moment.
  - cbn [let_in]. apply Hmost.
  - cbn [let_in]. cbn [in_order] in Horder. destruct Horder as [Hnow Horder].
    unfold asks_again, one_more. rewrite (Hsame now Hnow).
    destruct (Nat.ltb_spec (length (recent window now came)) most)
      as [Hfew | Hmany]; cbv beta iota.
    + apply (IH (now :: recent window now came) (now :: came) now Horder).
      * exact (the_newcomer_fits most window now came Hmost Hfew).
      * intros other Hother. apply recent_with_one_more.
        exact (recent_twice window now other came Hother).
    + apply (IH visits came now Horder); [exact Hmost |].
      intros other Hother. apply Hsame. lia.
Qed.

Theorem nobody_asks_too_often :
  forall most window asked moment,
  in_order 0 asked ->
  length (filter (in_the_window window moment)
    (let_in most window asked [] [])) <= most.
Proof.
  intros most window asked moment Horder.
  apply (never_more_are_let_in most window asked [] [] 0 Horder).
  - intros other. cbn [filter length]. lia.
  - intros now _. reflexivity.
Qed.

Theorem a_quiet_listener_may_ask_again :
  forall most window now visits,
  0 < most ->
  (forall visit, In visit visits -> visit + window <= now) ->
  asks_again most window now visits = Some [now].
Proof.
  intros most window now visits Hmost Hquiet. unfold asks_again.
  assert (Hnone : recent window now visits = []).
  { unfold recent. induction visits as [| visit others IH]; [reflexivity |].
    cbn [filter].
    destruct (Nat.ltb_spec now (visit + window)) as [Hlt | Hge].
    - specialize (Hquiet visit (or_introl eq_refl)). lia.
    - apply IH. intros other Hin. apply Hquiet. right. exact Hin. }
  rewrite Hnone. unfold one_more. cbn [length].
  destruct (Nat.ltb_spec 0 most); [reflexivity | lia].
Qed.

(* -- Who hears what happens as it happens. -- *)

Inductive seat :=
| Welcome
| Enough
| Full.

(** [here]: whose connections are open, one name for each. *)
Definition seat_for {name : Type} (same : name -> name -> bool)
  (most most_each : nat) (who : name) (here : list name) : seat :=
  if length here <? most
  then
    if length (filter (same who) here) <? most_each then Welcome else Enough
  else Full.

Definition subscribe {name : Type} (same : name -> name -> bool)
  (closed : bool) (most most_each : nat) (who : name) (here : list name) : seat :=
  if closed then Full else seat_for same most most_each who here.

Theorem a_closed_station_takes_no_listener :
  forall (name : Type) (same : name -> name -> bool) most most_each who here,
  subscribe same true most most_each who here = Full.
Proof. reflexivity. Qed.

Inductive move (name : Type) :=
| Comes (who : name)
| Leaves (place : nat).
Arguments Comes {name} who.
Arguments Leaves {name} place.

Fixpoint without {name : Type} (place : nat) (here : list name) {struct here}
  : list name :=
  match here with
  | [] => []
  | one :: others =>
      match place with
      | 0 => others
      | S further => one :: without further others
      end
  end.

Definition moved {name : Type} (same : name -> name -> bool)
  (most most_each : nat) (here : list name) (step : move name)
  : list name :=
  match step with
  | Comes who =>
      match seat_for same most most_each who here with
      | Welcome => who :: here
      | Enough => here
      | Full => here
      end
  | Leaves place => without place here
  end.

Lemma fewer_without :
  forall (name : Type) (chosen : name -> bool) here place,
  length (filter chosen (without place here)) <= length (filter chosen here).
Proof.
  intros name chosen here.
  induction here as [| one others IH]; intros place;
    [cbn [without filter length]; lia |].
  cbn [without]. destruct place as [| further].
  - cbn [filter]. destruct (chosen one); cbn [length]; lia.
  - specialize (IH further). cbn [filter].
    destruct (chosen one); cbn [length]; lia.
Qed.

Lemma not_longer_without :
  forall (name : Type) (here : list name) place,
  length (without place here) <= length here.
Proof.
  intros name here.
  induction here as [| one others IH]; intros place;
    [cbn [without length]; lia |].
  cbn [without]. destruct place as [| further]; cbn [length]; [lia |].
  specialize (IH further). lia.
Qed.

Lemma a_move_keeps_the_limits :
  forall (name : Type) (same : name -> name -> bool) most most_each here step,
  (forall one other, same one other = true -> one = other) ->
  length here <= most ->
  (forall who, length (filter (same who) here) <= most_each) ->
  length (moved same most most_each here step) <= most /\
  forall who,
  length (filter (same who) (moved same most most_each here step)) <=
  most_each.
Proof.
  intros name same most most_each here step Hsame Hall Heach.
  destruct step as [newcomer | place]; cbn [moved].
  - unfold seat_for.
    destruct (Nat.ltb_spec (length here) most) as [Hroom |];
      [| split; [exact Hall | exact Heach]].
    destruct (Nat.ltb_spec (length (filter (same newcomer) here)) most_each)
      as [Hown |]; [| split; [exact Hall | exact Heach]].
    split; [cbn [length]; lia |].
    intros who. cbn [filter].
    destruct (same who newcomer) eqn:He; cbv beta iota; [| apply Heach].
    rewrite (Hsame who newcomer He). cbn [length]. lia.
  - split.
    + pose proof (not_longer_without name here place). lia.
    + intros who.
      pose proof (fewer_without name (same who) here place).
      specialize (Heach who). lia.
Qed.

Theorem the_seats_never_run_over :
  forall (name : Type) (same : name -> name -> bool) most most_each steps,
  (forall one other, same one other = true -> one = other) ->
  length (fold_left (moved same most most_each) steps []) <= most /\
  forall who,
  length (filter (same who)
    (fold_left (moved same most most_each) steps [])) <= most_each.
Proof.
  intros name same most most_each steps Hsame.
  induction steps as [| step bygone IH] using rev_ind.
  - cbn [fold_left filter length]. split; [lia | intros who; lia].
  - rewrite fold_left_app. cbn [fold_left]. destruct IH as [Hall Heach].
    exact (a_move_keeps_the_limits name same most most_each
      (fold_left (moved same most most_each) bygone []) step Hsame
      Hall Heach).
Qed.

(* -- What a slow listener has not heard yet. -- *)

Definition room {message : Type} (most : nat) (waiting : list message)
  : list message :=
  match waiting with
  | [] => []
  | _ :: later => if length waiting <? most then waiting else later
  end.

Definition waits {message : Type} (most : nat) (waiting : list message)
  (news : message) : list message :=
  room most waiting ++ [news].

Lemma room_drops_the_oldest :
  forall (message : Type) most (waiting : list message),
  exists gone, waiting = gone ++ room most waiting.
Proof.
  intros message most waiting. unfold room.
  destruct waiting as [| oldest later]; [exists []; reflexivity |].
  destruct (length (oldest :: later) <? most).
  - exists []. reflexivity.
  - exists [oldest]. reflexivity.
Qed.

Lemma room_is_room :
  forall (message : Type) most (waiting : list message),
  0 < most -> length waiting <= most -> length (room most waiting) < most.
Proof.
  intros message most waiting Hmost Hlength. unfold room.
  destruct waiting as [| oldest later]; [cbn [length]; lia |].
  destruct (Nat.ltb_spec (length (oldest :: later)) most); [lia |].
  cbn [length] in Hlength. lia.
Qed.

Theorem a_slow_listener_misses_only_the_oldest :
  forall (message : Type) most (said : list message) news,
  exists missed kept,
  fold_left (waits most) (said ++ [news]) [] = kept ++ [news] /\
  said = missed ++ kept.
Proof.
  intros message most said news.
  assert (Hend : exists missed,
    said = missed ++ fold_left (waits most) said []).
  { induction said as [| one bygone IH] using rev_ind;
      [exists []; reflexivity |].
    destruct IH as [missed IH]. rewrite fold_left_app. cbn [fold_left].
    destruct (room_drops_the_oldest message most
      (fold_left (waits most) bygone [])) as [gone Hgone].
    exists (missed ++ gone). unfold waits at 1.
    rewrite <- app_assoc. rewrite (app_assoc gone).
    rewrite <- Hgone. rewrite app_assoc. rewrite <- IH. reflexivity. }
  destruct Hend as [missed Hend].
  destruct (room_drops_the_oldest message most
    (fold_left (waits most) said [])) as [gone Hgone].
  exists (missed ++ gone), (room most (fold_left (waits most) said [])).
  split.
  - rewrite fold_left_app. reflexivity.
  - rewrite <- app_assoc. rewrite <- Hgone. exact Hend.
Qed.

Theorem a_slow_listener_takes_a_bounded_space :
  forall (message : Type) most (said : list message),
  0 < most -> length (fold_left (waits most) said []) <= most.
Proof.
  intros message most said Hmost.
  induction said as [| one bygone IH] using rev_ind;
    [cbn [fold_left length]; lia |].
  rewrite fold_left_app. cbn [fold_left]. unfold waits at 1.
  rewrite length_app. cbn [length].
  pose proof (room_is_room message most
    (fold_left (waits most) bygone []) Hmost IH). lia.
Qed.

Theorem who_keeps_up_hears_everything :
  forall (message : Type) most (said : list message),
  length said <= most -> fold_left (waits most) said [] = said.
Proof.
  intros message most said.
  induction said as [| one bygone IH] using rev_ind;
    [intros _; reflexivity |].
  intros Hlength. rewrite length_app in Hlength. cbn [length] in Hlength.
  rewrite fold_left_app. cbn [fold_left]. rewrite IH; [| lia].
  unfold waits, room. destruct bygone as [| oldest later]; [reflexivity |].
  destruct (Nat.ltb_spec (length (oldest :: later)) most);
    [reflexivity | lia].
Qed.

(* -- Which part of a recording is sent. -- *)

Definition span (low high : nat) : option (nat * nat) :=
  if low <=? high then Some (low, high) else None.

(** Index of the last element, in a byte range or a page. *)
Definition newest (total : nat) : nat := total - 1.

Definition within (total low high : nat) : option (nat * nat) :=
  if low <? total then span low (Nat.min high (newest total)) else None.

(** The bytes to send, both ends included. Without a beginning, the number
    says how many bytes of the end are asked for. *)
Definition part (total : nat) (low high : option nat) : option (nat * nat) :=
  match low with
  | Some low =>
      match high with
      | Some high => within total low high
      | None => within total low (newest total)
      end
  | None =>
      match high with
      | Some count => within total (total - count) (newest total)
      | None => None
      end
  end.

Lemma within_lies_within :
  forall total low high from upto,
  within total low high = Some (from, upto) ->
  from = low /\ upto = Nat.min high (total - 1) /\
  from <= upto /\ upto < total.
Proof.
  intros total low high from upto. unfold within, span, newest.
  destruct (Nat.ltb_spec low total) as [Hlow | Hlow];
    [| intros He; discriminate He].
  destruct (Nat.leb_spec low (Nat.min high (total - 1))) as [Hhigh | Hhigh];
    [| intros He; discriminate He].
  cbv beta iota. intros He. injection He as Hfrom Hupto. lia.
Qed.

Theorem a_part_lies_in_the_recording :
  forall total low high from upto,
  part total low high = Some (from, upto) -> from <= upto /\ upto < total.
Proof.
  intros total low high from upto. unfold part, newest.
  destruct low as [low |]; destruct high as [high |]; cbv beta iota.
  - intros He. apply within_lies_within in He. lia.
  - intros He. apply within_lies_within in He. lia.
  - intros He. apply within_lies_within in He. lia.
  - intros He. discriminate He.
Qed.

Theorem the_end_of_a_recording_has_the_asked_length :
  forall total count from upto,
  part total None (Some count) = Some (from, upto) ->
  S upto = total /\ S upto - from = Nat.min count total.
Proof.
  intros total count from upto. unfold part, newest.
  cbv beta iota.
  intros He. apply within_lies_within in He. lia.
Qed.

Theorem an_asked_part_is_sent_as_asked :
  forall total low high,
  low <= high -> high < total ->
  part total (Some low) (Some high) = Some (low, high).
Proof.
  intros total low high Hlow Hhigh. unfold part, within, span, newest.
  replace (Nat.min high (total - 1)) with high by lia.
  destruct (Nat.ltb_spec low total); [| lia].
  destruct (Nat.leb_spec low high); [reflexivity | lia].
Qed.

(** Where the piece that begins at [low] ends. *)
Definition piece_end (most low high : nat) : nat :=
  Nat.min high (low + (most - 1)).

Fixpoint pieces (steps most low high : nat) : list (nat * nat) :=
  match steps with
  | 0 => []
  | S fewer =>
      if low <=? high
      then
        (low, piece_end most low high)
          :: pieces fewer most (S (piece_end most low high)) high
      else []
  end.

Definition bytes (piece : nat * nat) : list nat :=
  seq (fst piece) (S (snd piece) - fst piece).

Theorem every_byte_is_sent_once :
  forall steps most low high,
  0 < most -> S high - low <= steps ->
  concat (map bytes (pieces steps most low high)) =
  seq low (S high - low) /\
  forall piece,
  In piece (pieces steps most low high) -> length (bytes piece) <= most.
Proof.
  intros steps most low high Hmost. revert low.
  induction steps as [| steps IH]; intros low Hsteps.
  - replace (S high - low) with 0 by lia.
    split; [reflexivity | intros piece []].
  - cbn [pieces]. destruct (Nat.leb_spec low high) as [Hle | Hgt].
    + remember (piece_end most low high) as stop eqn:Hstop.
      unfold piece_end in Hstop.
      assert (Hrest : S high - S stop <= steps) by lia.
      destruct (IH (S stop) Hrest) as [Hall Heach].
      split.
      * cbn [map concat]. rewrite Hall. unfold bytes. cbn [fst snd].
        replace (seq (S stop) (S high - S stop))
          with (seq (low + (S stop - low)) (S high - S stop))
          by (f_equal; lia).
        rewrite <- seq_app. f_equal. lia.
      * intros piece [He | Hlater]; [| exact (Heach piece Hlater)].
        subst piece. unfold bytes. rewrite length_seq. cbn [fst snd]. lia.
    + replace (S high - low) with 0 by lia.
      split; [reflexivity | intros piece []].
Qed.

(* -- What a listener asks for. -- *)

(** A blank search asks for no offers, even with an ill-formed limit.
    The reader of the decimal field reports its sign and magnitude. *)
Inductive count :=
| Unspecified
| Malformed
| Negative
| Given (amount : nat).

Inductive discovery :=
| No_search
| Bad_limit
| Search_for (amount : nat).

Definition page_size (usual most : nat) (asked : count) : option nat :=
  match asked with
  | Unspecified => Some usual
  | Malformed => None
  | Negative => Some 1
  | Given amount => Some (Nat.max 1 (Nat.min amount most))
  end.

Definition discover (usual most : nat) (blank : bool) (asked : count) : discovery :=
  if blank then No_search
  else match page_size usual most asked with
  | None => Bad_limit
  | Some n => Search_for n
  end.

Theorem blank_words_require_no_search :
  forall usual most asked, discover usual most true asked = No_search.
Proof. reflexivity. Qed.

Theorem offers_stay_in_bounds :
  forall usual most blank asked count,
    1 <= usual <= most ->
    discover usual most blank asked = Search_for count ->
    1 <= count <= most.
Proof.
  intros usual most blank asked n [low high] E.
  assert (room : 1 <= most) by (exact (Nat.le_trans _ _ _ low high)).
  unfold discover in E. destruct blank; [discriminate E |].
  destruct asked as [| | |amount].
  - injection E as E. subst n. split; assumption.
  - discriminate E.
  - injection E as E. subst n. split; [reflexivity | exact room].
  - injection E as E. subst n.
    change (1 <= Nat.max 1 (Nat.min amount most) <= most).
    pose proof (Nat.le_min_r amount most) as bound.
    destruct (Nat.min amount most) as [|k].
    + split; [reflexivity | exact room].
    + change (1 <= S k <= most). split; [apply le_n_S, Nat.le_0_l | exact bound].
Qed.

(** The page can carry a video in addition to the typed request. A
    directly named recording on another service takes priority. For two
    videos the explicit selection wins. *)
Definition link_order {link : Type} (video : bool)
  (typed selected : option link) : list link :=
  match typed with
  | Some given =>
      match selected with
      | Some picked => if video then [picked; given] else [given; picked]
      | None => [given]
      end
  | None => match selected with Some picked => [picked] | None => [] end
  end.

Theorem the_selected_video_only_precedes_a_video :
  forall (link : Type) (given picked : link),
  link_order true (Some given) (Some picked) = [picked; given] /\
  link_order false (Some given) (Some picked) = [given; picked].
Proof. intros. split; reflexivity. Qed.

(** A song that the catalog has, the address of one, or what was typed. *)
Inductive wish (song link word : Type) :=
| Our_song (picked : song)
| Linked (there : link)
| Typed (text : word).

Arguments Our_song {song link word} picked.
Arguments Linked {song link word} there.
Arguments Typed {song link word} text.

(** [links] are in the order given by [link_order]. *)
Definition wished {song link word : Type} (known : option song)
  (links : list link) (typed : option word) : option (wish song link word) :=
  match known with
  | Some picked => Some (Our_song picked)
  | None =>
      match links with
      | there :: _ => Some (Linked there)
      | [] =>
          match typed with
          | Some text => Some (Typed text)
          | None => None
          end
      end
  end.

Theorem a_named_song_is_not_searched_for_by_words :
  forall (song link word : Type) (known : option song) (links : list link)
    (typed : option word) text,
  wished known links typed = Some (Typed text) -> known = None /\ links = [].
Proof.
  intros song link word known links typed text. unfold wished.
  destruct known as [picked |]; [intros He; discriminate He |].
  destruct links as [| there others]; [| intros He; discriminate He].
  intros _. split; reflexivity.
Qed.

Theorem only_an_empty_request_asks_for_nothing :
  forall (song link word : Type) (known : option song) (links : list link)
    (typed : option word),
  wished known links typed = None ->
  known = None /\ links = [] /\ typed = None.
Proof.
  intros song link word known links typed. unfold wished.
  destruct known as [picked |]; [intros He; discriminate He |].
  destruct links as [| there others]; [| intros He; discriminate He].
  destruct typed as [text |]; [intros He; discriminate He |].
  intros _. repeat split.
Qed.

(* -- A button that was pressed. -- *)

(** [asked]: the start of the programme that the page showed. One that does
    not say so means the programme of now. *)
Definition is_for_now (asked : option nat) (starts : nat) : bool :=
  match asked with
  | Some shown => shown =? starts
  | None => true
  end.

Theorem another_programme_gets_no_praise :
  forall shown starts, is_for_now (Some shown) starts = true -> shown = starts.
Proof.
  intros shown starts. unfold is_for_now. apply Nat.eqb_eq.
Qed.

(** What a listener can ask about a previous broadcast. A channel must
    still be open to read its scripts. Its playlist remains public. *)
Definition may_read (playlist enabled : bool) : bool := playlist || enabled.

Theorem a_closed_channel_keeps_its_scripts :
  forall playlist, may_read playlist false = true <-> playlist = true.
Proof. destruct playlist; cbn; tauto. Qed.

Theorem a_history_page_is_bounded :
  forall usual most asked n, 1 <= usual <= most ->
    page_size usual most asked = Some n -> 1 <= n <= most.
Proof.
  intros usual most asked n H E.
  apply (offers_stay_in_bounds usual most false asked n H).
  unfold discover. rewrite E. reflexivity.
Qed.

(** The ordered range contains one lookahead. The cursor is the position
    whose timestamp AND id must travel together, never the lookahead. *)
Definition next_script (size seen : nat) : option nat :=
  if size <? seen then Some (newest size) else None.

Theorem the_cursor_names_the_last_sent_script :
  forall size count i, 0 < size ->
    (next_script size count = Some i <-> S i = size /\ size < count).
Proof.
  intros size count i H. unfold next_script, newest.
  destruct (Nat.ltb_spec size count).
  - split.
    + intros E. injection E as E. lia.
    + intros [E _]. f_equal. lia.
  - split; [discriminate | intros [_ E]; lia].
Qed.

(** A picture can expire while the station is waiting for its
    notes database. A clock adjustment must not extend its lifetime
    relative to either observation of this same request. *)
Definition picture_age (opened completed expiry limit : nat) :=
  let seen := Nat.max opened completed in
  if seen <? expiry then Some (Nat.min limit (expiry - seen)) else None.

Theorem a_picture_expires_even_during_a_read :
  forall opened completed expiry limit,
    expiry <= completed -> picture_age opened completed expiry limit = None.
Proof.
  intros opened completed expiry limit Stale. unfold picture_age.
  pose proof (Nat.le_max_r opened completed).
  destruct (Nat.ltb_spec (Nat.max opened completed) expiry); [lia|reflexivity].
Qed.

Theorem a_picture_can_only_be_cached_while_retained :
  forall opened completed expiry limit age,
    picture_age opened completed expiry limit = Some age ->
    age <= limit /\ opened + age <= expiry /\ completed + age <= expiry.
Proof.
  intros opened completed expiry limit age Kept. unfold picture_age in Kept.
  destruct (Nat.max opened completed <? expiry) eqn:Live; [|discriminate].
  apply Nat.ltb_lt in Live. injection Kept as Same. subst age.
  split; [apply Nat.le_min_l|].
  pose proof (Nat.le_min_r limit (expiry - Nat.max opened completed)).
  pose proof (Nat.le_max_l opened completed).
  pose proof (Nat.le_max_r opened completed). lia.
Qed.

Theorem a_fresh_picture_is_served :
  forall opened completed expiry limit,
    opened < expiry -> completed < expiry ->
    exists age, picture_age opened completed expiry limit = Some age.
Proof.
  intros opened completed expiry limit Before After. unfold picture_age.
  assert (Live : Nat.max opened completed < expiry).
  { destruct (Nat.ltb_spec opened completed).
    - rewrite Nat.max_r; lia.
    - rewrite Nat.max_l; lia. }
  apply Nat.ltb_lt in Live. rewrite Live. eexists. reflexivity.
Qed.
