(** ExtrOcamlBasic maps bool, list, and pairs to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Coq Require Import ExtrOcamlBasic.
From MascPatchbayLoop Require Import PatchbayLoopLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "patchbay_loop_laws.ml"
  hears
  starts
  continues
  reached_from
  hold
  Recipients.allowed
  Recipients.targets.
