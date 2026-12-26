(** What the Design Studio worker decides about its records.

    A Keeper sends the words of a page and gets a draft with a number. The
    drawing is measured, and the promises of the design are held against the
    readings: those that its author wrote down, and those that every design
    makes from the start, such as words that can be read on their ground. A
    draft goes out as a release with a version, and other repositories use it.

    The RFC "keepers draw designs and people choose them" says what each answer
    is for: D1 the number, D3 and D6 the promises, D7 the versions. *)

From Stdlib Require Import QArith_base BinInt Znat Arith Bool Lia List Permutation Sorted.
Import ListNotations.
Open Scope nat_scope.

(** ---- The number of a draft ---- *)

(** [Already]: the call made that draft. [Next]: it makes a new one. *)
Inductive numbered := Already (draft : nat) | Next (draft : nat).

Section Numbers.

(** What tells one call from another: who asked, and all that was sent. *)
Context {call : Type}.
Variable same : call -> call -> bool.

(** [used]: the highest number that the design ever gave, as the studio wrote it
    down. It can be above all the drafts that are there. A design can go on from
    a release whose drafts are in an older file, and the studio can stop when it
    has written the number and not yet the draft.
    [drafts]: every draft with the call that made it, in any order. *)
Fixpoint number (used : nat) (drafts : list (nat * call)) (asked : call) : numbered :=
  match drafts with
  | [] => Next (S used)
  | (draft, made_by) :: rest =>
    if same made_by asked then Already draft else number (Nat.max used draft) rest asked
  end.

Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.

Lemma number_answers : forall drafts asked used,
  match number used drafts asked with
  | Already draft => In (draft, asked) drafts
  | Next draft =>
    (forall other, ~ In (other, asked) drafts) /\ draft = S (Nat.max used (list_max (map fst drafts)))
  end.
Proof.
  induction drafts as [|[first made_by] rest IH]; intros asked used; cbn [number].
  - split; [intros other [] | cbn; lia].
  - destruct (same made_by asked) eqn:E.
    + apply same_is_equal in E. subst made_by. left. reflexivity.
    + specialize (IH asked (Nat.max used first)).
      destruct (number (Nat.max used first) rest asked) as [draft|draft].
      * right. exact IH.
      * destruct IH as [N M]. split.
        -- intros other [K|K]; [|exact (N other K)]. injection K as _ K.
           apply same_is_equal in K. rewrite K in E. discriminate E.
        -- change (list_max (map fst ((first, made_by) :: rest))) with (Nat.max first (list_max (map fst rest))). lia.
Qed.

(** A number that is given back is the number of a draft that this call made. *)
Theorem an_old_number_is_of_the_same_call : forall used drafts asked draft,
  number used drafts asked = Already draft -> In (draft, asked) drafts.
Proof. intros used drafts asked draft E. pose proof (number_answers drafts asked used) as A. rewrite E in A. exact A. Qed.

(** A call that made no draft yet gets the next number after all that were used:
    1 for a new design. *)
Theorem a_new_call_gets_the_next_number : forall used drafts asked draft,
  number used drafts asked = Next draft ->
  draft = S (Nat.max used (list_max (map fst drafts)))
  /\ (forall other, ~ In (other, asked) drafts)
  /\ (forall other made_by, In (other, made_by) drafts -> other < draft).
Proof.
  intros used drafts asked draft E. pose proof (number_answers drafts asked used) as A.
  rewrite E in A. destruct A as [N M].
  split; [exact M|]. split; [exact N|]. intros other made_by K.
  pose proof (proj1 (list_max_le (map fst drafts) _) (Nat.le_refl _)) as Most. rewrite Forall_forall in Most.
  specialize (Most other (in_map fst _ _ K)). lia.
Qed.

(** A design as time goes by: the highest number that was used, and the drafts.
    The number of a new draft is written down first and then the draft, and one
    call is answered at a time. None is ever taken away. A table hands out its
    rows in any order. *)
Inductive grows_into (used : nat) (before : list (nat * call)) : nat -> list (nat * call) -> Prop :=
  | Still : grows_into used before used before
  | In_another_order later drafts again :
      grows_into used before later drafts -> Permutation drafts again -> grows_into used before later again
  | One_more later drafts asked draft :
      grows_into used before later drafts -> number later drafts asked = Next draft ->
      grows_into used before draft ((draft, asked) :: drafts)
  (** The studio stopped between the two. *)
  | One_left_out later drafts asked draft :
      grows_into used before later drafts -> number later drafts asked = Next draft ->
      grows_into used before draft drafts.

Lemma growth_goes_on : forall one two three first second third,
  grows_into one first two second -> grows_into two second three third -> grows_into one first three third.
Proof.
  intros one two three first second third G H.
  induction H as [|later drafts again H IH P|later drafts asked draft H IH E|later drafts asked draft H IH E].
  - exact G.
  - exact (In_another_order _ _ _ _ _ IH P).
  - exact (One_more _ _ _ _ _ _ IH E).
  - exact (One_left_out _ _ _ _ _ _ IH E).
Qed.

Lemma no_draft_is_lost : forall used before later after one,
  grows_into used before later after -> In one before -> In one after.
Proof.
  intros used before later after one G K.
  induction G as [|later drafts again G IH P|later drafts asked draft G IH E|later drafts asked draft G IH E].
  - exact K.
  - exact (Permutation_in _ P IH).
  - right. exact IH.
  - exact IH.
Qed.

Lemma what_was_used_only_grows : forall used before later after, grows_into used before later after -> used <= later.
Proof.
  intros used before later after G.
  induction G as [|later drafts again G IH P|later drafts asked draft G IH E|later drafts asked draft G IH E]; [lia | exact IH | |];
    pose proof (proj1 (a_new_call_gets_the_next_number _ _ _ _ E)); lia.
Qed.

(** A number that was used once never becomes the number of another draft, also
    when its own draft was never written or is in an older file. *)
Theorem a_number_is_used_once : forall used before later after draft asked,
  grows_into used before later after -> In (draft, asked) after -> In (draft, asked) before \/ used < draft.
Proof.
  intros used before later after draft asked G K.
  induction G as [|later drafts again G IH P|later drafts new next_one G IH E|later drafts new next_one G IH E].
  - left. exact K.
  - exact (IH (Permutation_in _ (Permutation_sym P) K)).
  - destruct K as [K|K]; [|exact (IH K)]. injection K as K _. subst next_one. right.
    pose proof (what_was_used_only_grows _ _ _ _ G). pose proof (proj1 (a_new_call_gets_the_next_number _ _ _ _ E)). lia.
  - exact (IH K).
Qed.

Lemma numbers_and_calls_are_different : forall used later drafts, grows_into used [] later drafts ->
  NoDup (map fst drafts) /\ NoDup (map snd drafts).
Proof.
  intros used later drafts G.
  induction G as [|later drafts again G IH P|later drafts asked draft G [N C] E|later drafts asked draft G IH E].
  - split; constructor.
  - rewrite <- P. exact IH.
  - destruct (a_new_call_gets_the_next_number _ _ _ _ E) as (_ & New & Above). cbn [map fst snd]. split; constructor.
    + intros K. apply in_map_iff in K. destruct K as [[other made_by] [Q K]]. cbn [fst] in Q. subst other.
      specialize (Above _ _ K). lia.
    + exact N.
    + intros K. apply in_map_iff in K. destruct K as [[other made_by] [Q K]]. cbn [snd] in Q. subst made_by. exact (New other K).
    + exact C.
  - exact IH.
Qed.

Lemma told_apart {row field : Type} (f : row -> field) : forall rows one other,
  NoDup (map f rows) -> In one rows -> In other rows -> f one = f other -> one = other.
Proof.
  induction rows as [|first rest IH]; intros one other N I J E; [destruct I|].
  cbn [map] in N. apply NoDup_cons_iff in N. destruct N as [Alone N].
  destruct I as [I|I]; destruct J as [J|J].
  - subst one other. reflexivity.
  - subst first. exfalso. apply Alone. rewrite E. apply in_map. exact J.
  - subst first. exfalso. apply Alone. rewrite <- E. apply in_map. exact I.
  - exact (IH one other N I J E).
Qed.

(** One number is one call, and one call has one number. *)
Theorem one_call_has_one_number : forall used later drafts one other a b,
  grows_into used [] later drafts -> In (one, a) drafts -> In (other, b) drafts -> (one = other <-> a = b).
Proof.
  intros used later drafts one other a b G I J. destruct (numbers_and_calls_are_different _ _ _ G) as [N C].
  split; intros E.
  - pose proof (told_apart fst drafts _ _ N I J E) as K. injection K as _ K. exact K.
  - pose proof (told_apart snd drafts _ _ C I J E) as K. injection K as K _. exact K.
Qed.

(** So a lost answer costs nothing. Whoever asks again gets the draft that the
    call made, whatever was drawn since, as long as that draft is in the list: a
    studio that goes on with another file gives the call a new number. *)
Theorem a_call_keeps_its_number_for_ever : forall used now later before after draft asked,
  grows_into used [] now before -> In (draft, asked) before -> grows_into now before later after ->
  number later after asked = Already draft.
Proof.
  intros used now later before after draft asked G I H. pose proof (growth_goes_on _ _ _ _ _ _ G H) as W.
  pose proof (no_draft_is_lost _ _ _ _ _ H I) as J. destruct (number later after asked) as [found|fresh] eqn:E.
  - pose proof (an_old_number_is_of_the_same_call _ _ _ _ E) as K. f_equal.
    exact (proj2 (one_call_has_one_number _ _ after found draft asked asked W K J) eq_refl).
  - destruct (proj1 (proj2 (a_new_call_gets_the_next_number _ _ _ _ E)) draft J).
Qed.

End Numbers.

(** ---- Whether a promise is kept ---- *)

(** So many parts of a whole. 5% is 5 of 100, a contrast of 4.5 is 45 of 10,
    and an area is the painted pixels of all pixels, as they were counted. *)
Record share := A_share { parts : Z; whole : Z }.

(** Products of two numbers below this end before 2^62, where OCaml stops counting. *)
Definition too_large : Z := 2147483648.

(** Parts of nothing are no share. Whatever two numbers come in, this tells
    whether they are one that can be compared. *)
Definition fits (one : share) : bool :=
  ((0 <=? parts one) && (parts one <? too_large) && (1 <=? whole one) && (whole one <? too_large))%Z.

Definition fraction (one : share) : Q := Qmake (parts one) (Z.to_pos (whole one)).

(** Nothing is divided, so nothing is rounded. *)
Definition at_most (one other : share) : bool := (parts one * whole other <=? parts other * whole one)%Z.

Lemma fits_iff : forall one,
  fits one = true <-> (0 <= parts one < too_large /\ 1 <= whole one < too_large)%Z.
Proof. intros one. unfold fits. rewrite !andb_true_iff, !Z.leb_le, !Z.ltb_lt. lia. Qed.

Theorem shares_are_compared_as_fractions : forall one other,
  fits one = true -> fits other = true -> (at_most one other = true <-> (fraction one <= fraction other)%Q).
Proof.
  intros one other F G. apply fits_iff in F, G. unfold at_most, fraction, Qle. cbn [Qnum Qden].
  rewrite Z.leb_le, !Z2Pos.id by lia. reflexivity.
Qed.

(** So OCaml finds the products that are meant here. *)
Theorem no_product_is_too_large : forall one other,
  fits one = true -> fits other = true -> (0 <= parts one * whole other < 2 ^ 62)%Z.
Proof.
  intros one other F G. apply fits_iff in F, G. unfold too_large in F, G.
  change (2 ^ 62)%Z with (2147483648 * 2147483648)%Z. split; [apply Z.mul_nonneg_nonneg; lia|].
  apply Z.mul_lt_mono_nonneg; lia.
Qed.

(** [Broken]: the places in the list of readings, from 0. [Not_comparable]: there
    is no bound, or one of the numbers is no share or too large. *)
Inductive verdict := Kept | Broken (places : list nat) | Not_measured | Not_comparable.

Definition inside (low high : option share) (reading : share) : bool :=
  match low with None => true | Some least => at_most least reading end &&
  match high with None => true | Some most => at_most reading most end.

(** The first of [readings] is at [place]. *)
Fixpoint places_outside (low high : option share) (place : nat) (readings : list share) : list nat :=
  match readings with
  | [] => []
  | one :: rest =>
    if inside low high one then places_outside low high (S place) rest
    else place :: places_outside low high (S place) rest
  end.

Definition bounds_fit (low high : option share) : bool :=
  match low, high with
  | None, None => false
  | Some least, None => fits least
  | None, Some most => fits most
  | Some least, Some most => fits least && fits most
  end.

(** [readings]: one for each place where there was something to measure. *)
Definition held (low high : option share) (readings : list share) : verdict :=
  if bounds_fit low high && forallb fits readings then
    match readings with
    | [] => Not_measured
    | _ :: _ =>
      match places_outside low high 0 readings with
      | [] => Kept
      | first :: others => Broken (first :: others)
      end
    end
  else Not_comparable.

(** A bound that is not there excludes nothing. *)
Definition lies_inside (low high : option share) (reading : share) : Prop :=
  (forall least, low = Some least -> (fraction least <= fraction reading)%Q) /\
  (forall most, high = Some most -> (fraction reading <= fraction most)%Q).

(** There is a bound, and every number is a share that is not too large. *)
Definition comparable (low high : option share) (readings : list share) : Prop :=
  (low <> None \/ high <> None) /\
  (forall bound, low = Some bound \/ high = Some bound -> fits bound = true) /\
  (forall one, In one readings -> fits one = true).

Lemma comparable_iff : forall low high readings,
  bounds_fit low high && forallb fits readings = true <-> comparable low high readings.
Proof.
  intros low high readings. unfold comparable. rewrite andb_true_iff, forallb_forall.
  assert (B : bounds_fit low high = true <->
              (low <> None \/ high <> None) /\ forall bound, low = Some bound \/ high = Some bound -> fits bound = true).
  { unfold bounds_fit. destruct low as [least|], high as [most|]; rewrite ?andb_true_iff; split.
    - intros [L H]. split; [left; discriminate|]. intros bound [E|E]; injection E as <-; assumption.
    - intros [_ All]. split; apply All; [left | right]; reflexivity.
    - intros L. split; [left; discriminate|]. intros bound [E|E]; [injection E as <-; exact L | discriminate E].
    - intros [_ All]. apply All. left. reflexivity.
    - intros H. split; [right; discriminate|]. intros bound [E|E]; [discriminate E | injection E as <-; exact H].
    - intros [_ All]. apply All. right. reflexivity.
    - discriminate.
    - intros [[N|N] _]; destruct (N eq_refl). }
  rewrite B. split; [intros [[A C] D] | intros (A & C & D)]; repeat split; assumption.
Qed.

Lemma inside_iff : forall low high readings reading,
  comparable low high readings -> In reading readings ->
  (inside low high reading = true <-> lies_inside low high reading).
Proof.
  intros low high readings reading (_ & Bounds & All) I. specialize (All _ I). unfold inside, lies_inside.
  rewrite andb_true_iff. split.
  - intros [L H]. split; intros bound E; subst.
    + apply shares_are_compared_as_fractions; [apply Bounds; left; reflexivity | exact All | exact L].
    + apply shares_are_compared_as_fractions; [exact All | apply Bounds; right; reflexivity | exact H].
  - intros [L H]. split.
    + destruct low as [least|]; [|reflexivity].
      apply shares_are_compared_as_fractions; [apply Bounds; left; reflexivity | exact All | exact (L _ eq_refl)].
    + destruct high as [most|]; [|reflexivity].
      apply shares_are_compared_as_fractions; [exact All | apply Bounds; right; reflexivity | exact (H _ eq_refl)].
Qed.

Lemma places_outside_iff : forall low high readings from place,
  In place (places_outside low high from readings) <->
  exists ahead one, place = from + ahead /\ nth_error readings ahead = Some one /\ inside low high one = false.
Proof.
  intros low high. induction readings as [|first rest IH]; intros from place; cbn [places_outside].
  - split; [intros [] | intros (ahead & one & _ & N & _); destruct ahead; discriminate N].
  - assert (Rest : In place (places_outside low high (S from) rest) <->
      exists ahead one, place = from + S ahead /\ nth_error rest ahead = Some one /\ inside low high one = false).
    { rewrite IH. split; intros (ahead & one & E & N); exists ahead, one; (split; [lia | exact N]). }
    destruct (inside low high first) eqn:F.
    + rewrite Rest. split.
      * intros (ahead & one & E & N). exists (S ahead), one. split; [exact E | exact N].
      * intros (ahead & one & E & N & O). destruct ahead as [|ahead].
        -- cbn [nth_error] in N. injection N as <-. rewrite F in O. discriminate O.
        -- exists ahead, one. split; [exact E|]. split; [exact N | exact O].
    + cbn [In]. rewrite Rest. split.
      * intros [K|(ahead & one & E & N)].
        -- exists 0, first. split; [lia|]. split; [reflexivity | exact F].
        -- exists (S ahead), one. split; [exact E | exact N].
      * intros (ahead & one & E & N). destruct ahead as [|ahead]; [left; lia|].
        right. exists ahead, one. split; [exact E | exact N].
Qed.

Lemma places_go_up : forall low high readings from, StronglySorted lt (places_outside low high from readings).
Proof.
  intros low high. induction readings as [|first rest IH]; intros from; cbn [places_outside]; [constructor|].
  destruct (inside low high first); [apply IH|]. constructor; [apply IH|]. apply Forall_forall.
  intros place K. apply places_outside_iff in K. destruct K as (ahead & _ & E & _). lia.
Qed.

(** One answer for each case, whatever comes in: these four leave none out. *)
Theorem not_comparable_means_no_bound_or_no_share : forall low high readings,
  held low high readings = Not_comparable <-> ~ comparable low high readings.
Proof.
  intros low high readings. rewrite <- comparable_iff. unfold held.
  destruct (bounds_fit low high && forallb fits readings); [|split; [discriminate | reflexivity]].
  split; [|intros N; destruct (N eq_refl)]. intros E. exfalso. revert E.
  destruct readings as [|first rest]; [discriminate|]. destruct (places_outside low high 0 (first :: rest)); discriminate.
Qed.

Theorem not_measured_means_no_reading : forall low high readings,
  held low high readings = Not_measured <-> comparable low high readings /\ readings = [].
Proof.
  intros low high readings. rewrite <- comparable_iff. unfold held.
  destruct (bounds_fit low high && forallb fits readings); [|split; [discriminate | intros [E _]; discriminate E]].
  destruct readings as [|first rest]; [split; [split; reflexivity | reflexivity]|].
  destruct (places_outside low high 0 (first :: rest)); split; [discriminate | intros [_ E]; discriminate E | discriminate | intros [_ E]; discriminate E].
Qed.

Theorem kept_means_that_every_reading_lies_inside : forall low high readings,
  held low high readings = Kept <->
  comparable low high readings /\ readings <> [] /\ forall one, In one readings -> lies_inside low high one.
Proof.
  intros low high readings. unfold held. destruct (bounds_fit low high && forallb fits readings) eqn:C.
  - apply comparable_iff in C. destruct readings as [|first rest].
    + split; [discriminate | intros (_ & N & _); destruct (N eq_refl)].
    + destruct (places_outside low high 0 (first :: rest)) as [|place others] eqn:E.
      * split; [|reflexivity]. intros _. split; [exact C|]. split; [discriminate|]. intros one K. apply (inside_iff _ _ _ _ C K).
        destruct (inside low high one) eqn:O; [reflexivity|]. apply In_nth_error in K. destruct K as [ahead K].
        assert (Out : In ahead (places_outside low high 0 (first :: rest))).
        { apply places_outside_iff. exists ahead, one. split; [reflexivity|]. split; [exact K | exact O]. }
        rewrite E in Out. destruct Out.
      * split; [discriminate|]. intros (_ & _ & All).
        assert (Out : In place (places_outside low high 0 (first :: rest))) by (rewrite E; left; reflexivity).
        apply places_outside_iff in Out. destruct Out as (ahead & one & _ & K & O).
        apply nth_error_In in K. pose proof (proj2 (inside_iff _ _ _ _ C K) (All _ K)) as Inside.
        rewrite Inside in O. discriminate O.
  - split; [discriminate|]. intros [K _]. apply comparable_iff in K. rewrite K in C. discriminate C.
Qed.

(** Every place where the reading lies outside is named, and no other, from the
    first to the last. *)
Theorem broken_names_the_places_outside : forall low high readings places,
  held low high readings = Broken places ->
  comparable low high readings /\ places <> [] /\ StronglySorted lt places /\
  forall place, In place places <-> exists one, nth_error readings place = Some one /\ ~ lies_inside low high one.
Proof.
  intros low high readings places H. unfold held in H.
  destruct (bounds_fit low high && forallb fits readings) eqn:C; [|discriminate H]. apply comparable_iff in C.
  destruct readings as [|first rest]; [discriminate H|].
  assert (E : places_outside low high 0 (first :: rest) = places /\ places <> []).
  { destruct (places_outside low high 0 (first :: rest)); [discriminate H|]. injection H as <-.
    split; [reflexivity | discriminate]. }
  destruct E as [E N]. split; [exact C|]. split; [exact N|]. subst places. split; [apply places_go_up|]. intros place.
  rewrite places_outside_iff. split.
  - intros (ahead & one & -> & K & O). exists one. split; [exact K|].
    rewrite <- (inside_iff _ _ _ _ C (nth_error_In _ _ K)), O. discriminate.
  - intros (one & K & O). exists place, one. split; [reflexivity|]. split; [exact K|].
    rewrite <- (inside_iff _ _ _ _ C (nth_error_In _ _ K)) in O. apply not_true_iff_false. exact O.
Qed.

Theorem one_reading_outside_breaks_a_promise : forall low high readings one, comparable low high readings ->
  In one readings -> ~ lies_inside low high one -> exists places, held low high readings = Broken places.
Proof.
  intros low high readings one C I O. destruct (held low high readings) as [|places| |] eqn:H.
  - apply kept_means_that_every_reading_lies_inside in H. destruct (O (proj2 (proj2 H) one I)).
  - exists places. reflexivity.
  - apply not_measured_means_no_reading in H. destruct H as [_ ->]. destruct I.
  - apply not_comparable_means_no_bound_or_no_share in H. destruct (H C).
Qed.

(** ---- The version of a release ---- *)

(** What a release is to those who use the last one. *)
Inductive release_kind := First | Same | Patch | Minor | Major.

Record version := Version { major : nat; minor : nat; patch : nat }.

(** [last]: the last version that was written down for the design, if there was
    one. [None] when there is nothing new to release. [kind] says [First] when
    the studio has no release to look at. When a version was written down all
    the same, nothing is known of what it had, so the first number goes up. *)
Definition next (last : option version) (how : release_kind) : option version :=
  match last with
  | None =>
    match how with
    | Same => None
    | First | Patch | Minor | Major => Some (Version 1 0 0)
    end
  | Some before =>
    match how with
    | Same => None
    | Patch => Some (Version (major before) (minor before) (S (patch before)))
    | Minor => Some (Version (major before) (S (minor before)) 0)
    | First | Major => Some (Version (S (major before)) 0 0)
    end
  end.

(** The usual order: the first number counts most, and the last one least. *)
Definition older (one other : version) : Prop :=
  major one < major other \/
  major one = major other /\ (minor one < minor other \/ minor one = minor other /\ patch one < patch other).

Theorem versions_stand_in_one_line :
  (forall one, ~ older one one) /\
  (forall one two three, older one two -> older two three -> older one three) /\
  (forall one other, older one other \/ one = other \/ older other one).
Proof.
  unfold older. split; [|split].
  - intros one. lia.
  - intros one two three. lia.
  - intros [a b c] [d e f]. cbn [major minor patch].
    destruct (lt_eq_lt_dec a d) as [[L|E]|G]; [left; left; exact L | subst d | right; right; left; exact G].
    destruct (lt_eq_lt_dec b e) as [[L|E]|G]; [left; right; lia | subst e | right; right; right; lia].
    destruct (lt_eq_lt_dec c f) as [[L|E]|G]; [left; right; lia | subst f | right; right; right; lia].
    right. left. reflexivity.
Qed.

Theorem the_first_version_is_1_0_0 : next None First = Some (Version 1 0 0).
Proof. reflexivity. Qed.

Theorem only_the_same_has_no_version : forall last how, next last how = None <-> how = Same.
Proof. intros last how. destruct last, how; split; (reflexivity || discriminate). Qed.

Theorem every_version_is_newer_than_the_last : forall before how after,
  next (Some before) how = Some after -> older before after.
Proof.
  intros before how after E. unfold older. destruct how; [|discriminate E| | |]; injection E as <-;
    cbn [major minor patch]; lia.
Qed.

(** The first number stays exactly when nothing that was there can be missed. *)
Theorem the_first_number_tells_the_kind : forall before how after,
  next (Some before) how = Some after -> (major after = major before <-> how = Patch \/ how = Minor).
Proof.
  intros before how after E. destruct how; [|discriminate E| | |]; injection E as <-; cbn [major].
  - split; [lia | intros [K|K]; discriminate K].
  - split; [left; reflexivity | reflexivity].
  - split; [right; reflexivity | reflexivity].
  - split; [lia | intros [K|K]; discriminate K].
Qed.

(** ---- The kind of a release ---- *)

(** What another repository takes from a release: names with their values,
    promises that its pages are checked against, parts, and the page with its
    pictures. A release also says who chose it, or that nobody did. *)
Inductive thing := A_name | A_promise | A_part | A_page | A_choice.

Record piece (key text : Type) := Piece { what : thing; called : key; says : text }.
Arguments Piece {key text} _ _ _.
Arguments what {key text} _.
Arguments called {key text} _.
Arguments says {key text} _.

Section Releases.

Context {key text : Type}.
Variable same_key : key -> key -> bool.
Variable same_text : text -> text -> bool.

Definition same_thing (one other : thing) : bool :=
  match one, other with
  | A_name, A_name => true
  | A_promise, A_promise => true
  | A_part, A_part => true
  | A_page, A_page => true
  | A_choice, A_choice => true
  | A_name, (A_promise | A_part | A_page | A_choice) => false
  | A_promise, (A_name | A_part | A_page | A_choice) => false
  | A_part, (A_name | A_promise | A_page | A_choice) => false
  | A_page, (A_name | A_promise | A_part | A_choice) => false
  | A_choice, (A_name | A_promise | A_part | A_page) => false
  end.

Definition same_piece (one other : piece key text) : bool :=
  same_thing (what one) (what other) && same_key (called one) (called other).

(** Whether the piece is among [pieces], whatever it says there. *)
Definition is_there (pieces : list (piece key text)) (one : piece key text) : bool :=
  existsb (same_piece one) pieces.

(** Whether it is there in the same words. *)
Definition reads_the_same (pieces : list (piece key text)) (one : piece key text) : bool :=
  existsb (fun other => same_piece one other && same_text (says one) (says other)) pieces.

(** The next three pick out the reasons for a kind. This one: a piece of the
    last release that whoever uses it would miss. *)
Definition is_missed (now : list (piece key text)) (one : piece key text) : bool :=
  match what one with
  | A_name => negb (is_there now one)
  | A_promise => negb (reads_the_same now one)
  | A_part => negb (is_there now one)
  | A_page => false
  | A_choice => false
  end.

(** A promise that the last release did not make in these words. A page that
    kept all of its promises may not keep this one. *)
Definition asks_for_more (last : list (piece key text)) (one : piece key text) : bool :=
  match what one with
  | A_name => false
  | A_promise => negb (reads_the_same last one)
  | A_part => false
  | A_page => false
  | A_choice => false
  end.

(** A name or a part that the last release did not have. *)
Definition is_new (last : list (piece key text)) (one : piece key text) : bool :=
  match what one with
  | A_name => negb (is_there last one)
  | A_promise => false
  | A_part => negb (is_there last one)
  | A_page => false
  | A_choice => false
  end.

Definition holds_the_same (last now : list (piece key text)) : bool :=
  forallb (reads_the_same now) last && forallb (reads_the_same last) now.

Definition breaks (last now : list (piece key text)) : bool :=
  existsb (is_missed now) last || existsb (asks_for_more last) now.

Definition adds (last now : list (piece key text)) : bool := existsb (is_new last) now.

(** [last]: the pieces of the last release, if there was one. *)
Definition kind (last : option (list (piece key text))) (now : list (piece key text)) : release_kind :=
  match last with
  | None => First
  | Some last =>
    if holds_the_same last now then Same
    else if breaks last now then Major
    else if adds last now then Minor
    else Patch
  end.

Hypothesis same_key_is_equal : forall a b, same_key a b = true <-> a = b.
Hypothesis same_text_is_equal : forall a b, same_text a b = true <-> a = b.

Definition a_name_or_a_part (one : piece key text) : Prop := what one = A_name \/ what one = A_part.

(** The piece is there, whatever it says. [In one pieces] is more: it is there
    in the same words. *)
Definition still_there (one : piece key text) (pieces : list (piece key text)) : Prop :=
  exists other, In other pieces /\ what other = what one /\ called other = called one.

(** Whoever uses [last] can take [now] in its place: every name, part and
    promise is there, and the promises are the same. *)
Definition goes_on_with (last now : list (piece key text)) : Prop :=
  (forall one, In one last -> a_name_or_a_part one -> still_there one now) /\
  (forall one, what one = A_promise -> (In one last <-> In one now)).

(** A name or a part is gone, a promise is gone or says something else, or a
    promise is new. *)
Definition may_break (last now : list (piece key text)) : Prop :=
  (exists one, In one last /\ a_name_or_a_part one /\ ~ still_there one now) \/
  (exists one, In one last /\ what one = A_promise /\ ~ In one now) \/
  (exists one, In one now /\ what one = A_promise /\ ~ In one last).

Definition has_more (last now : list (piece key text)) : Prop :=
  exists one, In one now /\ a_name_or_a_part one /\ ~ still_there one last.

Lemma same_piece_iff : forall one other,
  same_piece one other = true <-> what other = what one /\ called other = called one.
Proof.
  intros one other. unfold same_piece. rewrite andb_true_iff, same_key_is_equal.
  assert (T : same_thing (what one) (what other) = true <-> what other = what one).
  { destruct (what one), (what other); split; (reflexivity || discriminate). }
  rewrite T. split; intros [A B]; (split; [exact A | symmetry; exact B]).
Qed.

Lemma is_there_iff : forall pieces one, is_there pieces one = true <-> still_there one pieces.
Proof.
  intros pieces one. unfold is_there, still_there. rewrite existsb_exists.
  split; intros [other [I S]]; exists other; (split; [exact I | apply same_piece_iff; exact S]).
Qed.

Lemma reads_the_same_iff : forall pieces one, reads_the_same pieces one = true <-> In one pieces.
Proof.
  intros pieces one. unfold reads_the_same. rewrite existsb_exists. split.
  - intros [other [I S]]. apply andb_true_iff in S. destruct S as [S E]. apply same_piece_iff in S.
    apply same_text_is_equal in E. destruct S as [W C].
    destruct one, other. cbn [what called says] in *. subst. exact I.
  - intros I. exists one. split; [exact I|]. apply andb_true_iff.
    split; [apply same_piece_iff; split; reflexivity | apply same_text_is_equal; reflexivity].
Qed.

Lemma is_missed_iff : forall now one, is_missed now one = true <->
  a_name_or_a_part one /\ ~ still_there one now \/ what one = A_promise /\ ~ In one now.
Proof.
  intros now one. rewrite <- is_there_iff, <- reads_the_same_iff, !not_true_iff_false.
  unfold is_missed, a_name_or_a_part. destruct (what one); rewrite ?negb_true_iff; intuition discriminate.
Qed.

Lemma asks_for_more_iff : forall last one, asks_for_more last one = true <-> what one = A_promise /\ ~ In one last.
Proof.
  intros last one. rewrite <- reads_the_same_iff, not_true_iff_false. unfold asks_for_more.
  destruct (what one); rewrite ?negb_true_iff; intuition discriminate.
Qed.

Lemma is_new_iff : forall last one, is_new last one = true <-> a_name_or_a_part one /\ ~ still_there one last.
Proof.
  intros last one. rewrite <- is_there_iff, not_true_iff_false. unfold is_new, a_name_or_a_part.
  destruct (what one); rewrite ?negb_true_iff; intuition discriminate.
Qed.

Lemma holds_the_same_iff : forall last now, holds_the_same last now = true <-> forall one, In one last <-> In one now.
Proof.
  intros last now. unfold holds_the_same. rewrite andb_true_iff, !forallb_forall. split.
  - intros [A B] one. split; intros I; apply reads_the_same_iff; [exact (A one I) | exact (B one I)].
  - intros S. split; intros one I; apply reads_the_same_iff, S; exact I.
Qed.

Lemma breaks_iff : forall last now, breaks last now = true <-> may_break last now.
Proof.
  intros last now. unfold breaks, may_break. rewrite orb_true_iff, !existsb_exists.
  setoid_rewrite is_missed_iff. setoid_rewrite asks_for_more_iff. firstorder.
Qed.

Lemma adds_iff : forall last now, adds last now = true <-> has_more last now.
Proof. intros last now. unfold adds, has_more. rewrite existsb_exists. setoid_rewrite is_new_iff. reflexivity. Qed.

Lemma it_is_there : forall one pieces, In one pieces -> still_there one pieces.
Proof. intros one pieces I. exists one. split; [exact I | split; reflexivity]. Qed.

Lemma the_same_breaks_and_adds_nothing : forall last now,
  (forall one, In one last <-> In one now) -> ~ may_break last now /\ ~ has_more last now.
Proof.
  intros last now S. split.
  - intros [[one [I [_ N]]]|[[one [I [_ N]]]|[one [I [_ N]]]]]; apply N; [apply it_is_there| |]; apply S; exact I.
  - intros [one [I [_ N]]]. apply N, it_is_there, S. exact I.
Qed.

Lemma nothing_breaks_iff : forall last now, ~ may_break last now <-> goes_on_with last now.
Proof.
  intros last now. split.
  - intros N. split.
    + intros one I K. destruct (is_there now one) eqn:T; [apply is_there_iff; exact T|]. exfalso. apply N. left.
      exists one. split; [exact I|]. split; [exact K|]. rewrite <- is_there_iff, T. discriminate.
    + intros one K. split; intros I.
      * destruct (reads_the_same now one) eqn:T; [apply reads_the_same_iff; exact T|]. exfalso. apply N. right. left.
        exists one. split; [exact I|]. split; [exact K|]. rewrite <- reads_the_same_iff, T. discriminate.
      * destruct (reads_the_same last one) eqn:T; [apply reads_the_same_iff; exact T|]. exfalso. apply N. right. right.
        exists one. split; [exact I|]. split; [exact K|]. rewrite <- reads_the_same_iff, T. discriminate.
  - intros [Rest Promises] [[one [I [K N]]]|[[one [I [K N]]]|[one [I [K N]]]]]; apply N.
    + exact (Rest one I K).
    + apply (Promises one K). exact I.
    + apply (Promises one K). exact I.
Qed.

Theorem only_the_first_release_is_called_first : forall last now, kind last now = First <-> last = None.
Proof.
  intros last now. destruct last as [last|]; [|split; reflexivity]. unfold kind.
  destruct (holds_the_same last now), (breaks last now), (adds last now); split; discriminate.
Qed.

Theorem the_same_pieces_are_nothing_new : forall last now,
  kind (Some last) now = Same <-> forall one, In one last <-> In one now.
Proof.
  intros last now. rewrite <- holds_the_same_iff. unfold kind.
  destruct (holds_the_same last now), (breaks last now), (adds last now); split; (reflexivity || discriminate).
Qed.

Theorem major_means_that_something_may_break : forall last now, kind (Some last) now = Major <-> may_break last now.
Proof.
  intros last now. unfold kind. destruct (holds_the_same last now) eqn:S.
  - destruct (the_same_breaks_and_adds_nothing _ _ (proj1 (holds_the_same_iff _ _) S)) as [N _].
    split; [discriminate | intros B; destruct (N B)].
  - rewrite <- breaks_iff. destruct (breaks last now), (adds last now); split; (reflexivity || discriminate).
Qed.

(** What every other release keeps to. *)
Theorem unless_it_is_major_nothing_breaks : forall last now,
  kind (Some last) now <> Major <-> goes_on_with last now.
Proof. intros last now. rewrite major_means_that_something_may_break. apply nothing_breaks_iff. Qed.

Theorem minor_means_that_a_name_or_a_part_is_new : forall last now,
  kind (Some last) now = Minor <-> goes_on_with last now /\ has_more last now.
Proof.
  intros last now. rewrite <- nothing_breaks_iff, <- breaks_iff. unfold kind. destruct (holds_the_same last now) eqn:S.
  - destruct (the_same_breaks_and_adds_nothing _ _ (proj1 (holds_the_same_iff _ _) S)) as [_ N].
    split; [discriminate | intros [_ M]; destruct (N M)].
  - rewrite <- adds_iff. destruct (breaks last now), (adds last now); intuition discriminate.
Qed.

(** What is left: the names, parts and promises are the same, and a name, a part,
    a page or the choice says something else. *)
Theorem patch_means_that_only_words_changed : forall last now,
  kind (Some last) now = Patch <->
  goes_on_with last now /\ ~ has_more last now /\ ~ (forall one, In one last <-> In one now).
Proof.
  intros last now. rewrite <- nothing_breaks_iff, <- breaks_iff, <- adds_iff, <- holds_the_same_iff. unfold kind.
  destruct (holds_the_same last now), (breaks last now), (adds last now); intuition discriminate.
Qed.

(** A draft can go out before a person has chosen it. Once it was chosen, it goes
    out again under a new number, and nobody who uses it has anything to do. *)
Theorem a_choice_made_later_is_a_patch : forall others name before after, before <> after ->
  ~ In (Piece A_choice name before) others -> ~ In (Piece A_choice name after) others ->
  kind (Some (Piece A_choice name before :: others)) (Piece A_choice name after :: others) = Patch.
Proof.
  intros others name before after N B A. apply patch_means_that_only_words_changed. split; [split|split].
  - intros one [<-|I] [K|K]; [discriminate K | discriminate K | |]; exists one; (split; [right; exact I | split; reflexivity]).
  - intros one K. split; intros [<-|I]; [discriminate K | right; exact I | discriminate K | right; exact I].
  - intros (one & [<-|I] & [K|K] & M); [discriminate K | discriminate K | |];
      apply M; exists one; (split; [right; exact I | split; reflexivity]).
  - intros S. destruct (proj1 (S (Piece A_choice name before)) (or_introl eq_refl)) as [E|I]; [|exact (B I)].
    injection E as E. exact (N (eq_sym E)).
Qed.

(** Neither the order of the pieces counts, nor whether one is listed twice. *)
Theorem the_order_of_the_pieces_does_not_count : forall last now last' now',
  (forall one, In one last <-> In one last') -> (forall one, In one now <-> In one now') ->
  kind (Some last') now' = kind (Some last) now.
Proof.
  intros last now last' now' L N.
  assert (S : holds_the_same last' now' = holds_the_same last now).
  { apply eq_true_iff_eq. rewrite !holds_the_same_iff. setoid_rewrite L. setoid_rewrite N. reflexivity. }
  assert (B : breaks last' now' = breaks last now).
  { apply eq_true_iff_eq. rewrite !breaks_iff. unfold may_break, still_there.
    setoid_rewrite L. setoid_rewrite N. reflexivity. }
  assert (A : adds last' now' = adds last now).
  { apply eq_true_iff_eq. rewrite !adds_iff. unfold has_more, still_there.
    setoid_rewrite L. setoid_rewrite N. reflexivity. }
  unfold kind. rewrite S, B, A. reflexivity.
Qed.

Lemma some_are_picked : forall (test : piece key text -> bool) pieces,
  filter test pieces <> [] <-> existsb test pieces = true.
Proof.
  intros test pieces. induction pieces as [|one rest IH]; cbn [filter existsb].
  - split; [intros N; destruct (N eq_refl) | discriminate].
  - destruct (test one); [split; [reflexivity | discriminate] | exact IH].
Qed.

(** So whoever asks why a number went up can be shown the pieces. *)
Theorem a_number_goes_up_for_a_reason : forall last now,
  (kind (Some last) now = Major <-> filter (is_missed now) last <> [] \/ filter (asks_for_more last) now <> []) /\
  (kind (Some last) now = Minor -> filter (is_new last) now <> []).
Proof.
  intros last now. rewrite !some_are_picked, <- orb_true_iff. split.
  - rewrite major_means_that_something_may_break, <- breaks_iff. reflexivity.
  - intros M. apply minor_means_that_a_name_or_a_part_is_new in M. apply adds_iff. exact (proj2 M).
Qed.

(** ---- One release after another ---- *)

(** The releases of a design as time goes by, all of them newest first. [last]:
    the version that was written down last. [kept]: the releases that the studio
    can look at. [all]: every release that there was. One is made at a time: its
    version is written down first, and then the release. *)
Inductive released :
  option version -> list (version * list (piece key text)) -> list (version * list (piece key text)) -> Prop :=
  | Nothing_released : released None [] []
  | One_more_release last kept all now number :
      released last kept all -> next last (kind (option_map snd (hd_error kept)) now) = Some number ->
      released (Some number) ((number, now) :: kept) ((number, now) :: all)
  (** The studio stopped between the two. *)
  | One_release_left_out last kept all now number :
      released last kept all -> next last (kind (option_map snd (hd_error kept)) now) = Some number ->
      released (Some number) kept all
  (** The studio goes on with another file, and what was written down stays. *)
  | Another_file last kept all : released last kept all -> released last [] all.

Lemma going_on : forall one two three, goes_on_with one two -> goes_on_with two three -> goes_on_with one three.
Proof.
  intros one two three [A B] [C D]. split.
  - intros it I K. destruct (A it I K) as [other [J [W W']]].
    assert (K' : a_name_or_a_part other) by (unfold a_name_or_a_part; rewrite W; exact K).
    destruct (C other J K') as [third [L [X X']]]. exists third. split; [exact L|]. rewrite X, X'. split; assumption.
  - intros it K. rewrite (B it K). exact (D it K).
Qed.

Lemma going_on_with_itself : forall one, goes_on_with one one.
Proof. intros one. split; [intros it I _; exact (it_is_there it one I) | intros it _; reflexivity]. Qed.

(** What holds at any time: no release is newer than the version written down
    last, and those with its first number can be replaced by the one that the
    studio looks at. *)
Definition in_order (last : option version) (kept all : list (version * list (piece key text))) : Prop :=
  match last with
  | None => all = []
  | Some latest => forall old was, In (old, was) all ->
      ~ older latest old /\ forall top, hd_error kept = Some top -> major old = major latest -> goes_on_with was (snd top)
  end.

Lemma not_older : forall latest old, ~ older latest old -> older old latest \/ old = latest.
Proof.
  intros latest old N. destruct (proj2 (proj2 versions_stand_in_one_line) old latest) as [O|[E|O]];
    [left; exact O | right; exact E | destruct (N O)].
Qed.

Lemma a_step_forward : forall last kept all now number,
  in_order last kept all -> next last (kind (option_map snd (hd_error kept)) now) = Some number ->
  forall old was, In (old, was) all ->
    older old number
    /\ (major old = major number -> goes_on_with was now /\ forall top, hd_error kept = Some top -> goes_on_with was (snd top)).
Proof.
  intros last kept all now number O N old was I. destruct last as [latest|]; [|cbn [in_order] in O; subst all; destruct I].
  destruct (O old was I) as [Not Goes]. pose proof (every_version_is_newer_than_the_last _ _ _ N) as New.
  assert (Older : older old number).
  { destruct (not_older _ _ Not) as [Old| ->]; [exact (proj1 (proj2 versions_stand_in_one_line) _ _ _ Old New) | exact New]. }
  split; [exact Older|]. intros M.
  assert (E : major number = major latest /\ major old = major latest).
  { destruct (not_older _ _ Not) as [Old| ->]; unfold older in *; lia. }
  destruct E as [E E']. apply (the_first_number_tells_the_kind _ _ _ N) in E.
  destruct (hd_error kept) as [top|]; cbn [option_map] in *; [|destruct E as [E|E]; discriminate E].
  pose proof (Goes top eq_refl E') as To. split; [|intros other K; injection K as <-; exact To].
  apply (going_on _ (snd top)); [exact To|]. apply unless_it_is_major_nothing_breaks.
  destruct E as [-> | ->]; discriminate.
Qed.

Lemma always_in_order : forall last kept all, released last kept all -> in_order last kept all.
Proof.
  intros last kept all R. induction R as [|last kept all now number R IH N|last kept all now number R IH N|last kept all R IH].
  - reflexivity.
  - intros old was [I|I].
    + injection I as <- <-. split; [apply (proj1 versions_stand_in_one_line)|]. intros top E _.
      cbn [hd_error] in E. injection E as <-. apply going_on_with_itself.
    + destruct (a_step_forward _ _ _ _ _ IH N old was I) as [Old Goes]. split.
      * intros Back. exact (proj1 versions_stand_in_one_line _ (proj1 (proj2 versions_stand_in_one_line) _ _ _ Old Back)).
      * intros top E M. cbn [hd_error] in E. injection E as <-. exact (proj1 (Goes M)).
  - intros old was I. destruct (a_step_forward _ _ _ _ _ IH N old was I) as [Old Goes]. split.
    + intros Back. exact (proj1 versions_stand_in_one_line _ (proj1 (proj2 versions_stand_in_one_line) _ _ _ Old Back)).
    + intros top E M. exact (proj2 (Goes M) top E).
  - destruct last as [latest|]; [|exact IH]. intros old was I. split; [exact (proj1 (IH old was I)) | intros top E; discriminate E].
Qed.

(** What was there when a release was made. *)
Lemma when_it_was_made : forall last kept all, released last kept all -> forall later new now earlier,
  all = later ++ (new, now) :: earlier -> exists before kept_then,
    in_order before kept_then earlier /\ next before (kind (option_map snd (hd_error kept_then)) now) = Some new.
Proof.
  intros last kept all R. induction R as [|last kept all now number R IH N|last kept all now number R IH N|last kept all R IH];
    intros later new made earlier E; [destruct later; discriminate E| |exact (IH _ _ _ _ E)|exact (IH _ _ _ _ E)].
  destruct later as [|one later]; cbn [app] in E.
  - injection E as <- <- <-. exists last, kept. split; [exact (always_in_order _ _ _ R) | exact N].
  - injection E as _ E. exact (IH _ _ _ _ E).
Qed.

(** No version is given twice, whether the studio stopped halfway or goes on in
    another file. *)
Theorem every_release_is_newer_than_all_before : forall last kept later new now earlier old was,
  released last kept (later ++ (new, now) :: earlier) -> In (old, was) earlier -> older old new.
Proof.
  intros last kept later new now earlier old was R I. destruct (when_it_was_made _ _ _ R later new now earlier eq_refl) as (before & then_kept & O & N).
  exact (proj1 (a_step_forward _ _ _ _ _ O N old was I)).
Qed.

(** What a version tells whoever uses a release: while the first number stays,
    every later release can take its place, however many came between. *)
Theorem while_the_first_number_stays_nothing_breaks : forall last kept later new now earlier old was,
  released last kept (later ++ (new, now) :: earlier) -> In (old, was) earlier -> major new = major old -> goes_on_with was now.
Proof.
  intros last kept later new now earlier old was R I M.
  destruct (when_it_was_made _ _ _ R later new now earlier eq_refl) as (before & then_kept & O & N).
  exact (proj1 (proj2 (a_step_forward _ _ _ _ _ O N old was I) (eq_sym M))).
Qed.

End Releases.
