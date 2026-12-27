From Stdlib Require Import ExtrOcamlBasic.
From MascRadioAircheck Require Import RadioAircheckLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_aircheck_laws.ml"
  window complete own_voice interval inside retained linked feedback
  read_report offer_report edit_note.
