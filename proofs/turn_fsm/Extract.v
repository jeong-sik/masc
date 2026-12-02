(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Coq Require Import ExtrOcamlBasic.
From MascTurnFsm Require Import TurnFsmLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "turn_fsm_laws.ml"
  all_transition_actions
  is_idle
  is_active
  is_terminal
  classify_transition.
