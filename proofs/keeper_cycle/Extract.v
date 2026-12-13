From Coq Require Import ExtrOcamlBasic.
From MascKeeperCycle Require Import KeeperCycleLaws.

Extract Inlined Constant List.rev_append => "Stdlib.List.rev_append".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_cycle_laws.ml"
  separate decide.
