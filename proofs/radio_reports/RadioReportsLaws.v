(** What a radio station reads out from public reports of weather and traffic.

    A report holds for a while after its measurement. The national report names
    one place of each area of the country, and there is none while an area is
    missing. Listeners can hear their own place instead of its end: those words
    are recorded one after the other, and may stop at any time, so every area
    comes before any area comes again. Instants are whole seconds. Places are
    the numbers of their measuring stations. *)

From Stdlib Require Import List Bool Arith Lia Permutation.
Import ListNotations.

(** ---- While a report holds ---- *)

Definition holds (lasts since now : nat) : bool :=
  (since <=? now) && (now <? since + lasts).

(** An answer says when it was sent and how long a cache had kept it. It came
    between two whole seconds, [from] and [upto]. The clock of its sender may be
    ahead of ours, or [behind] it. *)
Definition just_sent (ahead behind sent kept from upto : nat) : bool :=
  (sent <=? from + ahead) && (upto <=? sent + behind) && (kept <=? behind).

(** ---- The national report ---- *)

Definition known (there : list nat) (place : nat) : bool :=
  existsb (Nat.eqb place) there.

(** The places of an area are in the order in which they may speak for it.
    [there] are the places with a measurement. *)
Fixpoint one_of_each (there : list nat) (areas : list (list nat))
  : option (list nat) :=
  match areas with
  | [] => Some []
  | area :: others =>
    match find (known there) area with
    | Some place =>
      match one_of_each there others with
      | Some places => Some (place :: places)
      | None => None
      end
    | None => None
    end
  end.

(** ---- One place at a time ---- *)

(** The next place of each area, and what follows it. *)
Fixpoint heads (areas : list (list nat)) : list nat :=
  match areas with
  | [] => []
  | area :: others =>
    match area with
    | [] => heads others
    | place :: _ => place :: heads others
    end
  end.

Fixpoint tails (areas : list (list nat)) : list (list nat) :=
  match areas with
  | [] => []
  | area :: others =>
    match area with
    | [] => tails others
    | _ :: more => more :: tails others
    end
  end.

(** As many rounds as [turns] is long. *)
Fixpoint in_rounds (turns : list nat) (areas : list (list nat)) : list nat :=
  match turns with
  | [] => []
  | _ :: more => heads areas ++ in_rounds more (tails areas)
  end.

Definition visited (there : list nat) (areas : list (list nat)) : list nat :=
  in_rounds (flat_map (filter (known there)) areas)
    (map (filter (known there)) areas).

Definition elsewhere (there : list nat) (areas : list (list nat)) : list nat :=
  filter (fun place => negb (existsb (fun area => known area place) areas))
    there.

(** From the place [first] on, and then those before it. *)
Definition turned (first : nat) (places : list nat) : list nat :=
  filter (fun place => first <=? place) places
  ++ filter (fun place => place <? first) places.

Definition local_order (first : nat) (there : list nat)
  (areas : list (list nat)) : list nat :=
  visited there areas ++ turned first (elsewhere there areas).

(** ---- The coldest and the warmest place ---- *)

Record reading := { rd_place : nat; rd_warmth : nat }.

Definition colder (a b : reading) : bool :=
  if rd_warmth a =? rd_warmth b then rd_place a <? rd_place b
  else rd_warmth a <? rd_warmth b.

Fixpoint coldest (best : reading) (others : list reading) : reading :=
  match others with
  | [] => best
  | m :: more => coldest (if colder m best then m else best) more
  end.

Fixpoint warmest (best : reading) (others : list reading) : reading :=
  match others with
  | [] => best
  | m :: more => warmest (if colder best m then m else best) more
  end.

Definition extremes (measures : list reading) : option (reading * reading) :=
  match measures with
  | [] => None
  | first :: others =>
    match others with
    | [] => None
    | _ :: _ => Some (coldest first others, warmest first others)
    end
  end.

(** ---- Theorems about time ---- *)

Theorem a_report_holds_from_its_measurement_on :
  forall lasts since now,
    holds lasts since now = true <-> since <= now /\ now < since + lasts.
Proof.
  intros lasts since now. unfold holds.
  rewrite andb_true_iff, Nat.leb_le, Nat.ltb_lt.
  split; intros H; exact H.
Qed.

Theorem an_old_answer_is_refused :
  forall ahead behind sent kept from upto now,
    just_sent ahead behind sent kept from upto = true ->
    from <= now -> now <= upto ->
    sent <= now + ahead /\ now <= sent + behind /\ kept <= behind.
Proof.
  intros ahead behind sent kept from upto now H A B. unfold just_sent in H.
  apply andb_true_iff in H. destruct H as [H K].
  apply andb_true_iff in H. destruct H as [F U].
  apply Nat.leb_le in F. apply Nat.leb_le in U. apply Nat.leb_le in K. lia.
Qed.

(** ---- Theorems about the national report ---- *)

Lemma known_iff : forall there place,
  known there place = true <-> In place there.
Proof.
  intros there place. unfold known. rewrite existsb_exists. split.
  - intros [x [H E]]. apply Nat.eqb_eq in E. subst x. exact H.
  - intros H. exists place. split; [exact H | apply Nat.eqb_refl].
Qed.

Theorem the_first_place_with_a_measurement_speaks :
  forall there area place,
    find (known there) area = Some place ->
    In place there
    /\ exists earlier later,
         area = earlier ++ place :: later
         /\ forall p, In p earlier -> ~ In p there.
Proof.
  intros there area place.
  induction area as [| p area IH]; cbn [find]; intros H; [discriminate H |].
  destruct (known there p) eqn:K.
  - injection H as H. subst p. split; [apply known_iff; exact K |].
    exists [], area. split; [reflexivity | intros q []].
  - destruct (IH H) as [I [earlier [later [E N]]]]. split; [exact I |].
    exists (p :: earlier), later. split; [rewrite E; reflexivity |].
    intros q [Q | Q].
    + subst q. intros T. apply known_iff in T. rewrite T in K. discriminate K.
    + exact (N q Q).
Qed.

Theorem a_national_report_names_a_place_of_every_area :
  forall there areas places,
    one_of_each there areas = Some places ->
    Forall2 (fun area place => find (known there) area = Some place)
      areas places.
Proof.
  intros there areas.
  induction areas as [| area areas IH]; cbn [one_of_each]; intros places H.
  - injection H as H. subst places. constructor.
  - destruct (find (known there) area) as [place |] eqn:F; [| discriminate H].
    destruct (one_of_each there areas) as [others |] eqn:W;
      [| discriminate H].
    injection H as H. subst places.
    constructor; [exact F |].
    apply IH. first [exact W | reflexivity].
Qed.

Lemma nobody_known : forall there area,
  find (known there) area = None <-> forall p, In p area -> ~ In p there.
Proof.
  intros there area. split.
  - intros H p I T. pose proof (find_none _ _ H p I) as K. cbv beta in K.
    apply known_iff in T. rewrite T in K. discriminate K.
  - intros H.
    destruct (find (known there) area) as [p |] eqn:F; [| reflexivity].
    apply find_some in F. destruct F as [I K]. apply known_iff in K.
    destruct (H p I K).
Qed.

Theorem without_an_area_there_is_no_national_report :
  forall there areas,
    one_of_each there areas = None
    <-> exists area, In area areas /\ forall p, In p area -> ~ In p there.
Proof.
  intros there areas.
  induction areas as [| area areas IH]; cbn [one_of_each]; split.
  - intros H. discriminate H.
  - intros [area [I _]]. destruct I.
  - intros H. destruct (find (known there) area) as [place |] eqn:F.
    + destruct (one_of_each there areas) as [places |] eqn:W;
        [discriminate H |].
      assert (M : exists other, In other areas
                                /\ forall p, In p other -> ~ In p there)
        by (apply IH; first [exact W | reflexivity]).
      destruct M as [missing [I N]]. exists missing.
      split; [right; exact I | exact N].
    + exists area. split; [left; reflexivity |].
      apply nobody_known. exact F.
  - intros [missing [I N]].
    destruct (find (known there) area) as [place |] eqn:F; [| reflexivity].
    destruct I as [I | I].
    + subst missing. apply find_some in F. destruct F as [A K].
      apply known_iff in K. destruct (N place A K).
    + destruct IH as [_ IH].
      rewrite IH; [reflexivity |]. exists missing. split; [exact I | exact N].
Qed.

(** ---- Theorems about the local places ---- *)

Lemma heads_and_tails : forall areas,
  Permutation (heads areas ++ concat (tails areas)) (concat areas).
Proof.
  induction areas as [| area areas IH]; [apply Permutation_refl |].
  destruct area as [| place more]; cbn [heads tails concat app]; [exact IH |].
  apply perm_skip.
  apply (Permutation_trans (Permutation_app_swap_app (heads areas) more
                              (concat (tails areas)))).
  apply Permutation_app_head. exact IH.
Qed.

Lemma a_round_takes_something : forall areas,
  concat (tails areas) = [] \/ 1 <= length (heads areas).
Proof.
  induction areas as [| area areas IH]; [left; reflexivity |].
  destruct area as [| place more]; cbn [heads tails]; [exact IH |].
  right. cbn [length]. lia.
Qed.

Lemma rounds_take_everything : forall turns areas,
  length (concat areas) <= length turns ->
  Permutation (in_rounds turns areas) (concat areas).
Proof.
  induction turns as [| turn turns IH]; intros areas L; cbn [in_rounds].
  - cbn [length] in L. destruct (concat areas) as [| p l] eqn:E;
      [apply Permutation_refl |].
    cbn [length] in L. lia.
  - eapply Permutation_trans; [| apply heads_and_tails].
    apply Permutation_app_head. apply IH.
    pose proof (Permutation_length (heads_and_tails areas)) as P.
    rewrite length_app in P. cbn [length] in L.
    destruct (a_round_takes_something areas) as [N | N].
    + rewrite N. cbn [length]. lia.
    + lia.
Qed.

Lemma visited_are_known : forall there areas,
  Permutation (visited there areas) (filter (known there) (concat areas)).
Proof.
  intros there areas. unfold visited.
  rewrite flat_map_concat_map, <- concat_filter_map.
  apply rounds_take_everything. apply Nat.le_refl.
Qed.

Lemma turned_keeps_everything : forall first places,
  Permutation (turned first places) places.
Proof.
  intros first places. unfold turned.
  induction places as [| x l IH]; cbn [filter]; [apply Permutation_refl |].
  destruct (first <=? x) eqn:E.
  - apply Nat.leb_le in E. destruct (x <? first) eqn:L.
    + apply Nat.ltb_lt in L. lia.
    + cbn [app]. apply perm_skip. exact IH.
  - apply Nat.leb_gt in E. apply Nat.ltb_lt in E. rewrite E.
    cbv iota. apply Permutation_sym. apply Permutation_cons_app.
    apply Permutation_sym. exact IH.
Qed.

Lemma belongs_iff : forall areas place,
  existsb (fun area => known area place) areas = true
  <-> In place (concat areas).
Proof.
  intros areas place. rewrite existsb_exists, in_concat. split.
  - intros [area [I K]]. cbv beta in K. exists area.
    split; [exact I | apply known_iff; exact K].
  - intros [area [I K]]. exists area. cbv beta.
    split; [exact I | apply known_iff; exact K].
Qed.

Theorem every_place_is_recorded_once :
  forall first there areas,
    NoDup there -> NoDup (concat areas) ->
    Permutation (local_order first there areas) there.
Proof.
  intros first there areas N A. unfold local_order.
  apply (Permutation_trans
           (Permutation_app (visited_are_known there areas)
              (turned_keeps_everything first (elsewhere there areas)))).
  unfold elsewhere. apply NoDup_Permutation; [| exact N |].
  - apply NoDup_app;
      [apply NoDup_filter; exact A | apply NoDup_filter; exact N |].
    intros p I J. apply filter_In in I. destruct I as [I _].
    apply filter_In in J. destruct J as [_ J]. cbv beta in J.
    apply belongs_iff in I. rewrite I in J. discriminate J.
  - intros p. rewrite in_app_iff, !filter_In. cbv beta. split.
    + intros [[_ K] | [T _]]; [apply known_iff; exact K | exact T].
    + intros T.
      destruct (existsb (fun area => known area p) areas) eqn:B.
      * left. split; [apply belongs_iff; exact B | apply known_iff; exact T].
      * right. split; [exact T | reflexivity].
Qed.

Lemma the_first_is_kept : forall (keep : nat -> bool) l p,
  find keep l = Some p -> exists others, filter keep l = p :: others.
Proof.
  intros keep l p.
  induction l as [| x l IH]; cbn [find filter]; intros H; [discriminate H |].
  destruct (keep x) eqn:E.
  - injection H as H. subst x. exists (filter keep l). reflexivity.
  - exact (IH H).
Qed.

Lemma heads_of_each : forall there areas places,
  one_of_each there areas = Some places ->
  heads (map (filter (known there)) areas) = places.
Proof.
  intros there areas.
  induction areas as [| area areas IH]; cbn [one_of_each]; intros places H.
  - injection H as H. subst places. reflexivity.
  - destruct (find (known there) area) as [place |] eqn:F; [| discriminate H].
    destruct (one_of_each there areas) as [others |] eqn:W;
      [| discriminate H].
    injection H as H. subst places.
    destruct (the_first_is_kept (known there) area place F) as [more M].
    cbn [map]. rewrite M. cbn [heads]. f_equal.
    apply IH. first [exact W | reflexivity].
Qed.

Theorem the_local_places_start_with_the_national_ones :
  forall first there areas places,
    one_of_each there areas = Some places ->
    exists others, local_order first there areas = places ++ others.
Proof.
  intros first there areas places H.
  pose proof (heads_of_each there areas places H) as E.
  destruct places as [| place places].
  - exists (local_order first there areas). reflexivity.
  - unfold local_order, visited.
    pose proof (Permutation_length
                  (heads_and_tails (map (filter (known there)) areas))) as L.
    rewrite <- (flat_map_concat_map (filter (known there)) areas) in L.
    rewrite E in L.
    destruct (flat_map (filter (known there)) areas) as [| turn turns].
    + cbn in L. discriminate L.
    + cbn [in_rounds]. rewrite E.
      exists (in_rounds turns (tails (map (filter (known there)) areas))
              ++ turned first (elsewhere there areas)).
      symmetry. apply app_assoc.
Qed.

(** ---- Theorems about the coldest and the warmest place ---- *)

Lemma colder_iff : forall a b,
  colder a b = true
  <-> rd_warmth a < rd_warmth b
      \/ (rd_warmth a = rd_warmth b /\ rd_place a < rd_place b).
Proof.
  intros a b. unfold colder.
  destruct (rd_warmth a =? rd_warmth b) eqn:E.
  - apply Nat.eqb_eq in E. rewrite Nat.ltb_lt. split; intros H; lia.
  - apply Nat.eqb_neq in E. rewrite Nat.ltb_lt. split; intros H; lia.
Qed.

Lemma not_colder_iff : forall a b,
  colder a b = false
  <-> rd_warmth b < rd_warmth a
      \/ (rd_warmth a = rd_warmth b /\ rd_place b <= rd_place a).
Proof.
  intros a b. unfold colder.
  destruct (rd_warmth a =? rd_warmth b) eqn:E.
  - apply Nat.eqb_eq in E. rewrite Nat.ltb_ge. split; intros H; lia.
  - apply Nat.eqb_neq in E. rewrite Nat.ltb_ge. split; intros H; lia.
Qed.

Lemma nothing_is_colder : forall others best,
  In (coldest best others) (best :: others)
  /\ forall m, In m (best :: others) -> colder m (coldest best others) = false.
Proof.
  induction others as [| x others IH]; intros best; cbn [coldest].
  - split; [left; reflexivity |]. intros m [H | []]. subst m.
    apply not_colder_iff. right. split; [reflexivity | apply Nat.le_refl].
  - destruct (colder x best) eqn:E; cbv iota.
    + destruct (IH x) as [I L]. split.
      * destruct I as [I | I]; [right; left; exact I | right; right; exact I].
      * intros m [H | [H | H]].
        -- subst m. pose proof (L x (or_introl eq_refl)) as B.
           apply not_colder_iff in B. apply colder_iff in E.
           apply not_colder_iff. lia.
        -- subst m. apply L. left. reflexivity.
        -- apply L. right. exact H.
    + destruct (IH best) as [I L]. split.
      * destruct I as [I | I]; [left; exact I | right; right; exact I].
      * intros m [H | [H | H]].
        -- subst m. apply L. left. reflexivity.
        -- subst m. pose proof (L best (or_introl eq_refl)) as B.
           apply not_colder_iff in B. apply not_colder_iff in E.
           apply not_colder_iff. lia.
        -- apply L. right. exact H.
Qed.

Lemma nothing_is_warmer : forall others best,
  In (warmest best others) (best :: others)
  /\ forall m, In m (best :: others) -> colder (warmest best others) m = false.
Proof.
  induction others as [| x others IH]; intros best; cbn [warmest].
  - split; [left; reflexivity |]. intros m [H | []]. subst m.
    apply not_colder_iff. right. split; [reflexivity | apply Nat.le_refl].
  - destruct (colder best x) eqn:E; cbv iota.
    + destruct (IH x) as [I L]. split.
      * destruct I as [I | I]; [right; left; exact I | right; right; exact I].
      * intros m [H | [H | H]].
        -- subst m. pose proof (L x (or_introl eq_refl)) as B.
           apply not_colder_iff in B. apply colder_iff in E.
           apply not_colder_iff. lia.
        -- subst m. apply L. left. reflexivity.
        -- apply L. right. exact H.
    + destruct (IH best) as [I L]. split.
      * destruct I as [I | I]; [left; exact I | right; right; exact I].
      * intros m [H | [H | H]].
        -- subst m. apply L. left. reflexivity.
        -- subst m. pose proof (L best (or_introl eq_refl)) as B.
           apply not_colder_iff in B. apply not_colder_iff in E.
           apply not_colder_iff. lia.
        -- apply L. right. exact H.
Qed.

Theorem the_coldest_and_the_warmest_are_named :
  forall measures low high,
    extremes measures = Some (low, high) ->
    In low measures /\ In high measures
    /\ forall m, In m measures ->
         colder m low = false /\ colder high m = false.
Proof.
  intros [| one [| two others]] low high H;
    [discriminate H | discriminate H |].
  cbn [extremes] in H. injection H as L W. subst low high.
  destruct (nothing_is_colder (two :: others) one) as [A B].
  destruct (nothing_is_warmer (two :: others) one) as [C D].
  split; [exact A | split; [exact C |]].
  intros m I. split; [exact (B m I) | exact (D m I)].
Qed.

Lemma one_reading_each : forall measures a b,
  NoDup (map rd_place measures) -> In a measures -> In b measures ->
  rd_place a = rd_place b -> a = b.
Proof.
  induction measures as [| m measures IH]; intros a b N A B E; [destruct A |].
  cbn [map] in N. apply NoDup_cons_iff in N. destruct N as [N M].
  destruct A as [A | A]; destruct B as [B | B].
  - rewrite <- A, <- B. reflexivity.
  - exfalso. apply N. rewrite A, E. apply in_map. exact B.
  - exfalso. apply N. rewrite B, <- E. apply in_map. exact A.
  - exact (IH a b M A B E).
Qed.

Theorem the_coldest_is_not_the_warmest :
  forall measures low high,
    NoDup (map rd_place measures) ->
    extremes measures = Some (low, high) ->
    rd_place low <> rd_place high.
Proof.
  intros measures low high N H E.
  destruct (the_coldest_and_the_warmest_are_named measures low high H)
    as [A [B C]].
  destruct measures as [| one [| two others]];
    [discriminate H | discriminate H |].
  pose proof (one_reading_each _ low high N A B E) as Q. subst high.
  destruct (C one (or_introl eq_refl)) as [F1 F2].
  destruct (C two (or_intror (or_introl eq_refl))) as [G1 G2].
  apply not_colder_iff in F1. apply not_colder_iff in F2.
  apply not_colder_iff in G1. apply not_colder_iff in G2.
  cbn [map] in N. apply NoDup_cons_iff in N. destruct N as [N _].
  apply N. left. lia.
Qed.
