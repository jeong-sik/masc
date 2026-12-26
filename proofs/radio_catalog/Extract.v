(** Pure decision extraction for a radio station's song catalog.
    Seconds, years and counts are nonnegative integers, so [nat] extracts to
    OCaml [int]. Ids and texts are an OCaml [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioCatalog Require Import RadioCatalogLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.mul => "( * )".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_catalog_laws.ml"
  updated others automatic settled ask_again looked_for rank_of before
  nearness_of ranked shown examined shortlisted reserve_source may_announce seed_reference seed_source.
