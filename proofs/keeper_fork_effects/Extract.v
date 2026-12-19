(** The branch machine's decision. ExtrOcamlBasic maps option, prod and
    list to OCaml's own types. Disabling Extraction Optimize keeps every
    constructor named in each match, so the module compiles under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascKeeperForkEffects Require Import KeeperForkEffectsLaws.

Extract Inlined Constant List.app => "Stdlib.List.append".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_fork_effects_laws.ml" branch_step.
