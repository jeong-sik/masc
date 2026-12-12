(** ExtrOcamlBasic maps bool, list, option, prod, and unit to OCaml's own types
    with the same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles cleanly under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Coq Require Import ExtrOcamlBasic.
From MascTaskLifecycle Require Import TaskLifecycleLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "workspace_task_lifecycle_laws.ml"
  locate replace_if_selected
  claim_decision_for_status
  resolve_claim
  decide_operator_cancel
  decide
  decide_verdict
  is_active_for
  holds_active
  focus_after_rejection.
