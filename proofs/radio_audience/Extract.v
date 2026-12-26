(** Pure decision extraction for the listeners of a radio station. Instants and
    lengths are nonnegative integers, so [nat] extracts to OCaml [int]. The key
    of a receiver is an OCaml [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioAudience Require Import RadioAudienceLaws.

Extract Inductive sum => "result" [ "Ok" "Error" ].
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.mul => "( * )".
Extract Inlined Constant Init.Nat.sub =>
  "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_audience_laws.ml"
  still_here takes counted within lowest highest added counts_from due
  report includes first_hour complete page.
