module Keeper_chat_wire_t = Keeper_chat_wire.Keeper_chat_wire_t

(* The run and turn the latest [Run_started] opened, until that turn's
   [Run_finished] or [Event_error] closes it. [turn] is the [Run_started]'s
   journal seq; a tool call's id needs both (Ag_ui.tool_call_id). *)
type open_turn =
  { turn_run_id : string
  ; turn : int
  }

(* A tool call a 1.0 client holds open, with the arguments text its
   TOOL_CALL_ARGS deltas built so far, stored newest fragment first. *)
type open_tool_call =
  { call : Ag_ui.tool_call
  ; argument_fragments : string list
  }

(* The items a 1.0 client holds open: the text message of the response
   writing now, the thinking block streaming now, and the tool calls started
   and not ended, oldest first. A turn's end and a provider retry close them
   all (RFC-agui-1-0-conformance D2, 「끊긴 item」). *)
type t =
  { thread_id : string
  ; run_id : string option
  ; open_turn : open_turn option
  ; open_message : Ag_ui.text_message option
  ; open_reasoning : Ag_ui.reasoning option
  ; open_tool_calls : open_tool_call list
  }

let initial =
  { thread_id = Ag_ui.default_thread_id
  ; run_id = None
  ; open_turn = None
  ; open_message = None
  ; open_reasoning = None
  ; open_tool_calls = []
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

(* One provider response is one message. Unobserved_scope (Some n), read
   only from journal lines, names scope n of the open turn, the same response
   an observed delta of that scope names. Like tool events, text outside an
   open turn has no frame. *)
let text_message state (response : Ag_ui.text_response) : Ag_ui.text_message option =
  match state.open_turn with
  | None -> None
  | Some { turn_run_id; turn } ->
    let author : Ag_ui.message_author =
      match response with
      | Observed_response { response_scope; _ } -> Provider_scope response_scope
      | Unobserved_scope (Some scope) -> Provider_scope scope
      | Unobserved_scope None -> Server_written
    in
    Some { message_run_id = turn_run_id; message_turn = turn; author }

(* An item is the one its id names, as for tool calls: the wire tells two
   items apart by id alone. *)
let same_text_message a b = String.equal (Ag_ui.text_message_id a) (Ag_ui.text_message_id b)

(* A thinking delta without a response comes only from journal lines written
   before thinking carried one; it names no block, so it has no frame. *)
let reasoning state ~index (response : Ag_ui.response_identity option) : Ag_ui.reasoning option =
  match state.open_turn, response with
  | Some { turn_run_id; turn }, Some response ->
    Some { reasoning_run_id = turn_run_id; reasoning_turn = turn; response; block_index = index }
  | None, (Some _ | None) | Some _, None -> None

let same_reasoning a b = String.equal (Ag_ui.reasoning_id a) (Ag_ui.reasoning_id b)

(* Whether [message] and [reasoning] belong to one provider response: same
   turn and same stream scope. Another response's item must close first;
   the same response keeps both (thinking and text of one answer). *)
let same_response_message_reasoning (message : Ag_ui.text_message)
    (reasoning : Ag_ui.reasoning) =
  match message.author, reasoning with
  | Ag_ui.Provider_scope scope, _ ->
    Int.equal message.message_turn reasoning.reasoning_turn
    && Int.equal scope reasoning.response.response_scope
  | Ag_ui.Server_written, _ -> false

let close_message ~timestamp state =
  match state.open_message with
  | None -> state, []
  | Some message ->
    ( { state with open_message = None }
    , [ Ag_ui.text_message_end ~timestamp ~thread_id:state.thread_id
          ~run_id:message.message_run_id ~message_id:(Ag_ui.text_message_id message) () ] )

let close_reasoning ~timestamp state =
  match state.open_reasoning with
  | None -> state, []
  | Some r ->
    ( { state with open_reasoning = None }
    , [ Ag_ui.reasoning_message_end ~timestamp ~thread_id:state.thread_id r
      ; Ag_ui.reasoning_end ~timestamp ~thread_id:state.thread_id r ] )

let close_open_items ~timestamp state =
  let state, reasoning = close_reasoning ~timestamp state in
  let state, message = close_message ~timestamp state in
  let tool_calls =
    List.map (fun { call; argument_fragments = _ } ->
      Ag_ui.tool_call_end ~timestamp ~thread_id:state.thread_id call)
      state.open_tool_calls
  in
  { state with open_tool_calls = [] }, reasoning @ message @ tool_calls

let same_tool_call (a : Ag_ui.tool_call) (b : Ag_ui.tool_call) =
  String.equal (Ag_ui.tool_call_id a) (Ag_ui.tool_call_id b)

let is_open_call call { call = open_call; argument_fragments = _ } = same_tool_call call open_call

(* The arguments text this call's frames built so far: empty for a call not
   open, whose frames a client cannot hold. *)
let arguments_sent state call =
  match List.find_opt (is_open_call call) state.open_tool_calls with
  | Some { argument_fragments; _ } -> String.concat "" (List.rev argument_fragments)
  | None -> ""

let update_arguments state call f =
  { state with
    open_tool_calls =
      List.map (fun open_call ->
        if is_open_call call open_call then
          { open_call with argument_fragments = f open_call.argument_fragments }
        else open_call)
        state.open_tool_calls }

(* How a provider snapshot of the whole arguments text reaches a 1.0 client,
   which only appends (RFC-agui-1-0-conformance Q5). The same text again
   adds nothing. A text that extends what was sent goes as the added part.
   One that rewrites it has no 1.0 frame: masc.KEEPER_TOOL_CALL_ARGS_REPLACED
   carries it, and a 1.0 client keeps the text it built. *)
type snapshot_frame =
  | Snapshot_adds_nothing
  | Snapshot_extends of string
  | Snapshot_rewrites

let snapshot_frame ~sent snapshot =
  if String.equal sent snapshot then Snapshot_adds_nothing
  else if String.starts_with ~prefix:sent snapshot
  then
    Snapshot_extends
      (String.sub snapshot (String.length sent) (String.length snapshot - String.length sent))
  else Snapshot_rewrites

let json_opt key value =
  match value with
  | None -> []
  | Some value -> [ key, value ]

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
  (* The journal's Run_started, Run_finished and Event_error bound a turn.
     The run is the operation: its head and end come from the operation
     record, not from here (RFC-agui-1-0-conformance D2 「턴 경계」). *)
  | Run_started { run_id; thread_id } ->
      (* A turn whose end missed the journal leaves its items open. They
         belong to that turn, so they close before the next one starts
         rather than inside it. *)
      let state, closed = close_open_items ~timestamp state in
      let state =
        { state with thread_id; run_id = Some run_id
        ; open_turn = Some { turn_run_id = run_id; turn = seq } }
      in
      ( state
      , closed @ [ custom ~timestamp state Keeper_chat_wire_t.Keeper_turn_started (`Assoc []) ] )
  | Text_message_start _ ->
      (* The route opens one message per turn in the journal. On the wire a
         message is one provider response, opened by its first text. *)
      state, []
  | Text_delta {text; response} ->
      (match text_message state response with
       | None -> state, []
       | Some message ->
         let message_id = Ag_ui.text_message_id message in
         let state, opened =
           match state.open_message with
           | Some current when same_text_message current message -> state, []
           | Some _ | None ->
             let state, closed =
               match state.open_reasoning with
               | Some r when not (same_response_message_reasoning message r) ->
                 let state, closed = close_reasoning ~timestamp state in
                 let state, closed_msg = close_message ~timestamp state in
                 state, closed @ closed_msg
               | Some _ | None ->
                 let state, closed = close_message ~timestamp state in
                 state, closed
             in
             ( { state with open_message = Some message }
             , closed
               @ [ Ag_ui.text_message_start ~timestamp ~thread_id:state.thread_id
                     ~run_id:message.message_run_id ~message_id ~role:Ag_ui.Assistant () ] )
         in
         ( state
         , opened
           @ [ Ag_ui.text_message_content ~timestamp ~thread_id:state.thread_id
                 ~run_id:message.message_run_id ~message_id ~text_response:response
                 ~delta:text () ] ))
  | Text_message_end -> close_message ~timestamp state
  | External_effect_completed { target } ->
      (* A typed target names the real destination so the dashboard stops
         assuming an external connector (#28374). *)
      let value =
        `Assoc [ "target", Keeper_surface_post.delivery_target_to_yojson target ]
      in
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_external_effect_completed value ]
  | Agent_core_stream_connected ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_connected `Null ]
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
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_runtime_attempt_started value ]
  | Provider_retry_observed { attempt; retry } ->
      let state, closed = close_open_items ~timestamp state in
      state, closed @ [ custom ~timestamp state Keeper_chat_wire_t.Keeper_provider_retry
        (`Assoc ["attempt", Runtime_native_tasks.attempt_to_json attempt;
                 "retry", Runtime_claude_api_retry.to_json retry]) ]
  | Agent_core_stream_message_start { content_generation; stream_scope; provider_message_id; model; usage } ->
      let value =
        `Assoc
          ([ "stream_scope", `Int stream_scope; "provider_message_id", `String provider_message_id
           ; "model", `String model
           ]
           @ json_opt "content_generation" (Option.map (fun value -> `Int value) content_generation)
       @ json_opt "usage" (Option.map api_usage_to_json usage))
      in
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_message_start value ]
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
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_message_delta value ]
  | Agent_core_stream_message_stop owner ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_message_stop
        (match owner with None -> `Null | Some owner -> response_identity_to_json owner) ]
  | Agent_core_stream_ping ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_ping `Null ]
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
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_content_block_start value ]
  | Model_content_activity activity ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_model_content_activity
                     (model_content_activity_to_json activity) ]
  | Agent_core_content_block_stop { index } ->
      let state, closed =
        match state.open_reasoning with
        | Some r when Int.equal r.block_index index -> close_reasoning ~timestamp state
        | Some _ | None -> state, []
      in
      state, closed @ [ custom ~timestamp state Keeper_chat_wire_t.Keeper_content_block_stop
                     (`Assoc [ "index", `Int index ]) ]
  | Agent_core_thinking_snapshot {index;snapshot;response} ->
      state,[ custom ~timestamp state Keeper_chat_wire_t.Keeper_thinking_snapshot
        (`Assoc(["index",`Int index;"snapshot",`String snapshot
           ;"response",response_identity_to_json response])) ]
  | Agent_core_thinking_delta { index; delta; response } ->
      (match reasoning state ~index response with
       | None -> state, []
       | Some r ->
         let state, opened =
           match state.open_reasoning with
           | Some current when same_reasoning current r -> state, []
           | Some _ | None ->
             let state, closed =
               match state.open_message with
               | Some m when not (same_response_message_reasoning m r) ->
                 let state, closed = close_message ~timestamp state in
                 let state, closed_reasoning = close_reasoning ~timestamp state in
                 state, closed @ closed_reasoning
               | Some _ | None ->
                 let state, closed = close_reasoning ~timestamp state in
                 state, closed
             in
             ( { state with open_reasoning = Some r }
             , closed
               @ [ Ag_ui.reasoning_start ~timestamp ~thread_id:state.thread_id r
                 ; Ag_ui.reasoning_message_start ~timestamp ~thread_id:state.thread_id r ] )
         in
         state, opened @ [ Ag_ui.reasoning_message_content ~timestamp ~thread_id:state.thread_id ~delta r ])
  | Agent_core_thinking_signature_delta { index; signature_bytes } ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_thinking_signature_delta
                     (`Assoc
                        [ "index", `Int index
                        ; "signature_bytes", `Int signature_bytes
                        ]) ]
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
         state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_attachment value ]
       | None ->
         state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_media_delta (generated_media_to_json media) ])
  | Agent_core_stream_protocol_error error ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_stream_protocol_error
                     (stream_protocol_error_to_json error) ]
  | Reply_details event ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_reply_details
                     (reply_details_to_json event) ]
  | Batch_bound {operation_id; execution_id} ->
      let value : Keeper_chat_wire_t.chat_batch_bound =
        { operation_id = Keeper_chat_operation.Operation_id.to_string operation_id
        ; execution_id = Keeper_chat_operation.Operation_id.to_string execution_id
        }
      in
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_chat_batch_bound
        (Yojson.Safe.from_string (Keeper_chat_wire.Keeper_chat_wire_j.string_of_chat_batch_bound value)) ]
  | Continuation_checkpoint event ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_continuation_checkpoint
                     (continuation_checkpoint_to_json event) ]
  | Native_tool_start tool ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_native_tool_start (native_tool_to_json tool) ]
  | Native_tool_progress (tool, progress) ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_native_tool_progress
        (native_tool_to_json ~progress tool) ]
  | Native_tool_end (tool, completion) ->
      let value = native_tool_to_json ~completion tool in
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_native_tool_end value ]
  | Tool_call_start { occurrence; tool_call_id; tool_call_name } ->
      (match tool_call state occurrence tool_call_id with
       | None -> state, []
       | Some tool_call ->
         let open_tool_calls =
           if List.exists (is_open_call tool_call) state.open_tool_calls
           then state.open_tool_calls
           else state.open_tool_calls @ [ { call = tool_call; argument_fragments = [] } ]
         in
         ( { state with open_tool_calls }
         , [ Ag_ui.tool_call_start ~timestamp ~thread_id:state.thread_id ~tool_call_name
                tool_call ] ))
  | Tool_call_admitted { occurrence; tool_call_id; provider_tool_name; tool_call_name } ->
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_call_admitted
        (`Assoc ([ "toolStreamScope", `Int occurrence.stream_scope
                 ; "toolCallBlockIndex", `Int occurrence.block_index
                 ; "providerToolName", `String provider_tool_name
                 ; "toolCallName", `String tool_call_name ]
                 @ json_opt "providerMessageId" (Option.map (fun value -> `String value) occurrence.provider_message_id)
                 @ json_opt "toolCallId" (Option.map (fun value -> `String value) tool_call_id))) ]
  | Tool_call_args { occurrence; tool_call_id; delta } ->
      (match tool_call state occurrence tool_call_id with
       | None -> state, []
       | Some tool_call ->
         ( update_arguments state tool_call (fun fragments -> delta :: fragments)
         , [ Ag_ui.tool_call_args ~timestamp ~thread_id:state.thread_id tool_call ~delta ] ))
  | Tool_call_args_snapshot { occurrence; tool_call_id; snapshot } ->
      (match tool_call state occurrence tool_call_id with
       | None -> state, []
       | Some tool_call ->
         let state' = update_arguments state tool_call (fun _ -> [snapshot]) in
         (match snapshot_frame ~sent:(arguments_sent state tool_call) snapshot with
          | Snapshot_adds_nothing -> state', []
          | Snapshot_extends delta ->
            ( state'
            , [ Ag_ui.tool_call_args ~timestamp ~thread_id:state.thread_id tool_call ~delta ] )
          | Snapshot_rewrites ->
            ( state'
            , [ Ag_ui.tool_call_args_replaced ~timestamp ~thread_id:state.thread_id tool_call
                  ~snapshot ] )))
  | Tool_call_end { occurrence; tool_call_id } ->
      (match tool_call state occurrence tool_call_id with
       | None -> state, []
       | Some tool_call ->
         ( { state with
             open_tool_calls =
               List.filter (fun open_call -> not (is_open_call tool_call open_call))
                 state.open_tool_calls }
         , [ Ag_ui.tool_call_end ~timestamp ~thread_id:state.thread_id
                tool_call ] ))
  | Tool_approval_requested { tool_call_id; approval_id; tool_call_name; args; question; because } ->
      ( state
      , [ custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_approval_requested
             (`Assoc
                [ ("tool_call_id", `String tool_call_id)
                ; ("approval_id", `String approval_id)
                ; ("tool_call_name", `String tool_call_name)
                ; ("args", `String args)
                ; ("question", `String question)
                ; ("because", `String because)
                ]) ] )
  | Tool_approval_settled { tool_call_id; approval_id; outcome } ->
      ( state
      , [ custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_approval_settled
             (`Assoc
                [ "tool_call_id", `String tool_call_id
                ; "approval_id", `String approval_id
                ; "outcome", `String outcome
                ]) ] )
  | Tool_result_ready { occurrence; tool_call_id; execution_id; is_error } ->
      ( state
      , [ custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_result_ready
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
                     (Option.map (fun value -> `Bool value) is_error))) ] )
  | Tool_transcript_committed { delivery_key; execution_id; ordinal } ->
      (state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_tool_transcript_committed
        (`Assoc [ "deliveryKey", Keeper_chat_delivery_identity.delivery_key_to_yojson delivery_key
                ; "executionId", `String (Ids.Execution_id.to_string execution_id)
                ; "ordinal", `Int ordinal ]) ])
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
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_attachment value ]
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
      state, [ custom ~timestamp state Keeper_chat_wire_t.Keeper_attachment value ]
  | Link_block _
  | Status_block _
  | Audio_block _
  | Tool_context_block _ -> state, []
  | Event_error { message } ->
      let state, closed = close_open_items ~timestamp state in
      let value = `Assoc [ "message", `String message; "code", `String public_error_code ] in
      ( { state with open_turn = None }
      , closed @ [ custom ~timestamp state Keeper_chat_wire_t.Keeper_turn_failed value ] )
  | Run_finished { run_id } ->
      let state, closed = close_open_items ~timestamp state in
      let state = { state with run_id = Some run_id; open_turn = None } in
      ( state
      , closed @ [ custom ~timestamp state Keeper_chat_wire_t.Keeper_turn_finished (`Assoc []) ] )

let project ?base_path ~seq ~timestamp ~redact_text state event =
  let state, frames = project_event ?base_path ~seq ~timestamp ~redact_text state event in
  ( state
  , List.mapi (fun index event -> { Chat_frame_position.seq; index }, event) frames )
