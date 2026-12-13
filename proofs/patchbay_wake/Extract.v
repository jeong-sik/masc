(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Coq Require Import ExtrOcamlBasic.
From MascPatchbayWake Require Import PatchbayWakeLaws.

Extract Inlined Constant List.rev_append => "Stdlib.List.rev_append".
Extract Inlined Constant List.app => "Stdlib.List.append".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "patchbay_wake_laws.ml"
  all_wake_modes
  all_target_kinds
  all_holds
  all_decisions
  all_hold_updates
  all_content_seen
  all_progress_steps
  decide
  hold_update_of
  pending_after
  progress_of
  Selection.order Selection.combine
  Delivery.cue Delivery.bound Delivery.plan Delivery.replay
  Occurrence.accepts
  Cue.intake Cue.current Cue.marked Cue.notice Cue.arrival
  Issuance.original
  History.original History.queued.
