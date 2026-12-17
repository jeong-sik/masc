From Stdlib Require Import ExtrOcamlBasic.
From MascMemoryBalance Require Import MemoryBalanceLaws.

(* OCaml validates nonnegative inputs. Arithmetic is bounded before extraction. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant Init.Nat.sub => "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Extract Inlined Constant List.length => "Stdlib.List.length".
Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Extract Inlined Constant List.forallb => "Stdlib.List.for_all".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "memory_balance_laws.ml"
  reconstruct
  Window.end_total
  World.contribution
  Hour.follows Hour.attach Hour.choose
  Projection.after_count Projection.successor
  Pending.confirm
  Stock.update Stock.counts Stock.reverse
  Series.start Series.push Series.finish
  Direct.consistent
  Support.justified
  Detail.possible Detail.appended.
