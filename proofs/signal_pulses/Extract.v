(** The signal bridge calls these. Minutes and times are nonnegative machine
    integers, so [nat] becomes [int]. [cron_run] and [interval_run] stay out of
    the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascSignalPulses Require Import SignalPulseLaws.

(* Times are nanoseconds. ExtrOcamlNatInt leaves these to recursions that count
   one by one. *)
Extract Inlined Constant Init.Nat.sub => "(fun n m -> Stdlib.max 0 (n-m))".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.min".
Extract Inlined Constant PeanoNat.Nat.div => "(fun n m -> if m=0 then 0 else n/m)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "signal_pulse_laws.ml"
  matches
  cron_step
  interval_due
  next_due
  wait_for.
