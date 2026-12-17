From Stdlib Require Import ExtrOcamlBasic.
From MascMemorySupport Require Import MemorySupportLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant List.fold_left => "(fun f keys seed -> Stdlib.List.fold_left f seed keys)".
Extract Inlined Constant List.forallb => "Stdlib.List.for_all".
Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "memory_support_laws.ml"
  certify
  Notification.receive
  Opening.candidate
  Frontier.external_root
  Seen.accepts Seen.touch Seen.rewind
  Witness.restore
  Missing.collect.
