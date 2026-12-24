(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascPatchWalk Require Import PatchWalkLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "patch_walk_laws.ml"
  Fanout.on_patch
  all_walk_tools
  walk_tool_eqb
  sends_outside
  run_tools
  stage_tools
  check
  after_walk
  after_review
  outcome_port
  outcome_draft
  connector_answer_outcome
  held_before_review
  release
  review_tools
  receipt_next
  on_restart
  decide_send
  status_after_send
  all_settled.
