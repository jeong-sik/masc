(** Pure decision extraction for the signals of a radio station.
    Attempts and seconds are nonnegative integers, so [nat] extracts to OCaml
    [int] with clamped subtraction. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioSignals Require Import RadioSignalsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.mul => "( * )".
Extract Inlined Constant Init.Nat.sub => "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_signals_laws.ml"
  priority live_call urgent requested added on_the_return needed
  answered_by_speaking due may_send settles failed still_unsent retries_now
  opened live moves_to_the_cue wakes cued watched interrupt presenter_line
  trace waiting_since earlier_wait reconcile reminder pursue fresh_break verify.
