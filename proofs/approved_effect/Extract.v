(** The decisions that the host asks for when a turn takes an approval, when
    its call came back and when the turn ends. The histories stay out of the
    extracted module.
    ExtrOcamlBasic maps option to OCaml's own type with the same
    constructors. Disabling Extraction Optimize keeps every constructor named
    in each match, so the module compiles under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascApprovedEffect Require Import ApprovedEffectLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "approved_effect_laws.ml" visit known after_the_turn
  keeps_unused.
