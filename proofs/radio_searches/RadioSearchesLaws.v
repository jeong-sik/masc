(** What a radio station does with a search for songs.

    Its own catalog comes first. A music service is asked only when it may add
    something. The songs that were found become choices: a recording is shown
    once, with every service that has it. Reading the catalog, comparing names
    and asking the services is the caller's. *)

From Stdlib Require Import List Bool Arith Lia Permutation.
Import ListNotations.

(** ---- Whom to ask ---- *)

(** A song of the catalog that fits the search. *)
Record known (service : Type) := {
  kn_from : service;
  kn_typed : bool;  (* the search is just its artist and its title *)
  kn_rests : bool   (* it may not be played again yet *)
}.

Arguments kn_from {service} _.
Arguments kn_typed {service} _.
Arguments kn_rests {service} _.
Arguments Build_known {service} _ _ _.

Inductive wanted (service : Type) :=
| From_all
| From_one (one : service).

Arguments From_all {service}.
Arguments From_one {service} _.

(** Whether the search names one song: it has an artist and a title apart, or
    the catalog has a song with just this name. *)
Definition by_name {service : Type} (parted : bool)
  (songs : list (known service)) : bool :=
  parted || existsb (fun song => kn_typed song) songs.

(** A song that can be played, and that is the one that was named. *)
Definition offers {service : Type} (same : service -> service -> bool)
  (named : bool) (place : service) (song : known service) : bool :=
  same place (kn_from song) && (negb (kn_rests song)
  && (negb named || kn_typed song)).

Definition offered {service : Type} (same : service -> service -> bool)
  (named : bool) (place : service) (songs : list (known service)) : nat :=
  length (filter (fun song => offers same named place song) songs).

(** Of a mix one song of each service is enough. Of one service there should be
    as many as fit on the page. *)
Definition is_asked {service : Type} (same : service -> service -> bool)
  (parted : bool) (most : nat) (songs : list (known service))
  (want : wanted service) (place : service) : bool :=
  match want with
  | From_all => offered same (by_name parted songs) place songs <? 1
  | From_one one =>
    same one place && (offered same false place songs <? most)
  end.

Definition asked {service : Type} (same : service -> service -> bool)
  (parted : bool) (most : nat) (songs : list (known service))
  (want : wanted service) (places : list service) : list service :=
  filter (fun place => is_asked same parted most songs want place) places.

(** ---- Each thing once ---- *)

(** The first of those that are the same stays. *)
Fixpoint distinct {A : Type} (same : A -> A -> bool) (l : list A) : list A :=
  match l with
  | [] => []
  | x :: rest => x :: filter (fun y => negb (same x y)) (distinct same rest)
  end.

(** What the catalog has, and then what else was found. *)
Definition listed {A : Type} (same : A -> A -> bool) (most : nat)
  (own more : list A) : list A :=
  firstn most (distinct same (own ++ more)).

(** ---- Choices ---- *)

(** A song that was found, and what its recordings are kept under. *)
Record found (recording song : Type) := {
  fo_song : song;
  fo_recording : option recording
}.

Arguments fo_song {recording song} _.
Arguments fo_recording {recording song} _.
Arguments Build_found {recording song} _ _.

Definition together {recording song : Type}
  (same : recording -> recording -> bool) (a b : found recording song)
  : bool :=
  match fo_recording a with
  | Some x =>
    match fo_recording b with
    | Some y => same x y
    | None => false
    end
  | None => false
  end.

Definition belongs {recording song : Type}
  (same : recording -> recording -> bool) (x : found recording song)
  (choice : list (found recording song)) : bool :=
  match choice with
  | [] => false
  | one :: _ => together same x one
  end.

Definition with_it {recording song : Type}
  (same : recording -> recording -> bool) (x : found recording song)
  (later : list (list (found recording song)))
  : list (found recording song) :=
  concat (filter (fun choice => belongs same x choice) later).

Definition without_it {recording song : Type}
  (same : recording -> recording -> bool) (x : found recording song)
  (later : list (list (found recording song)))
  : list (list (found recording song)) :=
  filter (fun choice => negb (belongs same x choice)) later.

Definition joined {recording song : Type}
  (same : recording -> recording -> bool) (x : found recording song)
  (later : list (list (found recording song)))
  : list (list (found recording song)) :=
  (x :: with_it same x later) :: without_it same x later.

(** The songs of one recording are one choice, which stands where the first of
    them was found. *)
Fixpoint choices {recording song : Type}
  (same : recording -> recording -> bool) (l : list (found recording song))
  : list (list (found recording song)) :=
  match l with
  | [] => []
  | x :: rest => joined same x (choices same rest)
  end.

(** What the first song says that says it at all. *)
Fixpoint first_known {A B : Type} (read : A -> option B) (l : list A)
  : option B :=
  match l with
  | [] => None
  | x :: rest =>
    match read x with
    | Some b => Some b
    | None => first_known read rest
    end
  end.

(** ---- Theorems about whom to ask ---- *)

Lemma nothing_offered : forall {service : Type} same named place
  (songs : list (known service)),
  (forall song, In song songs -> offers same named place song = false) ->
  offered same named place songs = 0.
Proof.
  intros service same named place songs H. unfold offered.
  induction songs as [| a rest IH]; [reflexivity |].
  cbn [filter]. rewrite (H a (in_eq a rest)). cbv iota.
  apply IH. intros song I. apply H. apply in_cons. exact I.
Qed.

Theorem a_service_without_a_song_to_play_is_asked :
  forall (service : Type) (same : service -> service -> bool) parted most
    songs place,
    (forall song, In song songs -> same place (kn_from song) = true ->
                  kn_rests song = true) ->
    is_asked same parted most songs From_all place = true.
Proof.
  intros service same parted most songs place H. unfold is_asked.
  rewrite (nothing_offered same (by_name parted songs) place songs);
    [reflexivity |].
  intros song I. unfold offers.
  destruct (same place (kn_from song)) eqn:E; [| reflexivity].
  rewrite (H song I E). reflexivity.
Qed.

Lemma named_songs_are_no_more : forall {service : Type} same named named' place
  (songs : list (known service)),
  (named = true -> named' = true) ->
  offered same named' place songs <= offered same named place songs.
Proof.
  intros service same named named' place songs H. unfold offered.
  induction songs as [| a rest IH]; [apply le_n |].
  cbn [filter].
  destruct (offers same named' place a) eqn:E'.
  - assert (E : offers same named place a = true).
    { unfold offers in *. apply andb_true_iff in E'. destruct E' as [P E'].
      apply andb_true_iff in E'. destruct E' as [R E'].
      rewrite P. rewrite R. destruct named; [| reflexivity].
      rewrite (H eq_refl) in E'. exact E'. }
    rewrite E. cbn [length]. lia.
  - destruct (offers same named place a); cbn [length]; lia.
Qed.

Theorem other_services_keep_nobody_from_being_asked :
  forall (service : Type) (same : service -> service -> bool) parted most
    songs more place,
    (forall song, In song more -> same place (kn_from song) = false) ->
    is_asked same parted most songs From_all place = true ->
    is_asked same parted most (songs ++ more) From_all place = true.
Proof.
  intros service same parted most songs more place Other H.
  unfold is_asked in *. apply Nat.ltb_lt in H. apply Nat.ltb_lt.
  assert (N : by_name parted songs = true ->
              by_name parted (songs ++ more) = true).
  { unfold by_name. rewrite existsb_app. intros T.
    apply orb_true_iff in T. apply orb_true_iff.
    destruct T as [T | T]; [left; exact T |].
    right. apply orb_true_iff. left. exact T. }
  assert (F : offered same (by_name parted (songs ++ more)) place more = 0).
  { apply nothing_offered. intros song I. unfold offers.
    rewrite (Other song I). reflexivity. }
  assert (L := named_songs_are_no_more same (by_name parted songs)
                 (by_name parted (songs ++ more)) place songs N).
  unfold offered in *. rewrite filter_app. rewrite length_app.
  rewrite F. lia.
Qed.

Theorem the_named_song_is_enough :
  forall (service : Type) (same : service -> service -> bool) parted most
    songs place song,
    In song songs -> same place (kn_from song) = true ->
    kn_typed song = true -> kn_rests song = false ->
    is_asked same parted most songs From_all place = false.
Proof.
  intros service same parted most songs place song I P T R.
  unfold is_asked. apply Nat.ltb_ge. unfold offered.
  assert (M : In song (filter (fun one =>
                offers same (by_name parted songs) place one) songs)).
  { apply filter_In. split; [exact I |]. unfold offers.
    rewrite P. rewrite R. rewrite T.
    destruct (by_name parted songs); reflexivity. }
  destruct (filter (fun one =>
              offers same (by_name parted songs) place one) songs)
    as [| a rest]; [destruct M |].
  cbn [length]. lia.
Qed.

Theorem one_service_is_asked_alone_and_for_a_page :
  forall (service : Type) (same : service -> service -> bool) parted most
    songs one place,
    is_asked same parted most songs (From_one one) place = true ->
    same one place = true
    /\ length (filter (fun song => same place (kn_from song)
                                   && negb (kn_rests song)) songs) < most.
Proof.
  intros service same parted most songs one place H. unfold is_asked in H.
  apply andb_true_iff in H. destruct H as [P H].
  split; [exact P |]. apply Nat.ltb_lt in H. unfold offered in H.
  rewrite (filter_ext (fun song => same place (kn_from song)
                                   && negb (kn_rests song))
             (fun song => offers same false place song)); [exact H |].
  intros song. unfold offers.
  destruct (same place (kn_from song)); destruct (kn_rests song);
    reflexivity.
Qed.

(** ---- Lists that leave something out ---- *)

Inductive part_of {A : Type} : list A -> list A -> Prop :=
| no_part : part_of [] []
| stays : forall x l m, part_of l m -> part_of (x :: l) (x :: m)
| left_out : forall x l m, part_of l m -> part_of l (x :: m).

Lemma part_of_a_part : forall {A : Type} (l m k : list A),
  part_of l m -> part_of m k -> part_of l k.
Proof.
  intros A l m k P Q. revert l P.
  induction Q as [| x m k Q IH | x m k Q IH]; intros l P.
  - exact P.
  - inversion P; subst.
    + apply stays. apply IH. assumption.
    + apply left_out. apply IH. assumption.
  - apply left_out. apply IH. exact P.
Qed.

Lemma a_filter_leaves_out : forall {A : Type} (p : A -> bool) (l : list A),
  part_of (filter p l) l.
Proof.
  intros A p l. induction l as [| x rest IH]; [exact no_part |].
  cbn [filter]. destruct (p x).
  - apply stays. exact IH.
  - apply left_out. exact IH.
Qed.

Lemma pairs_of_a_filter : forall {A : Type} (R : A -> A -> Prop)
  (p : A -> bool) (l : list A),
  ForallOrdPairs R l -> ForallOrdPairs R (filter p l).
Proof.
  intros A R p l H. induction H as [| x l F H IH]; [apply FOP_nil |].
  cbn [filter]. destruct (p x); [| exact IH].
  apply FOP_cons; [| exact IH].
  apply Forall_forall. intros y I. apply filter_In in I.
  exact (proj1 (Forall_forall (R x) l) F y (proj1 I)).
Qed.

(** ---- Theorems about each thing once ---- *)

Theorem nothing_is_there_twice :
  forall (A : Type) (same : A -> A -> bool) (l : list A),
    ForallOrdPairs (fun x y => same x y = false) (distinct same l).
Proof.
  intros A same l. induction l as [| x rest IH].
  - apply FOP_nil.
  - cbn [distinct]. apply FOP_cons.
    + apply Forall_forall. intros y I. apply filter_In in I.
      destruct I as [_ N]. cbv beta in N. apply negb_true_iff. exact N.
    + apply pairs_of_a_filter. exact IH.
Qed.

Theorem everything_or_the_same_is_there :
  forall (A : Type) (same : A -> A -> bool) (l : list A),
    (forall x, same x x = true) ->
    (forall x y z, same x y = true -> same y z = true -> same x z = true) ->
    forall y, In y l ->
    exists x, In x (distinct same l) /\ same x y = true.
Proof.
  intros A same l Itself Through y I.
  induction l as [| x rest IH]; [destruct I |].
  cbn [distinct]. destruct I as [E | I].
  - subst y. exists x. split; [apply in_eq | apply Itself].
  - destruct (IH I) as [z [Z M]].
    destruct (same x z) eqn:E.
    + exists x. split; [apply in_eq | exact (Through x z y E M)].
    + exists z. split; [| exact M]. apply in_cons. apply filter_In.
      split; [exact Z |]. rewrite E. reflexivity.
Qed.

Theorem what_stays_keeps_its_order :
  forall (A : Type) (same : A -> A -> bool) (l : list A),
    part_of (distinct same l) l.
Proof.
  intros A same l. induction l as [| x rest IH]; [exact no_part |].
  cbn [distinct]. apply stays.
  exact (part_of_a_part _ _ _ (a_filter_leaves_out _ _) IH).
Qed.

Theorem what_the_catalog_has_comes_first :
  forall (A : Type) (same : A -> A -> bool) (own more : list A),
    exists others,
      distinct same (own ++ more) = distinct same own ++ others.
Proof.
  intros A same own more. induction own as [| x rest IH].
  - exists (distinct same more). reflexivity.
  - destruct IH as [others IH].
    exists (filter (fun y => negb (same x y)) others).
    cbn [app]. cbn [distinct]. rewrite IH. rewrite filter_app.
    reflexivity.
Qed.

Theorem a_list_is_no_longer_than_wanted :
  forall (A : Type) (same : A -> A -> bool) most (own more : list A),
    length (listed same most own more) <= most.
Proof.
  intros A same most own more. unfold listed. apply firstn_le_length.
Qed.

(** ---- Theorems about choices ---- *)

Lemma both_parts_hold_everything : forall {A : Type} (p : list A -> bool)
  (l : list (list A)),
  Permutation (concat (filter p l)
                 ++ concat (filter (fun one => negb (p one)) l)) (concat l).
Proof.
  intros A p l. induction l as [| a rest IH]; [apply perm_nil |].
  cbn [filter]. destruct (p a); cbn [negb]; cbn [concat].
  - rewrite <- app_assoc. apply Permutation_app_head. exact IH.
  - apply (Permutation_trans (Permutation_app_swap_app _ _ _)).
    apply Permutation_app_head. exact IH.
Qed.

Theorem every_song_is_in_one_choice :
  forall (recording song : Type) (same : recording -> recording -> bool)
    (l : list (found recording song)),
    Permutation (concat (choices same l)) l.
Proof.
  intros recording song same l. induction l as [| x rest IH].
  - apply perm_nil.
  - cbn [choices]. unfold joined, with_it, without_it. cbn [concat]. cbn [app].
    apply perm_skip.
    apply (Permutation_trans
             (both_parts_hold_everything (belongs same x)
                (choices same rest))).
    exact IH.
Qed.

Section Same_recording.

Context {recording song : Type}.
Variable same : recording -> recording -> bool.
Hypothesis same_is : forall x y, same x y = true <-> x = y.

Lemma together_is : forall a b : found recording song,
  together same a b = true <->
  exists x, fo_recording a = Some x /\ fo_recording b = Some x.
Proof.
  intros a b. unfold together. split.
  - intros T. destruct (fo_recording a) as [x |]; [| discriminate T].
    destruct (fo_recording b) as [y |]; [| discriminate T].
    apply same_is in T. subst y. exists x. split; reflexivity.
  - intros [x [A B]]. rewrite A. rewrite B. apply same_is. reflexivity.
Qed.

Lemma together_through : forall a b c : found recording song,
  together same a b = true -> together same b c = true ->
  together same a c = true.
Proof.
  intros a b c P Q. apply together_is in P. apply together_is in Q.
  destruct P as [x [A B]]. destruct Q as [y [B' C]].
  rewrite B in B'. injection B' as B'. subst y.
  apply together_is. exists x. split; [exact A | exact C].
Qed.

Lemma together_back : forall a b : found recording song,
  together same a b = true -> together same b a = true.
Proof.
  intros a b P. apply together_is in P. destruct P as [x [A B]].
  apply together_is. exists x. split; [exact B | exact A].
Qed.

(** Its first song, or one that is the same recording as that. *)
Definition of_one_recording (choice : list (found recording song)) : Prop :=
  exists one others, choice = one :: others
    /\ forall y, In y others -> together same one y = true.

Lemma every_choice_is_of_one_recording :
  forall l : list (found recording song),
  Forall of_one_recording (choices same l).
Proof.
  intros l. induction l as [| x rest IH]; [apply Forall_nil |].
  assert (Each := proj1 (Forall_forall _ _) IH).
  cbn [choices]. unfold joined, with_it, without_it. apply Forall_cons.
  - exists x.
    exists (concat (filter (fun c => belongs same x c) (choices same rest))).
    split; [reflexivity |]. intros y I. apply in_concat in I.
    destruct I as [c [C I]]. apply filter_In in C. destruct C as [C B].
    destruct (Each c C) as [one [others [E All]]]. subst c.
    cbv beta in B. unfold belongs in B. destruct I as [I | I].
    + subst y. exact B.
    + exact (together_through x one y B (All y I)).
  - apply Forall_forall. intros c C. apply filter_In in C.
    exact (Each c (proj1 C)).
Qed.

Theorem a_choice_is_one_recording :
  forall (l : list (found recording song)) one others y,
  In (one :: others) (choices same l) -> In y others ->
  together same one y = true.
Proof.
  intros l one others y C I.
  destruct (proj1 (Forall_forall _ _) (every_choice_is_of_one_recording l)
              _ C) as [one' [others' [E All]]].
  injection E as E E'. subst one'. subst others'. exact (All y I).
Qed.

Theorem a_recording_is_one_choice : forall l : list (found recording song),
  ForallOrdPairs (fun a b => forall x y, In x a -> In y b ->
                             together same x y = false) (choices same l).
Proof.
  intros l. induction l as [| x rest IH]; [apply FOP_nil |].
  assert (Each := proj1 (Forall_forall _ _)
                    (every_choice_is_of_one_recording rest)).
  assert (Own := proj1 (Forall_forall _ _)
                   (every_choice_is_of_one_recording (x :: rest))).
  cbn [choices] in *. unfold joined, with_it, without_it in *.
  apply FOP_cons; [| apply pairs_of_a_filter; exact IH].
  apply Forall_forall. intros c C u y U Y.
  apply filter_In in C. destruct C as [C N]. cbv beta in N.
  apply negb_true_iff in N.
  destruct (together same u y) eqn:T; [| reflexivity].
  destruct (Each c C) as [one [others [E All]]]. subst c.
  unfold belongs in N. rewrite <- N. symmetry.
  assert (P : together same x y = true).
  { destruct (Own _ (in_eq _ _)) as [x' [others' [E' All']]].
    injection E' as E' F. subst x'. subst others'. destruct U as [U | U].
    - subst u. exact T.
    - exact (together_through x u y (All' u U) T). }
  destruct Y as [Y | Y].
  - subst y. exact P.
  - apply (together_through x y one P). apply together_back.
    exact (All y Y).
Qed.

End Same_recording.

Definition heading {A : Type} (choice : list A) : list A :=
  match choice with
  | [] => []
  | one :: _ => [one]
  end.

Lemma headings_of_a_part : forall {A : Type} (p : list A -> bool)
  (l : list (list A)),
  part_of (flat_map heading (filter p l)) (flat_map heading l).
Proof.
  intros A p l. induction l as [| c rest IH]; [exact no_part |].
  cbn [filter]. destruct (p c); cbn [flat_map]; destruct c as [| one others];
    cbn [heading]; cbn [app].
  - exact IH.
  - apply stays. exact IH.
  - exact IH.
  - apply left_out. exact IH.
Qed.

Theorem choices_keep_the_order :
  forall (recording song : Type) (same : recording -> recording -> bool)
    (l : list (found recording song)),
    part_of (flat_map heading (choices same l)) l.
Proof.
  intros recording song same l. induction l as [| x rest IH].
  - exact no_part.
  - cbn [choices]. unfold joined, with_it, without_it. cbn [flat_map].
    cbn [heading]. cbn [app]. apply stays.
    exact (part_of_a_part _ _ _ (headings_of_a_part _ _) IH).
Qed.

Theorem what_one_song_says_is_known :
  forall (A B : Type) (read : A -> option B) (l : list A),
    first_known read l = None <-> forall x, In x l -> read x = None.
Proof.
  intros A B read l. induction l as [| a rest IH].
  - split; [intros _ x I; destruct I | intros _; reflexivity].
  - cbn [first_known]. destruct (read a) as [b |] eqn:E.
    + split; [intros N; discriminate N |].
      intros H. rewrite <- E. exact (H a (in_eq a rest)).
    + split.
      * intros N x [I | I]; [subst x; exact E |].
        exact (proj1 IH N x I).
      * intros H. apply IH. intros x I. apply H. apply in_cons. exact I.
Qed.

(** The chart is the provider's complete ordered snapshot for the
    station's storefront. There is no partial page with new ranks. *)
Definition chart_page (same_store dated : bool) (size bound : nat) :=
  same_store && dated && (0 <? size) && (size <=? bound).

Definition chart_song (is_song decimal_id : bool) := is_song && decimal_id.

Fixpoint numbered {A : Type} (place : nat) (items : list A)
    : list (nat * A) :=
  match items with
  | [] => []
  | item :: tail => (place, item) :: numbered (S place) tail
  end.

Theorem the_chart_is_local_dated_and_bounded :
  forall same_store dated size bound,
    chart_page same_store dated size bound = true <->
    same_store = true /\ dated = true /\ 0 < size /\ size <= bound.
Proof.
  intros. unfold chart_page.
  rewrite !andb_true_iff, Nat.ltb_lt, Nat.leb_le. tauto.
Qed.

Theorem other_storefronts_are_not_a_chart :
  forall dated size bound, chart_page false dated size bound = false.
Proof. intros. reflexivity. Qed.

Theorem each_chart_entry_identifies_a_song :
  forall is_song decimal_id, chart_song is_song decimal_id = true <->
    is_song = true /\ decimal_id = true.
Proof. intros. apply andb_true_iff. Qed.

Theorem numbering_keeps_the_provider_order :
  forall (A : Type) (items : list A) place,
    map snd (numbered place items) = items.
Proof.
  intros A items. induction items as [|x rest IH]; intros place; cbn.
  - reflexivity.
  - rewrite IH. reflexivity.
Qed.

Theorem ranks_are_consecutive :
  forall (A : Type) (items : list A) place,
    map fst (numbered place items) = seq place (length items).
Proof.
  intros A items. induction items as [|x rest IH]; intros place; cbn.
  - reflexivity.
  - rewrite IH. reflexivity.
Qed.

(** Spend the cross-service lookup budget on the first five results
    of a single search, or the first six across a comparison. Clip
    before filtering by service or removing duplicates. *)
Definition candidates {A : Type} (pair : bool) (songs : list A) :=
  firstn (if pair then 6 else 5) songs.

Theorem linked_songs_are_from_the_front :
  forall A pair (songs : list A),
    length (candidates pair songs) <= (if pair then 6 else 5).
Proof. intros. unfold candidates. apply firstn_le_length. Qed.

Theorem a_later_page_cannot_displace_the_first_choices :
  forall A (pair : bool) (head rest : list A),
    (if pair then 6 else 5) <= length head ->
    candidates pair (head ++ rest) = candidates pair head.
Proof.
  intros A pair head rest H. unfold candidates.
  rewrite firstn_app.
  assert (E : (if pair then 6 else 5) - length head = 0) by lia.
  rewrite E. cbn. apply app_nil_r.
Qed.

(** The library can collect notes for the first choice of each
    page before reading the second choices. *)
Fixpoint alternating {A : Type} (first second : list A) : list A :=
  match first, second with
  | [], _ => second
  | _, [] => first
  | x :: xs, y :: ys => x :: y :: alternating xs ys
  end.

Theorem lookup_keeps_all_choices :
  forall A (first second : list A),
    Permutation (first ++ second) (alternating first second).
Proof.
  intros A first. induction first as [| x xs IH]; intros [| y ys]; cbn.
  - reflexivity.
  - reflexivity.
  - rewrite app_nil_r. reflexivity.
  - apply perm_skip. eapply Permutation_trans.
    + apply Permutation_sym. apply Permutation_middle.
    + apply perm_skip. apply IH.
Qed.

Definition unchanged (identity artist title duration file : bool) :=
  identity && artist && title && duration && file.

Theorem a_changed_recording_cannot_be_confirmed :
  forall identity artist title duration file,
    unchanged identity artist title duration file = true <->
    identity = true /\ artist = true /\ title = true /\ duration = true /\ file = true.
Proof. intros. unfold unchanged. rewrite !andb_true_iff. tauto. Qed.

Definition same_queue (specified equal : bool) := negb specified || equal.

Theorem a_queue_revision_is_binding :
  forall equal, same_queue true equal = equal.
Proof. reflexivity. Qed.
