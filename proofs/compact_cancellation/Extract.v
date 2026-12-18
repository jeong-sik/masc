From Stdlib Require Import ExtrOcamlBasic.
From MascCompactCancellation Require Import CompactCancellationLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_compact_cancellation_laws.ml" project current compact.
