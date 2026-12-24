From Stdlib Require Import ExtrOcamlBasic.
From MascTailWindow Require Import TailWindowLaws.

(* Message numbers and byte counts are integers at or above zero, and [step]
   keeps every divisor above it. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero after n -> if n = 0 then zero () else after (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.mul => "( * )".
Extract Inlined Constant Init.Nat.div => "(/)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant Init.Nat.pred => "(fun n -> Stdlib.Int.max 0 (n - 1))".
Extract Inlined Constant List.fold_left =>
  "(fun f list start -> Stdlib.List.fold_left f start list)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "tail_window_laws.ml" cut reach_back.
