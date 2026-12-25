(** producer-typed turn outcome.  See the interface for
    the contract; this module is the single mapping site from
    {!Runtime_agent.stop_reason} to the reply-surface outcome. *)

type t = Connector_laws.turn_outcome =
  | Visible_reply
  | Continuation_checkpoint
  | Input_restart
  | Terminal_effect_settled
  | Awaiting_gate_approval
  | Handed_to_next_turn
  | No_visible_reply
[@@deriving enumerate]

let equal a b =
  match (a, b) with
  | Visible_reply, Visible_reply
  | No_visible_reply, No_visible_reply
  | Terminal_effect_settled, Terminal_effect_settled
  | Awaiting_gate_approval, Awaiting_gate_approval
  | Handed_to_next_turn, Handed_to_next_turn
  | Continuation_checkpoint, Continuation_checkpoint
  | Input_restart, Input_restart ->
      true
  | ( Visible_reply
    | Continuation_checkpoint
    | Input_restart
    | Terminal_effect_settled
    | Awaiting_gate_approval
    | Handed_to_next_turn
    | No_visible_reply ), _ ->
    false

let to_label = function
  | Visible_reply -> "visible_reply"
  | Continuation_checkpoint -> "continuation_checkpoint"
  | Input_restart -> "input_restart"
  | Terminal_effect_settled -> "external_effect_completed"
  | Awaiting_gate_approval -> "external_effect_pending"
  | Handed_to_next_turn -> "handed_to_next_turn"
  | No_visible_reply -> "no_visible_reply"

let of_label s = List.find_opt (fun v -> String.equal (to_label v) s) all

let answer_comes_later = function
  | Continuation_checkpoint | Input_restart | Awaiting_gate_approval | Handed_to_next_turn -> true
  | Visible_reply | Terminal_effect_settled | No_visible_reply -> false

let of_result_surface ~response_text = function
  | Runtime_agent.Completed _ ->
      if String.trim response_text = "" then No_visible_reply else Visible_reply
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ ->
    Continuation_checkpoint
  | Runtime_agent.InputRequired _ -> Visible_reply
