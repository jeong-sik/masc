From Stdlib Require Import ExtrOcamlBasic.
From MascToolRank Require Import ToolRankLaws.

(* The caller supplies nonnegative counts. [fits_machine] bounds the
   arithmetic, and both divisions and the remainder use divisor 100. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub => "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant Init.Nat.mul => "( * )".
Extract Inlined Constant Init.Nat.div => "(/)".
Extract Inlined Constant Init.Nat.modulo => "(mod)".
Extract Inlined Constant Init.Nat.ltb => "(<)".
(* Keep the bounded bias internal to the three proved callers. *)
Extraction Inline position.
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "tool_rank_laws.ml" rank nearest_rank linear_rank route.
