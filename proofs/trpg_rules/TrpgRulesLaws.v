(** The numbers of a TRPG ruleset as addons/trpg-table/rules.py plays them,
    and the laws a ruleset keeps when the worker's reader accepts it
    (RFC: a TRPG campaign picks a ruleset and the game master draws each
    scene, section 4). The result of a round of choices, the goal and
    danger tracks and the ending they decide follow the RFC "a TRPG scene
    offers choices and the Add-on keeps their stakes", sections 3, 4 and 8.

    The model keeps only what the laws read. Names, labels and sentences
    stay in the package; an ability is a number here, its place in the
    ruleset's list. scripts/ci/tests/test_rocq_trpg_rules.py runs the
    extracted functions beside rules.py over every ruleset the package
    ships and compares them line by line. *)

From Stdlib Require Import BinInt Znat Lia List Bool Permutation.
Import ListNotations.
Open Scope Z_scope.

(** * Rulesets *)

(** The whole numbers from [low] to [high], both among them. *)
Record range := Range { low : Z; high : Z }.

Definition holds (r : range) (v : Z) : bool := (low r <=? v) && (v <=? high r).

Definition within (inner outer : range) : bool :=
  (low outer <=? low inner) && (high inner <=? high outer).

Record ruleset := Ruleset {
  abilities : list Z;
  score : range;
  deal_count : Z;
  deal_sides : Z;
  dropped : Z;
  modifiers : list Z;
  dice_count : Z;
  dice_sides : Z;
  hp_base : Z;
  hp_ability : Z;
  hp_floor : Z;
  scene_hp : range;
  goal_track : Z;
  danger_track : Z;
  idle_track : Z;
  option_gain : range;
  option_danger : range
}.

(** * The rules *)

(** rules.modifier: the modifier of a score, read from the table that
    holds one for each score, lowest first. *)
Definition modifier (rs : ruleset) (s : Z) : option Z :=
  if holds (score rs) s then nth_error (modifiers rs) (Z.to_nat (s - low (score rs)))
  else None.

(** The score a seat holds for [ability]. *)
Fixpoint score_of (scores : list (Z * Z)) (ability : Z) : option Z :=
  match scores with
  | [] => None
  | (a, s) :: rest => if a =? ability then Some s else score_of rest ability
  end.

(** rules.abilities_problem is None: a score for each ability of the
    ruleset, none for another, each in the ruleset's range. *)
Definition seated (rs : ruleset) (scores : list (Z * Z)) : bool :=
  forallb (fun a => existsb (fun p => fst p =? a) scores) (abilities rs)
  && forallb (fun p => existsb (Z.eqb (fst p)) (abilities rs) && holds (score rs) (snd p)) scores.

(** rules.max_hp: the base and the modifier of the ruleset's hit point
    ability, never below the floor. *)
Definition max_hp (rs : ruleset) (scores : list (Z * Z)) : option Z :=
  match score_of scores (hp_ability rs) with
  | Some s =>
      match modifier rs s with
      | Some m => Some (Z.max (hp_floor rs) (hp_base rs + m))
      | None => None
      end
  | None => None
  end.

Fixpoint total (ds : list Z) : Z :=
  match ds with
  | [] => 0
  | d :: rest => d + total rest
  end.

(** rules.check: the total of a check and whether it meets the difficulty. *)
Definition check (rs : ruleset) (ds : list Z) (s dc : Z) : option (Z * bool) :=
  match modifier rs s with
  | Some m => Some (total ds + m, dc <=? total ds + m)
  | None => None
  end.

Definition success (rs : ruleset) (ds : list Z) (s dc : Z) : bool :=
  match check rs ds s dc with
  | Some (_, ok) => ok
  | None => false
  end.

Definition face (sides d : Z) : bool := (1 <=? d) && (d <=? sides).

(** rules.dice_problem is None: as many dice as a check rolls, each on one
    of its faces. *)
Definition dice_fit (rs : ruleset) (ds : list Z) : bool :=
  (Z.of_nat (length ds) =? dice_count rs) && forallb (face (dice_sides rs)) ds.

(** The dice a seat is dealt for one score, as flow.dealt rolls them. *)
Definition deal_fit (rs : ruleset) (ds : list Z) : bool :=
  (Z.of_nat (length ds) =? deal_count rs) && forallb (face (deal_sides rs)) ds.

Fixpoint insert (x : Z) (l : list Z) : list Z :=
  match l with
  | [] => [x]
  | y :: rest => if x <=? y then x :: l else y :: insert x rest
  end.

Fixpoint sort (l : list Z) : list Z :=
  match l with
  | [] => []
  | x :: rest => insert x (sort rest)
  end.

(** rules.kept: the score dealt dice give, the lowest [dropped] of them
    left out. *)
Definition kept (rs : ruleset) (ds : list Z) : Z :=
  total (skipn (Z.to_nat (dropped rs)) (sort ds)).

(** rounds.hp_after, one step: hit points after one change of [delta], kept
    between 0 and the most the seat has. *)
Definition affected (hp delta most : Z) : Z := Z.max 0 (Z.min most (hp + delta)).

Fixpoint after (hp most : Z) (deltas : list Z) : Z :=
  match deltas with
  | [] => hp
  | delta :: rest => after (affected hp delta most) most rest
  end.

(** * A round of choices *)

(** One choice a scene offers, by what the laws read: what a success adds
    to the goal track, what a failure adds to the danger track, and what a
    failure does to the hit points of the seat that failed. The text, the
    ability, the difficulty and the item stay in the package. *)
Record offer := Offer { offer_gain : Z; offer_danger : Z; offer_hp : Z }.

(** A seat's declaration in a round: a roll on the choice at [pick] that
    succeeded or failed, or holding back. A pick with no roll, or a roll
    with no pick, cannot be written. *)
Inductive declaration : Set :=
| Rolled (seat : nat) (pick : nat) (ok : bool)
| HeldBack (seat : nat).

Definition seat_of (d : declaration) : nat :=
  match d with
  | Rolled s _ _ => s
  | HeldBack s => s
  end.

Definition succeeded (i : nat) (d : declaration) : bool :=
  match d with
  | Rolled _ j ok => Nat.eqb j i && ok
  | HeldBack _ => false
  end.

Definition failed (i : nat) (d : declaration) : bool :=
  match d with
  | Rolled _ j ok => Nat.eqb j i && negb ok
  | HeldBack _ => false
  end.

Definition rolled (d : declaration) : bool :=
  match d with
  | Rolled _ _ _ => true
  | HeldBack _ => false
  end.

(** How far a track rises: the choices from place [i] on each add their
    [amount] once when some declaration on them is [hit]. *)
Fixpoint rises (hit : nat -> declaration -> bool) (amount : offer -> Z)
    (os : list offer) (i : nat) (ds : list declaration) : Z :=
  match os with
  | [] => 0
  | o :: rest => (if existsb (hit i) ds then amount o else 0) + rises hit amount rest (S i) ds
  end.

(** How far the goal track rises in a round: each choice some seat
    succeeded on adds its gain once. *)
Definition goal_rise (os : list offer) (ds : list declaration) : Z :=
  rises succeeded offer_gain os 0 ds.

(** How far the danger track rises in a round: each choice some seat
    failed on adds its danger once, and a round nobody rolled in adds the
    ruleset's idle step. *)
Definition danger_rise (rs : ruleset) (os : list offer) (ds : list declaration) : Z :=
  rises failed offer_danger os 0 ds + (if existsb rolled ds then 0 else idle_track rs).

(** The hit point change one declaration gives [seat]: the choice's when
    the seat failed on it, none otherwise. *)
Definition wound_of (os : list offer) (seat : nat) (d : declaration) : list Z :=
  match d with
  | Rolled s j ok =>
      if Nat.eqb s seat && negb ok then
        match nth_error os j with
        | Some o => [offer_hp o]
        | None => []
        end
      else []
  | HeldBack _ => []
  end.

(** The hit point changes a seat takes in a round: one for each choice it
    failed on, in the order of the declarations. *)
Fixpoint wounds (os : list offer) (seat : nat) (ds : list declaration) : list Z :=
  match ds with
  | [] => []
  | d :: rest => wound_of os seat d ++ wounds os seat rest
  end.

(** Whether each character stands after a round. A character is its seat,
    its hit points when the round began and the most it can have. *)
Definition standing_after (os : list offer) (ds : list declaration)
    (party : list (nat * Z * Z)) : list bool :=
  map (fun c => match c with (s, hp, most) => 0 <? after hp most (wounds os s ds) end) party.

(** The seat that takes the item of the choice at [i]: the first, in the
    order of the declarations, that succeeded on it. *)
Fixpoint finder (i : nat) (ds : list declaration) : option nat :=
  match ds with
  | [] => None
  | d :: rest => if succeeded i d then Some (seat_of d) else finder i rest
  end.

(** Whether a round keeps the ruleset's ranges: each choice's gain, danger
    and hit point change lie in the ruleset's, and each roll picks one of
    the choices. *)
Definition picks_within (n : nat) (d : declaration) : bool :=
  match d with
  | Rolled _ j _ => Nat.ltb j n
  | HeldBack _ => true
  end.

Definition fair (rs : ruleset) (os : list offer) (ds : list declaration) : bool :=
  forallb (fun o => holds (option_gain rs) (offer_gain o) && holds (option_danger rs) (offer_danger o)
                    && holds (scene_hp rs) (offer_hp o)) os
  && forallb (picks_within (length os)) ds.

(** The ending the tracks decide. *)
Inductive decision : Set :=
| GoalMet
| GoalMissed
| PartyDown.

Definition by_tracks (rs : ruleset) (g d : Z) : option decision :=
  if goal_track rs <=? g then Some GoalMet
  else if danger_track rs <=? d then Some GoalMissed
  else None.

(** After a round's result, whether each character stands, and the two
    tracks: the party being down comes first, then the goal, then the
    danger. A campaign without characters is never down. *)
Definition decided (rs : ruleset) (standing : list bool) (g d : Z) : option decision :=
  match standing with
  | [] => by_tracks rs g d
  | _ :: _ => if forallb negb standing then Some PartyDown else by_tracks rs g d
  end.

(** The tracks after a run of rounds, from zero. *)
Fixpoint goal_after (rounds : list (list offer * list declaration)) : Z :=
  match rounds with
  | [] => 0
  | (os, ds) :: rest => goal_rise os ds + goal_after rest
  end.

Fixpoint danger_after (rs : ruleset) (rounds : list (list offer * list declaration)) : Z :=
  match rounds with
  | [] => 0
  | (os, ds) :: rest => danger_rise rs os ds + danger_after rs rest
  end.

(** * What the laws assume

    Each is one check rulesets.py makes as it reads a ruleset file. The
    reader refuses more than this (a die of one side, a blank name); a law
    needs only these. *)

(** A1: one modifier for each score. *)
Definition covers (rs : ruleset) : bool :=
  Z.of_nat (length (modifiers rs)) =? high (score rs) - low (score rs) + 1.

Fixpoint rising (l : list Z) : bool :=
  match l with
  | x :: ((y :: _) as rest) => (x <=? y) && rising rest
  | _ => true
  end.

(** A2: a modifier never falls as the score rises. *)
Definition steady (rs : ruleset) : bool := rising (modifiers rs).

(** A3: the hit point ability is one of the abilities. *)
Definition hp_named (rs : ruleset) : bool := existsb (Z.eqb (hp_ability rs)) (abilities rs).

(** A4: a seat has one hit point at least. *)
Definition floor_stands (rs : ruleset) : bool := 1 <=? hp_floor rs.

(** A5: a scene never heals. *)
Definition scene_wounds (rs : ruleset) : bool := high (scene_hp rs) <=? 0.

(** A6: a deal keeps one die at least, and what it deals is a score. *)
Definition deal_reaches (rs : ruleset) : bool :=
  (0 <=? dropped rs) && (dropped rs <? deal_count rs)
  && within (Range (deal_count rs - dropped rs) ((deal_count rs - dropped rs) * deal_sides rs))
       (score rs).

(** A7: a success on a choice moves the goal track. *)
Definition gains_reach (rs : ruleset) : bool := 1 <=? low (option_gain rs).

(** A8: a failure on a choice moves the danger track. *)
Definition dangers_reach (rs : ruleset) : bool := 1 <=? low (option_danger rs).

(** A9: each track has one step at least, and a round nobody rolled in
    moves the danger track. *)
Definition tracks_reach (rs : ruleset) : bool :=
  (1 <=? goal_track rs) && (1 <=? danger_track rs) && (1 <=? idle_track rs).

(** A1 to A9 in order: true where the ruleset keeps the assumption. *)
Definition kept_assumptions (rs : ruleset) : list bool :=
  [covers rs; steady rs; hp_named rs; floor_stands rs; scene_wounds rs; deal_reaches rs;
   gains_reach rs; dangers_reach rs; tracks_reach rs].

(** * Lemmas *)

Lemma holds_bounds : forall r v, holds r v = true <-> low r <= v <= high r.
Proof.
  intros r v. unfold holds. rewrite andb_true_iff, !Z.leb_le. reflexivity.
Qed.

Lemma face_bounds : forall sides d, face sides d = true <-> 1 <= d <= sides.
Proof.
  intros sides d. unfold face. rewrite andb_true_iff, !Z.leb_le. reflexivity.
Qed.

Lemma total_bounds : forall sides ds,
  Forall (fun d => 1 <= d <= sides) ds ->
  Z.of_nat (length ds) <= total ds <= Z.of_nat (length ds) * sides.
Proof.
  intros sides ds F. induction F as [|d rest Hd _ IH].
  - simpl. lia.
  - cbn [length total]. rewrite Nat2Z.inj_succ. nia.
Qed.

Lemma forallb_faces : forall sides ds,
  forallb (face sides) ds = true -> Forall (fun d => 1 <= d <= sides) ds.
Proof.
  intros sides ds E. apply Forall_forall. intros d I.
  apply face_bounds. rewrite forallb_forall in E. auto.
Qed.

Lemma insert_keeps : forall (P : Z -> Prop) x l,
  P x -> Forall P l -> Forall P (insert x l) /\ length (insert x l) = S (length l).
Proof.
  intros P x l Px F. induction F as [|y rest Py Frest IH]; simpl.
  - split; [constructor; [exact Px | constructor] | reflexivity].
  - destruct (x <=? y); simpl.
    + split; [constructor; [exact Px | constructor; assumption] | reflexivity].
    + destruct IH as [IH1 IH2]. split; [constructor; assumption | rewrite IH2; reflexivity].
Qed.

Lemma sort_keeps : forall (P : Z -> Prop) l,
  Forall P l -> Forall P (sort l) /\ length (sort l) = length l.
Proof.
  intros P l F. induction F as [|x rest Px _ IH]; simpl.
  - split; [constructor | reflexivity].
  - destruct IH as [IH1 IH2].
    destruct (insert_keeps P x (sort rest) Px IH1) as [K1 K2].
    split; [exact K1 | rewrite K2, IH2; reflexivity].
Qed.

Lemma skipn_keeps : forall (P : Z -> Prop) k l, Forall P l -> Forall P (skipn k l).
Proof.
  intros P k. induction k as [|k IH]; intros l F; [exact F|].
  destruct F as [|y rest Py Frest]; simpl; [constructor | exact (IH rest Frest)].
Qed.

Lemma modifier_in_range : forall rs s m, modifier rs s = Some m -> holds (score rs) s = true.
Proof.
  intros rs s m E. unfold modifier in E. destruct (holds (score rs) s); [reflexivity | discriminate].
Qed.

Lemma rising_tail : forall x l, rising (x :: l) = true -> rising l = true.
Proof.
  intros x [|y l] R; auto. simpl in R. apply andb_true_iff in R. tauto.
Qed.

Lemma rising_head : forall l x j y,
  rising (x :: l) = true -> nth_error (x :: l) j = Some y -> x <= y.
Proof.
  induction l as [|z l IH]; intros x j y R N.
  - destruct j as [|[|j]]; simpl in N; try discriminate. injection N; lia.
  - simpl in R. apply andb_true_iff in R as [Hxz R]. apply Z.leb_le in Hxz.
    destruct j as [|j]; simpl in N.
    + injection N; lia.
    + specialize (IH z j y R N). lia.
Qed.

Lemma rising_nth : forall l i j x y,
  rising l = true -> (i <= j)%nat -> nth_error l i = Some x -> nth_error l j = Some y -> x <= y.
Proof.
  induction l as [|a l IH]; intros i j x y R Hij Ni Nj.
  - destruct i; discriminate.
  - destruct i as [|i].
    + simpl in Ni. injection Ni as <-. eapply rising_head; eauto.
    + destruct j as [|j]; [lia|]. simpl in Ni, Nj.
      apply (IH i j); [eapply rising_tail; eauto | lia | exact Ni | exact Nj].
Qed.

Lemma score_of_found : forall scores a,
  existsb (fun p => fst p =? a) scores = true ->
  exists s, score_of scores a = Some s /\ In (a, s) scores.
Proof.
  induction scores as [|[b s] rest IH]; intros a E; simpl in E; [discriminate|].
  simpl. destruct (b =? a) eqn:B.
  - apply Z.eqb_eq in B. subst. exists s. auto.
  - destruct (IH a E) as [s' [F I]]. exists s'. auto.
Qed.

(** * Laws *)

(** L1: every score in the range has a modifier. *)
Theorem modifier_is_defined : forall rs s,
  covers rs = true -> holds (score rs) s = true -> exists m, modifier rs s = Some m.
Proof.
  intros rs s Hc Hs. unfold modifier. rewrite Hs.
  destruct (nth_error (modifiers rs) (Z.to_nat (s - low (score rs)))) as [m|] eqn:E; eauto.
  exfalso. apply nth_error_None in E. apply holds_bounds in Hs.
  unfold covers in Hc. apply Z.eqb_eq in Hc.
  apply Nat2Z.inj_le in E. rewrite Z2Nat.id in E by lia. lia.
Qed.

(** L2: a higher roll and a higher score never turn a success into a
    failure. Either may stay where it was. *)
Theorem success_never_falls : forall rs r1 r2 s1 s2 dc,
  covers rs = true -> steady rs = true ->
  holds (score rs) s2 = true -> s1 <= s2 -> total r1 <= total r2 ->
  success rs r1 s1 dc = true -> success rs r2 s2 dc = true.
Proof.
  intros rs r1 r2 s1 s2 dc Hc Hr Hs2 Hs Ht Ok.
  unfold success, check in *.
  destruct (modifier rs s1) as [m1|] eqn:M1; [|discriminate].
  destruct (modifier_is_defined rs s2 Hc Hs2) as [m2 M2]. rewrite M2.
  apply Z.leb_le in Ok. apply Z.leb_le.
  assert (Hs1 : holds (score rs) s1 = true) by (eapply modifier_in_range; eauto).
  unfold modifier in M1, M2. rewrite Hs1 in M1. rewrite Hs2 in M2.
  apply holds_bounds in Hs1, Hs2.
  assert (m1 <= m2).
  { eapply rising_nth; [exact Hr | | exact M1 | exact M2]. apply Z2Nat.inj_le; lia. }
  lia.
Qed.

(** L3: a seat whose scores fit sits down with one hit point at least, so
    it sits down standing. *)
Theorem a_seat_sits_standing : forall rs scores,
  covers rs = true -> hp_named rs = true -> floor_stands rs = true ->
  seated rs scores = true ->
  exists hp, max_hp rs scores = Some hp /\ 1 <= hp.
Proof.
  intros rs scores Hc Hn Hf Hs.
  unfold seated in Hs. apply andb_true_iff in Hs as [Named Scored].
  rewrite forallb_forall in Named, Scored.
  unfold hp_named in Hn. apply existsb_exists in Hn as [a [Ia Ea]].
  apply Z.eqb_eq in Ea. subst a.
  destruct (score_of_found scores (hp_ability rs) (Named _ Ia)) as [s [F I]].
  specialize (Scored _ I). simpl in Scored. apply andb_true_iff in Scored as [_ Hs].
  destruct (modifier_is_defined rs s Hc Hs) as [m M].
  unfold max_hp. rewrite F, M. eexists. split; [reflexivity|].
  unfold floor_stands in Hf. apply Z.leb_le in Hf. lia.
Qed.

(** L4, one change: hit points stay between 0 and the most, never rise,
    and a seat that is down stays down. *)
Theorem a_scene_never_heals : forall rs hp delta most,
  scene_wounds rs = true -> holds (scene_hp rs) delta = true -> 0 <= hp <= most ->
  0 <= affected hp delta most <= hp /\ (hp = 0 -> affected hp delta most = 0).
Proof.
  intros rs hp delta most Hw Hd Hh.
  unfold scene_wounds in Hw. apply Z.leb_le in Hw. apply holds_bounds in Hd.
  unfold affected. lia.
Qed.

(** L4, any number of changes. *)
Theorem scenes_never_heal : forall rs deltas hp most,
  scene_wounds rs = true -> Forall (fun d => holds (scene_hp rs) d = true) deltas ->
  0 <= hp <= most ->
  0 <= after hp most deltas <= hp /\ (hp = 0 -> after hp most deltas = 0).
Proof.
  intros rs deltas. induction deltas as [|d rest IH]; intros hp most Hw F Hh; simpl.
  - lia.
  - inversion F as [|? ? Hd Hrest]; subst.
    destruct (a_scene_never_heals rs hp d most Hw Hd Hh) as [[H0 H1] Hdown].
    destruct (IH (affected hp d most) most Hw Hrest ltac:(lia)) as [[I0 I1] Idown].
    split; [lia|]. intros ->. apply Idown, Hdown. reflexivity.
Qed.

(** L5: the dice of a deal always give a score of the ruleset, so the
    score has a modifier (L1). *)
Theorem a_dealt_score_is_a_score : forall rs ds,
  deal_reaches rs = true -> deal_fit rs ds = true -> holds (score rs) (kept rs ds) = true.
Proof.
  intros rs ds Hr Hf.
  unfold deal_reaches in Hr. apply andb_true_iff in Hr as [Hr Hw].
  apply andb_true_iff in Hr as [H0 Hlt]. apply Z.leb_le in H0. apply Z.ltb_lt in Hlt.
  unfold within in Hw. simpl in Hw. apply andb_true_iff in Hw as [Wlow Whigh].
  apply Z.leb_le in Wlow, Whigh.
  unfold deal_fit in Hf. apply andb_true_iff in Hf as [Hn Faces].
  apply Z.eqb_eq in Hn. apply forallb_faces in Faces.
  destruct (sort_keeps _ ds Faces) as [Fs Ls].
  pose proof (skipn_keeps _ (Z.to_nat (dropped rs)) _ Fs) as Fk.
  pose proof (total_bounds _ _ Fk) as B.
  rewrite length_skipn, Ls in B. rewrite Nat2Z.inj_sub in B by lia.
  rewrite Z2Nat.id in B by lia.
  unfold kept. apply holds_bounds. nia.
Qed.

(** L6: the total of a check's dice lies between their count and their
    count times their sides. *)
Theorem a_roll_stays_on_its_dice : forall rs ds,
  dice_fit rs ds = true -> dice_count rs <= total ds <= dice_count rs * dice_sides rs.
Proof.
  intros rs ds Hf. unfold dice_fit in Hf. apply andb_true_iff in Hf as [Hn Faces].
  apply Z.eqb_eq in Hn. apply forallb_faces in Faces.
  pose proof (total_bounds _ _ Faces). lia.
Qed.

(** * The laws of a round *)

Lemma existsb_permutation : forall (f : declaration -> bool) l l',
  Permutation l l' -> existsb f l = existsb f l'.
Proof.
  intros f l l' P. induction P as [| x l l' P IH | x y l | l l' l'' P1 IH1 P2 IH2]; simpl.
  - reflexivity.
  - rewrite IH. reflexivity.
  - destruct (f x), (f y); reflexivity.
  - rewrite IH1. exact IH2.
Qed.

Lemma rises_follow_hits : forall hit amount os i ds ds',
  (forall j, existsb (hit j) ds = existsb (hit j) ds') ->
  rises hit amount os i ds = rises hit amount os i ds'.
Proof.
  intros hit amount os. induction os as [| o rest IH]; intros i ds ds' H; simpl.
  - reflexivity.
  - rewrite H, (IH (S i) ds ds' H). reflexivity.
Qed.

Lemma total_permutation : forall l l', Permutation l l' -> total l = total l'.
Proof. intros l l' P. induction P; simpl; lia. Qed.

Lemma total_nonpositive : forall l, Forall (fun d => d <= 0) l -> total l <= 0.
Proof. intros l F. induction F; simpl; lia. Qed.

Lemma wounds_permutation : forall os seat ds ds',
  Permutation ds ds' -> Permutation (wounds os seat ds) (wounds os seat ds').
Proof.
  intros os seat ds ds' P. induction P as [| x l l' P IH | x y l | l l' l'' P1 IH1 P2 IH2]; simpl.
  - constructor.
  - apply Permutation_app_head. exact IH.
  - rewrite !app_assoc. apply Permutation_app_tail. apply Permutation_app_comm.
  - eapply Permutation_trans; eassumption.
Qed.

Lemma after_is_total : forall deltas hp most,
  Forall (fun d => d <= 0) deltas -> 0 <= hp <= most ->
  after hp most deltas = Z.max 0 (hp + total deltas).
Proof.
  induction deltas as [| d rest IH]; intros hp most F H; simpl.
  - lia.
  - apply Forall_cons_iff in F as [Hd Hrest].
    pose proof (total_nonpositive rest Hrest).
    rewrite (IH (affected hp d most) most Hrest); unfold affected; lia.
Qed.

Lemma wounds_from_offers : forall rs os seat ds,
  Forall (fun o => holds (scene_hp rs) (offer_hp o) = true) os -> scene_wounds rs = true ->
  Forall (fun d => d <= 0) (wounds os seat ds).
Proof.
  intros rs os seat ds Fo Hw. unfold scene_wounds in Hw. apply Z.leb_le in Hw.
  rewrite Forall_forall in Fo |- *.
  induction ds as [| d rest IH]; simpl; intros w Hin.
  - destruct Hin.
  - apply in_app_or in Hin as [Hin | Hin]; [ | exact (IH w Hin) ].
    destruct d as [s j ok | s]; simpl in Hin.
    + destruct (Nat.eqb s seat && negb ok); [ | destruct Hin ].
      destruct (nth_error os j) as [o |] eqn:E; [ | destruct Hin ].
      destruct Hin as [<- | []].
      apply nth_error_In in E. specialize (Fo o E). apply holds_bounds in Fo. lia.
    + destruct Hin.
Qed.

(** R1: the order of the declarations changes neither track nor the hit
    points of any seat. What it does decide is which seat takes an item
    ([order_picks_the_finder]). The hit points rest on A5: a failed choice
    never heals. *)
Theorem order_moves_only_the_item : forall rs os ds ds' seat hp most,
  scene_wounds rs = true -> Forall (fun o => holds (scene_hp rs) (offer_hp o) = true) os ->
  0 <= hp <= most -> Permutation ds ds' ->
  goal_rise os ds = goal_rise os ds'
  /\ danger_rise rs os ds = danger_rise rs os ds'
  /\ after hp most (wounds os seat ds) = after hp most (wounds os seat ds').
Proof.
  intros rs os ds ds' seat hp most Hw Fo Hh P.
  assert (E : forall f, existsb f ds = existsb f ds') by (intros f; apply existsb_permutation, P).
  split; [ | split ].
  - unfold goal_rise. apply rises_follow_hits. intros j. apply E.
  - unfold danger_rise.
    rewrite (rises_follow_hits failed offer_danger os 0 ds ds' (fun j => E (failed j))), (E rolled).
    reflexivity.
  - rewrite (after_is_total _ hp most (wounds_from_offers rs os seat ds Fo Hw) Hh).
    rewrite (after_is_total _ hp most (wounds_from_offers rs os seat ds' Fo Hw) Hh).
    rewrite (total_permutation _ _ (wounds_permutation os seat ds ds' P)). reflexivity.
Qed.

Lemma rises_nonnegative : forall hit amount os i ds,
  Forall (fun o => 0 <= amount o) os -> 0 <= rises hit amount os i ds.
Proof.
  intros hit amount os. induction os as [| o rest IH]; intros i ds F; simpl; [ lia | ].
  apply Forall_cons_iff in F as [Ho Hrest]. specialize (IH (S i) ds Hrest).
  destruct (existsb (hit i) ds); lia.
Qed.

Lemma rises_reach : forall hit amount os i ds k o,
  Forall (fun o => 0 <= amount o) os -> nth_error os k = Some o ->
  existsb (hit (i + k)%nat) ds = true -> amount o <= rises hit amount os i ds.
Proof.
  intros hit amount os. induction os as [| o' rest IH]; intros i ds k o F N Hk; simpl.
  - destruct k; discriminate N.
  - apply Forall_cons_iff in F as [Ho Hrest].
    pose proof (rises_nonnegative hit amount rest (S i) ds Hrest).
    destruct k as [| k]; simpl in N.
    + injection N as <-. rewrite Nat.add_0_r in Hk. rewrite Hk. lia.
    + replace (i + S k)%nat with (S i + k)%nat in Hk by lia.
      specialize (IH (S i) ds k o Hrest N Hk).
      destruct (existsb (hit i) ds); lia.
Qed.

Lemma a_roll_hits_its_pick : forall ds n,
  forallb (picks_within n) ds = true -> existsb rolled ds = true ->
  exists j, (j < n)%nat /\ (existsb (succeeded j) ds = true \/ existsb (failed j) ds = true).
Proof.
  intros ds n Hp Hr. apply existsb_exists in Hr as [d [Hin Hd]].
  destruct d as [s j ok | s]; [ | discriminate Hd ].
  rewrite forallb_forall in Hp. specialize (Hp _ Hin). simpl in Hp. apply Nat.ltb_lt in Hp.
  exists j. split; [ exact Hp | ].
  destruct ok; [ left | right ]; apply existsb_exists; eexists; split; try exact Hin;
    simpl; rewrite Nat.eqb_refl; reflexivity.
Qed.

(** R2: every round moves the goal track or the danger track by one step
    at least: a success moves the goal, a failure the danger, and a round
    nobody rolled in the danger. *)
Theorem every_round_moves_a_track : forall rs os ds,
  gains_reach rs = true -> dangers_reach rs = true -> tracks_reach rs = true ->
  fair rs os ds = true ->
  1 <= goal_rise os ds + danger_rise rs os ds.
Proof.
  intros rs os ds Hg Hd Ht Hf.
  unfold gains_reach in Hg. unfold dangers_reach in Hd. unfold tracks_reach in Ht.
  apply Z.leb_le in Hg, Hd. apply andb_true_iff in Ht as [_ Hi]. apply Z.leb_le in Hi.
  unfold fair in Hf. apply andb_true_iff in Hf as [Ho Hp]. rewrite forallb_forall in Ho.
  assert (Gs : Forall (fun o => 1 <= offer_gain o) os).
  { apply Forall_forall. intros o I. specialize (Ho o I).
    apply andb_true_iff in Ho as [Ho _]. apply andb_true_iff in Ho as [G _].
    apply holds_bounds in G. lia. }
  assert (Ds : Forall (fun o => 1 <= offer_danger o) os).
  { apply Forall_forall. intros o I. specialize (Ho o I).
    apply andb_true_iff in Ho as [Ho _]. apply andb_true_iff in Ho as [_ D].
    apply holds_bounds in D. lia. }
  assert (G0 : Forall (fun o => 0 <= offer_gain o) os) by (revert Gs; apply Forall_impl; intros; lia).
  assert (D0 : Forall (fun o => 0 <= offer_danger o) os) by (revert Ds; apply Forall_impl; intros; lia).
  pose proof (rises_nonnegative succeeded offer_gain os 0 ds G0) as NG.
  pose proof (rises_nonnegative failed offer_danger os 0 ds D0) as ND.
  unfold goal_rise, danger_rise in *.
  destruct (existsb rolled ds) eqn:R.
  - destruct (a_roll_hits_its_pick ds (length os) Hp R) as [j [Hj [Hs | Hf]]];
      (destruct (nth_error os j) as [o |] eqn:N; [ | apply nth_error_None in N; lia ]);
      rewrite Forall_forall in Gs, Ds; pose proof (nth_error_In _ _ N) as I.
    + pose proof (rises_reach succeeded offer_gain os 0 ds j o G0 N Hs).
      specialize (Gs o I). lia.
    + pose proof (rises_reach failed offer_danger os 0 ds j o D0 N Hf).
      specialize (Ds o I). lia.
  - lia.
Qed.

Lemma tracks_reach_the_rounds : forall rs rounds,
  gains_reach rs = true -> dangers_reach rs = true -> tracks_reach rs = true ->
  Forall (fun r => fair rs (fst r) (snd r) = true) rounds ->
  Z.of_nat (length rounds) <= goal_after rounds + danger_after rs rounds.
Proof.
  intros rs rounds Hg Hd Ht F.
  induction F as [| [os ds] rest Hr F IH]; simpl in *; [ lia | ].
  pose proof (every_round_moves_a_track rs os ds Hg Hd Ht Hr). lia.
Qed.

(** R3: the tracks decide an ending by round [goal + danger - 1] at the
    latest. *)
Theorem the_end_comes_in_time : forall rs standing rounds,
  gains_reach rs = true -> dangers_reach rs = true -> tracks_reach rs = true ->
  Forall (fun r => fair rs (fst r) (snd r) = true) rounds ->
  goal_track rs + danger_track rs - 1 <= Z.of_nat (length rounds) ->
  decided rs standing (goal_after rounds) (danger_after rs rounds) <> None.
Proof.
  intros rs standing rounds Hg Hd Ht F L.
  pose proof (tracks_reach_the_rounds rs rounds Hg Hd Ht F) as C.
  assert (B : by_tracks rs (goal_after rounds) (danger_after rs rounds) <> None).
  { unfold by_tracks.
    destruct (goal_track rs <=? goal_after rounds) eqn:G; [ discriminate | ].
    destruct (danger_track rs <=? danger_after rs rounds) eqn:D; [ discriminate | ].
    apply Z.leb_gt in G, D. lia. }
  unfold decided. destruct standing as [| b rest]; [ exact B | ].
  destruct (forallb negb (b :: rest)); [ discriminate | exact B ].
Qed.

(** R4: a success on a choice that already has one moves the goal track
    no further, wherever the two stand among the declarations. *)
Theorem a_shared_success_counts_once : forall os ds d i,
  succeeded i d = true -> existsb (succeeded i) ds = true ->
  goal_rise os (d :: ds) = goal_rise os ds.
Proof.
  intros os ds d i Hd Hs. unfold goal_rise. apply rises_follow_hits. intros j. simpl.
  destruct d as [s k ok | s]; [ | discriminate Hd ].
  simpl in Hd |- *. apply andb_true_iff in Hd as [Hk Hok]. apply Nat.eqb_eq in Hk. subst k ok.
  destruct (Nat.eqb i j) eqn:E; simpl; [ | reflexivity ].
  apply Nat.eqb_eq in E. subst j. rewrite Hs. reflexivity.
Qed.

(** R1, the other half: the order of the declarations picks the seat that
    takes the item. *)
Theorem order_picks_the_finder :
  finder 0 [Rolled 0 0 true; Rolled 1 0 true] = Some 0%nat
  /\ finder 0 [Rolled 1 0 true; Rolled 0 0 true] = Some 1%nat.
Proof. split; reflexivity. Qed.

Lemma rises_positive_has_a_hit : forall hit amount os i ds,
  0 < rises hit amount os i ds -> exists j, existsb (hit j) ds = true.
Proof.
  intros hit amount os. induction os as [| o rest IH]; intros i ds H; simpl in H; [ lia | ].
  destruct (existsb (hit i) ds) eqn:E; [ exists i; exact E | ].
  apply (IH (S i) ds). lia.
Qed.

Lemma no_seat_no_wound : forall os seat ds,
  ~ In seat (map seat_of ds) -> wounds os seat ds = [].
Proof.
  intros os seat ds. induction ds as [| d rest IH]; intros N; [ reflexivity | ].
  simpl in N. simpl. rewrite IH by tauto. rewrite app_nil_r.
  destruct d as [s j ok | s]; simpl; [ | reflexivity ].
  destruct (Nat.eqb s seat) eqn:E; simpl; [ | reflexivity ].
  exfalso. apply N. left. simpl. apply Nat.eqb_eq. exact E.
Qed.

Lemma a_lone_success_takes_no_wound : forall os ds s i,
  NoDup (map seat_of ds) -> In (Rolled s i true) ds -> wounds os s ds = [].
Proof.
  intros os ds s i. induction ds as [| d rest IH]; intros N Hin; [ destruct Hin | ].
  simpl in N. apply NoDup_cons_iff in N as [Nd Nrest].
  simpl. destruct Hin as [-> | Hin].
  - simpl. rewrite Nat.eqb_refl. simpl. apply no_seat_no_wound. exact Nd.
  - rewrite (IH Nrest Hin), app_nil_r.
    destruct d as [s' j ok | s']; simpl; [ | reflexivity ].
    destruct (Nat.eqb s' s) eqn:E; simpl; [ | reflexivity ].
    exfalso. apply Nat.eqb_eq in E. subst s'. apply Nd. simpl.
    apply (in_map seat_of) in Hin. exact Hin.
Qed.

(** R5: the round that fills the goal track ends in GoalMet, never in
    PartyDown: the goal track rises only by a success, and the seat that
    succeeded takes no wound. Each seat declares once in a round, and a
    seat that rolls stands when it rolls. *)
Theorem the_round_that_meets_the_goal_ends_in_goal_met : forall rs os ds party g d,
  NoDup (map seat_of ds) ->
  (forall s i ok, In (Rolled s i ok) ds -> exists hp most, In (s, hp, most) party /\ 1 <= hp) ->
  g < goal_track rs -> goal_track rs <= g + goal_rise os ds ->
  decided rs (standing_after os ds party) (g + goal_rise os ds) d = Some GoalMet.
Proof.
  intros rs os ds party g d N Stand Before After.
  assert (G : 0 < goal_rise os ds) by lia.
  destruct (rises_positive_has_a_hit _ _ _ _ _ G) as [i Hi].
  apply existsb_exists in Hi as [dd [Hin Hs]].
  destruct dd as [s j ok | s]; [ | discriminate Hs ].
  simpl in Hs. apply andb_true_iff in Hs as [Hj Hok]. apply Nat.eqb_eq in Hj. subst j ok.
  destruct (Stand s i true Hin) as [hp [most [Hp Hhp]]].
  assert (Up : In true (standing_after os ds party)).
  { unfold standing_after. apply in_map_iff. exists (s, hp, most). split; [ | exact Hp ].
    rewrite (a_lone_success_takes_no_wound os ds s i N Hin). simpl. apply Z.ltb_lt. lia. }
  assert (NotDown : forallb negb (standing_after os ds party) = false).
  { destruct (forallb negb (standing_after os ds party)) eqn:F; [ | reflexivity ].
    rewrite forallb_forall in F. specialize (F true Up). discriminate F. }
  assert (Met : by_tracks rs (g + goal_rise os ds) d = Some GoalMet).
  { unfold by_tracks. apply Z.leb_le in After. rewrite After. reflexivity. }
  revert Up NotDown. unfold decided.
  destruct (standing_after os ds party) as [| b rest]; intros Up NotDown; [ destruct Up | ].
  rewrite NotDown. exact Met.
Qed.

(** R5: a campaign without characters is never down. *)
Theorem no_party_is_never_down : forall rs g d, decided rs [] g d <> Some PartyDown.
Proof.
  intros rs g d. unfold decided, by_tracks.
  destruct (goal_track rs <=? g); [ discriminate | ].
  destruct (danger_track rs <=? d); discriminate.
Qed.

(** R6: with A9 a campaign opens undecided: neither track is full before
    its first round. *)
Theorem a_campaign_opens_undecided : forall rs, tracks_reach rs = true -> by_tracks rs 0 0 = None.
Proof.
  intros rs H. unfold tracks_reach in H. apply andb_true_iff in H as [H _].
  apply andb_true_iff in H as [Hg Hd]. apply Z.leb_le in Hg, Hd. unfold by_tracks.
  destruct (goal_track rs <=? 0) eqn:G; [ apply Z.leb_le in G; lia | ].
  destruct (danger_track rs <=? 0) eqn:D; [ apply Z.leb_le in D; lia | reflexivity ].
Qed.

Lemma wounds_come_from_offers : forall os seat ds w,
  In w (wounds os seat ds) -> exists o, In o os /\ w = offer_hp o.
Proof.
  intros os seat ds w. induction ds as [| d rest IH]; simpl; intros Hin; [ destruct Hin | ].
  apply in_app_or in Hin as [Hin | Hin]; [ | exact (IH Hin) ].
  destruct d as [s j ok | s]; simpl in Hin; [ | destruct Hin ].
  destruct (Nat.eqb s seat && negb ok); [ | destruct Hin ].
  destruct (nth_error os j) as [o |] eqn:E; [ | destruct Hin ].
  destruct Hin as [<- | []]. exists o. split; [ exact (nth_error_In _ _ E) | reflexivity ].
Qed.

(** L4 for a round of choices: under A5 the wounds a round gives a seat
    keep its hit points between 0 and where they were, and a fallen seat
    stays down. *)
Theorem failed_choices_never_heal : forall rs os seat ds hp most,
  scene_wounds rs = true -> Forall (fun o => holds (scene_hp rs) (offer_hp o) = true) os ->
  0 <= hp <= most ->
  0 <= after hp most (wounds os seat ds) <= hp
  /\ (hp = 0 -> after hp most (wounds os seat ds) = 0).
Proof.
  intros rs os seat ds hp most Hw Fo Hh. apply (scenes_never_heal rs); [ exact Hw | | exact Hh ].
  apply Forall_forall. intros w Hin.
  destruct (wounds_come_from_offers os seat ds w Hin) as [o [Ho ->]].
  rewrite Forall_forall in Fo. exact (Fo o Ho).
Qed.

(** * Designs

    A scenario designer narrows a ruleset for the next campaign (RFC "the
    TRPG game master agrees each campaign with a scenario designer",
    sections 3.2 and 6.1): the length of each track, and the ranges of a
    choice's gain, a choice's danger and a failure's hit point change. The
    difficulty class is narrowed too, but no law reads it, so its check
    stays in rulesets.py. A design is taken only within the ruleset it
    narrows; how hard it makes the campaign is the designer's to judge. *)

Record design := Design {
  design_goal_track : Z;
  design_danger_track : Z;
  design_idle_track : Z;
  design_option_gain : range;
  design_option_danger : range;
  design_scene_hp : range
}.

(** A range whose low end is not above its high end. *)
Definition upright (r : range) : bool := low r <=? high r.

(** A track of one step at least and no longer than the ruleset's. *)
Definition track_within (steps most : Z) : bool := (1 <=? steps) && (steps <=? most).

(** rulesets.design_problem: each track is one step at least and no longer
    than the ruleset's, and each range stands upright within the ruleset's. *)
Definition design_within (d : design) (rs : ruleset) : bool :=
  track_within (design_goal_track d) (goal_track rs)
  && track_within (design_danger_track d) (danger_track rs)
  && track_within (design_idle_track d) (idle_track rs)
  && upright (design_option_gain d) && within (design_option_gain d) (option_gain rs)
  && upright (design_option_danger d) && within (design_option_danger d) (option_danger rs)
  && upright (design_scene_hp d) && within (design_scene_hp d) (scene_hp rs).

(** rulesets.apply_design: the ruleset with the design's six values. *)
Definition apply_design (d : design) (rs : ruleset) : ruleset := {|
  abilities := abilities rs; score := score rs;
  deal_count := deal_count rs; deal_sides := deal_sides rs; dropped := dropped rs;
  modifiers := modifiers rs;
  dice_count := dice_count rs; dice_sides := dice_sides rs;
  hp_base := hp_base rs; hp_ability := hp_ability rs; hp_floor := hp_floor rs;
  scene_hp := design_scene_hp d;
  goal_track := design_goal_track d; danger_track := design_danger_track d;
  idle_track := design_idle_track d;
  option_gain := design_option_gain d; option_danger := design_option_danger d |}.

Lemma design_within_bounds : forall d rs, design_within d rs = true ->
  1 <= design_goal_track d <= goal_track rs
  /\ 1 <= design_danger_track d <= danger_track rs
  /\ 1 <= design_idle_track d <= idle_track rs
  /\ low (option_gain rs) <= low (design_option_gain d)
  /\ low (option_danger rs) <= low (design_option_danger d)
  /\ high (design_scene_hp d) <= high (scene_hp rs).
Proof.
  intros d rs W. unfold design_within, track_within, upright, within in W.
  repeat rewrite andb_true_iff in W. rewrite !Z.leb_le in W. lia.
Qed.

(** D1: a design within a ruleset that keeps every assumption keeps every
    assumption too, so the laws R1 to R6 hold for every designed campaign.
    The rulesets that break one assumption each (below) are what a design
    outside the ruleset would make: [goalless] has no goal track, a
    [healing_scene] heals and [free_gain] gains nothing. *)
Theorem a_design_keeps_every_assumption : forall d rs,
  kept_assumptions rs = [true; true; true; true; true; true; true; true; true] ->
  design_within d rs = true ->
  kept_assumptions (apply_design d rs) = [true; true; true; true; true; true; true; true; true].
Proof.
  intros d rs K W.
  destruct (design_within_bounds d rs W) as (Hg & Hd & Hi & Hgain & Hdanger & Hhp).
  unfold kept_assumptions in *.
  injection K as Hc Hs Hn Hf Hw Hr Hga Hda Ht.
  unfold scene_wounds, gains_reach, dangers_reach, tracks_reach in Hw, Hga, Hda, Ht.
  rewrite !andb_true_iff, !Z.leb_le in Ht. rewrite Z.leb_le in Hw, Hga, Hda.
  unfold covers, steady, hp_named, floor_stands, scene_wounds, deal_reaches, gains_reach,
    dangers_reach, tracks_reach; simpl.
  unfold covers in Hc; unfold steady in Hs; unfold hp_named in Hn; unfold floor_stands in Hf;
    unfold deal_reaches in Hr.
  rewrite Hc, Hs, Hn, Hf, Hr.
  replace (high (design_scene_hp d) <=? 0) with true by (symmetry; apply Z.leb_le; lia).
  replace (1 <=? low (design_option_gain d)) with true by (symmetry; apply Z.leb_le; lia).
  replace (1 <=? low (design_option_danger d)) with true by (symmetry; apply Z.leb_le; lia).
  replace (1 <=? design_goal_track d) with true by (symmetry; apply Z.leb_le; lia).
  replace (1 <=? design_danger_track d) with true by (symmetry; apply Z.leb_le; lia).
  replace (1 <=? design_idle_track d) with true by (symmetry; apply Z.leb_le; lia).
  reflexivity.
Qed.

(** D2: a designed campaign is decided no later than its ruleset's: the
    round R3 names, [goal + danger - 1], comes no later. *)
Theorem a_design_ends_no_later : forall d rs,
  design_within d rs = true ->
  goal_track (apply_design d rs) + danger_track (apply_design d rs) - 1
  <= goal_track rs + danger_track rs - 1.
Proof.
  intros d rs W. destruct (design_within_bounds d rs W) as (Hg & Hd & _). simpl. lia.
Qed.

(** * Each assumption is needed

    Each ruleset below breaks one assumption and keeps the other eight, and
    the law that rests on it fails there. The comparison test reads these
    rulesets from the extraction and checks that rulesets.py refuses each. *)

Definition sound : ruleset := {|
  abilities := [0]; score := Range 1 3;
  deal_count := 1; deal_sides := 3; dropped := 0;
  modifiers := [-1; 0; 1];
  dice_count := 1; dice_sides := 4;
  hp_base := 2; hp_ability := 0; hp_floor := 1;
  scene_hp := Range (-2) 0;
  goal_track := 2; danger_track := 2; idle_track := 1;
  option_gain := Range 1 2; option_danger := Range 1 2 |}.

Theorem sound_keeps_every_assumption : kept_assumptions sound = [true; true; true; true; true; true; true; true; true].
Proof. reflexivity. Qed.

Definition short_table : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := [-1; 0];
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound; goal_track := goal_track sound;
  danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_covers_a_score_has_no_modifier :
  kept_assumptions short_table = [false; true; true; true; true; true; true; true; true]
  /\ holds (score short_table) 3 = true /\ modifier short_table 3 = None.
Proof. repeat split. Qed.

Definition falling_table : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := [1; 0; 1];
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound; goal_track := goal_track sound;
  danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_steady_a_higher_score_fails :
  kept_assumptions falling_table = [true; false; true; true; true; true; true; true; true]
  /\ success falling_table [3] 1 4 = true /\ success falling_table [3] 2 4 = false.
Proof. repeat split. Qed.

Definition unnamed_hp : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := 7; hp_floor := hp_floor sound; scene_hp := scene_hp sound; goal_track := goal_track sound;
  danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_hp_named_a_seat_has_no_hit_points :
  kept_assumptions unnamed_hp = [true; true; false; true; true; true; true; true; true]
  /\ seated unnamed_hp [(0, 2)] = true /\ max_hp unnamed_hp [(0, 2)] = None.
Proof. repeat split. Qed.

(** The base falls too, or the floor would never be reached: the base is
    no assumption, so this ruleset still breaks A4 alone. *)
Definition low_floor : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := 1;
  hp_ability := hp_ability sound; hp_floor := 0; scene_hp := scene_hp sound; goal_track := goal_track sound;
  danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_floor_stands_a_seat_sits_down_fallen :
  kept_assumptions low_floor = [true; true; true; false; true; true; true; true; true]
  /\ seated low_floor [(0, 1)] = true /\ max_hp low_floor [(0, 1)] = Some 0.
Proof. repeat split. Qed.

Definition healing_scene : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := Range (-2) 2; goal_track := goal_track sound;
  danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_scene_wounds_a_fallen_seat_stands :
  kept_assumptions healing_scene = [true; true; true; true; false; true; true; true; true]
  /\ holds (scene_hp healing_scene) 2 = true /\ affected 0 2 3 = 2.
Proof. repeat split. Qed.

Definition wide_deal : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := 2; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound; goal_track := goal_track sound;
  danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_deal_reaches_a_dealt_score_is_no_score :
  kept_assumptions wide_deal = [true; true; true; true; true; false; true; true; true]
  /\ deal_fit wide_deal [3; 3] = true /\ holds (score wide_deal) (kept wide_deal [3; 3]) = false.
Proof. repeat split. Qed.

Definition free_gain : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound;
  goal_track := goal_track sound; danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := Range 0 2; option_danger := option_danger sound |}.

Theorem without_gains_reach_a_success_moves_no_track :
  kept_assumptions free_gain = [true; true; true; true; true; true; false; true; true]
  /\ fair free_gain [Offer 0 1 0] [Rolled 0 0 true] = true
  /\ goal_rise [Offer 0 1 0] [Rolled 0 0 true]
     + danger_rise free_gain [Offer 0 1 0] [Rolled 0 0 true] = 0.
Proof. repeat split. Qed.

Definition free_danger : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound;
  goal_track := goal_track sound; danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := Range 0 2 |}.

Theorem without_dangers_reach_a_failure_moves_no_track :
  kept_assumptions free_danger = [true; true; true; true; true; true; true; false; true]
  /\ fair free_danger [Offer 1 0 0] [Rolled 0 0 false] = true
  /\ goal_rise [Offer 1 0 0] [Rolled 0 0 false]
     + danger_rise free_danger [Offer 1 0 0] [Rolled 0 0 false] = 0.
Proof. repeat split. Qed.

Definition idle_free : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound;
  goal_track := goal_track sound; danger_track := danger_track sound; idle_track := 0;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_tracks_reach_a_round_held_back_moves_no_track :
  kept_assumptions idle_free = [true; true; true; true; true; true; true; true; false]
  /\ fair idle_free [Offer 1 1 0] [HeldBack 0] = true
  /\ goal_rise [Offer 1 1 0] [HeldBack 0] + danger_rise idle_free [Offer 1 1 0] [HeldBack 0] = 0.
Proof. repeat split. Qed.

Definition goalless : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound;
  goal_track := 0; danger_track := danger_track sound; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_tracks_reach_a_campaign_opens_with_its_goal_met :
  kept_assumptions goalless = [true; true; true; true; true; true; true; true; false]
  /\ by_tracks goalless 0 0 = Some GoalMet.
Proof. split; reflexivity. Qed.

(** D1 needs [design_within]: a design outside [sound] that empties its goal
    track narrows it to [goalless], which breaks A9 above. *)
Theorem a_design_outside_may_break_an_assumption :
  exists d, design_within d sound = false /\ apply_design d sound = goalless.
Proof.
  exists (Design 0 (danger_track sound) (idle_track sound) (option_gain sound) (option_danger sound) (scene_hp sound)).
  split; reflexivity.
Qed.

Definition dangerless : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound;
  goal_track := goal_track sound; danger_track := 0; idle_track := idle_track sound;
  option_gain := option_gain sound; option_danger := option_danger sound |}.

Theorem without_tracks_reach_a_campaign_opens_with_its_goal_missed :
  kept_assumptions dangerless = [true; true; true; true; true; true; true; true; false]
  /\ by_tracks dangerless 0 0 = Some GoalMissed.
Proof. split; reflexivity. Qed.
