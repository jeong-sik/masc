(** Durations are nonnegative seconds, so [nat] becomes [int]. The proof-only
    enumeration stays out of the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioClock Require Import RadioClockLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_clock_laws.ml" clock timed_slot all_reasons explanations material_mismatch.
