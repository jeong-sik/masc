(** Pure decision extraction for the voices of a radio station. Times are
    nonnegative seconds, so [nat] extracts to OCaml [int]. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioVoices Require Import RadioVoicesLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_voices_laws.ml" by_default next rest
  route numbered selected audible presenter.
