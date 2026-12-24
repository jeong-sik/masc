(** The decisions that the host asks for: which fact a record takes, what a
    restart still has to do with it, and what a look at the Task or the Goal
    means for the change. The histories stay out of the extracted module.
    ExtrOcamlBasic maps bool, option and list to OCaml's own types with the
    same constructors. Disabling Extraction Optimize keeps every constructor
    named in each match, so the module compiles under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRequestProgress Require Import RequestProgressLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "request_progress_laws.ml" captured add owes shown fact_of ended.
