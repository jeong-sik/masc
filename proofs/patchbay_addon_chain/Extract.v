(** The ledger's steps and the rule that reads the Lane's store into them.
    The joined model of [Composition.v] stays out of the extracted module.
    ExtrOcamlBasic maps bool and option to OCaml's own types with the same
    constructors. Disabling Extraction Optimize keeps every constructor
    named in each match, so the module compiles under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascPatchbayAddonChain Require Import PatchbayAddonChainLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "patchbay_addon_chain_laws.ml"
  claim_of
  outcome_eqb
  outcome_of_worker
  settle
  abort_before_worker
  mark_emitted
  owed_step
  read.
