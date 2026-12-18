From Stdlib Require Import ExtrOcamlBasic.
From MascWriterRegistry Require Import WriterRegistryLaws.

(* Counts and offsets have been validated before arithmetic. *)
Extract Inductive sum => "Either.t" [ "Either.Left" "Either.Right" ].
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
Extraction "librarian_registry_laws.ml"
  route start detach removal
  first_answer
  explain
  recovery_stop recovered_line
  Owner.route Owner.eligible Owner.cleanup.
