(* One fixture per CUSTOM name, cut from the frames the server's projection
   writes (RFC-agui-1-0-conformance D1). [source] takes a name and gives the
   journal events, after a turn's Run_started, whose projection carries it,
   so each fixture value is the server's own and not a copy of it. A name
   added to the ATD fails this match until it has its events.
   masc.MASC_EVENT belongs to the /ag-ui/events stream, which builds it with
   Ag_ui.of_custom instead of projecting a journal. *)

module E = Masc.Keeper_chat_events
module W = Keeper_chat_wire.Keeper_chat_wire_t
module Projection = Server_keeper_chat_agui_projection

type source =
  | Journal of E.keeper_chat_event list  (** after the turn's Run_started *)
  | Built of Ag_ui.event

let ( let* ) = Result.bind
let timestamp = Agui_frame_cases.timestamp
let run_id = Agui_frame_cases.run

let occurrence : E.tool_stream_occurrence =
  { stream_scope = 3; provider_message_id = Some "msg_01"; block_index = 1 }

let provider_tool_call_id = Some Agui_frame_cases.occurrence_id
let response : E.response_identity = { response_generation = 1; response_scope = 3 }

let tool_call_start =
  E.Tool_call_start { occurrence; tool_call_id = provider_tool_call_id; tool_call_name = "shell" }

let native_tool : E.native_tool =
  { occurrence = { occurrence with block_index = 2 }
  ; tool_call_id = Some "srvtoolu_01"
  ; tool_call_name = Some "web_search"
  }

let execution_id = Ids.Execution_id.of_string "exec-1"

let source (name : W.custom_name) : (source, string) result =
  match name with
  | Keeper_turn_started -> Ok (Journal [])
  | Keeper_turn_finished -> Ok (Journal [ E.Run_finished { run_id } ])
  | Keeper_turn_failed -> Ok (Journal [ E.Event_error { message = "provider refused" } ])
  | Keeper_connected -> Ok (Journal [ E.Agent_core_stream_connected ])
  | Keeper_runtime_attempt_started ->
    Ok
      (Journal
         [ E.Agent_core_runtime_attempt_started
             { runtime_id = Some "claude-fixture"; attempt_index = Some 1 }
         ])
  | Keeper_provider_retry ->
    Ok
      (Journal
         [ E.Provider_retry_observed
             { attempt =
                 { Runtime_native_tasks.routing_run_id = "routing-1"
                 ; runtime_id = "claude-fixture"
                 ; lane_attempt_index = 1
                 }
             ; retry =
                 { Runtime_claude_api_retry.observation_id = "retry-1"
                 ; attempt = 1
                 ; max_retries = 10
                 ; retry_delay_ms = 615
                 ; error_status = None
                 }
             }
         ])
  | Keeper_stream_message_start ->
    Ok
      (Journal
         [ E.Agent_core_stream_message_start
             { content_generation = Some 1
             ; stream_scope = 3
             ; provider_message_id = "msg_01"
             ; model = "claude-fixture"
             ; usage = None
             }
         ])
  | Keeper_stream_message_delta ->
    Ok
      (Journal
         [ E.Agent_core_stream_message_delta
             { content_generation = Some 1
             ; stream_scope = 3
             ; stop_reason = Some Agent_core.Types.EndTurn
             ; usage = None
             }
         ])
  | Keeper_stream_message_stop -> Ok (Journal [ E.Agent_core_stream_message_stop (Some response) ])
  | Keeper_stream_ping -> Ok (Journal [ E.Agent_core_stream_ping ])
  | Keeper_content_block_start ->
    Ok
      (Journal
         [ E.Agent_core_content_block_start
             { index = 1
             ; content_type = "tool_use"
             ; tool_call_id = provider_tool_call_id
             ; tool_call_name = Some "shell"
             }
         ])
  | Keeper_content_block_stop -> Ok (Journal [ E.Agent_core_content_block_stop { index = 1 } ])
  | Keeper_model_content_activity ->
    Ok
      (Journal
         [ E.Model_content_activity
             { content_generation = 1
             ; content_scope = 3
             ; content_index = 0
             ; content_provider_message_id = Some "msg_01"
             ; channel = E.Model_thinking
             ; state = E.Content_observed
             }
         ])
  | Keeper_thinking_snapshot ->
    Ok
      (Journal
         [ E.Agent_core_thinking_snapshot { index = 0; snapshot = "Weighing it"; response } ])
  | Keeper_thinking_signature_delta ->
    Ok (Journal [ E.Agent_core_thinking_signature_delta { index = 0; signature_bytes = 42 } ])
  | Keeper_media_delta ->
    Ok
      (Journal
         [ E.Agent_core_media_delta
             { index = 2
             ; media_type = "image/png"
             ; source_type = Agent_core.Types.Base64_kind
             ; media_ref = "/api/v1/media/tok-1"
             ; response
             }
         ])
  | Keeper_attachment ->
    Ok
      (Journal
         [ E.Attachment_emitted
             { attachment_id = "att_" ^ String.make 64 'a'
             ; role = E.Attachment_assistant
             ; tool_call_id = None
             ; caption = Some "chart"
             }
         ])
  | Keeper_stream_protocol_error ->
    Ok
      (Journal
         [ E.Agent_core_stream_protocol_error
             { kind = E.Tool_args_without_start
             ; quarantined_occurrence = Some occurrence
             ; index = Some 1
             ; tool_call_id = provider_tool_call_id
             ; event_type = Some "content_block_delta"
             ; reason = Some "args before start"
             ; raw_bytes = Some 128
             }
         ])
  | Keeper_chat_batch_bound ->
    let* operation_id = Keeper_operation_id.of_string "op-2" in
    let* execution_id = Keeper_operation_id.of_string "op-1" in
    Ok (Journal [ E.Batch_bound { operation_id; execution_id } ])
  | Keeper_continuation_checkpoint ->
    Ok
      (Journal
         [ E.Continuation_checkpoint { message = "Paused at a checkpoint."; request_id = Some "op-1" } ])
  | Keeper_external_effect_completed ->
    Ok
      (Journal
         [ E.External_effect_completed { target = Masc.Keeper_surface_post.Delivered_to_dashboard } ])
  | Keeper_reply_details ->
    Ok
      (Journal
         [ E.Reply_details
             { reply = "final"
             ; turn_outcome = Masc.Keeper_turn_outcome.Visible_reply
             ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:3
             ; terminal_stream_scope = Some 3
             }
         ])
  | Keeper_tool_approval_requested ->
    Ok
      (Journal
         [ tool_call_start
         ; E.Tool_approval_requested
             { tool_call_id = Agui_frame_cases.occurrence_id
             ; approval_id = "approval-1"
             ; tool_call_name = "shell"
             ; args = "{\"cmd\":\"ls\"}"
             ; question = "Run ls?"
             ; because = "The policy asks before a shell command."
             }
         ])
  | Keeper_tool_approval_settled ->
    Ok
      (Journal
         [ tool_call_start
         ; E.Tool_approval_settled
             { tool_call_id = Agui_frame_cases.occurrence_id
             ; approval_id = "approval-1"
             ; outcome = "approved"
             }
         ])
  | Keeper_tool_call_admitted ->
    Ok
      (Journal
         [ tool_call_start
         ; E.Tool_call_admitted
             { occurrence
             ; tool_call_id = provider_tool_call_id
             ; provider_tool_name = "shell1"
             ; tool_call_name = "shell"
             }
         ])
  | Keeper_tool_call_args_replaced ->
    Ok
      (Journal
         [ tool_call_start
         ; E.Tool_call_args { occurrence; tool_call_id = provider_tool_call_id; delta = "{\"cmd\":" }
         ; E.Tool_call_args_snapshot
             { occurrence; tool_call_id = provider_tool_call_id; snapshot = "{\"path\":\"/tmp\"}" }
         ])
  | Keeper_tool_result_ready ->
    Ok
      (Journal
         [ tool_call_start
         ; E.Tool_call_end { occurrence; tool_call_id = provider_tool_call_id }
         ; E.Tool_result_ready
             { occurrence; tool_call_id = provider_tool_call_id; execution_id; is_error = Some false }
         ])
  | Keeper_tool_transcript_committed ->
    let* request_id = Keeper_chat_delivery_identity.Request_id.of_string "op-1" in
    Ok
      (Journal
         [ E.Tool_transcript_committed
             { delivery_key = Keeper_chat_delivery_identity.Operation request_id
             ; execution_id
             ; ordinal = 0
             }
         ])
  | Keeper_native_tool_start -> Ok (Journal [ E.Native_tool_start native_tool ])
  | Keeper_native_tool_progress ->
    Ok
      (Journal
         [ E.Native_tool_start native_tool
         ; E.Native_tool_progress
             (native_tool, Runtime_native_tools.Heartbeat_reported { elapsed_seconds = 30 })
         ])
  | Keeper_native_tool_end ->
    Ok
      (Journal
         [ E.Native_tool_start native_tool
         ; E.Native_tool_end (native_tool, Runtime_native_tools.end_observed)
         ])
  | Masc_event ->
    Ok
      (Built
         (Ag_ui.of_custom ~timestamp ~name:Masc_event (`Assoc [ "type", `String "task_updated" ])))

let carries (name : W.custom_name) (event : Ag_ui.event) =
  match (event :> W.frame) with
  | Custom { name = carried; _ } -> carried = name
  | Run_started _ | Run_finished _ | Run_error _ | Text_message_start _
  | Text_message_content _ | Text_message_end _ | Reasoning_start _
  | Reasoning_message_start _ | Reasoning_message_content _ | Reasoning_message_end _
  | Reasoning_end _ | Tool_call_start _ | Tool_call_args _ | Tool_call_end _ -> false

(* The frames a fresh projection writes for the turn's Run_started and then
   [events], at journal seqs from 1. *)
let project events =
  let _, _, frames =
    List.fold_left
      (fun (state, seq, frames) event ->
        let state, projected =
          Projection.project ~seq ~timestamp ~redact_text:Fun.id state event
        in
        state, seq + 1, frames @ List.map snd projected)
      (Projection.initial, 1, [])
      (E.Run_started { run_id; thread_id = Agui_frame_cases.thread } :: events)
  in
  frames

(* The first frame that carries [name], or why there is none. *)
let case ~json_name (name : W.custom_name) : (string * Ag_ui.event, string) result =
  let* source = source name in
  let frames =
    match source with
    | Journal events -> project events
    | Built event -> [ event ]
  in
  match List.find_opt (carries name) frames with
  | Some frame -> Ok ("projected " ^ json_name, frame)
  | None -> Error (Printf.sprintf "%s: its source writes no frame that carries it" json_name)
