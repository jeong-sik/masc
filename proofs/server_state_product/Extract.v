(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascServerStateProduct Require Import ServerStateProductLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "server_state_product_laws.ml"
  all_lifecycle_phases
  all_lifecycle_events
  all_readiness_phases
  all_readiness_events
  all_invariant_violations
  all_startup_phases
  lifecycle_apply_event
  lifecycle_apply_event_lossy
  readiness_apply_event
  readiness_apply_event_lossy
  initial_product_core
  check_product_violations
  product_invariants_ok
  core_step_is_ok
  validate_product_core
  step_lifecycle_core
  step_lazy_core
  step_readiness_core
  derive_startup_phase
  Inventory.outstanding Inventory.may_start Inventory.remove.
