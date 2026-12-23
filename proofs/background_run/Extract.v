(** The one decision the host asks for: which end a run is settled with. The
    histories stay out of the extracted module. ExtrOcamlBasic maps option to
    OCaml's own type with the same constructors. Disabling Extraction Optimize
    keeps every constructor named in each match, so the module compiles under
    MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascBackgroundRun Require Import BackgroundRunLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "background_run_laws.ml"
  end_to_settle.
