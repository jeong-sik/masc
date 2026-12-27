From Stdlib Require Import ExtrOcamlBasic.
From MascRadioReel Require Import RadioReelLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_reel_laws.ml"
  accepts evergreen permitted covers due playable
  in_month fits_day inside_rest stronger scheduled current page
  empty_supply include_kind ready.
