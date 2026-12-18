(** ExtrOcamlBasic maps bool and list to OCaml's own types with the same
    constructors. Disabling Extraction Optimize preserves explicit constructor
    branches so the extracted module compiles without fragile-match warnings
    under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascTurnPhase Require Import TurnPhaseLaws.

Unset Extraction Optimize.
Extraction Language OCaml.
Set Extraction Output Directory ".".

(* Extract ONLY the live pure functions consumed by
   [Keeper_registry_types_turn_phase] and [Keeper_registry_types_decision] so
   the committed module carries zero dead bindings. *)
Extraction "keeper_turn_phase_laws.ml"
  all_turn_phases
  is_turn_idle
  is_turn_active
  is_turn_terminal
  resolve_turn_phase_transition
  all_decision_stages
  is_decision_idle
  is_decision_active
  is_decision_terminal
  decision_active_to_stage.
