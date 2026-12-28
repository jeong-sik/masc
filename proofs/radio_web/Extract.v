(** Pure decision extraction for the door of a radio station's pages. A moment
    and a length are nonnegative whole numbers, so [nat] extracts to OCaml
    [int]. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioWeb Require Import RadioWebLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub =>
  "(fun a b -> if a <= b then 0 else a - b)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_web_laws.ml" at_the_door to_change trusts_address asks_again subscribe waits
  part piece_end discover link_order wished is_for_now may_read next_script
  picture_age.
