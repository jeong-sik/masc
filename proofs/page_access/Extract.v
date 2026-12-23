(** A worker that serves a page on this computer calls these. Header values are
    OCaml [string]s. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascPageAccess Require Import PageAccessLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "page_access_laws.ml" asks_to answered.
