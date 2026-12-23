(** The hosts of a runtime attempt call this for the reading of the attempt and
    before they send its turn again. The Keeper's walk over a lane asks it for
    the next step after a runtime failed. Disabling Extraction Optimize keeps
    every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRuntimeWalk Require Import RuntimeWalkLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "runtime_walk_laws.ml"
  nothing_yet note effect_of nothing_to_repeat may_resend next_step.
