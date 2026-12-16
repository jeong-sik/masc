From Coq Require Import ExtrOcamlBasic.
From MascWriterBudget Require Import WriterBudgetLaws.

(* Counts and offsets have been validated before arithmetic. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant Init.Nat.sub => "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant List.map => "Stdlib.List.map".
Extract Inlined Constant List.filter => "Stdlib.List.filter".
Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Extract Inlined Constant List.length => "Stdlib.List.length".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Extract Inlined Constant Init.Nat.add => "(+)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_memory_budget_laws.ml"
  hard_limit classify
  Routing.select
  Publication.finish Publication.publish
  Notices.remember Notices.deliver
  Binding.pick Binding.stable
  Revision.plan
  Retirement.capture Retirement.notice Retirement.edit
  Payload.join Payload.bytes Payload.retained
  Crossing.confirm
  Replacement.step Replacement.classify Replacement.publication.
