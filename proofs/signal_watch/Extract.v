(** The signal bridge calls these. A charge is a small whole number, so [nat]
    becomes [int]. The runs stay out of the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascSignalWatch Require Import SignalWatchLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "signal_watch_laws.ml" to_tell in_turn settle battery_step battery_told.
