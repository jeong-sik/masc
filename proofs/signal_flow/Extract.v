(** The signal bridge calls these. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascSignalFlow Require Import SignalFlowLaws.

(* Times are nanoseconds. ExtrOcamlNatInt leaves these to recursions that count
   one by one. *)
Extract Inlined Constant Init.Nat.sub => "(fun n m -> Stdlib.max 0 (n-m))".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.min".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "signal_flow_laws.ml" spend retry.
