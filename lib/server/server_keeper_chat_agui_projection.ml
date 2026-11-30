module Keeper_chat_wire_t = Keeper_chat_wire.Keeper_chat_wire_t

(* The run and turn the latest [Run_started] opened, until that turn's
   [Run_finished] or [Event_error] closes it. [turn] is the [Run_started]'s
   journal seq; a tool call's id needs both (Ag_ui.tool_call_id). *)
type open_turn =
  { turn_run_id : string
  ; turn : int
  }

type t =
  { thread_id : string
  ; run_id : string option
  ; message_id : string option
  ; open_turn : open_turn option
  }

let initial =
  { thread_id = Ag_ui.default_thread_id
  ; run_id = None
  ; message_id = None
  ; open_turn = None
  }

(* Tool events come only from the stream bridge inside a turn, after the
   route or the autonomous stream published that turn's Run_started. With no
   open turn, as when a continuation turn's Run_started missed the journal,
   the previous turn's seq would name another call, so the frame is dropped
   (RFC-agui-1-0-conformance D2). Dropping keeps replay and the live
   adapter going: a whole-replay failure here would take the body, earlier
   turns and the terminal frame with it. *)
let tool_call state occurrence provider_tool_call_id :
    Ag_ui.tool_call option =
  match state.open_turn with
  | Some { turn_run_id; turn } ->
    Some { run_id = turn_run_id; turn; occurrence; provider_tool_call_id }
  | None -> None

let json_opt key value =
  match value with
  | None -> []
  | Some value -> [ key, value ]

let ag_role (role : Keeper_chat_events.role) =
  match role with
  | Keeper_chat_events.User -> Ag_ui.User
  | Keeper_chat_events.Assistant -> Ag_ui.Assistant

let custom ~timestamp state name value =
  Ag_ui.custom ~timestamp ~thread_id:state.thread_id ?run_id:state.run_id ~name value

let reply_details_to_json
    (event : Keeper_chat_events.reply_details) =
  `Assoc
    ([ "reply", `String event.reply
    ; "turn_outcome", `String (Keeper_turn_outcome.to_label event.turn_outcome)
    ; "turn_ref", `String (Ids.Turn_ref.to_string event.turn_ref)
    ] @ json_opt "terminal_stream_scope" (Option.map (fun scope -> `Int scope) event.terminal_stream_scope))

let continuation_checkpoint_to_json
    (event : Keeper_chat_events.continuation_checkpoint) =
  `Assoc
    ([ "message", `String event.message ]
     @ json_opt "request_id"
         (Option.map (fun value -> `String value) event.request_id))

let native_tool_to_json ?progress ?completion (tool : Keeper_chat_events.native_tool) =
  `Assoc
    ([ "toolStreamScope", `Int tool.occurrence.stream_scope
     ; "toolCallBlockIndex", `Int tool.occurrence.block_index
     ]
     @ json_opt "providerMessageId"
         (Option.map (fun value -> `String value) tool.occurrence.provider_message_id)
     @ json_opt "toolCallId"
         (Option.map (fun value -> `String value) tool.tool_call_id)
     @ json_opt "toolCallName"
         (Option.map (fun value -> `String value) tool.tool_call_name)
     @ json_opt "completion" (Option.map Runtime_native_tools.completion_to_json completion)
     @ json_opt "progress" (Option.map Runtime_native_tools.progress_to_json progress))

let attachment_id_of_url url =
  let trimmed = String.trim url in
  let prefix = Attachment_store.url_prefix in
  let plen = String.length prefix in
  if String.starts_with ~prefix trimmed
  then
    let rest = String.sub trimmed plen (String.length trimmed - plen) in
    let raw_id =
      match String.index_opt rest '?' with
      | Some idx -> String.sub rest 0 idx
      | None -> rest
    in
    match Attachment_store.parse_id raw_id with
    | Ok _ -> Some raw_id
    | Error _ -> None
  else None

let kind_of_mime mime =
  let m = String.lowercase_ascii (String.trim mime) in
  if String.starts_with ~prefix:"image/" m then "image"
  else if String.starts_with ~prefix:"audio/" m then "audio"
  else "document"

let attachment_event_json
    ?base_path
    ?(origin = "model_generated")
    ?(role = "assistant")
    ?mime_type
    ?block_index
    ?tool_call_id
    ?response
    ?caption
    ~url
    ()
  =
  let meta_opt =
    match base_path, attachment_id_of_url url with
    | Some bp, Some att_id ->
      (match Attachment_store.get_meta (Attachment_store.create ~base_path:bp) ~id:att_id with
       | Ok (Some meta) -> Some meta
       | Ok None | Error _ -> None)
    | _ -> None
  in
  let base_fields =
    match meta_opt with
    | Some meta ->
      (match Attachment_store.meta_to_wire_json meta with
       | `Assoc fields -> fields
       | _ -> [])
    | None ->
      let att_id =
        match attachment_id_of_url url with
        | Some id -> id
        | None -> url
      in
      let mime = Option.value mime_type ~default:"image/png" in
      [ "attachment_id", `String att_id
      ; "id", `String att_id
      ; "url", `String url
      ; "mime_type", `String mime
      ; "kind", `String (kind_of_mime mime)
      ; "bytes", `Int 0
      ; "width", `Null
      ; "height", `Null
      ; "filename", `Null
      ; "origin", `String origin
      ; "retention", `String "durable"
      ]
  in
  let extra =
    [ "role", `String role
    ; "tool_call_id", (match tool_call_id with Some id -> `String id | None -> `Null)
    ]
    @ json_opt "block_index" (Option.map (fun i -> `Int i) block_index)
    @ json_opt "response" (Option.map Keeper_chat_events.response_identity_to_json response)
    @ json_opt "caption" (Option.map (fun c -> `String c) caption)
  in
  `Assoc (base_fields @ extra)

(* The frame one journal event projects to, when it has one. *)
let project_event ?base_path ~seq ~timestamp ~redact_text state event =
  let open Keeper_chat_events in
  match public_content ~redact_text event with
  | Run_started { run_id; thread_id } ->
      let state =
        { state with thread_id; run_id = Some run_id
        ; open_turn = Some { turn_run_id = run_id; turn = seq } }
      in
      ( state
      , Some
          (Ag_ui.run_started ~timestamp ~thread_id ~run_id ()) )
  | Text_message_start { message_id; role } ->
      let state = { state with message_id = Some message_id } in
      ( state
      , Some
          (Ag_ui.text_message_start ~timestamp ~thread_id:state.thread_id
             ?run_id:state.run_id ~message_id ~role:(ag_role role) ()) )
  | Text_delta {text; response} ->
      ( state
      , Some
          (Ag_ui.text_message_content ~timestamp ~thread_id:state.thread_id
             ?run_id:state.run_id ?message_id:state.message_id
             ~text_response:response ~delta:text ()) )
  | Text_message_end ->
      ( state
      , Some
          (Ag_ui.text_message_end ~timestamp ~thread_id:state.thread_id
             ?run_id:state.run_id ?message_id:state.message_id ()) )
  | External_effect_completed { target } ->
      (* A typed target names the real destination so the dashboard stops
         assuming an external connector (#28374). *)
      let value =
        `Assoc [ "target", Keeper_surface_post.delivery_target_to_yojson target ]
      in
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_external_effect_completed value)
  | Agent_core_stream_connected ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_connected `Null)
  | Agent_core_runtime_attempt_started { runtime_id; attempt_index } ->
      let value =
        match runtime_id with
        | None -> `Null
        | Some rid when String.trim rid = "" -> `Null
        | Some rid ->
            `Assoc
              ([ "runtime_id", `String rid ]
               @ json_opt "attempt_index"
                   (Option.map (fun i -> `Int i) attempt_index))
      in
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_runtime_attempt_started value)
  | Provider_retry_observed { attempt; retry } ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_provider_retry
        (`Assoc ["attempt", Runtime_native_tasks.attempt_to_json attempt;
                 "retry", Runtime_claude_api_retry.to_json retry]))
  | Agent_core_stream_message_start { content_generation; stream_scope; provider_message_id; model; usage } ->
      let value =
        `Assoc
          ([ "stream_scope", `Int stream_scope; "provider_message_id", `String provider_message_id
           ; "model", `String model
           ]
           @ json_opt "content_generation" (Option.map (fun value -> `Int value) content_generation)
       @ json_opt "usage" (Option.map api_usage_to_json usage))
      in
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_message_start value)
  | Agent_core_stream_message_delta { content_generation; stream_scope; stop_reason; usage } ->
      let value =
        `Assoc
          (["stream_scope", `Int stream_scope]
       @ json_opt "content_generation" (Option.map (fun value -> `Int value) content_generation)
           @ json_opt "stop_reason"
             (Option.map
                (fun reason ->
                   `String (Agent_core.Types.stop_reason_to_string reason))
                stop_reason)
           @ json_opt "usage" (Option.map delta_usage_to_json usage))
      in
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_message_delta value)
  | Agent_core_stream_message_stop owner ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_message_stop
        (match owner with None -> `Null | Some owner -> response_identity_to_json owner))
  | Agent_core_stream_ping ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_ping `Null)
  | Agent_core_content_block_start
      { index; content_type; tool_call_id; tool_call_name } ->
      let value =
        `Assoc
          ([ "index", `Int index
           ; "content_type", `String content_type
           ]
           @ json_opt "tool_call_id"
               (Option.map (fun value -> `String value) tool_call_id)
           @ json_opt "tool_call_name"
               (Option.map (fun value -> `String value) tool_call_name))
      in
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_content_block_start value)
  | Model_content_activity activity ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_model_content_activity
                     (model_content_activity_to_json activity))
  | Agent_core_content_block_stop { index } ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_content_block_stop
                     (`Assoc [ "index", `Int index ]))
  | Agent_core_thinking_snapshot {index;snapshot;response} ->
      state,Some(custom ~timestamp state Keeper_chat_wire_t.Keeper_thinking_snapshot
        (`Assoc(["index",`Int index;"snapshot",`String snapshot
           ;"response",response_identity_to_json response])))
  | Agent_core_thinking_delta { index; delta; response } ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_thinking_delta
                     (`Assoc ([ "index", `Int index; "delta", `String delta ]
                       @ json_opt "response" (Option.map response_identity_to_json response))))
  | Agent_core_thinking_signature_delta { index; signature_bytes } ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_thinking_signature_delta
                     (`Assoc
                        [ "index", `Int index
                        ; "signature_bytes", `Int signature_bytes
                        ]))
  | Agent_core_media_delta media ->
      (match attachment_id_of_url media.media_ref with
       | Some _ ->
         let value =
           attachment_event_json
             ?base_path
             ~origin:"model_generated"
             ~role:"assistant"
             ~mime_type:media.media_type
             ~block_index:media.index
             ~response:media.response
             ~url:media.media_ref
             ()
         in
         state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_attachment value)
       | None ->
         state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_media_delta (generated_media_to_json media)))
  | Agent_core_stream_protocol_error error ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_protocol_error
                     (stream_protocol_error_to_json error))
  | Reply_details event ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_reply_details
                     (reply_details_to_json event))
  | Batch_bound {operation_id; execution_id} ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_chat_batch_bound
        (`Assoc ["operation_id", `String (Keeper_chat_operation.Operation_id.to_string operation_id);
          "execution_id", `String (Keeper_chat_operation.Operation_id.to_string execution_id)]))
  | Continuation_checkpoint event ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_continuation_checkpoint
                     (continuation_checkpoint_to_json event))
  | Native_tool_start tool ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_native_tool_start (native_tool_to_json tool))
  | Native_tool_progress (tool, progress) ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_native_tool_progress
        (native_tool_to_json ~progress tool))
  | Native_tool_end (tool, completion) ->
      let value = native_tool_to_json ~completion tool in
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_native_tool_end value)
  | Tool_call_start { occurrence; tool_call_id; tool_call_name } ->
      (match tool_call state occurrence tool_call_id with
       | None -> state, None
       | Some tool_call ->
         ( state
         , Some
             (Ag_ui.tool_call_start ~timestamp ~thread_id:state.thread_id ~tool_call_name
                tool_call) ))
  | Tool_call_admitted { occurrence; tool_call_id; provider_tool_name; tool_call_name } ->
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_call_admitted
        (`Assoc ([ "toolStreamScope", `Int occurrence.stream_scope
                 ; "toolCallBlockIndex", `Int occurrence.block_index
                 ; "providerToolName", `String provider_tool_name
                 ; "toolCallName", `String tool_call_name ]
                 @ json_opt "providerMessageId" (Option.map (fun value -> `String value) occurrence.provider_message_id)
                 @ json_opt "toolCallId" (Option.map (fun value -> `String value) tool_call_id))))
  | Tool_call_args { occurrence; tool_call_id; delta } ->
      (match tool_call state occurrence tool_call_id with
       | None -> state, None
       | Some tool_call ->
         ( state
         , Some
             (Ag_ui.tool_call_args ~timestamp ~thread_id:state.thread_id
                tool_call
                (Ag_ui.Arguments_delta delta)) ))
  | Tool_call_args_snapshot { occurrence; tool_call_id; snapshot } ->
      (match tool_call state occurrence tool_call_id with
       | None -> state, None
       | Some tool_call ->
         ( state
         , Some
             (Ag_ui.tool_call_args ~timestamp ~thread_id:state.thread_id
                tool_call
                (Ag_ui.Arguments_snapshot snapshot)) ))
  | Tool_call_end { occurrence; tool_call_id } ->
      (match tool_call state occurrence tool_call_id with
       | None -> state, None
       | Some tool_call ->
         ( state
         , Some
             (Ag_ui.tool_call_end ~timestamp ~thread_id:state.thread_id
                tool_call) ))
  | Tool_approval_requested { tool_call_id; approval_id; tool_call_name; args; question; because } ->
      ( state
      , Some
          (custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_approval_requested
             (`Assoc
                [ ("tool_call_id", `String tool_call_id)
                ; ("approval_id", `String approval_id)
                ; ("tool_call_name", `String tool_call_name)
                ; ("args", `String args)
                ; ("question", `String question)
                ; ("because", `String because)
                ])) )
  | Tool_approval_settled { tool_call_id; approval_id; outcome } ->
      ( state
      , Some
          (custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_approval_settled
             (`Assoc
                [ "tool_call_id", `String tool_call_id
                ; "approval_id", `String approval_id
                ; "outcome", `String outcome
                ])) )
  | Tool_result_ready { occurrence; tool_call_id; execution_id; is_error } ->
      ( state
      , Some
          (custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_result_ready
             (`Assoc
                ([ "toolStreamScope", `Int occurrence.stream_scope
                 ; "toolCallBlockIndex", `Int occurrence.block_index
                 ; "executionId", `String (Ids.Execution_id.to_string execution_id)
                 ]
                 @ json_opt "providerMessageId"
                     (Option.map (fun value -> `String value) occurrence.provider_message_id)
                 @ json_opt "toolCallId"
                     (Option.map (fun value -> `String value) tool_call_id)
                 @ json_opt "isError"
                     (Option.map (fun value -> `Bool value) is_error)))) )
  | Tool_transcript_committed { delivery_key; execution_id; ordinal } ->
      (state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_transcript_committed
        (`Assoc [ "deliveryKey", Keeper_chat_delivery_identity.delivery_key_to_yojson delivery_key
                ; "executionId", `String (Ids.Execution_id.to_string execution_id)
                ; "ordinal", `Int ordinal ])))
  | Attachment_emitted { attachment_id; role; tool_call_id; caption } ->
      let origin =
        match role with
        | Attachment_user -> "user_upload"
        | Attachment_tool -> "tool_capture"
        | Attachment_assistant -> "model_generated"
      in
      let value =
        attachment_event_json
          ?base_path
          ~origin
          ~role:(attachment_role_to_string role)
          ?tool_call_id
          ?caption
          ~url:(Attachment_store.url_of_id attachment_id)
          ()
      in
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_attachment value)
  | Image_block { url; caption } ->
      let value =
        attachment_event_json
          ?base_path
          ~origin:"model_generated"
          ~role:"assistant"
          ~mime_type:"image/png"
          ?caption
          ~url
          ()
      in
      state, Some (custom ~timestamp state Keeper_chat_wire_t.Keeper_attachment value)
  | Link_block _
  | Status_block _
  | Audio_block _
  | Tool_context_block _ -> state, None
  | Event_error { message } ->
      ( { state with open_turn = None }
      , Some
          (Ag_ui.run_error ~timestamp ~message ~code:public_error_code ()) )
  | Run_finished { run_id } ->
      let state = { state with run_id = Some run_id; open_turn = None } in
      ( state
      , Some
          (Ag_ui.run_finished ~timestamp ~thread_id:state.thread_id ~run_id ()) )

let project ?base_path ~seq ~timestamp ~redact_text state event =
  let state, frame = project_event ?base_path ~seq ~timestamp ~redact_text state event in
  ( state
  , List.mapi
      (fun index event -> { Chat_frame_position.seq; index }, event)
      (Option.to_list frame) )
