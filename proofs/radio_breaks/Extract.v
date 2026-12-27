(** All the inputs are in one nonnegative time unit. *)
From Stdlib Require Import ExtrOcamlBasic.
From MascRadioBreaks Require Import RadioBreaksLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant Init.Nat.sub => "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_breaks_laws.ml"
  signed_off sending holds_turn decide solo while_playing offer_relief.
