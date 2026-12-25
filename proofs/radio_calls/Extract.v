(** Pure decision extraction for the calls of a radio station to its
    presenters. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioCalls Require Import RadioCallsLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_calls_laws.ml" said learned unsent_yet.
