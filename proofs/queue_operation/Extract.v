From Stdlib Require Import ExtrOcamlBasic.
From MascQueueOperation Require Import QueueOperationLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_queue_operation_laws.ml" available keep accepts retired PausedAck.reconcile
  Snapshot.retained Snapshot.exact.
