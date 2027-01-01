From Stdlib Require Import ExtrOcamlBasic.
From MascRuntimeContext Require Import RuntimeContextLaws.

(* Counts are integers. The extracted decisions use comparison and min. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant option_map => "Stdlib.Option.map".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "runtime_context_laws.ml" declared effective requested tighter admits_spare
  combine_compaction refresh_required.
