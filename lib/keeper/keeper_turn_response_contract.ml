let normalize_response_text_for_finalization ~stop_reason ~text =
  match Keeper_turn_outcome.of_result_surface ~response_text:text stop_reason with
  | Keeper_turn_outcome.Continuation_checkpoint -> ""
  | Visible_reply | No_visible_reply | Input_restart | Terminal_effect_settled
  | Awaiting_gate_approval | Handed_to_next_turn ->
    if String.trim text = "" then "" else text
;;
