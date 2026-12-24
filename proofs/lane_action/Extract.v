(** The decisions the Lane worker and host make about a receipt. The histories
    and their counts stay out of the extracted module. ExtrOcamlBasic maps
    bool and option to OCaml's own types with the same constructors.
    Disabling Extraction Optimize keeps every constructor named in each
    match, so the module compiles under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascLaneAction Require Import LaneActionLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "lane_action_laws.ml"
  worker_status
  state_of_package
  settled
  next
  admission_of
  due_act_of.
