(** Pure decision extraction for the reports that a radio station reads by
    itself. Times are nonnegative milliseconds or seconds, so [nat] extracts
    to OCaml [int]. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioBulletins Require Import RadioBulletinsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_bulletins_laws.ml" fits asks_until asks takes_over served
  shares pause.
