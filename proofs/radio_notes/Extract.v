From Stdlib Require Import ExtrOcamlBasic.
From MascRadioNotes Require Import RadioNotesLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_notes_laws.ml" state_of include_artist may_quote
  due progress settle together.
