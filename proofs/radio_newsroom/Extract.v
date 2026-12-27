(** Pure decision extraction for the news desk of a radio station. A time is a
    nonnegative whole number, so [nat] extracts to OCaml [int]. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioNewsroom Require Import RadioNewsroomLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub =>
  "(fun a b -> if a <= b then 0 else a - b)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_newsroom_laws.ml" asks rest tells standing_of
  read_again kept looks readership may_check display_until.
