(* The journal events whose projection carries each CUSTOM name, after the
   turn's Run_started (Custom_name_cases). The match has a case per name, so a
   name added to the ATD fails it until it has its events. *)

module E = Masc.Keeper_chat_events
module W = Keeper_chat_wire.Keeper_chat_wire_t

type source =
  | Journal of E.keeper_chat_event list  (** after the turn's Run_started *)
  | Stored of E.keeper_chat_event list
      (** A [Journal] that names an attachment in the store: its frame must
          carry the store's meta, not the frame the projection builds when
          the store has none. *)
  | Delivered of Masc.Sse.delivery
      (** What the event bus hands [GET /ag-ui/events]; the endpoint's own
          builder makes the frame. *)
  | Built of Ag_ui.event
      (** A frame the RunAgentInput route writes itself, from the builder it
          calls; no journal event projects to it. *)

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

(* A fixed PNG put in the store under [base_path] at the fixture's time.
   Attachment ids are the bytes' sha256, so the id is the same every run. *)
let stored_attachment ~base_path =
  let* png = Rgb_png.encode ~width:2 ~height:2 ~rgb:(String.make 12 '\x80') in
  let* meta =
    Attachment_store.put ~now:timestamp ~origin:Model_generated ~created_by:"fixture"
      ~retention:Durable (Attachment_store.create ~base_path) ~bytes:png
    |> Result.map_error Attachment_store.put_error_to_string
  in
  Ok
    (E.Attachment_emitted
       { attachment_id = meta.id
       ; role = E.Attachment_assistant
       ; tool_call_id = None
       ; caption = Some "chart"
       })

let source ~base_path (name : W.custom_name) : (source, string) result =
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
    let* attachment = stored_attachment ~base_path in
    Ok (Stored [ attachment ])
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
  | Keeper_input_part_skipped ->
    Ok
      (Built
         (Ag_ui.input_part_skipped ~timestamp ~thread_id:Agui_frame_cases.thread ~run_id
            ~message_id:"client-message-1"
            ( { W.index = 1; part_type = "image" }
            , [ { W.index = 3; part_type = "x-unknown" } ] )))
  | Keeper_restore_failed ->
    Ok
      (Built
         (Ag_ui.restore_failed ~timestamp ~thread_id:Agui_frame_cases.thread ~run_id
            { W.message = "Keeper chat history could not be read"
            ; code = "store_unreadable"
            ; incident_id = "agui-3980faf1614c11842a40c24a35c9f1ca"
            }))
  | Masc_event ->
    Ok
      (Delivered
         { Masc.Sse.event_id = 1
         ; frame = "" (* the endpoint reads [payload], never [frame] (Sse.delivery) *)
         ; payload = `Assoc [ "type", `String "task_updated" ]
         ; emitted_at = timestamp
         ; audience =
             Masc.Sse.Broadcast_audience
               { target = Masc.Sse.Observers; about = Masc.Sse.About.Workspace }
         })
