From Stdlib Require Import ExtrOcamlBasic.
From MascRadioArticles Require Import RadioArticlesLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant Init.Nat.sub =>
  "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_articles_laws.ml" prefer quote include_section picture.
