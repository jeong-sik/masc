open Keeper_activity_summary

let failure_class_token = function
  | Keeper_tool_call_view.Dependency_unavailable ->
    Tool_result.tool_failure_class_to_string Tool_result.Dependency_unavailable
  | Keeper_tool_call_view.Policy_rejection ->
    Tool_result.tool_failure_class_to_string Tool_result.Policy_rejection
  | Keeper_tool_call_view.Runtime_failure ->
    Tool_result.tool_failure_class_to_string Tool_result.Runtime_failure
  | Keeper_tool_call_view.Workflow_rejection ->
    Tool_result.tool_failure_class_to_string Tool_result.Workflow_rejection
  | Keeper_tool_call_view.Operator_cancelled ->
    Tool_result.tool_failure_class_to_string Tool_result.Operator_cancelled
;;

let turn_fields turn_ref =
  [ "trace_id", `String (Ids.Turn_ref.trace_id turn_ref)
  ; "turn", `Int (Ids.Turn_ref.absolute_turn turn_ref)
  ]
;;

let float_or_null = function
  | Some value -> `Float value
  | None -> `Null
;;

let ended_fields = function
  | Closed outcome ->
    [ "ended", `String "closed"; "outcome", `String (Keeper_turn_log_codec.outcome_token outcome) ]
  | Open -> [ "ended", `String "open"; "outcome", `Null ]
  | Not_in_log -> [ "ended", `String "not_in_log"; "outcome", `Null ]
;;

let tool_count_json (count : tool_count) =
  `Assoc
    [ "tool", `String count.tool
    ; "calls", `Int count.calls
    ; "repeated", `Int count.repeated
    ; "failed", `Int count.failed
    ]
;;

let turn_json turn =
  `Assoc
    (turn_fields turn.turn_ref
     @ [ "opened_at", float_or_null turn.opened_at
       ; "first_call_at", `Float turn.first_call_at
       ; "last_call_at", `Float turn.last_call_at
       ]
     @ ended_fields turn.ended
     @ [ "tools", `List (List.map tool_count_json turn.tools) ])
;;

let attention_json = function
  | Ended_not_completed { turn_ref; outcome; calls } ->
    `Assoc
      ((("kind", `String "ended_not_completed") :: turn_fields turn_ref)
       @ [ "outcome", `String (Keeper_turn_log_codec.outcome_token outcome); "calls", `Int calls ])
  | Failed_calls { failure_class; calls } ->
    `Assoc
      [ "kind", `String "failed_calls"
      ; ( "failure_class"
        , match failure_class with
          | Some failure_class -> `String (failure_class_token failure_class)
          | None -> `Null )
      ; "calls", `Int calls
      ]
  | Repeated_calls { calls; turns } ->
    `Assoc [ "kind", `String "repeated_calls"; "calls", `Int calls; "turns", `Int turns ]
;;

let to_json summary =
  `Assoc
    [ "keeper", `String summary.keeper
    ; "from", `Float summary.from_
    ; "until", `Float summary.until
    ; "calls", `Int summary.calls
    ; "calls_outside_turns", `Int summary.calls_outside_turns
    ; "truncated", `Bool summary.truncated
    ; "ledger_from", float_or_null summary.ledger_from
    ; "counted_from", `Float summary.counted_from
    ; "turns", `List (List.map turn_json summary.turns)
    ; "attention", `List (List.map attention_json summary.attention)
    ]
;;
