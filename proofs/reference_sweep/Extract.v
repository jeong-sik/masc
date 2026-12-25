(** The Lane Add-on evidence sweep calls this. A number of rounds becomes an OCaml [int].
    Disabling Extraction Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascReferenceSweep Require Import ReferenceSweepLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ] "(fun z s n -> if n <= 0 then z () else s (n - 1))".

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "reference_sweep_laws.ml" verdicts.
