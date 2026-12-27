(** Pure decision extraction for the calls of a radio station to its
    presenters. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioCalls Require Import RadioCallsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_calls_laws.ml" said learned unsent_yet release_call batch
  before_batch after_batch.
