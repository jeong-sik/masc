(** ExtrOcamlBasic maps bool, list, option, prod, and unit to OCaml's own types
    with the same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles cleanly under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

(** Allocation takes nonnegative machine integers. The checked range
    bounds the successor, subtraction and all offsets before use. *)
From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascTaskLifecycle Require Import TaskLifecycleLaws.

(* Parenthesize the standard natural subtraction realizer when inlined. *)
Extract Inlined Constant Init.Nat.sub => "(fun n m -> Stdlib.max 0 (n-m))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "workspace_task_lifecycle_laws.ml"
  locate replace_if_selected allocation_start creation_available can_stage_verdict
  claim_decision_for_status
  resolve_claim
  decide_operator_cancel
  decide
  decide_verdict
  is_active_for
  holds_active
  focus_after_rejection
  Reading.next Reading.version_stands
  VerdictDelivery.inspect VerdictDelivery.matches_done
  VerdictConfirmation.settle
  Rejection.active Rejection.finish Rejection.recheck Rejection.retired_by.
