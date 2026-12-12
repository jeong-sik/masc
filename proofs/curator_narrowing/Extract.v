From Coq Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascCuratorNarrowing Require Import CuratorNarrowingLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "workspace_memory_narrowing_laws.ml"
  combine_wake free_for_walk all_refused refusal_marks decide_unanswered remember_size.
