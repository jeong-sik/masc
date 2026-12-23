(** ExtrOcamlBasic maps bool, list, option, and prod to OCaml's own types with
    the same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascToolDispatch Require Import ToolDispatchLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "tool_dispatch_laws.ml"
  all_dispatch_outcomes
  outcome_of_option
  all_tool_surfaces
  observer_for_surface
  sample_pre_hook_decisions
  all_response_stop_classes
  tool_execution_admitted
  keeps_tool_row
  rows_after
  rows_owed
  select_handler
  run_pre_hook_chain
  execute_selected
  execute_dispatch_core.
