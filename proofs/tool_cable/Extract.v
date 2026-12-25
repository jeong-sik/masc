(** The patchbay asks [check] before a save and when it reads its folder. The
    Gate asks [decide] about each call that reaches it. Disabling Extraction
    Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascToolCable Require Import ToolCableLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "tool_cable_laws.ml"
  check
  decide.
