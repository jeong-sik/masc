(** The signal bridge calls [arrive], [follow] and [enter]. Ports and hops are small whole numbers, so
    [nat] becomes [int]. [chain] stays out of the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascSignalFollow Require Import SignalFollowLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "signal_follow_laws.ml" arrive follow enter.
