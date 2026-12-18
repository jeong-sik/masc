(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascPatchbayHeardAt Require Import PatchbayHeardAtLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "patchbay_heard_at_laws.ml"
  all_source_kinds
  all_fact_classes
  all_heard_shapes
  heard_decide
  Roster.lookup
  Roster.groups.
