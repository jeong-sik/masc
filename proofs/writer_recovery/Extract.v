From Stdlib Require Import ExtrOcamlBasic.
From MascWriterRecovery Require Import WriterRecoveryLaws.

(* Counts and offsets have been validated before arithmetic. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant Init.Nat.sub => "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "librarian_recovery_laws.ml"
  matches recover
  Tail.accepts
  Receipt.check Receipt.baseline
  Row.check Row.position
  Snapshot.read Snapshot.confirm
  Opening.permitted Opening.boot Opening.adopt Opening.inspect
  Sampling.miss Sampling.poll
  Clock.boot Clock.check
  Inheritance.expected Inheritance.accepts Inheritance.check.
