From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioReserve Require Import RadioReserveLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_reserve_laws.ml"
  supply_of room_for_words choose oldest still_free promised
  consult opening page_for submit attribute visibility.
