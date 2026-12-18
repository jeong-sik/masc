(** The numbers of a TRPG ruleset as addons/trpg-table/rules.py plays them,
    and the laws a ruleset keeps when the worker's reader accepts it
    (RFC: a TRPG campaign picks a ruleset and the game master draws each
    scene, section 4).

    The model keeps only what the laws read. Names, labels and sentences
    stay in the package; an ability is a number here, its place in the
    ruleset's list. scripts/ci/tests/test_rocq_trpg_rules.py runs the
    extracted functions beside rules.py over every ruleset the package
    ships and compares them line by line. *)

From Stdlib Require Import BinInt Znat Lia List Bool.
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
  scene_hp : range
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

(** rules.Character.affected: hit points after a scene, kept between 0 and
    the most the seat has. *)
Definition affected (hp delta most : Z) : Z := Z.max 0 (Z.min most (hp + delta)).

Fixpoint after (hp most : Z) (deltas : list Z) : Z :=
  match deltas with
  | [] => hp
  | delta :: rest => after (affected hp delta most) most rest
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

(** A1 to A6 in order: true where the ruleset keeps the assumption. *)
Definition kept_assumptions (rs : ruleset) : list bool :=
  [covers rs; steady rs; hp_named rs; floor_stands rs; scene_wounds rs; deal_reaches rs].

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

(** L4, one scene: hit points stay between 0 and the most, never rise,
    and a seat that is down stays down. *)
Theorem a_scene_never_heals : forall rs hp delta most,
  scene_wounds rs = true -> holds (scene_hp rs) delta = true -> 0 <= hp <= most ->
  0 <= affected hp delta most <= hp /\ (hp = 0 -> affected hp delta most = 0).
Proof.
  intros rs hp delta most Hw Hd Hh.
  unfold scene_wounds in Hw. apply Z.leb_le in Hw. apply holds_bounds in Hd.
  unfold affected. lia.
Qed.

(** L4, any number of scenes. *)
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

(** * Each assumption is needed

    Each ruleset below breaks one assumption and keeps the other five, and
    the law that rests on it fails there. The comparison test reads these
    rulesets from the extraction and checks that rulesets.py refuses each. *)

Definition sound : ruleset := {|
  abilities := [0]; score := Range 1 3;
  deal_count := 1; deal_sides := 3; dropped := 0;
  modifiers := [-1; 0; 1];
  dice_count := 1; dice_sides := 4;
  hp_base := 2; hp_ability := 0; hp_floor := 1;
  scene_hp := Range (-2) 0 |}.

Theorem sound_keeps_every_assumption : kept_assumptions sound = [true; true; true; true; true; true].
Proof. reflexivity. Qed.

Definition short_table : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := [-1; 0];
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound |}.

Theorem without_covers_a_score_has_no_modifier :
  kept_assumptions short_table = [false; true; true; true; true; true]
  /\ holds (score short_table) 3 = true /\ modifier short_table 3 = None.
Proof. repeat split. Qed.

Definition falling_table : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := [1; 0; 1];
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound |}.

Theorem without_steady_a_higher_score_fails :
  kept_assumptions falling_table = [true; false; true; true; true; true]
  /\ success falling_table [3] 1 4 = true /\ success falling_table [3] 2 4 = false.
Proof. repeat split. Qed.

Definition unnamed_hp : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := 7; hp_floor := hp_floor sound; scene_hp := scene_hp sound |}.

Theorem without_hp_named_a_seat_has_no_hit_points :
  kept_assumptions unnamed_hp = [true; true; false; true; true; true]
  /\ seated unnamed_hp [(0, 2)] = true /\ max_hp unnamed_hp [(0, 2)] = None.
Proof. repeat split. Qed.

(** The base falls too, or the floor would never be reached: the base is
    no assumption, so this ruleset still breaks A4 alone. *)
Definition low_floor : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := 1;
  hp_ability := hp_ability sound; hp_floor := 0; scene_hp := scene_hp sound |}.

Theorem without_floor_stands_a_seat_sits_down_fallen :
  kept_assumptions low_floor = [true; true; true; false; true; true]
  /\ seated low_floor [(0, 1)] = true /\ max_hp low_floor [(0, 1)] = Some 0.
Proof. repeat split. Qed.

Definition healing_scene : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := deal_count sound; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := Range (-2) 2 |}.

Theorem without_scene_wounds_a_fallen_seat_stands :
  kept_assumptions healing_scene = [true; true; true; true; false; true]
  /\ holds (scene_hp healing_scene) 2 = true /\ affected 0 2 3 = 2.
Proof. repeat split. Qed.

Definition wide_deal : ruleset := {| abilities := abilities sound; score := score sound;
  deal_count := 2; deal_sides := deal_sides sound; dropped := dropped sound;
  modifiers := modifiers sound;
  dice_count := dice_count sound; dice_sides := dice_sides sound; hp_base := hp_base sound;
  hp_ability := hp_ability sound; hp_floor := hp_floor sound; scene_hp := scene_hp sound |}.

Theorem without_deal_reaches_a_dealt_score_is_no_score :
  kept_assumptions wide_deal = [true; true; true; true; true; false]
  /\ deal_fit wide_deal [3; 3] = true /\ holds (score wide_deal) (kept wide_deal [3; 3]) = false.
Proof. repeat split. Qed.
