(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascGoalPhase Require Import GoalPhaseLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "goal_phase_laws.ml"
  all_phases
  Kind.all
  all_actions
  Public_action.all
  Public_action.to_action
  kind_of_phase
  restore
  resume_phase
  admits_self_directed_progress
  accepts_task
  criterion_changed
  decide_transition
  moves_goal
  offers_public_action.
