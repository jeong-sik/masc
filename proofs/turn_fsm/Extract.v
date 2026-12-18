(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascTurnFsm Require Import TurnFsmLaws.

(* A turn starts with zero calls. Its count is bounded by the calls in
   one turn and must stay representable as an OCaml int. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inductive sum => "result" [ "Ok" "Error" ].
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "turn_fsm_laws.ml"
  all_transition_actions
  is_idle
  is_active
  is_terminal
  classify_transition
  ToolBus.correlate
  ToolBus.advance
  ToolBus.waiting
  ToolBus.complete
  Finish.advance
  Finish.settle
  Finish.succeeded
  Finish.may_retire
  Lane.observe
  Lane.facts.
