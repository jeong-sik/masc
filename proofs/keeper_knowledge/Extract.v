From Stdlib Require Import ExtrOcamlBasic.
From MascKeeperKnowledge Require Import KeeperKnowledgeLaws.

(* A caller must pass nonnegative integers; nothing here checks it. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant Init.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub => "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant List.length => "Stdlib.List.length".
Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Extract Inlined Constant List.forallb => "Stdlib.List.for_all".
Extract Inlined Constant List.filter => "Stdlib.List.filter".
Extract Inlined Constant List.map => "Stdlib.List.map".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_knowledge_laws.ml" commit_answer recall valid in_effect.
