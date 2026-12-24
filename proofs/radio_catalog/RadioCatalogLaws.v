(** What a radio station's song catalog keeps, finds and lets stand in.

    A song is known by the id of one service or file. This says how new details
    of a song join the known ones, which other recordings may be played for it,
    from which places a listener without any service can hear it, when the other
    services are asked for it again, and how well a song answers a search. Reading
    ids, texts and files is the caller's. *)

From Stdlib Require Import String List Bool Arith Lia Permutation.
Import ListNotations.

(** ---- What is known of a song ---- *)

Section Details.

(** An ISRC. No rule here looks at it. *)
Context {I : Type}.

Record details := {
  de_artist : string;
  de_title : string;
  de_seconds : nat;
  de_channel : option string;
  de_tags : list string;
  de_isrc : option I;
  de_album : option string;
  de_year : option nat;
  de_file : option string   (* where a file of the station is *)
}.

Definition newer {X : Type} (said known : option X) : option X :=
  match said with
  | Some _ => said
  | None => known
  end.

(** A song that is queued or playing keeps its details until it is over. *)
Definition updated (in_use : bool) (known said : details) : details :=
  if in_use then known
  else {| de_artist := de_artist said;
          de_title := de_title said;
          de_seconds := de_seconds said;
          de_channel := newer (de_channel said) (de_channel known);
          de_tags := match de_tags said with
                     | [] => de_tags known
                     | _ :: _ => de_tags said
                     end;
          de_isrc := newer (de_isrc said) (de_isrc known);
          de_album := newer (de_album said) (de_album known);
          de_year := newer (de_year said) (de_year known);
          de_file := newer (de_file said) (de_file known) |}.

Theorem a_song_in_use_does_not_change :
  forall known said, updated true known said = known.
Proof. reflexivity. Qed.

Theorem nothing_known_is_forgotten :
  forall in_use known said,
    (de_channel known <> None -> de_channel (updated in_use known said) <> None)
    /\ (de_tags known <> [] -> de_tags (updated in_use known said) <> [])
    /\ (de_isrc known <> None -> de_isrc (updated in_use known said) <> None)
    /\ (de_album known <> None -> de_album (updated in_use known said) <> None)
    /\ (de_year known <> None -> de_year (updated in_use known said) <> None)
    /\ (de_file known <> None -> de_file (updated in_use known said) <> None).
Proof.
  intros in_use known said. destruct in_use.
  - split; [| split; [| split; [| split; [| split]]]]; intros H; exact H.
  - unfold updated, newer. cbn [de_channel de_tags de_isrc de_album de_year de_file].
    split; [| split; [| split; [| split; [| split]]]].
    + destruct (de_channel said); intros H; [discriminate | exact H].
    + destruct (de_tags said); intros H; [exact H | discriminate].
    + destruct (de_isrc said); intros H; [discriminate | exact H].
    + destruct (de_album said); intros H; [discriminate | exact H].
    + destruct (de_year said); intros H; [discriminate | exact H].
    + destruct (de_file said); intros H; [discriminate | exact H].
Qed.

Theorem what_is_said_of_a_free_song_is_known :
  forall known said,
    let now := updated false known said in
    de_artist now = de_artist said
    /\ de_title now = de_title said
    /\ de_seconds now = de_seconds said
    /\ (forall c, de_channel said = Some c -> de_channel now = Some c)
    /\ (forall t ts, de_tags said = t :: ts -> de_tags now = t :: ts)
    /\ (forall i, de_isrc said = Some i -> de_isrc now = Some i)
    /\ (forall a, de_album said = Some a -> de_album now = Some a)
    /\ (forall y, de_year said = Some y -> de_year now = Some y)
    /\ (forall f, de_file said = Some f -> de_file now = Some f).
Proof.
  intros known said now. subst now. unfold updated, newer.
  cbn [de_artist de_title de_seconds de_channel de_tags de_isrc de_album de_year
       de_file].
  split; [reflexivity |]. split; [reflexivity |]. split; [reflexivity |].
  split; [intros c H; rewrite H; reflexivity |].
  split; [intros t ts H; rewrite H; reflexivity |].
  split; [intros i H; rewrite H; reflexivity |].
  split; [intros a H; rewrite H; reflexivity |].
  split; [intros y H; rewrite H; reflexivity |].
  intros f H; rewrite H; reflexivity.
Qed.

Theorem saying_it_again_changes_nothing :
  forall in_use known said,
    updated in_use (updated in_use known said) said = updated in_use known said.
Proof.
  intros in_use known said. destruct in_use; [reflexivity |].
  unfold updated, newer.
  cbn [de_artist de_title de_seconds de_channel de_tags de_isrc de_album de_year
       de_file].
  destruct (de_channel said); destruct (de_tags said); destruct (de_isrc said);
    destruct (de_album said); destruct (de_year said); destruct (de_file said);
    reflexivity.
Qed.

End Details.

(** ---- Other recordings of a song ---- *)

Inductive source :=
| Apple_music
| Spotify
| Youtube
| Soundcloud
| Vault
| Local.

Definition same_source (a b : source) : bool :=
  match a, b with
  | Apple_music, Apple_music
  | Spotify, Spotify
  | Youtube, Youtube
  | Soundcloud, Soundcloud
  | Vault, Vault
  | Local, Local => true
  | _, _ => false
  end.

Lemma same_source_is_equality : forall a b, same_source a b = true <-> a = b.
Proof.
  intros a b.
  destruct a; destruct b; split; intros H;
    first [reflexivity | cbn in H; discriminate H].
Qed.

(** The two that the station keeps itself. *)
Definition is_file (s : source) : bool :=
  match s with
  | Vault | Local => true
  | Apple_music | Spotify | Youtube | Soundcloud => false
  end.

Record take := {
  tk_id : string;
  tk_source : source;
  tk_seconds : nat;
  tk_pin : option string   (* the contents a file must have *)
}.

Definition named (ids : list string) (m : take) : bool :=
  existsb (String.eqb (tk_id m)) ids.

Lemma not_named :
  forall ids m, named ids m = false -> ~ In (tk_id m) ids.
Proof.
  intros ids m Hn Hin.
  assert (named ids m = true) as Hy.
  { unfold named. apply existsb_exists. exists (tk_id m).
    split; [exact Hin | apply String.eqb_refl]. }
  rewrite Hy in Hn. discriminate Hn.
Qed.

Definition lasts (seconds : nat) (m : take) : bool := tk_seconds m =? seconds.

(** A group lists recordings that a person declared the same. It speaks for a
    song only at the length that the catalog has for both. *)
Definition declared (song : take) (groups : list (list take)) : list take :=
  flat_map (fun g =>
    if existsb (fun m => String.eqb (tk_id m) (tk_id song)
                         && lasts (tk_seconds song) m) g
    then filter (lasts (tk_seconds song)) g
    else []) groups.

Theorem a_declared_recording_is_of_the_song :
  forall song groups m,
    In m (declared song groups) ->
    tk_seconds m = tk_seconds song
    /\ exists g n, In g groups /\ In m g /\ In n g
                   /\ tk_id n = tk_id song /\ tk_seconds n = tk_seconds song.
Proof.
  intros song groups m Hin. unfold declared in Hin.
  apply in_flat_map in Hin. destruct Hin as [g [Hg Hm]]. cbn beta in Hm.
  destruct (existsb (fun m => String.eqb (tk_id m) (tk_id song)
                              && lasts (tk_seconds song) m) g) eqn:E;
    [| destruct Hm].
  apply filter_In in Hm. destruct Hm as [Hm Hl].
  unfold lasts in Hl. apply Nat.eqb_eq in Hl.
  apply existsb_exists in E. destruct E as [n [Hn En]].
  apply andb_true_iff in En. destruct En as [E1 E2].
  apply String.eqb_eq in E1. unfold lasts in E2. apply Nat.eqb_eq in E2.
  split; [exact Hl |]. exists g, n.
  split; [exact Hg |]. split; [exact Hm |]. split; [exact Hn |].
  split; [exact E1 | exact E2].
Qed.

(** Recordings that the station found to be the same by itself, one for each
    service that is not there yet. *)
Fixpoint linked (out : list string) (have : list source) (siblings : list take)
  : list take :=
  match siblings with
  | [] => []
  | m :: rest =>
      if named out m || is_file (tk_source m)
         || existsb (same_source (tk_source m)) have
      then linked out have rest
      else m :: linked out (tk_source m :: have) rest
  end.

Lemma a_linked_recording :
  forall siblings out have m,
    In m (linked out have siblings) ->
    In m siblings /\ named out m = false /\ is_file (tk_source m) = false
    /\ existsb (same_source (tk_source m)) have = false.
Proof.
  induction siblings as [| s rest IH]; intros out have m Hin.
  - destruct Hin.
  - cbn [linked] in Hin.
    destruct (named out s || is_file (tk_source s)
              || existsb (same_source (tk_source s)) have) eqn:E.
    + destruct (IH out have m Hin) as [H1 [H2 [H3 H4]]].
      split; [right; exact H1 |]. split; [exact H2 |].
      split; [exact H3 | exact H4].
    + apply orb_false_iff in E. destruct E as [E E3].
      apply orb_false_iff in E. destruct E as [E1 E2].
      destruct Hin as [Hin | Hin].
      * subst m. split; [left; reflexivity |]. split; [exact E1 |].
        split; [exact E2 | exact E3].
      * destruct (IH out (tk_source s :: have) m Hin) as [H1 [H2 [H3 H4]]].
        cbn [existsb] in H4. apply orb_false_iff in H4. destruct H4 as [_ H4].
        split; [right; exact H1 |]. split; [exact H2 |].
        split; [exact H3 | exact H4].
Qed.

Theorem linked_recordings_are_of_different_services :
  forall siblings out have, NoDup (map tk_source (linked out have siblings)).
Proof.
  induction siblings as [| s rest IH]; intros out have.
  - constructor.
  - cbn [linked].
    destruct (named out s || is_file (tk_source s)
              || existsb (same_source (tk_source s)) have).
    + apply IH.
    + cbn [map]. constructor; [| apply IH].
      intros Hin. apply in_map_iff in Hin. destruct Hin as [n [Hs Hn]].
      apply a_linked_recording in Hn. destruct Hn as [_ [_ [_ Hd]]].
      cbn [existsb] in Hd. apply orb_false_iff in Hd. destruct Hd as [Hd _].
      apply same_source_is_equality in Hs. rewrite Hs in Hd. discriminate Hd.
Qed.

(** What may be played for a song, besides itself. [gone] are the videos that
    no page can show. *)
Definition others (gone : list string) (song : take) (groups : list (list take))
    (siblings : list take) : list take :=
  let out := tk_id song :: gone in
  let chosen := filter (fun m => negb (named out m)) (declared song groups) in
  chosen ++ linked out (tk_source song :: map tk_source chosen) siblings.

Lemma every_other_is_allowed :
  forall gone song groups siblings m,
    In m (others gone song groups siblings) ->
    named (tk_id song :: gone) m = false
    /\ (In m (declared song groups)
        \/ (In m siblings /\ is_file (tk_source m) = false)).
Proof.
  intros gone song groups siblings m Hin. unfold others in Hin. cbv zeta in Hin.
  apply in_app_iff in Hin. destruct Hin as [Hin | Hin].
  - apply filter_In in Hin. destruct Hin as [H1 H2]. cbn beta in H2.
    apply negb_true_iff in H2. split; [exact H2 | left; exact H1].
  - apply a_linked_recording in Hin. destruct Hin as [H1 [H2 [H3 _]]].
    split; [exact H2 | right; split; [exact H1 | exact H3]].
Qed.

Theorem another_recording_is_another_and_can_be_shown :
  forall gone song groups siblings m,
    In m (others gone song groups siblings) ->
    tk_id m <> tk_id song /\ ~ In (tk_id m) gone.
Proof.
  intros gone song groups siblings m Hin.
  apply every_other_is_allowed in Hin. destruct Hin as [Hn _].
  apply not_named in Hn. split.
  - intros He. apply Hn. left. symmetry. exact He.
  - intros Hg. apply Hn. right. exact Hg.
Qed.

(** The station gives out one of its files only where a person declared it. *)
Theorem a_link_gives_out_no_file :
  forall gone song groups siblings m,
    In m (others gone song groups siblings) ->
    is_file (tk_source m) = true ->
    In m (declared song groups).
Proof.
  intros gone song groups siblings m Hin Hf.
  apply every_other_is_allowed in Hin.
  destruct Hin as [_ [Hd | [_ Hn]]]; [exact Hd |].
  rewrite Hf in Hn. discriminate Hn.
Qed.

(** ---- Where a listener without a service can hear a song ---- *)

Definition playable (gone : list string) (ready : take -> bool) (m : take) : bool :=
  match tk_source m with
  | Youtube => negb (named gone m)
  | Vault | Local => ready m
  | Apple_music | Spotify | Soundcloud => false
  end.

Definition with_source (found : list source) (m : take) : list source :=
  if existsb (same_source (tk_source m)) found then found
  else found ++ [tk_source m].

Fixpoint gather (can : take -> bool) (found : list source) (ms : list take)
  : list source :=
  match ms with
  | [] => found
  | m :: rest => gather can (if can m then with_source found m else found) rest
  end.

Lemma a_gathered_source :
  forall ms can found s,
    In s (gather can found ms) ->
    In s found \/ exists m, In m ms /\ can m = true /\ tk_source m = s.
Proof.
  induction ms as [| m rest IH]; intros can found s Hin.
  - left. exact Hin.
  - cbn [gather] in Hin.
    destruct (IH can (if can m then with_source found m else found) s Hin)
      as [H | [n [H1 [H2 H3]]]].
    + destruct (can m) eqn:Hc; [| left; exact H].
      unfold with_source in H.
      destruct (existsb (same_source (tk_source m)) found); [left; exact H |].
      apply in_app_iff in H. destruct H as [H | H]; [left; exact H |].
      destruct H as [H | H]; [| destruct H].
      right. exists m. split; [left; reflexivity |]. split; [exact Hc | exact H].
    + right. exists n. split; [right; exact H1 |]. split; [exact H2 | exact H3].
Qed.

Lemma gathered_sources_differ :
  forall ms can found, NoDup found -> NoDup (gather can found ms).
Proof.
  induction ms as [| m rest IH]; intros can found Hd; [exact Hd |].
  cbn [gather]. apply IH. destruct (can m); [| exact Hd].
  unfold with_source.
  destruct (existsb (same_source (tk_source m)) found) eqn:E; [exact Hd |].
  apply (Permutation_NoDup (Permutation_cons_append found (tk_source m))).
  constructor; [| exact Hd]. intros Hin.
  assert (existsb (same_source (tk_source m)) found = true) as Hy.
  { apply existsb_exists. exists (tk_source m).
    split; [exact Hin | apply same_source_is_equality; reflexivity]. }
  rewrite Hy in E. discriminate E.
Qed.

(** The songs in a question can have another length than the catalog gives
    them. A group cannot speak for such a song. *)
Definition settled (asked : list take) (groups : list (list take)) : list (list take) :=
  map (filter (fun m =>
    forallb (fun p => negb (String.eqb (tk_id p) (tk_id m))
                      || lasts (tk_seconds m) p) asked)) groups.

(** While songs are only put in order, a file without a pin counts as ready
    before anybody looks at it. *)
Definition own_ready (ordering : bool) (ready : take -> bool) (m : take) : bool :=
  (ordering && match tk_pin m with None => true | Some _ => false end) || ready m.

Definition automatic (ordering : bool) (gone : list string) (ready : take -> bool)
    (song : take) (groups : list (list take)) (siblings : list take) : list source :=
  gather (fun m => same_source (tk_source m) Youtube && playable gone ready m)
    (gather (playable gone ready)
       (if playable gone (own_ready ordering ready) song then [tk_source song] else [])
       (declared song groups))
    siblings.

Theorem automatic_sources_differ :
  forall ordering gone ready song groups siblings,
    NoDup (automatic ordering gone ready song groups siblings).
Proof.
  intros ordering gone ready song groups siblings. unfold automatic.
  apply gathered_sources_differ. apply gathered_sources_differ.
  destruct (playable gone (own_ready ordering ready) song).
  - constructor; [intros H; destruct H | constructor].
  - constructor.
Qed.

(** Each place has a recording of the song that is there: a video a page can
    show, or a file that was ready. *)
Theorem an_automatic_source_has_a_recording :
  forall ordering gone ready song groups siblings s,
    In s (automatic ordering gone ready song groups siblings) ->
    (exists m, tk_source m = s /\ playable gone ready m = true
               /\ (m = song \/ In m (declared song groups) \/ In m siblings))
    \/ (s = tk_source song /\ is_file s = true /\ ordering = true
        /\ tk_pin song = None).
Proof.
  intros ordering gone ready song groups siblings s Hin. unfold automatic in Hin.
  apply a_gathered_source in Hin. destruct Hin as [Hin | [m [H1 [H2 H3]]]].
  - apply a_gathered_source in Hin. destruct Hin as [Hin | [m [H1 [H2 H3]]]].
    + destruct (playable gone (own_ready ordering ready) song) eqn:Hp;
        [| destruct Hin].
      destruct Hin as [Hin | Hin]; [| destruct Hin]. subst s.
      destruct (playable gone ready song) eqn:Hr.
      * left. exists song. split; [reflexivity |]. split; [exact Hr |].
        left. reflexivity.
      * right. split; [reflexivity |].
        unfold playable, own_ready in Hp. unfold playable in Hr.
        destruct (tk_source song);
          try discriminate Hp; try (rewrite Hr in Hp; discriminate Hp);
          (split; [reflexivity |]);
          rewrite Hr in Hp; rewrite orb_false_r in Hp;
          apply andb_true_iff in Hp; destruct Hp as [Ho Hn];
          (split; [exact Ho |]);
          destruct (tk_pin song); [discriminate Hn | reflexivity
                                   | discriminate Hn | reflexivity].
    + left. exists m. split; [exact H3 |]. split; [exact H2 |].
      right. left. exact H1.
  - cbn beta in H2. apply andb_true_iff in H2. destruct H2 as [_ H2].
    left. exists m. split; [exact H3 |]. split; [exact H2 |].
    right. right. exact H1.
Qed.

(** ---- When the other services are asked again ---- *)

Inductive outcome :=
| Linked        (* a recording on another service was found *)
| Alone         (* every service answered, and none has it *)
| Unanswered.

(** In quarters of an hour. *)
Definition rests (o : outcome) : nat :=
  match o with
  | Linked => 4 * 24
  | Alone => 4
  | Unanswered => 1
  end.

(** [age] is how long ago they were asked, and [quarter] a quarter of an hour in
    the same unit. *)
Definition ask_again (quarter : nat) (o : outcome) (age : nat) : bool :=
  rests o * quarter <=? age.

Theorem once_due_it_stays_due :
  forall quarter o age later,
    age <= later -> ask_again quarter o age = true ->
    ask_again quarter o later = true.
Proof.
  intros quarter o age later Hle Hdue. unfold ask_again in *.
  apply Nat.leb_le in Hdue. apply Nat.leb_le. lia.
Qed.

Theorem what_was_found_rests_longest :
  forall quarter o age,
    ask_again quarter Linked age = true -> ask_again quarter o age = true
    /\ ask_again quarter Unanswered age = true.
Proof.
  intros quarter o age H. unfold ask_again in *.
  apply Nat.leb_le in H. cbn [rests] in H.
  split; apply Nat.leb_le; [| cbn [rests]; lia].
  destruct o; cbn [rests]; lia.
Qed.

(** ---- How well a song answers a search ---- *)

(** The words that are looked for: those that say something, or all of them when
    none does. *)
Definition looked_for {A : Type} (says : A -> bool) (words : list A) : list A :=
  match filter says words with
  | [] => words
  | w :: ws => w :: ws
  end.

Theorem something_is_looked_for :
  forall (A : Type) (says : A -> bool) (words : list A),
    (words <> [] -> looked_for says words <> [])
    /\ (forall w, In w (looked_for says words) -> In w words).
Proof.
  intros A says words. unfold looked_for.
  destruct (filter says words) as [| w ws] eqn:E.
  - split; [intros H; exact H | intros w H; exact H].
  - split; [intros _ H; discriminate H |].
    intros v Hv. rewrite <- E in Hv. apply filter_In in Hv. apply Hv.
Qed.

Inductive rank :=
| Whole               (* the searched words stand there as they were typed *)
| Every_word
| Words (n : nat).    (* so many of them, half or more *)

Definition found_words (hits : list bool) : nat :=
  length (filter (fun hit => hit) hits).

Definition word_rank (hits : list bool) : option rank :=
  if found_words hits =? 0 then None
  else if found_words hits =? length hits then Some Every_word
  else if length hits <=? 2 * found_words hits then Some (Words (found_words hits))
  else None.

Definition rank_of (whole : bool) (hits : list bool) : option rank :=
  if whole then Some Whole else word_rank hits.

(** [a] is listed before [b]. *)
Definition before (a b : rank) : bool :=
  match a, b with
  | Whole, Whole => false
  | Whole, Every_word => true
  | Whole, Words _ => true
  | Every_word, Whole => false
  | Every_word, Every_word => false
  | Every_word, Words _ => true
  | Words _, Whole => false
  | Words _, Every_word => false
  | Words m, Words n => n <? m
  end.

Theorem before_orders_the_ranks :
  (forall a, before a a = false)
  /\ (forall a b c, before a b = true -> before b c = true -> before a c = true).
Proof.
  split.
  - intros a. destruct a; cbn [before]; [reflexivity | reflexivity | apply Nat.ltb_irrefl].
  - intros a b c Hab Hbc.
    destruct a; destruct b; cbn [before] in Hab; try discriminate Hab;
      destruct c; cbn [before] in Hbc |- *; try discriminate Hbc;
      try reflexivity.
    apply Nat.ltb_lt in Hab. apply Nat.ltb_lt in Hbc. apply Nat.ltb_lt. lia.
Qed.

Lemma found_words_are_searched_words :
  forall hits, found_words hits <= length hits.
Proof.
  intros hits. unfold found_words. apply filter_length_le.
Qed.

(** Of two songs asked about the same words, the one with more of them is not
    listed after the other, and it is listed if the other is. *)
Theorem more_words_rank_no_lower :
  forall fewer more r,
    length fewer = length more -> found_words fewer <= found_words more ->
    word_rank fewer = Some r ->
    exists better, word_rank more = Some better /\ before r better = false.
Proof.
  intros fewer more r Hlen Hmore Hf.
  pose proof (found_words_are_searched_words fewer) as Bf.
  pose proof (found_words_are_searched_words more) as Bm.
  unfold word_rank in Hf |- *.
  destruct (found_words fewer =? 0) eqn:F0; [discriminate Hf |].
  apply Nat.eqb_neq in F0.
  assert ((found_words more =? 0) = false) as M0 by (apply Nat.eqb_neq; lia).
  rewrite M0.
  destruct (found_words fewer =? length fewer) eqn:F1.
  - apply Nat.eqb_eq in F1. injection Hf as Hf. subst r.
    assert ((found_words more =? length more) = true) as M1
      by (apply Nat.eqb_eq; lia).
    rewrite M1. exists Every_word. split; reflexivity.
  - destruct (length fewer <=? 2 * found_words fewer) eqn:F2; [| discriminate Hf].
    apply Nat.leb_le in F2. injection Hf as Hf. subst r.
    destruct (found_words more =? length more) eqn:M1.
    + exists Every_word. split; reflexivity.
    + assert ((length more <=? 2 * found_words more) = true) as M2
        by (apply Nat.leb_le; lia).
      rewrite M2. exists (Words (found_words more)). split; [reflexivity |].
      cbn [before]. apply Nat.ltb_ge. exact Hmore.
Qed.
