(** The signal bridge calls [knocked]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascSignalKnocks Require Import SignalKnockLaws.

(* Times are nanoseconds, and the standard subtraction needs its parentheses
   when it is inlined. *)
Extract Inlined Constant Init.Nat.sub => "(fun n m -> Stdlib.max 0 (n-m))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "signal_knock_laws.ml" knocked.
