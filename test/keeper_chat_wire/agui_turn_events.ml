(* The journal events one Keeper turn writes, in the order the route
   publishes them (server_routes_http_keeper_stream.ml): Run_started, the
   runtime's stream events, then Reply_details ... Text_message_end,
   Run_finished on success, or Text_message_end, Event_error on failure.
   Agui_response_cases puts turns together into operations. *)

module E = Masc.Keeper_chat_events

(* Where a turn's events are written. [generation] is the seq of the turn's
   Run_started, as the route's publish_with_sequence returns it. *)
type turn_context =
  { run_id : string
  ; operation_id : string  (** the request a continuation names *)
  ; generation : int
  ; absolute_turn : int
  }

type ending =
  | Visible of string
  | Continuation of string
  | Awaiting_gate
  | Turn_error of string

let response ctx scope : E.response_identity =
  { response_generation = ctx.generation; response_scope = scope }

let provider_message_id scope = Printf.sprintf "msg_%d" scope

let occurrence ~scope : E.tool_stream_occurrence =
  { stream_scope = scope; provider_message_id = Some (provider_message_id scope); block_index = 1 }

let connected =
  [ E.Agent_core_stream_connected
  ; E.Agent_core_runtime_attempt_started { runtime_id = Some "claude-fixture"; attempt_index = Some 1 }
  ]

(* One provider response: its stream scope restarts in every turn. *)
let message ctx ~scope content =
  (E.Agent_core_stream_message_start
     { content_generation = Some ctx.generation
     ; stream_scope = scope
     ; provider_message_id = provider_message_id scope
     ; model = "claude-fixture"
     ; usage = None
     }
   :: content)
  @ [ E.Agent_core_stream_message_stop (Some (response ctx scope)) ]

let text ctx ~scope chunks =
  List.map (fun text -> E.Text_delta { text; response = E.Observed_response (response ctx scope) }) chunks

let thinking ctx ~scope delta =
  E.Agent_core_thinking_delta { index = 0; delta; response = Some (response ctx scope) }

let tool_call ~scope ~id ~args =
  let occurrence = occurrence ~scope in
  [ E.Tool_call_start { occurrence; tool_call_id = Some id; tool_call_name = "shell" }
  ; E.Tool_call_args { occurrence; tool_call_id = Some id; delta = args }
  ; E.Tool_call_end { occurrence; tool_call_id = Some id }
  ]

let tool_result ~scope ~id =
  E.Tool_result_ready
    { occurrence = occurrence ~scope
    ; tool_call_id = Some id
    ; execution_id = Ids.Execution_id.of_string ("exec-" ^ id)
    ; is_error = Some false
    }

let reply ctx ~text_scope reply turn_outcome =
  E.Reply_details
    { reply
    ; turn_outcome
    ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-fixture" ~absolute_turn:ctx.absolute_turn
    ; terminal_stream_scope = text_scope
    }

let turn_end ctx ~text_scope = function
  | Visible answer ->
    [ reply ctx ~text_scope answer Masc.Keeper_turn_outcome.Visible_reply
    ; E.Text_message_end
    ; E.Run_finished { run_id = ctx.run_id }
    ]
  | Continuation message ->
    [ reply ctx ~text_scope message Masc.Keeper_turn_outcome.Continuation_checkpoint
    ; E.Status_block { kind = Masc.Keeper_chat_blocks.Continuation_checkpoint }
    ; E.Continuation_checkpoint { message; request_id = Some ctx.operation_id }
    ; E.Text_message_end
    ; E.Run_finished { run_id = ctx.run_id }
    ]
  | Awaiting_gate ->
    [ reply ctx ~text_scope "Waiting for approval to run shell."
        Masc.Keeper_turn_outcome.Awaiting_gate_approval
    ; E.Status_block { kind = Masc.Keeper_chat_blocks.Awaiting_gate_approval }
    ; E.Text_message_end
    ; E.Run_finished { run_id = ctx.run_id }
    ]
  | Turn_error message -> [ E.Text_message_end; E.Event_error { message } ]
