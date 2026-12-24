From Stdlib Require Import ExtrOcamlBasic.
From MascLibrarianWidth Require Import LibrarianWidthLaws.

(* Only nonnegative counts cross this boundary. All differences in the
   extracted code are guarded by a strict comparison. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant Init.Nat.sub => "(-)".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant PeanoNat.Nat.div2 => "(fun n -> n / 2)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "librarian_width_laws.ml"
  empty wider passed_count refused committed next within checked_end checked_past.
