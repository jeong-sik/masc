(** Scores, modifiers, dice and hit points are small whole numbers, so [Z]
    and [nat] become [int]. The proofs stay out of the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt ExtrOcamlZInt.
From MascTrpgRules Require Import TrpgRulesLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "trpg_rules_laws.ml" modifier seated max_hp check dice_fit kept
  goal_rise danger_rise wounds after finder fair decided
  design_within apply_design kept_assumptions.
