(** The branch machine's and the arbiter's decisions. ExtrOcamlBasic
    maps option, prod, list and sumbool to OCaml's own types. Disabling Extraction Optimize keeps every
    constructor named in each match, so the module compiles under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascKeeperForkEffects Require Import KeeperForkEffectsLaws.

Extract Inlined Constant List.app => "Stdlib.List.append".
Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Extract Inlined Constant List.filter => "Stdlib.List.filter".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_fork_effects_laws.ml" branch_step arbiter_step conflict after_join.
