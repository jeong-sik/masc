From Stdlib Require Import ExtrOcamlBasic.
From MascShadowComparison Require Import ShadowComparisonLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "shadow_comparison_laws.ml" assess accepted validate_match.
