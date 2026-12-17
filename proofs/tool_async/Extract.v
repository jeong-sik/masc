From Stdlib Require Import ExtrOcamlBasic.
From MascToolAsync Require Import ToolAsyncLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.

Extraction "tool_async_laws.ml"
  phase_equal
  phase_transition
  result_ready
  decide_start.
