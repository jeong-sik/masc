From Stdlib Require Import ExtrOcamlBasic.
From MascKeeperCycle Require Import KeeperCycleLaws.

Extract Inlined Constant List.rev_append => "Stdlib.List.rev_append".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_cycle_laws.ml"
  separate decide
  Cadence.served Cadence.settle Cadence.next_cycle Cadence.retry_at_boundary
  Cadence.stage Cadence.advance
  Receipt.summarize Receipt.settled Receipt.complete
  Checkpoint.may_ack Checkpoint.decide
  Exit.batch Exit.records Exit.continuation Exit.finish.
