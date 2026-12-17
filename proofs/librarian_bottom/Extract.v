From Stdlib Require Import ExtrOcamlBasic.
From MascLibrarianBottom Require Import LibrarianBottomLaws.

(* The OCaml adapter checks signed counts before entry. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "librarian_bottom_laws.ml"
  judge silent learn known empty call_list find_fact select fits same_request
  missing_offer decision e4 fill to_votes.
