(** Pure decision extraction for the recordings that a radio station made for
    itself. Times are nonnegative nanoseconds, so [nat] extracts to OCaml
    [int]. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioThemes Require Import RadioThemesLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.mul => "( * )".
Extract Inlined Constant Init.Nat.sub =>
  "(fun a b -> if a <= b then 0 else a - b)".
Extract Inlined Constant PeanoNat.Nat.div =>
  "(fun a b -> if b = 0 then 0 else a / b)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_themes_laws.ml" leaves announces next_in_turn.
