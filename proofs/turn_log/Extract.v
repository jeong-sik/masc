From Stdlib Require Import ExtrOcamlBasic.
From MascTurnLog Require Import TurnLogLaws.

(* Signed input checks belong to the wire and store adapters. *)
Extract Inductive Settlement.write => "result" [ "Ok" "Error" ].
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub =>
  "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Extract Inlined Constant List.filter => "Stdlib.List.filter".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_turn_log_laws.ml"
  replacement named_below split_at
  advance schedule empty_file
  count predecessor slices
  prepare_change sealed recovering rewrite_below
  admitted_offset close_at_exit close_at_boot
  Settlement.of_exception Settlement.ending Settlement.checkpoint
  preserve_system before_rejected.
