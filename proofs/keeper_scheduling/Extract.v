From Stdlib Require Import ExtrOcamlBasic.
From MascKeeperScheduling Require Import KeeperSchedulingLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_scheduling_laws.ml"
  all_slot_lines
  all_contended_slots
  pick_slot_line
  all_slot_selections_unit
  select_slot_winner
  line_of_selection
  Permit.during
  Permit.access
  all_carrier_forms
  all_initial_carrier_actions
  decide_initial_carrier_action
  all_carrier_switch_decisions
  decide_carrier_switch
  Decision_line.whose
  Turn_rows.scope_of
  Turn_rows.merge
  Turn_rows.conversation.
