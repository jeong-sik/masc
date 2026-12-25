(** Pure decision extraction for the programmes that a radio station listens to.
    Instants are nonnegative integers, so [nat] extracts to OCaml [int]. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioHeard Require Import RadioHeardLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant Init.Nat.add => "(+)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_heard_laws.ml"
  may_start answered settled live_call tidied decided offered.
