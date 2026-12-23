(** Revisions and milliseconds are nonnegative integers, so [nat] extracts to
    OCaml [int]. Names and header values are OCaml [string]s. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascCameraPreview Require Import CameraPreviewLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub => "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "camera_preview_laws.ml" fresh shown settle remaining ask hear answered.
