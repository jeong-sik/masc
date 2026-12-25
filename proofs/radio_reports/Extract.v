(** Pure decision extraction for the public reports that a radio station reads
    out. Instants, places and temperatures are nonnegative integers, so [nat]
    extracts to OCaml [int]. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioReports Require Import RadioReportsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.add => "(+)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_reports_laws.ml"
  holds just_sent known one_of_each elsewhere local_order extremes.
