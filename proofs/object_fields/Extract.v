(** The three list walks are the standard library's, so the extracted module
    is the decision alone. *)

From Stdlib Require Import ExtrOcamlBasic List Bool.
From MascObjectFields Require Import ObjectFieldsLaws.

Extract Inlined Constant existsb => "Stdlib.List.exists".
Extract Inlined Constant filter => "Stdlib.List.filter".
Extract Inlined Constant negb => "Stdlib.not".
Extract Inlined Constant app => "Stdlib.List.append".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "object_fields_laws.ml" check.
