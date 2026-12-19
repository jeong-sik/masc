(** Scores, modifiers, dice and hit points are small whole numbers, so [Z]
    and [nat] become [int]. The proofs stay out of the extracted module;
    the rulesets that break one assumption each go in, so the comparison
    test can hand them to the package's reader. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt ExtrOcamlZInt.
From MascTrpgRules Require Import TrpgRulesLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "trpg_rules_laws.ml" modifier seated max_hp check dice_fit kept affected
  goal_rise danger_rise wounds standing_after finder fair decided
  design_within apply_design kept_assumptions sound short_table falling_table unnamed_hp low_floor healing_scene wide_deal
  free_gain free_danger idle_free goalless dangerless.
