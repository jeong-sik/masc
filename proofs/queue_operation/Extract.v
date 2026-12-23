From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascQueueOperation Require Import QueueOperationLaws.

(* A queue in memory has a representable list length. The count starts
   at that length and changes by exactly one per insertion or removal.
   Use native tail-recursive traversals, including when the back rotates. *)
Extract Inlined Constant List.find => "Stdlib.List.find_opt".
Extract Inlined Constant List.length => "Stdlib.List.length".
Extract Inlined Constant List.rev_append => "Stdlib.List.rev_append".
Extract Inlined Constant List.app => "Stdlib.List.append".
(* Keep saturating predecessor specialized to machine integers. *)
Extract Inlined Constant Init.Nat.pred =>
  "(fun n -> if n = 0 then 0 else n - 1)".
Extraction Inline Fifo.normalize.
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_queue_operation_laws.ml" available keep accepts retired PausedAck.reconcile
  Snapshot.retained Snapshot.exact
  Fifo.of_list Fifo.view Fifo.enqueue Fifo.peek Fifo.find_first Fifo.dequeue.
