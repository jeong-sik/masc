From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascRowFacts Require Import RowFactsLaws.

(* The input is an existing OCaml list and a nonnegative window size.
   Their difference fits in a machine integer. Use tail-recursive library
   primitives for the two traversals even on large windows. *)
Extract Inlined Constant List.length => "List.length".
Extract Inlined Constant List.app => "( @ )".
Extract Inlined Constant Init.Nat.sub => "(fun n m -> Stdlib.max 0 (n-m))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "fact_cell_laws.ml"
  settle_slot display_next cache_allowed window_step selected_step decision_visible
  one_line segment_after may_follow.
