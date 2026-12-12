From Coq Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascRowFacts Require Import RowFactsLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "fact_cell_laws.ml"
  settle_slot display_next cache_allowed.
