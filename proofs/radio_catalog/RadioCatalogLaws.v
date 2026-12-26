(** What a radio station's song catalog keeps, finds and lets stand in.

    A song is known by the id of one service or file. This says how new details
    of a song join the known ones, which other recordings may be played for it,
    from which places a listener without any service can hear it, when the other
    services are asked for it again, how well a song answers a search, and in
    which order the found songs are shown. Reading ids, texts and files is the
    caller's. *)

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

(** ---- In which order found songs are shown ---- *)

(** Who put a video there. *)
Inductive uploader :=
| Topic       (* YouTube itself, in the channel it keeps for the artist *)
| Artist
| Somebody.

(** How near a song is to what was meant. *)
Inductive nearness :=
| Own              (* its artist and title were typed, and the station has it *)
| Of_the_topic     (* they were typed, and it is a video of that uploader *)
| Of_the_artist
| Named
| Loose.           (* something else was typed *)

Definition nearness_of (typed : bool) (s : source) (account : uploader)
  : nearness :=
  if typed then
    match s with
    | Apple_music => Named
    | Spotify => Named
    | Youtube =>
      match account with
      | Topic => Of_the_topic
      | Artist => Of_the_artist
      | Somebody => Named
      end
    | Soundcloud => Named
    | Vault => Own
    | Local => Own
    end
  else Loose.

Definition distance (n : nearness) : nat :=
  match n with
  | Own => 0
  | Of_the_topic => 1
  | Of_the_artist => 2
  | Named => 3
  | Loose => 4
  end.

Definition nearnesses : list nearness :=
  [Own; Of_the_topic; Of_the_artist; Named; Loose].

(** Of two services that are as near, the one listed here goes first. *)
Definition turns : list source :=
  [Spotify; Apple_music; Youtube; Soundcloud; Vault; Local].

Section Shown.

(** A song. No rule here looks at more of it than the choice says. *)
Context {X : Type}.

Record choice := {
  ch_song : X;
  ch_source : source;
  ch_near : nearness;
  ch_played : bool;      (* too lately to be played again *)
  ch_automatic : bool    (* a listener without any service hears it *)
}.

Definition is_at (n : nearness) (c : choice) : bool :=
  distance (ch_near c) =? distance n.

Definition by_nearness (songs : list choice) : list choice :=
  flat_map (fun n => filter (is_at n) songs) nearnesses.

(** Songs of one service stand in a line. *)
Definition is_from (s : source) (c : choice) : bool :=
  same_source (ch_source c) s.

Definition starts_at (n : nearness) (line : list choice) : bool :=
  match line with
  | [] => false
  | c :: _ => is_at n c
  end.

Definition nearest_first (lines : list (list choice)) : list (list choice) :=
  flat_map (fun n => filter (starts_at n) lines) nearnesses.

Definition lines_of (songs : list choice) : list (list choice) :=
  nearest_first (map (fun s => filter (is_from s) (by_nearness songs)) turns).

Fixpoint heads (lines : list (list choice)) : list choice :=
  match lines with
  | [] => []
  | line :: rest =>
    match line with
    | [] => heads rest
    | c :: _ => c :: heads rest
    end
  end.

Fixpoint tails (lines : list (list choice)) : list (list choice) :=
  match lines with
  | [] => []
  | line :: rest =>
    match line with
    | [] => tails rest
    | _ :: more => more :: tails rest
    end
  end.

(** One of every line, then the next of every line, for as many rounds as
    [rounds] is long. *)
Fixpoint in_rounds (rounds : list choice) (lines : list (list choice))
  : list choice :=
  match rounds with
  | [] => []
  | _ :: more => heads lines ++ in_rounds more (tails lines)
  end.

Definition mixed (songs : list choice) : list choice :=
  in_rounds songs (lines_of songs).

Definition automatic_first (songs : list choice) : list choice :=
  filter (fun c => ch_automatic c) songs
  ++ filter (fun c => negb (ch_automatic c)) songs.

Definition unplayed_first (songs : list choice) : list choice :=
  filter (fun c => negb (ch_played c)) songs
  ++ filter (fun c => ch_played c) songs.

(** ---- What a person sees ---- *)

Definition typed_first (songs : list choice) : list choice :=
  automatic_first (mixed (filter (fun c => negb (is_at Loose c)) songs))
  ++ automatic_first (mixed (filter (is_at Loose) songs)).

Definition ranked (songs : list choice) : list choice :=
  typed_first (filter (fun c => negb (ch_played c)) songs)
  ++ typed_first (filter (fun c => ch_played c) songs).

(** [taken] places of the page are gone. *)
Fixpoint page (saved : choice -> bool) (most taken : nat) (songs : list choice)
  : list choice :=
  match songs with
  | [] => []
  | c :: more =>
    if saved c then c :: page saved most taken more
    else if most <=? taken then page saved most taken more
    else c :: page saved most (S taken) more
  end.

(** A video that the search has just written into the catalog stays on the page.
    The first of the others fill it. *)
Definition shown (saved : choice -> bool) (most : nat) (songs : list choice)
  : list choice :=
  page saved most (length (filter saved songs)) songs.

(** ---- Which songs of the catalog are looked at ---- *)

Definition examined (songs : list choice) : list choice :=
  unplayed_first (by_nearness (automatic_first songs)).

Definition can_be_heard (ready : choice -> bool) (c : choice) : bool :=
  negb (is_file (ch_source c)) || ready c.

(** [taken] songs are in. After [enough] of them the first song whose names were
    not typed ends the list, and it never has more than [most]. *)
Fixpoint shortlisted (ready : choice -> bool) (enough most taken : nat)
  (songs : list choice) : list choice :=
  match songs with
  | [] => []
  | c :: more =>
    if most <=? taken then []
    else if (enough <=? taken) && is_at Loose c then []
    else if can_be_heard ready c
         then c :: shortlisted ready enough most (S taken) more
         else shortlisted ready enough most taken more
  end.

End Shown.

(** ---- Theorems about parts of a list ---- *)

Lemma both_parts_are_all : forall (A : Type) (p : A -> bool) (l : list A),
  Permutation (filter p l ++ filter (fun x => negb (p x)) l) l.
Proof.
  intros A p l.
  induction l as [| x l IH]; cbn [filter]; [apply Permutation_refl |].
  destruct (p x); cbn [negb app].
  - apply perm_skip. exact IH.
  - apply Permutation_sym. apply Permutation_cons_app.
    apply Permutation_sym. exact IH.
Qed.

Lemma the_other_part_first : forall (A : Type) (p : A -> bool) (l : list A),
  Permutation (filter (fun x => negb (p x)) l ++ filter p l) l.
Proof.
  intros A p l. eapply Permutation_trans; [apply Permutation_app_comm |].
  apply both_parts_are_all.
Qed.

Lemma one_more_in_its_parts :
  forall (A K : Type) (at_key : K -> A -> bool) (a : A) (l : list A)
         (keys : list K),
    Permutation
      (flat_map (fun k => filter (at_key k) (a :: l)) keys)
      (repeat a (length (filter (fun k => at_key k a) keys))
       ++ flat_map (fun k => filter (at_key k) l) keys).
Proof.
  intros A K at_key a l keys.
  induction keys as [| k keys IH]; [apply Permutation_refl |].
  cbn [flat_map]. cbn [filter]. destruct (at_key k a).
  - cbn [length repeat app]. apply perm_skip.
    eapply Permutation_trans; [apply Permutation_app_head; exact IH |].
    apply Permutation_app_swap_app.
  - cbv iota.
    eapply Permutation_trans; [apply Permutation_app_head; exact IH |].
    apply Permutation_app_swap_app.
Qed.

Lemma nothing_has_no_parts :
  forall (A K : Type) (at_key : K -> A -> bool) (keys : list K),
    flat_map (fun k => filter (at_key k) []) keys = [].
Proof.
  intros A K at_key keys.
  induction keys as [| k keys IH]; [reflexivity |]. exact IH.
Qed.

Lemma its_parts_are_all :
  forall (A K : Type) (at_key : K -> A -> bool) (keys : list K),
    (forall a, length (filter (fun k => at_key k a) keys) = 1) ->
    forall l, Permutation (flat_map (fun k => filter (at_key k) l) keys) l.
Proof.
  intros A K at_key keys One l. induction l as [| a l IH].
  - rewrite (nothing_has_no_parts A K at_key keys). apply Permutation_refl.
  - eapply Permutation_trans;
      [apply (one_more_in_its_parts A K at_key a l keys) |].
    rewrite One. cbn [repeat app]. apply perm_skip. exact IH.
Qed.

Lemma the_same_in_another_order :
  forall (A B : Type) (g : A -> list B) (l m : list A),
    Permutation l m -> Permutation (flat_map g l) (flat_map g m).
Proof.
  intros A B g l m P.
  induction P as [| x l m P IH | x y l | l m n P1 IH1 P2 IH2];
    cbn [flat_map].
  - apply Permutation_refl.
  - apply Permutation_app_head. exact IH.
  - apply Permutation_app_swap_app.
  - apply (Permutation_trans IH1 IH2).
Qed.

(** ---- Theorems about songs in order ---- *)

(** No later one has a smaller [place]. *)
Fixpoint in_order {A : Type} (place : A -> nat) (l : list A) : Prop :=
  match l with
  | [] => True
  | a :: more =>
    (forall b, In b more -> place a <= place b) /\ in_order place more
  end.

Lemma joined_in_order : forall (A : Type) (place : A -> nat) (l m : list A),
  in_order place l -> in_order place m ->
  (forall a b, In a l -> In b m -> place a <= place b) ->
  in_order place (l ++ m).
Proof.
  intros A place l m. induction l as [| a l IH]; intros Hl Hm C; [exact Hm |].
  cbn [app in_order]. destruct Hl as [F Hl]. split.
  - intros b I. apply in_app_iff in I. destruct I as [I | I].
    + apply F. exact I.
    + apply C; [left; reflexivity | exact I].
  - apply IH; [exact Hl | exact Hm |].
    intros x b Ix Ib. apply C; [right; exact Ix | exact Ib].
Qed.

Lemma one_place_in_order :
  forall (A : Type) (place : A -> nat) (n : nat) (l : list A),
    (forall a, In a l -> place a = n) -> in_order place l.
Proof.
  intros A place n l. induction l as [| a l IH]; intros H; [exact I |].
  cbn [in_order]. split.
  - intros b Hb. rewrite (H a (or_introl eq_refl)).
    rewrite (H b (or_intror Hb)). apply Nat.le_refl.
  - apply IH. intros b Hb. apply H. right. exact Hb.
Qed.

Lemma a_part_in_order :
  forall (A : Type) (place : A -> nat) (p : A -> bool) (l : list A),
    in_order place l -> in_order place (filter p l).
Proof.
  intros A place p l. induction l as [| a l IH]; intros H; [exact I |].
  destruct H as [F H]. cbn [filter]. destruct (p a); [| apply IH; exact H].
  cbn [in_order]. split; [| apply IH; exact H].
  intros b Hb. apply filter_In in Hb. apply F. apply Hb.
Qed.

Lemma parts_in_order :
  forall (A : Type) (place : A -> nat) (at_near : nearness -> A -> bool)
         (l : list A) (ns : list nearness),
    (forall n a, at_near n a = true -> place a = distance n) ->
    in_order distance ns ->
    in_order place (flat_map (fun n => filter (at_near n) l) ns).
Proof.
  intros A place at_near l ns P.
  induction ns as [| n ns IH]; intros H; [exact I |].
  destruct H as [F H]. cbn [flat_map]. apply joined_in_order.
  - apply (one_place_in_order A place (distance n)).
    intros a Ha. apply filter_In in Ha. apply P. apply Ha.
  - apply IH. exact H.
  - intros a b Ha Hb. apply filter_In in Ha. destruct Ha as [_ Ha].
    apply in_flat_map in Hb. destruct Hb as [m [Hm Hb]]. cbv beta in Hb.
    apply filter_In in Hb. destruct Hb as [_ Hb].
    rewrite (P n a Ha). rewrite (P m b Hb). apply F. exact Hm.
Qed.

Lemma places_that_agree :
  forall (A : Type) (place other : A -> nat) (l : list A),
    (forall a b, In a l -> In b l -> place a <= place b ->
                 other a <= other b) ->
    in_order place l -> in_order other l.
Proof.
  intros A place other l. induction l as [| a l IH]; intros G H; [exact I |].
  destruct H as [F H]. cbn [in_order]. split.
  - intros b Hb. apply G; [left; reflexivity | right; exact Hb |].
    apply F. exact Hb.
  - apply IH; [| exact H]. intros x y Hx Hy L.
    apply G; [right; exact Hx | right; exact Hy | exact L].
Qed.

Lemma nearnesses_in_order : in_order distance nearnesses.
Proof.
  unfold nearnesses. cbn [in_order].
  repeat (split;
          [intros b H; cbn [In] in H;
           repeat (destruct H as [H | H]; [subst b; cbn [distance]; lia |]);
           destruct H |]).
  exact I.
Qed.

(** ---- Theorems about found songs ---- *)

Theorem only_typed_names_are_near : forall typed s account,
  nearness_of typed s account = Loose <-> typed = false.
Proof.
  intros typed s account. destruct typed; [| split; intros _; reflexivity].
  split; intros H; [| discriminate H].
  destruct s; try discriminate H. destruct account; discriminate H.
Qed.

Section About_shown.

Context {X : Type}.

Lemma the_place_of_a_nearness : forall n (c : @choice X),
  is_at n c = true -> distance (ch_near c) = distance n.
Proof. intros n c H. apply Nat.eqb_eq. exact H. Qed.

Lemma every_nearness_is_listed_once : forall c : @choice X,
  length (filter (fun n => is_at n c) nearnesses) = 1.
Proof.
  intros c. unfold is_at, nearnesses. destruct (ch_near c); reflexivity.
Qed.

Lemma every_source_is_listed_once : forall c : @choice X,
  length (filter (fun s => is_from s c) turns) = 1.
Proof.
  intros c. unfold is_from, turns. destruct (ch_source c); reflexivity.
Qed.

Lemma by_nearness_keeps_every_song : forall songs : list (@choice X),
  Permutation (by_nearness songs) songs.
Proof.
  intros songs. unfold by_nearness.
  apply (its_parts_are_all _ _ is_at). exact every_nearness_is_listed_once.
Qed.

Lemma by_nearness_is_in_order : forall songs : list (@choice X),
  in_order (fun c => distance (ch_near c)) (by_nearness songs).
Proof.
  intros songs. unfold by_nearness.
  apply (parts_in_order _ _ is_at); [| exact nearnesses_in_order].
  exact the_place_of_a_nearness.
Qed.

(** ---- Theorems about lines of songs ---- *)

Lemma a_line_starts_once : forall line : list (@choice X),
  length (filter (fun n => starts_at n line) nearnesses)
  = match line with
    | [] => 0
    | _ :: _ => 1
    end.
Proof.
  intros line. destruct line as [| c line]; [reflexivity |].
  exact (every_nearness_is_listed_once c).
Qed.

Lemma lines_in_another_order :
  forall (B : Type) (g : list (@choice X) -> list B) lines,
    g [] = [] ->
    Permutation (flat_map g (nearest_first lines)) (flat_map g lines).
Proof.
  intros B g lines E. unfold nearest_first.
  induction lines as [| line lines IH].
  - rewrite (nothing_has_no_parts _ _ starts_at nearnesses).
    apply Permutation_refl.
  - eapply Permutation_trans;
      [apply the_same_in_another_order;
       apply (one_more_in_its_parts _ _ starts_at line lines nearnesses) |].
    rewrite (a_line_starts_once line). rewrite flat_map_app.
    destruct line as [| c line]; cbn [repeat flat_map app].
    + rewrite E. exact IH.
    + rewrite app_nil_r. apply Permutation_app_head. exact IH.
Qed.

Lemma lines_as_one : forall lines : list (list (@choice X)),
  flat_map (fun line => line) lines = concat lines.
Proof.
  intros lines. rewrite flat_map_concat_map. rewrite map_id. reflexivity.
Qed.

Lemma lines_hold_every_song : forall songs : list (@choice X),
  Permutation (concat (lines_of songs)) songs.
Proof.
  intros songs. unfold lines_of. rewrite <- lines_as_one.
  eapply Permutation_trans; [apply lines_in_another_order; reflexivity |].
  rewrite lines_as_one. rewrite <- flat_map_concat_map.
  eapply Permutation_trans; [| apply by_nearness_keeps_every_song].
  apply (its_parts_are_all _ _ is_from). exact every_source_is_listed_once.
Qed.

Lemma heads_and_tails : forall lines : list (list (@choice X)),
  Permutation (heads lines ++ concat (tails lines)) (concat lines).
Proof.
  induction lines as [| line lines IH]; [apply Permutation_refl |].
  destruct line as [| c more]; cbn [heads tails concat app]; [exact IH |].
  apply perm_skip.
  apply (Permutation_trans (Permutation_app_swap_app (heads lines) more
                              (concat (tails lines)))).
  apply Permutation_app_head. exact IH.
Qed.

Lemma a_round_takes_something : forall lines : list (list (@choice X)),
  concat (tails lines) = [] \/ 1 <= length (heads lines).
Proof.
  induction lines as [| line lines IH]; [left; reflexivity |].
  destruct line as [| c more]; cbn [heads tails]; [exact IH |].
  right. cbn [length]. lia.
Qed.

Lemma rounds_take_everything : forall (rounds : list (@choice X)) lines,
  length (concat lines) <= length rounds ->
  Permutation (in_rounds rounds lines) (concat lines).
Proof.
  induction rounds as [| r rounds IH]; intros lines L; cbn [in_rounds].
  - cbn [length] in L. destruct (concat lines) as [| c l] eqn:E;
      [apply Permutation_refl |].
    cbn [length] in L. lia.
  - eapply Permutation_trans; [| apply heads_and_tails].
    apply Permutation_app_head. apply IH.
    pose proof (Permutation_length (heads_and_tails lines)) as P.
    rewrite length_app in P. cbn [length] in L.
    destruct (a_round_takes_something lines) as [N | N].
    + rewrite N. cbn [length]. lia.
    + lia.
Qed.

Lemma mixing_keeps_every_song : forall songs : list (@choice X),
  Permutation (mixed songs) songs.
Proof.
  intros songs. unfold mixed.
  eapply Permutation_trans; [| apply lines_hold_every_song].
  apply rounds_take_everything.
  rewrite (Permutation_length (lines_hold_every_song songs)).
  apply Nat.le_refl.
Qed.

(** ---- Theorems about the first round ---- *)

Lemma heads_one_by_one : forall lines : list (list (@choice X)),
  heads lines = flat_map (firstn 1) lines.
Proof.
  induction lines as [| line lines IH]; [reflexivity |].
  destruct line as [| c more]; cbn [heads flat_map firstn app];
    [exact IH |].
  f_equal. exact IH.
Qed.

Lemma heads_are_of_their_sources :
  forall (l : list (@choice X)) (among : list source) (s : source),
    In s (map ch_source (heads (map (fun s => filter (is_from s) l) among))) ->
    In s among.
Proof.
  intros l among s. induction among as [| t among IH]; intros H; [exact H |].
  cbn [map heads] in H.
  destruct (filter (is_from t) l) as [| c more] eqn:E.
  - right. apply IH. exact H.
  - cbn [map] in H. destruct H as [H | H]; [| right; apply IH; exact H].
    left. assert (M : In c (filter (is_from t) l))
      by (rewrite E; left; reflexivity).
    apply filter_In in M. destruct M as [_ M]. unfold is_from in M.
    apply same_source_is_equality in M. rewrite <- M. exact H.
Qed.

Lemma heads_are_of_different_sources :
  forall (l : list (@choice X)) (among : list source),
    NoDup among ->
    NoDup (map ch_source (heads (map (fun s => filter (is_from s) l) among))).
Proof.
  intros l among. induction among as [| t among IH]; intros D;
    cbn [map heads]; [constructor |].
  apply NoDup_cons_iff in D. destruct D as [N D].
  destruct (filter (is_from t) l) as [| c more] eqn:E; cbn [map];
    [apply IH; exact D |].
  constructor; [| apply IH; exact D].
  assert (M : In c (filter (is_from t) l)) by (rewrite E; left; reflexivity).
  apply filter_In in M. destruct M as [_ M]. unfold is_from in M.
  apply same_source_is_equality in M. rewrite M. intros H. apply N.
  apply (heads_are_of_their_sources l). exact H.
Qed.

Lemma turns_differ : NoDup turns.
Proof.
  unfold turns.
  repeat (constructor;
          [intros H; cbn [In] in H;
           repeat (destruct H as [H | H]; [discriminate H |]); exact H |]).
  constructor.
Qed.

Lemma a_first_song_is_a_head :
  forall (c : @choice X) more lines,
    In (c :: more) lines -> In c (heads lines).
Proof.
  intros c more lines H. rewrite heads_one_by_one. apply in_flat_map.
  exists (c :: more). split; [exact H |]. left. reflexivity.
Qed.

(** A song's line starts with a song of its service that is no farther. *)
Lemma the_line_of_a_song : forall (songs : list (@choice X)) d,
  In d songs ->
  exists c more, In (c :: more) (lines_of songs)
                 /\ ch_source c = ch_source d
                 /\ distance (ch_near c) <= distance (ch_near d).
Proof.
  intros songs d I.
  assert (M : In d (filter (is_from (ch_source d)) (by_nearness songs))).
  { apply filter_In. split.
    - apply (Permutation_in _ (Permutation_sym
                                 (by_nearness_keeps_every_song songs))).
      exact I.
    - unfold is_from. apply same_source_is_equality. reflexivity. }
  pose proof (a_part_in_order _ _ (is_from (ch_source d)) _
                (by_nearness_is_in_order songs)) as Sorted.
  destruct (filter (is_from (ch_source d)) (by_nearness songs))
    as [| c more] eqn:E; [destruct M |].
  exists c, more. split; [| split].
  - unfold lines_of, nearest_first. apply in_flat_map.
    exists (ch_near c). split.
    + unfold nearnesses. destruct (ch_near c); cbn [In]; auto 10.
    + apply filter_In.
      split; [| exact (Nat.eqb_refl (distance (ch_near c)))].
      apply in_map_iff. exists (ch_source d). split; [exact E |].
      unfold turns. destruct (ch_source d); cbn [In]; auto 10.
  - assert (H : In c (filter (is_from (ch_source d)) (by_nearness songs)))
      by (rewrite E; left; reflexivity).
    apply filter_In in H. destruct H as [_ H].
    apply same_source_is_equality. exact H.
  - destruct Sorted as [F _]. destruct M as [M | M].
    + subst d. apply Nat.le_refl.
    + apply F. exact M.
Qed.

(** Where the first song of a line is. A line without a song is the last. *)
Definition opening (line : list (@choice X)) : nat :=
  match line with
  | [] => S (distance Loose)
  | c :: _ => distance (ch_near c)
  end.

Lemma lines_start_in_order : forall songs : list (@choice X),
  in_order opening (lines_of songs).
Proof.
  intros songs. unfold lines_of, nearest_first.
  apply (parts_in_order _ _ starts_at); [| exact nearnesses_in_order].
  intros n line H. destruct line as [| c line]; [discriminate H |].
  exact (the_place_of_a_nearness n c H).
Qed.

Lemma a_line_has_a_song : forall (songs : list (@choice X)) line,
  In line (lines_of songs) -> line <> [].
Proof.
  intros songs line H E. subst line.
  unfold lines_of, nearest_first in H.
  apply in_flat_map in H. destruct H as [n [_ H]]. cbv beta in H.
  apply filter_In in H. destruct H as [_ H]. discriminate H.
Qed.

Lemma it_starts_with_the_first_round : forall songs : list (@choice X),
  exists more, mixed songs = heads (lines_of songs) ++ more.
Proof.
  intros songs. unfold mixed. destruct songs as [| c songs].
  - exists []. reflexivity.
  - cbn [in_rounds]. eexists. reflexivity.
Qed.

Theorem the_nearest_song_is_the_first :
  forall (songs : list (@choice X)) c more,
    mixed songs = c :: more ->
    forall d, In d songs -> distance (ch_near c) <= distance (ch_near d).
Proof.
  intros songs c more M d I.
  destruct (the_line_of_a_song songs d I) as [h [t [L [_ H]]]].
  destruct (it_starts_with_the_first_round songs) as [others E].
  rewrite M in E. pose proof (lines_start_in_order songs) as Sorted.
  destruct (lines_of songs) as [| first rest] eqn:Lines; [destruct L |].
  assert (N : first <> [])
    by (apply (a_line_has_a_song songs); rewrite Lines; left; reflexivity).
  destruct first as [| f first]; [destruct (N eq_refl) |].
  cbn [heads app] in E. injection E as E _. subst f.
  apply (Nat.le_trans _ (distance (ch_near h))); [| exact H].
  destruct Sorted as [F _]. destruct L as [L | L].
  - injection L as L _. subst h. apply Nat.le_refl.
  - exact (F (h :: t) L).
Qed.

(** No service has its second song before the first of another one. What people
    see is ranked after this, so there a second one can come earlier. *)
Theorem every_service_is_in_the_first_round :
  forall songs : list (@choice X),
    exists first more,
      mixed songs = first ++ more
      /\ NoDup (map ch_source first)
      /\ (forall d, In d songs -> In (ch_source d) (map ch_source first)).
Proof.
  intros songs.
  destruct (it_starts_with_the_first_round songs) as [more E].
  exists (heads (lines_of songs)), more. split; [exact E |]. split.
  - eapply Permutation_NoDup;
      [| apply (heads_are_of_different_sources (by_nearness songs) turns);
         exact turns_differ].
    apply Permutation_map. apply Permutation_sym.
    rewrite (heads_one_by_one (lines_of songs)). rewrite heads_one_by_one.
    unfold lines_of. apply lines_in_another_order. reflexivity.
  - intros d I.
    destruct (the_line_of_a_song songs d I) as [c [t [L [H _]]]].
    rewrite <- H. apply in_map. apply (a_first_song_is_a_head c t). exact L.
Qed.

(** ---- Theorems about the ranking ---- *)

Lemma automatic_first_keeps_every_song : forall songs : list (@choice X),
  Permutation (automatic_first songs) songs.
Proof. intros songs. apply both_parts_are_all. Qed.

Lemma typed_first_keeps_every_song : forall songs : list (@choice X),
  Permutation (typed_first songs) songs.
Proof.
  intros songs. unfold typed_first.
  eapply Permutation_trans; [| apply (the_other_part_first _ (is_at Loose))].
  apply Permutation_app;
    (eapply Permutation_trans;
       [apply automatic_first_keeps_every_song |
        apply mixing_keeps_every_song]).
Qed.

Theorem ranking_keeps_every_song : forall songs : list (@choice X),
  Permutation (ranked songs) songs.
Proof.
  intros songs. unfold ranked.
  eapply Permutation_trans;
    [| apply (the_other_part_first _ (fun c => ch_played c))].
  apply Permutation_app; apply typed_first_keeps_every_song.
Qed.

(** Playing a song again too soon weighs most, then whether its names were
    typed, then whether everybody can hear it. *)
Definition standing (c : @choice X) : nat :=
  (if ch_played c then 4 else 0)
  + (if is_at Loose c then 2 else 0)
  + (if ch_automatic c then 0 else 1).

Lemma one_kind_in_order :
  forall (played loose : bool) (songs : list (@choice X)),
    (forall c, In c songs -> ch_played c = played /\ is_at Loose c = loose) ->
    in_order standing (automatic_first (mixed songs))
    /\ (forall c, In c (automatic_first (mixed songs)) ->
                  ch_played c = played /\ is_at Loose c = loose).
Proof.
  intros played loose songs K.
  assert (M : forall c, In c (mixed songs) ->
                        ch_played c = played /\ is_at Loose c = loose).
  { intros c H. apply K.
    apply (Permutation_in _ (mixing_keeps_every_song songs)). exact H. }
  split.
  - unfold automatic_first. apply joined_in_order.
    + apply (one_place_in_order _ _
               ((if played then 4 else 0) + (if loose then 2 else 0) + 0)).
      intros c H. apply filter_In in H. destruct H as [H A]. cbv beta in A.
      destruct (M c H) as [P L]. unfold standing. rewrite P, L, A.
      reflexivity.
    + apply (one_place_in_order _ _
               ((if played then 4 else 0) + (if loose then 2 else 0) + 1)).
      intros c H. apply filter_In in H. destruct H as [H A]. cbv beta in A.
      apply negb_true_iff in A.
      destruct (M c H) as [P L]. unfold standing. rewrite P, L, A.
      reflexivity.
    + intros a b Ha Hb. apply filter_In in Ha. apply filter_In in Hb.
      destruct Ha as [Ha A]. destruct Hb as [Hb B].
      cbv beta in A. cbv beta in B. apply negb_true_iff in B.
      destruct (M a Ha) as [Pa La]. destruct (M b Hb) as [Pb Lb].
      unfold standing. rewrite Pa, La, A, Pb, Lb, B.
      destruct played; destruct loose; cbn; lia.
  - intros c H. apply M.
    apply (Permutation_in _ (automatic_first_keeps_every_song _)). exact H.
Qed.

Lemma typed_first_in_order : forall (played : bool) (songs : list (@choice X)),
  (forall c, In c songs -> ch_played c = played) ->
  in_order standing (typed_first songs).
Proof.
  intros played songs K. unfold typed_first.
  assert (K1 : forall c, In c (filter (fun c => negb (is_at Loose c)) songs) ->
                         ch_played c = played /\ is_at Loose c = false).
  { intros c H. apply filter_In in H. destruct H as [H L]. cbv beta in L.
    split; [apply K; exact H | apply negb_true_iff; exact L]. }
  assert (K2 : forall c, In c (filter (is_at Loose) songs) ->
                         ch_played c = played /\ is_at Loose c = true).
  { intros c H. apply filter_In in H. destruct H as [H L].
    split; [apply K; exact H | exact L]. }
  destruct (one_kind_in_order played false _ K1) as [O1 M1].
  destruct (one_kind_in_order played true _ K2) as [O2 M2].
  apply joined_in_order; [exact O1 | exact O2 |].
  intros a b Ha Hb. destruct (M1 a Ha) as [Pa La].
  destruct (M2 b Hb) as [Pb Lb]. unfold standing. rewrite Pa, La, Pb, Lb.
  destruct played; destruct (ch_automatic a); destruct (ch_automatic b);
    cbn; lia.
Qed.

Theorem ranking_is_in_order : forall songs : list (@choice X),
  in_order standing (ranked songs).
Proof.
  intros songs. unfold ranked. apply joined_in_order.
  - apply (typed_first_in_order false). intros c H.
    apply filter_In in H. destruct H as [_ H]. cbv beta in H.
    apply negb_true_iff. exact H.
  - apply (typed_first_in_order true). intros c H.
    apply filter_In in H. destruct H as [_ H]. exact H.
  - intros a b Ha Hb.
    apply (Permutation_in _ (typed_first_keeps_every_song _)) in Ha.
    apply (Permutation_in _ (typed_first_keeps_every_song _)) in Hb.
    apply filter_In in Ha. apply filter_In in Hb.
    destruct Ha as [_ Ha]. destruct Hb as [_ Hb].
    cbv beta in Ha. cbv beta in Hb. apply negb_true_iff in Ha.
    unfold standing. rewrite Ha, Hb.
    destruct (is_at Loose a); destruct (ch_automatic a);
      destruct (is_at Loose b); destruct (ch_automatic b); cbn; lia.
Qed.

(** ---- Theorems about a page ---- *)

Lemma a_page_from_there_on : forall saved most (songs : list (@choice X)) taken,
  filter saved (page saved most taken songs) = filter saved songs
  /\ filter (fun c => negb (saved c)) (page saved most taken songs)
     = firstn (most - taken) (filter (fun c => negb (saved c)) songs).
Proof.
  intros saved most. induction songs as [| c songs IH]; intros taken.
  - split; [reflexivity |]. cbn [page filter]. rewrite firstn_nil. reflexivity.
  - cbn [page]. destruct (saved c) eqn:E.
    + destruct (IH taken) as [H1 H2]. cbn [filter]. rewrite E. cbn [negb].
      split; [f_equal; exact H1 | exact H2].
    + destruct (most <=? taken) eqn:L.
      * destruct (IH taken) as [H1 H2]. cbn [filter]. rewrite E. cbn [negb].
        apply Nat.leb_le in L. split; [exact H1 |]. rewrite H2.
        assert (N : most - taken = 0) by lia. rewrite N. reflexivity.
      * destruct (IH (S taken)) as [H1 H2]. cbn [filter]. rewrite E.
        cbn [negb]. apply Nat.leb_gt in L. split; [exact H1 |]. rewrite H2.
        assert (N : most - taken = S (most - S taken)) by lia. rewrite N.
        reflexivity.
Qed.

Theorem a_page_has_the_saved_songs_and_the_first_others :
  forall saved most (songs : list (@choice X)),
    filter saved (shown saved most songs) = filter saved songs
    /\ filter (fun c => negb (saved c)) (shown saved most songs)
       = firstn (most - length (filter saved songs))
           (filter (fun c => negb (saved c)) songs).
Proof.
  intros saved most songs. unfold shown. apply a_page_from_there_on.
Qed.

Theorem a_page_is_full : forall saved most (songs : list (@choice X)),
  length (filter saved songs) <= most ->
  length (shown saved most songs) = Nat.min most (length songs).
Proof.
  intros saved most songs L.
  destruct (a_page_has_the_saved_songs_and_the_first_others saved most songs)
    as [H1 H2].
  pose proof (Permutation_length (both_parts_are_all _ saved songs)) as P.
  pose proof (Permutation_length
                (both_parts_are_all _ saved (shown saved most songs))) as Q.
  rewrite length_app in P. rewrite length_app in Q.
  rewrite H1, H2 in Q. rewrite length_firstn in Q. lia.
Qed.

Lemma a_page_has_only_these_songs :
  forall saved most (songs : list (@choice X)) taken c,
    In c (page saved most taken songs) -> In c songs.
Proof.
  intros saved most. induction songs as [| d songs IH]; intros taken c H;
    [destruct H |].
  cbn [page] in H. destruct (saved d).
  - destruct H as [H | H]; [left; exact H | right; exact (IH taken c H)].
  - destruct (most <=? taken); [right; exact (IH taken c H) |].
    destruct H as [H | H]; [left; exact H | right; exact (IH (S taken) c H)].
Qed.

Lemma a_page_in_order_from_there_on :
  forall (place : @choice X -> nat) saved most songs taken,
    in_order place songs -> in_order place (page saved most taken songs).
Proof.
  intros place saved most. induction songs as [| c songs IH]; intros taken H;
    [exact I |].
  destruct H as [F H]. cbn [page]. destruct (saved c).
  - cbn [in_order]. split; [| exact (IH taken H)].
    intros b Hb. apply F.
    exact (a_page_has_only_these_songs saved most songs taken b Hb).
  - destruct (most <=? taken); [exact (IH taken H) |].
    cbn [in_order]. split; [| exact (IH (S taken) H)].
    intros b Hb. apply F.
    exact (a_page_has_only_these_songs saved most songs (S taken) b Hb).
Qed.

(** By whatever [place] the songs are in order. *)
Theorem a_page_leaves_the_order :
  forall (place : @choice X -> nat) saved most songs,
    in_order place songs -> in_order place (shown saved most songs).
Proof.
  intros place saved most songs H. unfold shown.
  apply a_page_in_order_from_there_on. exact H.
Qed.

(** ---- Theorems about the shortlist ---- *)

Definition unheard (c : @choice X) : nat := if ch_automatic c then 0 else 1.

Definition less_like (c : @choice X) : nat :=
  2 * distance (ch_near c) + unheard c.

(** Playing a song again too soon weighs most, then how near its names are to
    the typed ones, then whether everybody can hear it. *)
Definition examined_at (c : @choice X) : nat :=
  (if ch_played c then 10 else 0) + less_like c.

Lemma unheard_is_small : forall c : @choice X, unheard c <= 1.
Proof.
  intros c. unfold unheard. destruct (ch_automatic c); cbv iota; lia.
Qed.

Lemma less_like_is_small : forall c : @choice X, less_like c <= 9.
Proof.
  intros c. unfold less_like. pose proof (unheard_is_small c) as U.
  destruct (ch_near c); cbn [distance]; lia.
Qed.

Lemma automatic_first_in_order : forall songs : list (@choice X),
  in_order unheard (automatic_first songs).
Proof.
  intros songs. unfold automatic_first. apply joined_in_order.
  - apply (one_place_in_order _ _ 0). intros c H. apply filter_In in H.
    destruct H as [_ H]. cbv beta in H. unfold unheard. rewrite H.
    reflexivity.
  - apply (one_place_in_order _ _ 1). intros c H. apply filter_In in H.
    destruct H as [_ H]. cbv beta in H. apply negb_true_iff in H.
    unfold unheard. rewrite H. reflexivity.
  - intros a b Ha _. apply filter_In in Ha. destruct Ha as [_ Ha].
    cbv beta in Ha. unfold unheard at 1. rewrite Ha. apply Nat.le_0_l.
Qed.

Lemma nearnesses_differ : NoDup (map distance nearnesses).
Proof.
  unfold nearnesses. cbn [map distance].
  repeat (constructor;
          [intros H; cbn [In] in H;
           repeat (destruct H as [H | H]; [discriminate H |]); exact H |]).
  constructor.
Qed.

Lemma near_songs_in_order :
  forall (songs : list (@choice X)) (ns : list nearness),
    in_order unheard songs ->
    in_order distance ns -> NoDup (map distance ns) ->
    in_order less_like (flat_map (fun n => filter (is_at n) songs) ns).
Proof.
  intros songs ns Heard. induction ns as [| n ns IH]; intros Sorted D;
    [exact I |].
  destruct Sorted as [F Sorted]. cbn [map] in D.
  apply NoDup_cons_iff in D. destruct D as [N D].
  cbn [flat_map]. apply joined_in_order.
  - apply (places_that_agree _ unheard less_like).
    + intros a b Ha Hb L. apply filter_In in Ha. apply filter_In in Hb.
      destruct Ha as [_ Ha]. destruct Hb as [_ Hb]. unfold less_like.
      rewrite (the_place_of_a_nearness n a Ha).
      rewrite (the_place_of_a_nearness n b Hb). lia.
    + apply a_part_in_order. exact Heard.
  - apply IH; [exact Sorted | exact D].
  - intros a b Ha Hb. apply filter_In in Ha. destruct Ha as [_ Ha].
    apply in_flat_map in Hb. destruct Hb as [m [Hm Hb]]. cbv beta in Hb.
    apply filter_In in Hb. destruct Hb as [_ Hb]. unfold less_like.
    rewrite (the_place_of_a_nearness n a Ha).
    rewrite (the_place_of_a_nearness m b Hb).
    assert (E : distance n <> distance m).
    { intros E. apply N. rewrite E. apply in_map. exact Hm. }
    pose proof (F m Hm) as L. pose proof (unheard_is_small a) as U. lia.
Qed.

Theorem songs_are_examined_in_order : forall songs : list (@choice X),
  in_order examined_at (examined songs).
Proof.
  intros songs.
  assert (Sorted : in_order less_like (by_nearness (automatic_first songs))).
  { unfold by_nearness. apply near_songs_in_order.
    - apply automatic_first_in_order.
    - exact nearnesses_in_order.
    - exact nearnesses_differ. }
  unfold examined, unplayed_first. apply joined_in_order.
  - apply (places_that_agree _ less_like examined_at).
    + intros a b Ha Hb L. apply filter_In in Ha. apply filter_In in Hb.
      destruct Ha as [_ Ha]. destruct Hb as [_ Hb].
      cbv beta in Ha. cbv beta in Hb.
      apply negb_true_iff in Ha. apply negb_true_iff in Hb.
      unfold examined_at. rewrite Ha, Hb. cbv iota. lia.
    + apply a_part_in_order. exact Sorted.
  - apply (places_that_agree _ less_like examined_at).
    + intros a b Ha Hb L. apply filter_In in Ha. apply filter_In in Hb.
      destruct Ha as [_ Ha]. destruct Hb as [_ Hb].
      cbv beta in Ha. cbv beta in Hb.
      unfold examined_at. rewrite Ha, Hb. cbv iota. lia.
    + apply a_part_in_order. exact Sorted.
  - intros a b Ha Hb. apply filter_In in Ha. apply filter_In in Hb.
    destruct Ha as [_ Ha]. destruct Hb as [_ Hb].
    cbv beta in Ha. cbv beta in Hb. apply negb_true_iff in Ha.
    unfold examined_at. rewrite Ha, Hb. cbv iota.
    pose proof (less_like_is_small a) as U. lia.
Qed.

Theorem every_song_is_examined : forall songs : list (@choice X),
  Permutation (examined songs) songs.
Proof.
  intros songs. unfold examined, unplayed_first.
  eapply Permutation_trans;
    [apply (the_other_part_first _ (fun c => ch_played c)) |].
  eapply Permutation_trans; [apply by_nearness_keeps_every_song |].
  apply automatic_first_keeps_every_song.
Qed.

Theorem a_shortlisted_song_can_be_heard :
  forall ready enough most (songs : list (@choice X)) taken c,
    In c (shortlisted ready enough most taken songs) ->
    In c songs /\ (is_file (ch_source c) = true -> ready c = true).
Proof.
  intros ready enough most. induction songs as [| d songs IH];
    intros taken c H; [destruct H |].
  cbn [shortlisted] in H. destruct (most <=? taken); [destruct H |].
  destruct ((enough <=? taken) && is_at Loose d); [destruct H |].
  destruct (can_be_heard ready d) eqn:R.
  - destruct H as [H | H].
    + subst d. split; [left; reflexivity |]. intros F.
      unfold can_be_heard in R. rewrite F in R. exact R.
    + destruct (IH (S taken) c H) as [M C].
      split; [right; exact M | exact C].
  - destruct (IH taken c H) as [M C]. split; [right; exact M | exact C].
Qed.

Theorem a_shortlist_is_short :
  forall ready enough most (songs : list (@choice X)) taken,
    taken <= most ->
    length (shortlisted ready enough most taken songs) <= most - taken.
Proof.
  intros ready enough most. induction songs as [| c songs IH];
    intros taken L; cbn [shortlisted]; [cbn [length]; lia |].
  destruct (most <=? taken) eqn:M; [cbn [length]; lia |].
  apply Nat.leb_gt in M.
  destruct ((enough <=? taken) && is_at Loose c); [cbn [length]; lia |].
  destruct (can_be_heard ready c); cbv iota; [| apply IH; exact L].
  cbn [length]. pose proof (IH (S taken) M) as H. lia.
Qed.

(** However many are enough. *)
Theorem typed_songs_are_shortlisted :
  forall ready enough most (songs : list (@choice X)) taken c,
    (forall d, In d songs -> is_at Loose d = false) ->
    taken + length songs <= most ->
    In c songs -> can_be_heard ready c = true ->
    In c (shortlisted ready enough most taken songs).
Proof.
  intros ready enough most. induction songs as [| d songs IH];
    intros taken c T L I R; [destruct I |].
  cbn [length] in L. cbn [shortlisted].
  assert (M : (most <=? taken) = false) by (apply Nat.leb_gt; lia).
  rewrite M. rewrite (T d (or_introl eq_refl)). rewrite andb_false_r.
  destruct I as [I | I].
  - subst d. rewrite R. left. reflexivity.
  - assert (T' : forall x, In x songs -> is_at Loose x = false)
      by (intros x Hx; apply T; right; exact Hx).
    destruct (can_be_heard ready d); cbv iota.
    + right. apply IH; [exact T' | lia | exact I | exact R].
    + apply IH; [exact T' | lia | exact I | exact R].
Qed.

End About_shown.

(** The station's unattended reserve uses an external recording that
    a presenter has played. A known unavailable video is never announced.
    A station that requires automatic playback also needs a usable video
    among the catalog's sources of this recording. *)
Definition reserve_source (s : source) : bool :=
  match s with
  | Apple_music | Spotify | Youtube => true
  | Soundcloud | Vault | Local => false
  end.

Definition may_announce (s : source) (blocked automatic_only video : bool) : bool :=
  reserve_source s && negb blocked && (negb automatic_only || video).

Theorem an_unavailable_upload_stays_off_the_reserve :
  forall s automatic_only video, may_announce s true automatic_only video = false.
Proof. intros. unfold may_announce. destruct (reserve_source s); reflexivity. Qed.

Theorem the_station_only_announces_supported_sources :
  forall s blocked automatic_only video, may_announce s blocked automatic_only video = true <->
    (s = Apple_music \/ s = Spotify \/ s = Youtube) /\ blocked = false /\
    (automatic_only = true -> video = true).
Proof.
  intros s blocked automatic_only video. unfold may_announce.
  destruct s, blocked, automatic_only, video; cbn; intuition discriminate.
Qed.

(** Which address a supplied catalogue entry designates. A choice can
    itself be a refusal. A malformed explicit field is still present and
    cannot silently yield to an unrelated video in an older export. *)
Definition seed_reference {X : Type}
    (spotify apple soundcloud id url video : option X) : option X :=
  newer spotify (newer apple (newer soundcloud (newer id (newer url video)))).

Theorem a_dedicated_entry_has_priority :
  forall (X : Type) (s a c id url video : option X),
    newer s (newer a c) <> None ->
    seed_reference s a c id url video = newer s (newer a c).
Proof. intros X [s|] [a|] [c|] id url video H; cbn in *; congruence. Qed.

Theorem an_identifier_precedes_an_old_video :
  forall (X : Type) (id : X) url video,
    seed_reference None None None (Some id) url video = Some id.
Proof. reflexivity. Qed.

Theorem an_address_precedes_an_old_video :
  forall (X : Type) (url : X) video,
    seed_reference None None None None (Some url) video = Some url.
Proof. reflexivity. Qed.

(** A path in the local library comes from the folder scanner alone. *)
Definition seed_source (declared : option source) (actual : source) : bool :=
  negb (same_source actual Local) &&
    match declared with None => true | Some named => same_source named actual end.

Theorem a_seed_never_introduces_a_local_path :
  forall declared, seed_source declared Local = false.
Proof. reflexivity. Qed.

Theorem a_declared_provider_must_match :
  forall named actual, seed_source (Some named) actual = true -> named = actual.
Proof.
  intros named actual H. unfold seed_source in H. apply andb_true_iff in H.
  apply same_source_is_equality. exact (proj2 H).
Qed.
