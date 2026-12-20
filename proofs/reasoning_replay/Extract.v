(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascReasoningReplay Require Import ReasoningReplayLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "reasoning_replay_laws.ml"
  newest_caller
  position_at
  effective_policy
  selects_text
  selects
  requires
  check_continuity
  admitted
  project_reasoning.
