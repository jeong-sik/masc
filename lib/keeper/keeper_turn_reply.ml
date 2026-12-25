type t =
  { text : string
  ; outcome : Keeper_turn_outcome.t
  ; effect_receipt : Keeper_tool_execution.terminal_effect_receipt option
  }

let of_run ~text ~stop_reason (effect_state : Keeper_tools_agent_core.terminal_effect_state) =
  let text =
    Keeper_turn_response_contract.normalize_response_text_for_finalization ~stop_reason ~text
  in
  let outcome = Keeper_turn_outcome.of_result_surface ~response_text:text stop_reason in
  match effect_state with
  | Terminal_effect_failed { failure_class; effect_disposition; detail } ->
    (* A post may have acted before failing. Yield never turns that failure
       into success or permits a fallback to replay the effect. *)
    Error
      (Keeper_internal_error.core_error_of_masc_internal_error
         (Keeper_internal_error.Terminal_effect_failed
            { failure_class; effect_disposition; detail }))
  | Terminal_effect_completed receipt ->
    let outcome =
      match outcome with
      | Keeper_turn_outcome.Continuation_checkpoint ->
        (* Posting progress proves delivery, not completion of the operation
           whose settled conversation must still be retained for resumption. *)
        Keeper_turn_outcome.Continuation_checkpoint
      | Visible_reply | No_visible_reply | Input_restart | Terminal_effect_settled
      | Awaiting_gate_approval | Handed_to_next_turn -> Terminal_effect_settled
    in
    Ok { text; outcome; effect_receipt = Some receipt }
  | Terminal_effect_open | Deferred_tool_result | External_effect_deferred ->
    Ok { text; outcome; effect_receipt = None }
;;

(* The stop reason alone cannot tell that a tool delivered the answer: a model
   that answers in plain text after a Gate replay settled the post stops like
   any other. *)
let withheld_reason reply =
  match reply.outcome with
  | Keeper_turn_outcome.Continuation_checkpoint -> Some "control_checkpoint"
  | Terminal_effect_settled -> Some "terminal_effect_settled"
  | Visible_reply | Input_restart | Awaiting_gate_approval | Handed_to_next_turn
  | No_visible_reply -> None
;;

let withheld reply = Option.is_some (withheld_reason reply)

let replayed reply =
  if withheld reply || String.trim reply.text = "" then None else Some reply.text
;;

let count_withheld ~keeper_name reply =
  Option.iter
    (fun reason ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string WireCaptureResponseSuppressed)
         ~labels:[ "keeper", keeper_name; "reason", reason ]
         ())
    (withheld_reason reply)
;;
