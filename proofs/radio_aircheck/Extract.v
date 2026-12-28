From Stdlib Require Import ExtrOcamlBasic.
From MascRadioAircheck Require Import RadioAircheckLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub => "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_aircheck_laws.ml"
  window in_full complete own_voice interval inside retained linked feedback
  read_report offer_report edit_note
  blank advance finish_at music_during restart_at_cut continuous presenter_start
  cover_page came_back sounded set_aside replayable introduces
  episode release_sound.
