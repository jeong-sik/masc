(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascReceiptWaitState Require Import ReceiptWaitStateLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_receipt_wait_state_laws.ml"
  all_tasks
  all_events
  derive_awaiting
  derive_task
  visible_to
  may_retire
  first_conflict
  register_once
  resolve_matching
  Admission.claimable
  Admission.retain
  Admission.observe
  Admission.place
  Admission.move
  Admission.witness
  Restart.verdict_of
  Approvals.answer
  Place.resume
  step.
