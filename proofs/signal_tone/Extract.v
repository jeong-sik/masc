(** The signal bridge calls [hear] and [tell]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascSignalTone Require Import SignalToneLaws.

(* The standard subtraction needs its parentheses when it is inlined, and
   ExtrOcamlNatInt leaves these two names as they are. *)
Extract Inlined Constant Init.Nat.sub => "(fun n m -> Stdlib.max 0 (n-m))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.mul => "( * )".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "signal_tone_laws.ml" hear tell.
