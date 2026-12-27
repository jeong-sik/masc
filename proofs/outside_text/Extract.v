(** The decision, standing, approval, answering and the save check. The bug
    examples stay out of the extracted module, and so do the session's events:
    [proofs/conversation_start] reads the lines of the session record.
    Disabling Extraction Optimize keeps every constructor named in each
    match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascOutsideText Require Import OutsideTextLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "outside_text_laws.ml"
  decide answered_by queue_chat_review read_rules standings standing_of same_as identity_eqb principal_eqb
  mem_identity entry_writers tool_effect addon_effect
  tool_writers command_writers speaker_of principal_of asking_writers grant_applies operator_identity
  answer_accepted save_check route_of outward askable
  choose_connector answer_route_of landing_of landing_effect asks_answer_cable
  target_matches plan_review may_take_waiter poster_of discord_writer
  addon_writers handed_record.
