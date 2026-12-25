(** Pure decision extraction for what a radio station remembers between its
    questions to music services. Instants and lengths are nonnegative integers,
    so [nat] extracts to OCaml [int]. Questions and tokens are OCaml [string]s,
    and an answer and a login are whatever the station keeps. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioAsks Require Import RadioAsksLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant Init.Nat.sub =>
  "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_asks_laws.ml"
  recalled with_answer next used_for without_token.
