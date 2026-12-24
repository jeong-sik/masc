(** Which rulesets a scene can be told in.

    A model writes each scene, and the table refuses one that its ruleset
    cannot play. If every scene of a ruleset had a flaw, each story would be
    refused, and the operator would be asked how to go on until they end the
    campaign. So the package takes only a ruleset in which some scene has none.

    lib/trpg_table/trpg_ruleset.ml asks [can_be_told] how many abilities it
    takes. lib/trpg_table/trpg_state.ml, [scene_flaw], hands [flaw_of] its
    facts: where the ruleset lists the ability of a choice, whether the
    difficulty lies in the ruleset's range, and [fair] for what the choice wins
    and costs. *)

From Stdlib Require Import Arith Bool BinInt List Lia.
From MascTrpgRules Require TrpgRulesLaws.
From MascTrpgScenes Require TrpgSceneLaws.
Import ListNotations.
Module R := TrpgRulesLaws.
Module S := TrpgSceneLaws.

(** A choice by what the table compares. An ability and an item are numbers
    here. *)
Record choice := Choice { ability : nat; difficulty : Z; stakes : R.offer; item : option nat }.

(** lib/trpg_table/trpg_ruleset.ml, [place]. *)
Definition place (rs : R.ruleset) (one : choice) : option nat :=
  if ability one <? length (R.abilities rs) then Some (ability one) else None.

Definition same_item (one another : option nat) : bool :=
  match one, another with
  | Some a, Some b => a =? b
  | None, None => true
  | Some _, None => false
  | None, Some _ => false
  end.

Definition alike (one another : choice) : bool :=
  (ability one =? ability another) && (difficulty one =? difficulty another)%Z
  && (R.offer_gain (stakes one) =? R.offer_gain (stakes another))%Z
  && (R.offer_hp (stakes one) =? R.offer_hp (stakes another))%Z
  && (R.offer_danger (stakes one) =? R.offer_danger (stakes another))%Z
  && same_item (item one) (item another).

(** [checks]: how hard a check may be. [least] and [most]: how many choices
    the package's schema of a scene asks for. *)
Definition flaw (rs : R.ruleset) (checks : R.range) (least most : nat) (offered : list choice)
    : option (S.scene_flaw choice) :=
  S.flaw_of (place rs) (fun one => R.holds checks (difficulty one)) (fun one => R.fair rs [stakes one] [])
    alike least most offered.

(** The ranges that a choice's numbers lie in. *)
Definition upright (rs : R.ruleset) (checks : R.range) : bool :=
  R.upright checks && R.upright (R.option_gain rs) && R.upright (R.option_danger rs) && R.upright (R.scene_hp rs).

Lemma low_holds : forall r, R.upright r = true -> R.holds r (R.low r) = true.
Proof.
  intros r U. unfold R.upright in U. apply Z.leb_le in U. apply R.holds_bounds. lia.
Qed.

(** What a scene without a flaw costs, the ruleset allows. *)
Lemma a_scene_costs_what_is_allowed : forall rs checks least most offered,
  flaw rs checks least most offered = None ->
  Forall (fun one => R.holds (R.scene_hp rs) (R.offer_hp one) = true) (map stakes offered).
Proof.
  intros rs checks least most offered F. apply Forall_forall. intros o I.
  apply in_map_iff in I. destruct I as [one [E I]]. subst o.
  destruct (S.every_choice_can_be_rolled _ _ _ _ _ _ _ F) as [_ All]. destruct (All one I) as [_ [_ Fits]].
  unfold R.fair in Fits. cbn [forallb] in Fits. rewrite !andb_true_r in Fits. apply andb_true_iff in Fits. exact (proj2 Fits).
Qed.

(** The package takes a ruleset exactly when some scene of it has no flaw: a
    scene needs two abilities that differ, and with two there is always one.
    The package's schema asks for 2 to 4 choices, and [range_of] refuses a
    range whose low end is above its high end. *)
Theorem a_scene_can_be_told_with_two_abilities : forall rs checks least most,
  upright rs checks = true -> least <= 2 <= most ->
  (exists offered, flaw rs checks least most offered = None) <-> S.can_be_told (length (R.abilities rs)) = true.
Proof.
  intros rs checks least most U [L M]. unfold S.can_be_told. rewrite Nat.leb_le. split.
  - intros [offered F]. unfold flaw in F.
    destruct (S.a_scene_offers_different_choices _ _ _ _ _ _ _ F) as [[one [another [I [J D]]]] _].
    destruct (S.every_choice_can_be_rolled _ _ _ _ _ _ _ F) as [_ All].
    destruct (All one I) as [[a A] _]. destruct (All another J) as [[b B] _].
    destruct (Nat.le_gt_cases 2 (length (R.abilities rs))) as [E | E]; [exact E |]. exfalso. apply D.
    unfold place in *. destruct (Nat.ltb_spec (ability one) (length (R.abilities rs))); [| discriminate A].
    destruct (Nat.ltb_spec (ability another) (length (R.abilities rs))); [| discriminate B]. f_equal. lia.
  - intros Two. unfold upright in U. repeat (apply andb_true_iff in U; destruct U as [U ?Range]).
    set (offers := fun n => Choice n (R.low checks)
      (R.Offer (R.low (R.option_gain rs)) (R.low (R.option_danger rs)) (R.low (R.scene_hp rs))) None).
    exists [offers 0; offers 1].
    assert (Fits : forall n, n < 2 -> S.choice_flaw (place rs) (fun one => R.holds checks (difficulty one))
      (fun one => R.fair rs [stakes one] []) (offers n) = None).
    { intros n N. unfold S.choice_flaw, place, R.fair. cbn [ability difficulty stakes offers].
      replace (n <? length (R.abilities rs)) with true by (symmetry; apply Nat.ltb_lt; lia).
      cbn [forallb R.offer_gain R.offer_danger R.offer_hp]. rewrite !low_holds by assumption. reflexivity. }
    unfold flaw, S.flaw_of. cbn [length].
    replace (least <=? 2) with true by (symmetry; apply Nat.leb_le; exact L).
    replace (2 <=? most) with true by (symmetry; apply Nat.leb_le; exact M).
    cbn [andb S.first_flaw]. rewrite (Fits 0), (Fits 1) by lia.
    assert (Other : S.other_ability (place rs) (offers 0) (offers 1) = true).
    { unfold S.other_ability, place. cbn [ability offers].
      replace (0 <? length (R.abilities rs)) with true by (symmetry; apply Nat.ltb_lt; lia).
      replace (1 <? length (R.abilities rs)) with true by (symmetry; apply Nat.ltb_lt; lia). reflexivity. }
    unfold S.two_abilities. cbn [existsb]. rewrite Other. reflexivity.
Qed.

(** A scenario designer narrows the numbers of a ruleset and none of its
    abilities, so a campaign that opens from a proposal can be told too. *)
Theorem a_designed_campaign_can_be_told : forall d rs checks least most,
  S.can_be_told (length (R.abilities rs)) = true -> R.design_within d rs = true -> R.upright checks = true ->
  least <= 2 <= most ->
  exists offered, flaw (R.apply_design d rs) checks least most offered = None.
Proof.
  intros d rs checks least most Two W C B. apply a_scene_can_be_told_with_two_abilities; [| exact B | exact Two].
  unfold upright. cbn [R.apply_design R.option_gain R.option_danger R.scene_hp]. rewrite C.
  unfold R.design_within in W. repeat (apply andb_true_iff in W; destruct W as [W ?Range]).
  repeat match goal with H : R.upright _ = true |- _ => rewrite H; clear H end. reflexivity.
Qed.

(** The nine assumptions of a ruleset say nothing about this: [R.sound] keeps
    them all and names one ability. *)
Example no_scene_can_be_told_with_one_ability :
  R.kept_assumptions R.sound = [true; true; true; true; true; true; true; true; true] /\
  forall offered, flaw R.sound (R.Range 5 30) 2 4 offered <> None.
Proof.
  split; [reflexivity |]. intros offered F.
  assert (Two : S.can_be_told (length (R.abilities R.sound)) = true).
  { apply (a_scene_can_be_told_with_two_abilities R.sound (R.Range 5 30) 2 4); [reflexivity | lia |].
    exists offered. exact F. }
  discriminate Two.
Qed.
