From Stdlib Require Import ExtrOcamlBasic List.
From MascMemoryReplacement Require Import MemoryReplacementLaws.

Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_memory_replacement_laws.ml" advance.
