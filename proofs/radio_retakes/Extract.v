From Stdlib Require Import ExtrOcamlBasic.
From MascRadioRetakes Require Import RadioRetakesLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant Init.Nat.mul => "( * )".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_retakes_laws.ml" reset due may_finish failures pause
  by_deadline room_to_speak capacity_for displaces reserve_guest place
  announce note_return release_action_for check_booking check_requests
  song_fits register_question with_selection.
