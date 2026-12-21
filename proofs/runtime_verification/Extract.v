From Stdlib Require Import ExtrOcamlBasic.
From MascRuntimeVerification Require Import RuntimeVerificationLaws.
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "runtime_verification_laws.ml" judge agrees.
