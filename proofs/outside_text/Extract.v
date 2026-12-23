(** The decision, the session record, standing, approval, answering and the
    save check. The bug examples stay out of the extracted module. Disabling
    Extraction Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascOutsideText Require Import OutsideTextLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "outside_text_laws.ml"
  decide answered_by read_rules standings standing_of same_as identity_eqb principal_eqb
  mem_identity session_step session_run carried entry_writers tool_effect
  tool_writers command_writers principal_of grant_applies operator_identity
  persons_of person_wrote same_person wrote_in answer_accepted save_check route_of outward
  choose_connector target_matches plan_review may_take_waiter.
