(** ExtrOcamlBasic maps bool, list, and prod to OCaml's own types with the same
    constructors. Disabling Extraction Optimize preserves explicit constructor
    branches so the extracted module compiles cleanly under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascKeeperStateMachine Require Import KeeperStateMachineLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_state_machine_laws.ml"
  all_phases
  phase_eqb
  is_terminal
  can_execute_turn
  plan_turn
  can_transition
  default_conditions
  derive_phase
  update_conditions
  entry_actions_for
  apply_event
  Advice.recommend.
