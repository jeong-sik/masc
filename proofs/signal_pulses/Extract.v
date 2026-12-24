(** The signal bridge calls these. Minutes and times are nonnegative machine
    integers, so [nat] becomes [int]. [cron_run] and [interval_run] stay out of
    the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascSignalPulses Require Import SignalPulseLaws.

(* Parenthesize the standard natural subtraction realizer when inlined. *)
Extract Inlined Constant Init.Nat.sub => "(fun n m -> Stdlib.max 0 (n-m))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "signal_pulse_laws.ml"
  matches
  cron_step
  interval_due
  next_due
  wait_for.
