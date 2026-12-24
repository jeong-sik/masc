(** ExtrOcamlBasic maps bool, list, and pairs to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascPatchbayLoop Require Import PatchbayLoopLaws.

(* Group counts are nonnegative OCaml integers bounded by the
   number of members. Malformed negative requests take no seats. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant List.length => "Stdlib.List.length".
Extract Inlined Constant Init.Nat.sub => "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "patchbay_loop_laws.ml"
  hears
  starts
  continues
  reached_from
  hold
  Recipients.admission Recipients.admitted Recipients.awaits
  Recipients.targets Recipients.assign Recipients.allocate
  Tick.opens_on_a_persons_runtime Tick.writer_of Tick.of_schedule
  Source.combine Source.after
  Recipients.enough Cable.hearing Cable.route Cable.restrict
  Cable.both Cable.invert Cable.direct
  Roles.hidden Roles.reserve Roles.possible Roles.idle
  Roles.capacity Roles.all_idle Roles.end_asks Roles.owner Roles.viable
  Declaration.classify Declaration.absent
  Joint.empty Joint.require Joint.fits Joint.deficit
  Joint.permits Joint.essential Joint.coherent.
