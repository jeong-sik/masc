From Stdlib Require Import ExtrOcamlBasic.
From MascTurnReader Require Import TurnReaderLaws.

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
Extract Inlined Constant List.map => "Stdlib.List.map".
Extract Inlined Constant List.app => "Stdlib.List.append".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "librarian_reader_laws.ml"
  root_from sweep_row retry_from_start
  take_lock allow_sweep
  consistent needs_row usable resume advance
  passed split earlier replay_boundary cut attribute
  check_cursor
  same_partition
  legacy_turn
  Collector.start.
